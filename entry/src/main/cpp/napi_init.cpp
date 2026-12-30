#include "archive_formats.h"
#include "web_package.h"
#include "crash_guard.h"
#include "steam_crypto.h"
#include "vn_renderer.h"

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <cstring>
#include <hilog/log.h>
#include <napi/native_api.h>
#include <string>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x4741
#define LOG_TAG "GalEngineNAPI"

namespace {

std::string GetStringArg(napi_env env, napi_value val) {
    size_t len = 0;
    napi_get_value_string_utf8(env, val, nullptr, 0, &len);
    std::string out(len, '\0');
    if (len > 0) {
        napi_get_value_string_utf8(env, val, out.data(), len + 1, &len);
    }
    return out;
}

struct PackageJob {
    std::string source, dest, result;
    napi_deferred deferred = nullptr;
    napi_async_work work = nullptr;
};
void UnzipWorker(napi_env, void* ptr) {
    auto* job = static_cast<PackageJob*>(ptr);
    try {
        job->result = harmonygal::ExpandWebPackage(job->source, job->dest);
    } catch (...) {
        job->result = "!memory";
    }
}
void FinishUnzip(napi_env env, napi_status status, void* ptr) {
    auto* job = static_cast<PackageJob*>(ptr);
    napi_value result;
    napi_create_string_utf8(env, status == napi_ok ? job->result.c_str() : "!worker", NAPI_AUTO_LENGTH, &result);
    napi_resolve_deferred(env, job->deferred, result);
    napi_delete_async_work(env, job->work);
    delete job;
}
napi_value ExpandWeb(napi_env env, napi_callback_info info) {
    napi_value args[2], promise, name;
    size_t n=2;
    napi_get_cb_info(env,info,&n,args,nullptr,nullptr);
    auto* job = new PackageJob();
    napi_create_promise(env,&job->deferred,&promise);
    napi_create_string_utf8(env,"ExpandWeb",NAPI_AUTO_LENGTH,&name);
    if (n==2) {
        job->source=GetStringArg(env,args[0]);
        job->dest=GetStringArg(env,args[1]);
    }
    if (n!=2 || napi_create_async_work(env,nullptr,name,UnzipWorker,FinishUnzip,job,&job->work)!=napi_ok ||
        napi_queue_async_work(env,job->work)!=napi_ok) {
        if (job->work) napi_delete_async_work(env,job->work);
        napi_reject_deferred(env,job->deferred,name);
        delete job;
    }
    return promise;
}

napi_value CreateArrayBuffer(napi_env env, const std::vector<uint8_t>& vec) {
    void* bufData = nullptr;
    napi_value arrayBuffer = nullptr;
    napi_create_arraybuffer(env, vec.size(), &bufData, &arrayBuffer);
    if (!vec.empty() && bufData != nullptr) {
        std::memcpy(bufData, vec.data(), vec.size());
    }
    return arrayBuffer;
}

napi_value GetEngineVersion(napi_env env, napi_callback_info) {
    napi_value res = nullptr;
    const char* ver = "HarmonyGalEngine 2.0.0 (C++17 / Zstd+LZMA / TLG5+6 / PSB+RPYC / CrashGuard)";
    napi_create_string_utf8(env, ver, NAPI_AUTO_LENGTH, &res);
    return res;
}

napi_value InspectArchive(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string path = argc >= 1 ? GetStringArg(env, args[0]) : "";
    auto idx = harmonygal::ArchiveReader::ReadIndex(path);
    std::string json = harmonygal::ArchiveReader::IndexToJson(idx);
    napi_value res = nullptr;
    napi_create_string_utf8(env, json.c_str(), json.size(), &res);
    return res;
}

napi_value ExtractArchiveEntry(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return CreateArrayBuffer(env, {});
    std::string archivePath = GetStringArg(env, args[0]);
    std::string entryName = GetStringArg(env, args[1]);
    auto bytes = harmonygal::ArchiveReader::ExtractEntry(archivePath, entryName);
    return CreateArrayBuffer(env, bytes);
}

napi_value ExtractArchiveAll(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int count = 0;
    if (argc >= 2) {
        count = harmonygal::ArchiveReader::ExtractAll(GetStringArg(env, args[0]), GetStringArg(env, args[1]));
    }
    napi_value res = nullptr;
    napi_create_int32(env, count, &res);
    return res;
}

napi_value DecompressZlib(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return CreateArrayBuffer(env, {});
    void* data = nullptr;
    size_t len = 0;
    napi_get_arraybuffer_info(env, args[0], &data, &len);
    auto out = harmonygal::SteamCrypto::DecompressZlibOrGzip(static_cast<const uint8_t*>(data), len);
    return CreateArrayBuffer(env, out);
}

napi_value UnpackSteamManifestContainer(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return CreateArrayBuffer(env, {});
    void* data = nullptr;
    size_t len = 0;
    napi_get_arraybuffer_info(env, args[0], &data, &len);
    auto out = harmonygal::SteamCrypto::UnpackSteamManifestZip(static_cast<const uint8_t*>(data), len);
    return CreateArrayBuffer(env, out);
}

napi_value DecryptSteamChunk(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return CreateArrayBuffer(env, {});
    void *encData = nullptr, *keyData = nullptr;
    size_t encLen = 0, keyLen = 0;
    napi_get_arraybuffer_info(env, args[0], &encData, &encLen);
    napi_get_arraybuffer_info(env, args[1], &keyData, &keyLen);
    auto out = harmonygal::SteamCrypto::DecryptSteamSymmetric(
        static_cast<const uint8_t*>(encData), encLen,
        static_cast<const uint8_t*>(keyData), keyLen
    );
    return CreateArrayBuffer(env, out);
}

napi_value DecryptAndDecompressSteamChunk(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 3) return CreateArrayBuffer(env, {});
    void *encData = nullptr, *keyData = nullptr;
    size_t encLen = 0, keyLen = 0;
    uint32_t expectedSize = 0;
    napi_get_arraybuffer_info(env, args[0], &encData, &encLen);
    napi_get_arraybuffer_info(env, args[1], &keyData, &keyLen);
    napi_get_value_uint32(env, args[2], &expectedSize);
    auto out = harmonygal::SteamCrypto::DecryptAndDecompressChunk(
        static_cast<const uint8_t*>(encData), encLen,
        static_cast<const uint8_t*>(keyData), keyLen,
        expectedSize
    );
    return CreateArrayBuffer(env, out);
}

