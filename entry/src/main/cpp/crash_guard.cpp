#include "crash_guard.h"

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <dlfcn.h>
#include <fcntl.h>
#include <hilog/log.h>
#include <setjmp.h>
#include <signal.h>
#include <sstream>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <ucontext.h>
#include <unistd.h>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x4741
#define LOG_TAG "GalCrashGuard"

extern "C" {
extern char** environ;
}

namespace harmonygal {

namespace {

char g_filesDir[512] = "/data/storage/el2/base/files";
char g_crashPath[560] = "/data/storage/el2/base/files/crash.txt";
volatile sig_atomic_t g_installed = 0;
volatile sig_atomic_t g_inCrashHandler = 0;
thread_local volatile sig_atomic_t g_inExecProbe = 0;
thread_local sigjmp_buf g_execProbeJmp;

void WriteRaw(int fd, const char* s) {
    if (fd >= 0 && s != nullptr) {
        ssize_t r = write(fd, s, std::strlen(s));
        (void)r;
    }
}

void FatalSignalHandler(int sig, siginfo_t* info, void* uctx) {
    // Safe catch during Hardware ExecMem Probe (prevents crash on kernels that silently ignore mprotect)
    if (g_inExecProbe && (sig == SIGSEGV || sig == SIGBUS || sig == SIGILL)) {
        g_inExecProbe = 0;
        siglongjmp(g_execProbeJmp, sig);
    }

    // Seccomp SIGSYS emulation for NUMA/rseq syscalls (learned from cocolinfff/HSL)
    if (sig == SIGSYS && uctx != nullptr) {
#if defined(__aarch64__)
        auto* uc = static_cast<ucontext_t*>(uctx);
        int nr = info != nullptr ? info->si_syscall : static_cast<int>(uc->uc_mcontext.regs[8]);
        if (nr == 235 || nr == 236 || nr == 237 || nr == 239 || nr == 283 || nr == 293) {
            uc->uc_mcontext.regs[0] = static_cast<uint64_t>(-ENOSYS);
            return;
        }
#endif
    }

    if (g_inCrashHandler) {
        _exit(128 + sig);
    }
    g_inCrashHandler = 1;

    int fd = open(g_crashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    char buf[512];
    int n = std::snprintf(
        buf, sizeof(buf),
        "HarmonyGalSteam Native Crash Report\nSignal: %d | si_code: %d | fault_addr: %p\n",
        sig,
        info != nullptr ? info->si_code : 0,
        info != nullptr ? info->si_addr : nullptr
    );
    if (n > 0) {
        WriteRaw(fd, buf);
        OH_LOG_ERROR(LOG_APP, "%{public}s", buf);
    }

#if defined(__aarch64__)
    if (uctx != nullptr) {
        auto* uc = static_cast<ucontext_t*>(uctx);
        int m = std::snprintf(
            buf, sizeof(buf),
            "ARM64 pc=0x%lx lr=0x%lx sp=0x%lx fp=0x%lx\n",
            static_cast<unsigned long>(uc->uc_mcontext.pc),
            static_cast<unsigned long>(uc->uc_mcontext.regs[30]),
            static_cast<unsigned long>(uc->uc_mcontext.sp),
            static_cast<unsigned long>(uc->uc_mcontext.regs[29])
        );
        if (m > 0) {
            WriteRaw(fd, buf);
            OH_LOG_ERROR(LOG_APP, "%{public}s", buf);
        }
    }
#endif

    if (fd >= 0) {
        fsync(fd);
        close(fd);
    }

    // Re-raise with default handler so HarmonyOS FaultLogger also records the crash
    signal(sig, SIG_DFL);
    raise(sig);
}

std::string EscapeJsonStr(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        if (c == '"') out += "\\\"";
        else if (c == '\\') out += "\\\\";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else out.push_back(c);
    }
    return out;
}

std::vector<std::string> SplitByChar(const std::string& s, char delim) {
    std::vector<std::string> parts;
    size_t start = 0;
    while (start <= s.size()) {
        size_t idx = s.find(delim, start);
        if (idx == std::string::npos) {
            std::string sub = s.substr(start);
            if (!sub.empty()) parts.push_back(sub);
            break;
        }
        std::string sub = s.substr(start, idx - start);
        if (!sub.empty()) parts.push_back(sub);
        start = idx + 1;
    }
    return parts;
}

} // namespace

void CrashGuard::Install(const std::string& filesDir) {
    if (!filesDir.empty() && filesDir.size() < sizeof(g_filesDir) - 1) {
        std::strncpy(g_filesDir, filesDir.c_str(), sizeof(g_filesDir) - 1);
        g_filesDir[sizeof(g_filesDir) - 1] = '\0';
        std::snprintf(g_crashPath, sizeof(g_crashPath), "%s/crash.txt", g_filesDir);

        // Rotate previous crash.txt -> crash.prev.txt so user diagnostics are preserved
        struct stat st{};
        if (stat(g_crashPath, &st) == 0 && st.st_size > 0) {
            char prevPath[580];
            std::snprintf(prevPath, sizeof(prevPath), "%s/crash.prev.txt", g_filesDir);
            rename(g_crashPath, prevPath);
        }
    }

    if (g_installed) {
        return;
    }
    g_installed = 1;

    struct sigaction sa{};
    sa.sa_sigaction = FatalSignalHandler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);

