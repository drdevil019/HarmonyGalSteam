#pragma once

#include <cstdint>
#include <string>

namespace harmonygal {

class CrashGuard {
public:
    static void Install(const std::string& filesDir);
    static std::string ReadLastCrashReport(const std::string& filesDir);
    static int64_t StatFileSize(const std::string& filePath);
    static std::string ProbeExecMemCapability();
    static std::string LaunchBox64ForkChild(
        const std::string& box64SoPath,
        const std::string& targetElf,
        const std::string& argsJoined,
        const std::string& envJoined,
        const std::string& workDir
    );
};

} // namespace harmonygal