napi_value ComputeSha1Hex(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string hex;
    if (argc >= 1) {
        void* data = nullptr;
        size_t len = 0;
        napi_get_arraybuffer_info(env, args[0], &data, &len);
        hex = harmonygal::SteamCrypto::Sha1Hex(static_cast<const uint8_t*>(data), len);
    }
    napi_value res = nullptr;
    napi_create_string_utf8(env, hex.c_str(), hex.size(), &res);
    return res;
}

napi_value SetVnSceneVisual(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 4) {
        harmonygal::VnRenderer::Instance().SetVisualState(
            GetStringArg(env, args[0]),
            GetStringArg(env, args[1]),
            GetStringArg(env, args[2]),
            GetStringArg(env, args[3])
        );
    }
    return nullptr;
}

napi_value TriggerVnTouch(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 3) {
        double x = 0.5, y = 0.5;
        int32_t action = 0;
        napi_get_value_double(env, args[0], &x);
        napi_get_value_double(env, args[1], &y);
        napi_get_value_int32(env, args[2], &action);
        harmonygal::VnRenderer::Instance().OnTouch(static_cast<float>(x), static_cast<float>(y), action);
    }
    return nullptr;
}

napi_value PlayNativeAudio(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool ok = false;
    if (argc >= 4) {
        bool loop = false;
        double vol = 1.0;
        napi_get_value_bool(env, args[2], &loop);
        napi_get_value_double(env, args[3], &vol);
        ok = harmonygal::VnRenderer::Instance().PlayAudioChannel(
            GetStringArg(env, args[0]),
            GetStringArg(env, args[1]),
            loop,
            static_cast<float>(vol)
        );
    }
    napi_value res = nullptr;
    napi_get_boolean(env, ok, &res);
    return res;
}

napi_value StopNativeAudio(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc >= 1) {
        harmonygal::VnRenderer::Instance().StopAudioChannel(GetStringArg(env, args[0]));
    }
    return nullptr;
}

napi_value LoadExternalEnginePlugin(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool ok = false;
    if (argc >= 2) {
        ok = harmonygal::VnRenderer::Instance().LoadExternalSoPlugin(
            GetStringArg(env, args[0]),
            GetStringArg(env, args[1])
        );
    }
    napi_value res = nullptr;
    napi_get_boolean(env, ok, &res);
    return res;
}