    sigaction(SIGSEGV, &sa, nullptr);
    sigaction(SIGBUS, &sa, nullptr);
    sigaction(SIGABRT, &sa, nullptr);
    sigaction(SIGFPE, &sa, nullptr);
    sigaction(SIGILL, &sa, nullptr);
    sigaction(SIGSYS, &sa, nullptr);

    OH_LOG_INFO(LOG_APP, "Installed HarmonyGalSteam Native CrashGuard (dir=%{public}s)", g_filesDir);
}

std::string CrashGuard::ReadLastCrashReport(const std::string& filesDir) {
    std::string dir = filesDir.empty() ? std::string(g_filesDir) : filesDir;
    const char* names[] = { "/crash.txt", "/crash.prev.txt" };
    for (const char* nm : names) {
        std::string p = dir + nm;
        int fd = open(p.c_str(), O_RDONLY);
        if (fd >= 0) {
            char buf[4096];
            ssize_t r = read(fd, buf, sizeof(buf) - 1);
            close(fd);
            if (r > 0) {
                buf[r] = '\0';
                return std::string(buf, static_cast<size_t>(r));
            }
        }
    }
    return "";
}

int64_t CrashGuard::StatFileSize(const std::string& filePath) {
    if (filePath.empty()) return -1;
    struct stat st{};
    if (stat(filePath.c_str(), &st) != 0) {
        return -1;
    }
    return static_cast<int64_t>(st.st_size);
}

