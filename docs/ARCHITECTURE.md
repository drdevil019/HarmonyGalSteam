# HarmonyGalSteam 技术架构设计文档

## 1. 系统总体分层架构

```mermaid
flowchart TD
    subgraph UI["ArkUI 声明式视图层 (HarmonyOS 5 / 6 / 7)"]
        IDX["Index.ets (游戏库/下载/云存档/设置)"]
        LOGIN["LoginPage.ets (QR扫码 / RSA密码+2FA)"]
        DETAIL["GameDetailPage.ets (引擎识别/成就/下载)"]
        VNP["VnPlayerPage.ets (横屏 XComponent + Gal HUD)"]
        WEBP["WebPlayerPage.ets (ArkWeb + JS Steam Bridge)"]
        CLOUDUI["CloudSyncPage.ets (UFS差异/冲突裁决)"]
    end

    subgraph STEAM["Steam 协议核心层 (Strict ArkTS)"]
        AUTH["SteamAuthService (IAuthenticationService Protobuf)"]
        CM["SteamCmClient (WebSocket + PROTO_MASK + PICS)"]
        DEPOT["SteamDepotDownloader (SteamPipe CDN + Manifest)"]
        CLOUD["SteamCloudSyncService + SteamCloudPlanner (ICloudService UFS 3-Way)"]
        LIB["SteamLibraryService (OwnedGames + Achievements)"]
    end

    subgraph RUNTIME["多引擎自适应调度层"]
        DET["EngineDetector (自动特征识别)"]
        VM["VnScriptEngine (KAG3 / Ren'Py / ONScripter VM)"]
        SAVE["SaveBridgeManager (UFS 沙盒统一落盘)"]
        WBRIDGE["WebRuntimeBridge (localgame.harmonygal 拦截器)"]
        COMPAT["CompatLayerAdapter (.so 热加载 + PC Companion)"]
    end

    subgraph NATIVE["C++17 NAPI 原生加速层 (libgalengine.so)"]
        CRYPTO["SteamCrypto (FIPS-197 AES-256 / Zlib / ZIP / SHA-1)"]
        ARCH["ArchiveReader (XP3 / RPA-3.0 Pickle VM / NSA LZSS)"]
        GLES["VnRenderer (OH_NativeXComponent + EGL + GLES 3.0 + OHAudio)"]
    end

    UI --> STEAM
    UI --> RUNTIME
    DEPOT --> CM
    DEPOT --> CRYPTO
    CLOUD --> SAVE
    VNP --> VM
    VNP --> GLES
    VNP --> ARCH
    WEBP --> WBRIDGE
    WBRIDGE --> SAVE
    COMPAT --> GLES
```

## 2. Steam Cloud（UFS）三方防冲突同步流程

```mermaid
sequenceDiagram
    participant Phone as 鸿蒙手机沙盒 (saves/appId)
    participant Planner as SteamCloudPlanner (3-Way Diff)
    participant Cloud as Steam ICloudService

    Phone->>Planner: 扫描本地 UFS 映射文件 + 计算 SHA-1
    Cloud->>Planner: EnumerateUserFiles 返回云端清单 + SHA-1
    Planner->>Planner: 对比本地 / 云端 / 上次基线 (.harmonygal_sync_baseline.json)
    alt 仅本地修改或新增
        Planner->>Cloud: ClientBeginFileUpload -> HTTP PUT -> ClientCommitFileUpload
    else 仅云端修改或新增
        Planner->>Phone: 创建本地防丢档快照 (snapshots/appId/timestamp)
        Planner->>Cloud: ClientFileDownload -> HTTP GET 写入沙盒
    else 手机与 PC 离线双向均改动
        Planner->>Phone: 弹出 CloudConflictDialog 供玩家选择 (云端/本地/双份保留)
    end
```

## 3. HarmonyOS 5 / 6 / 7 跨版本适配机制

1. **编译期多 Profile 隔离**：通过 `profiles/harmonyos5`（API 12–15）、`profiles/harmonyos6`（API 20）、`profiles/harmonyos7`（API 26.0.0）分别对齐对应版本的 DevEco Studio 与 Hvigor `modelVersion`，严格满足 `compatibleSdkVersion <= targetSdkVersion <= compileSdkVersion`。
2. **运行期动态能力探测 (`OsCompat.ets`)**：通过 `@kit.BasicServicesKit` 的 `deviceInfo.sdkApiVersion` 自动判定设备代数，动态调整 Steam 分片并发数（4 / 6 / 8）、纹理缓存上限（256 / 384 / 512 MB）与高刷 `XComponent` 帧步进策略。
3. **NDK ABI 零外部依赖**：C++17 核心层内置纯 C++ AES-256 与 SHA-1，仅链接鸿蒙 NDK 全版本稳定系统库（`libace_napi.z.so`、`libace_ndk.z.so`、`libhilog_ndk.z.so`、`libEGL.so`、`libGLESv3.so`、`libohaudio.so`、`libz.so`、`libdl.so`），确保在 API 12 至 API 26 上零链接冲突。