napi_value DecodeTlgToBmp(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return CreateArrayBuffer(env, {});
    void* data = nullptr;
    size_t len = 0;
    napi_get_arraybuffer_info(env, args[0], &data, &len);
    auto out = harmonygal::ArchiveReader::DecodeTlgToBmp(static_cast<const uint8_t*>(data), len);
    return CreateArrayBuffer(env, out);
}

napi_value ParsePsbScenario(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string out;
    if (argc >= 1) {
        void* data = nullptr;
        size_t len = 0;
        napi_get_arraybuffer_info(env, args[0], &data, &len);
        out = harmonygal::ArchiveReader::ParsePsbScenarioToKag(static_cast<const uint8_t*>(data), len);
    }
    napi_value res = nullptr;
    napi_create_string_utf8(env, out.c_str(), out.size(), &res);
    return res;
}

napi_value DecodeNscriptDat(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string out;
    if (argc >= 1) {
        void* data = nullptr;
        size_t len = 0;
        napi_get_arraybuffer_info(env, args[0], &data, &len);
        out = harmonygal::ArchiveReader::DecodeNscriptDat(static_cast<const uint8_t*>(data), len);
    }
    napi_value res = nullptr;
    napi_create_string_utf8(env, out.c_str(), out.size(), &res);
    return res;
}

napi_value DecodeTextAuto(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string out;
    if (argc >= 1) {
        void* data = nullptr;
        size_t len = 0;
        napi_get_arraybuffer_info(env, args[0], &data, &len);
        out = harmonygal::ArchiveReader::DecodeTextAuto(static_cast<const uint8_t*>(data), len);
    }
    napi_value res = nullptr;
    napi_create_string_utf8(env, out.c_str(), out.size(), &res);
    return res;
}

napi_value InspectPeExecutable(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string path = argc >= 1 ? GetStringArg(env, args[0]) : "";
    std::string json = harmonygal::ArchiveReader::InspectPeExecutable(path);
    napi_value res = nullptr;
    napi_create_string_utf8(env, json.c_str(), json.size(), &res);
    return res;
}

napi_value ParseRpycScenario(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string out;
    if (argc >= 1) {
        void* data = nullptr;
        size_t len = 0;
        napi_get_arraybuffer_info(env, args[0], &data, &len);
        out = harmonygal::ArchiveReader::ParseRpycScenarioToRpy(static_cast<const uint8_t*>(data), len);
    }
    napi_value res = nullptr;
    napi_create_string_utf8(env, out.c_str(), out.size(), &res);
    return res;
}

napi_value ComputeSteamAdler32(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    uint32_t checksum = 0;
    if (argc >= 1) {
        void* data = nullptr;
        size_t len = 0;
        napi_get_arraybuffer_info(env, args[0], &data, &len);
        checksum = harmonygal::SteamCrypto::SteamAdler32(static_cast<const uint8_t*>(data), len);
    }
    napi_value res = nullptr;
    napi_create_uint32(env, checksum, &res);
    return res;
}

napi_value InstallCrashGuard(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string dir = argc >= 1 ? GetStringArg(env, args[0]) : "";
    harmonygal::CrashGuard::Install(dir);
    return nullptr;
}

napi_value ReadLastCrashReport(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string dir = argc >= 1 ? GetStringArg(env, args[0]) : "";
    std::string report = harmonygal::CrashGuard::ReadLastCrashReport(dir);
    napi_value res = nullptr;
    napi_create_string_utf8(env, report.c_str(), report.size(), &res);
    return res;
}

napi_value StatFileSize(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string path = argc >= 1 ? GetStringArg(env, args[0]) : "";
    int64_t sz = harmonygal::CrashGuard::StatFileSize(path);
    napi_value res = nullptr;
    napi_create_int64(env, sz, &res);
    return res;
}

napi_value ProbeExecMemCapability(napi_env env, napi_callback_info) {
    std::string json = harmonygal::CrashGuard::ProbeExecMemCapability();
    napi_value res = nullptr;
    napi_create_string_utf8(env, json.c_str(), json.size(), &res);
    return res;
}

napi_value LaunchBox64ForkChild(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value args[5];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string json = "{\"ok\":false,\"pid\":0,\"error\":\"Missing arguments\"}";
    if (argc >= 5) {
        json = harmonygal::CrashGuard::LaunchBox64ForkChild(
            GetStringArg(env, args[0]),
            GetStringArg(env, args[1]),
            GetStringArg(env, args[2]),
            GetStringArg(env, args[3]),
            GetStringArg(env, args[4])
        );
    }
    napi_value res = nullptr;
    napi_create_string_utf8(env, json.c_str(), json.size(), &res);
    return res;
}