std::string CrashGuard::ProbeExecMemCapability() {
    // Ensure our SIGSEGV probe guard is installed first
    if (!g_installed) {
        Install("");
    }

    bool anonRwx = false;
    int errnoRwx = 0;
    void* pRwx = mmap(nullptr, 4096, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (pRwx != MAP_FAILED) {
        anonRwx = true;
        munmap(pRwx, 4096);
    } else {
        errnoRwx = errno;
    }

    bool anonRwToRx = false;
    bool anonExecExecuted = false;
    int errnoRwToRx = 0;
    void* pRw = mmap(nullptr, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (pRw != MAP_FAILED) {
#if defined(__aarch64__)
        // ARM64: mov w0, #42 (0x52800540); ret (0xD65F03C0)
        uint32_t code[2] = { 0x52800540u, 0xD65F03C0u };
        std::memcpy(pRw, code, sizeof(code));
        __builtin___clear_cache(static_cast<char*>(pRw), static_cast<char*>(pRw) + sizeof(code));
#endif
        if (mprotect(pRw, 4096, PROT_READ | PROT_EXEC) == 0) {
            anonRwToRx = true;
#if defined(__aarch64__)
            using Fn = int (*)();
            Fn fn = reinterpret_cast<Fn>(pRw);
            if (sigsetjmp(g_execProbeJmp, 1) == 0) {
                g_inExecProbe = 1;
                int res = fn();
                g_inExecProbe = 0;
                anonExecExecuted = (res == 42);
            } else {
                g_inExecProbe = 0;
                anonExecExecuted = false;
            }
#endif
        } else {
            errnoRwToRx = errno;
        }
        munmap(pRw, 4096);
    } else {
        errnoRwToRx = errno;
    }

    // Safely test fork() support (WineHua's phone process backend)
    bool forkSupported = false;
    int errnoFork = 0;
    pid_t pid = fork();
    if (pid == 0) {
        _exit(42);
    } else if (pid > 0) {
        int status = 0;
        waitpid(pid, &status, 0);
        if (WIFEXITED(status) && WEXITSTATUS(status) == 42) {
            forkSupported = true;
        }
    } else {
        errnoFork = errno;
    }

    std::string summary;
    if (anonExecExecuted && forkSupported) {
        summary = "本机内核已开放匿名可执行内存(RW→RX)与 fork：支持本地直跑 Box64+Wine 容器 + 全量原生 Galgame 内核！";
    } else if (anonExecExecuted) {
        summary = "本机支持匿名可执行内存(RW→RX)，但不支持 fork（平板/PC 可走 NCP 子进程模式）+ 全量原生 Galgame 内核。";
    } else {
        summary = "本机内核拒绝匿名页 PROT_EXEC（errno=" + std::to_string(errnoRwToRx) +
                  "，纯血鸿蒙手机安全策略限制）：本地 100% 满速原生运行 Kirikiri/Ren'Py/Artemis/ONS/HTML5 Galgame；闭源 x86 .exe 可一键对接 WineHua 或 USB/局域网容器桌面。";
    }

    std::ostringstream oss;
    oss << "{\"anonRwx\":" << (anonRwx ? "true" : "false")
        << ",\"anonRwToRx\":" << (anonRwToRx ? "true" : "false")
        << ",\"anonExecExecuted\":" << (anonExecExecuted ? "true" : "false")
        << ",\"forkSupported\":" << (forkSupported ? "true" : "false")
        << ",\"errnoRwx\":" << errnoRwx
        << ",\"errnoRwToRx\":" << errnoRwToRx
        << ",\"errnoFork\":" << errnoFork
#if defined(__aarch64__)
        << ",\"arch\":\"arm64-v8a\""
#else
        << ",\"arch\":\"other\""
#endif
        << ",\"summary\":\"" << EscapeJsonStr(summary) << "\"}";
    OH_LOG_INFO(LOG_APP, "ExecMemProbe: %{public}s", oss.str().c_str());
    return oss.str();
}

std::string CrashGuard::LaunchBox64ForkChild(
    const std::string& box64SoPath,
    const std::string& targetElf,
    const std::string& argsJoined,
    const std::string& envJoined,
    const std::string& workDir
) {
    if (box64SoPath.empty() || targetElf.empty()) {
        return "{\"ok\":false,\"pid\":0,\"error\":\"Missing box64SoPath or targetElf\"}";
    }
    struct stat st{};
    if (stat(targetElf.c_str(), &st) != 0) {
        return "{\"ok\":false,\"pid\":0,\"error\":\"Target executable not found\"}";
    }

    std::string logPath = workDir.empty() ? (std::string(g_filesDir) + "/box64_child.log") : (workDir + "/box64_child.log");

    // HarmonyBox best practice: NEVER dlopen libbox64.so in parent process; only dlopen inside forked child!
    pid_t pid = fork();
    if (pid < 0) {
        return "{\"ok\":false,\"pid\":0,\"error\":\"fork() denied by sandbox errno=" + std::to_string(errno) + "\"}";
    }
    if (pid == 0) {
        int logFd = open(logPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (logFd >= 0) {
            dup2(logFd, STDOUT_FILENO);
            dup2(logFd, STDERR_FILENO);
            close(logFd);
        }
        if (!workDir.empty()) {
            (void)chdir(workDir.c_str());
        }
        auto envs = SplitByChar(envJoined, '\n');
        for (const auto& kv : envs) {
            size_t eq = kv.find('=');
            if (eq != std::string::npos && eq > 0) {
                setenv(kv.substr(0, eq).c_str(), kv.substr(eq + 1).c_str(), 1);
            }
        }

        void* handle = dlopen(box64SoPath.c_str(), RTLD_NOW | RTLD_LOCAL);
        if (handle == nullptr) {
            std::fprintf(stderr, "[HarmonyGalBox64] dlopen(%s) failed: %s\n", box64SoPath.c_str(), dlerror());
            _exit(127);
        }

        using Box64MainFn = int (*)(int, char**, char**);
        auto fn = reinterpret_cast<Box64MainFn>(dlsym(handle, "box64_hmos_main"));
        if (fn == nullptr) {
            fn = reinterpret_cast<Box64MainFn>(dlsym(handle, "box64_run"));
        }
        if (fn == nullptr) {
            std::fprintf(stderr, "[HarmonyGalBox64] Neither box64_hmos_main nor box64_run found in %s\n", box64SoPath.c_str());
            _exit(126);
        }

        std::vector<std::string> argVec;
        argVec.push_back("box64");
        argVec.push_back(targetElf);
        auto extraArgs = SplitByChar(argsJoined, '\n');
        for (const auto& a : extraArgs) argVec.push_back(a);

        std::vector<char*> argv;
        for (auto& s : argVec) argv.push_back(s.data());
        argv.push_back(nullptr);

        int rc = fn(static_cast<int>(argv.size() - 1), argv.data(), ::environ);
        _exit(rc);
    }

    std::ostringstream oss;
    oss << "{\"ok\":true,\"pid\":" << pid << ",\"logPath\":\"" << EscapeJsonStr(logPath) << "\",\"error\":\"\"}";
    return oss.str();
}

} // namespace harmonygal