napi_value ClearArchiveCache(napi_env, napi_callback_info) {
    harmonygal::ArchiveReader::ClearCache();
    return nullptr;
}

// OH_NativeXComponent lifecycle callbacks
void OnSurfaceCreatedCB(OH_NativeXComponent* component, void* window) {
    uint64_t width = 1280, height = 720;
    OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    harmonygal::VnRenderer::Instance().AttachSurface(component, window, width, height);
}

void OnSurfaceChangedCB(OH_NativeXComponent* component, void* window) {
    uint64_t width = 1280, height = 720;
    OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    harmonygal::VnRenderer::Instance().ResizeSurface(width, height);
}

void OnSurfaceDestroyedCB(OH_NativeXComponent*, void*) {
    harmonygal::VnRenderer::Instance().DetachSurface();
}

void DispatchTouchEventCB(OH_NativeXComponent*, void*) {
    // Touch coordinates are forwarded via NAPI TriggerVnTouch for unified ArkUI + GLES3 gesture handling
}

static OH_NativeXComponent_Callback gXComponentCallback = {
    .OnSurfaceCreated = OnSurfaceCreatedCB,
    .OnSurfaceChanged = OnSurfaceChangedCB,
    .OnSurfaceDestroyed = OnSurfaceDestroyedCB,
    .DispatchTouchEvent = DispatchTouchEventCB
};

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "expandWebPackage", nullptr, ExpandWeb, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "getEngineVersion", nullptr, GetEngineVersion, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "inspectArchive", nullptr, InspectArchive, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "extractArchiveEntry", nullptr, ExtractArchiveEntry, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "extractArchiveAll", nullptr, ExtractArchiveAll, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "decompressZlib", nullptr, DecompressZlib, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "unpackSteamManifestContainer", nullptr, UnpackSteamManifestContainer, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "decryptSteamChunk", nullptr, DecryptSteamChunk, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "decryptAndDecompressSteamChunk", nullptr, DecryptAndDecompressSteamChunk, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "computeSha1Hex", nullptr, ComputeSha1Hex, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "setVnSceneVisual", nullptr, SetVnSceneVisual, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "triggerVnTouch", nullptr, TriggerVnTouch, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "playNativeAudio", nullptr, PlayNativeAudio, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "stopNativeAudio", nullptr, StopNativeAudio, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "loadExternalEnginePlugin", nullptr, LoadExternalEnginePlugin, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "decodeTlgToBmp", nullptr, DecodeTlgToBmp, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "parsePsbScenario", nullptr, ParsePsbScenario, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "decodeNscriptDat", nullptr, DecodeNscriptDat, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "decodeTextAuto", nullptr, DecodeTextAuto, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "inspectPeExecutable", nullptr, InspectPeExecutable, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "parseRpycScenario", nullptr, ParseRpycScenario, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "computeSteamAdler32", nullptr, ComputeSteamAdler32, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "installCrashGuard", nullptr, InstallCrashGuard, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "readLastCrashReport", nullptr, ReadLastCrashReport, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "statFileSize", nullptr, StatFileSize, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "probeExecMemCapability", nullptr, ProbeExecMemCapability, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "launchBox64ForkChild", nullptr, LaunchBox64ForkChild, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "clearArchiveCache", nullptr, ClearArchiveCache, nullptr, nullptr, nullptr, napi_default, nullptr }
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);

    // Register OH_NativeXComponent callbacks when loaded via XComponent({ libraryname: 'galengine' })
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) == napi_ok &&
        exportInstance != nullptr) {
        OH_NativeXComponent* nativeXComponent = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void**>(&nativeXComponent)) == napi_ok &&
            nativeXComponent != nullptr) {
            OH_NativeXComponent_RegisterCallback(nativeXComponent, &gXComponentCallback);
            OH_LOG_INFO(LOG_APP, "Registered OH_NativeXComponent callbacks on libgalengine.so");
        }
    }
    return exports;
}
EXTERN_C_END

static napi_module galEngineModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "galengine",
    .nm_priv = nullptr,
    .reserved = { 0 }
};

extern "C" __attribute__((constructor)) void RegisterGalEngineModule(void) {
    napi_module_register(&galEngineModule);
}
