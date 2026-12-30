# HarmonyGalSteam — 纯血鸿蒙 NEXT Steam Galgame 客户端与云存档引擎

[![CI Verification](https://github.com/drdevil019/HarmonyGalSteam/actions/workflows/ci.yml/badge.svg)](https://github.com/drdevil019/HarmonyGalSteam/actions/workflows/ci.yml)
![HarmonyOS](https://img.shields.io/badge/HarmonyOS-5.0%20%7C%206.0%20%7C%207.0-7C5CFF)
![ArkTS + C++17 NAPI](https://img.shields.io/badge/Stack-ArkTS%20%2B%20C%2B%2B17%20NAPI%20%2B%20GLES3-FF6B9E)
![License](https://img.shields.io/badge/License-MIT-2EE59D)

> **HarmonyGalSteam** 是一款专为 **纯血鸿蒙（HarmonyOS NEXT 5.0 / 6.0 / 7.0）** 原生打造的 Steam Galgame / 视觉小说游玩与数据同步应用。采用 **ArkTS（Stage 模型）+ C++17 NAPI 原生核心 + OpenGL ES 3.0 + ArkWeb** 混合架构，打通 **Steam 账号认证 → 游戏库/成就同步 → 游戏本体直接下载至手机沙盒 → Steam Cloud（UFS）双向云存档 → 多引擎自适应游玩** 的完整链路。

---

## 一、核心功能特性

1. **Steam 账号原生认证与数据同步**
   - 实现 Steam 现代 `IAuthenticationService`（Protobuf over HTTPS）：支持 **Steam Guard 二维码扫码无密登录**、**账号密码 RSA PKCS#1 v1.5 加密登录 + Steam Guard 令牌** 及 JWT `refresh_token` 持久刷新。
   - 同步已购游戏库（`IPlayerService/GetOwnedGames`）、Galgame / 视觉小说智能识别筛选、游戏时长、封面与 Steam 成就（`ISteamUserStats`）。
   - 内置 **离线体验沙盒模式** 与两款内置可游玩测试作品（Kirikiri KAG3 原生渲染篇 + ArkWeb HTML5 星光咖啡馆），无需配置即可验收全链路。

2. **SteamPipe Depot 正版直下引擎（借鉴 `SteamDepot` / `StS2-Launcher`）**
   - 内置 **Steam CM WebSocket 客户端**（`PROTO_MASK = 0x80000000` 帧封装、`ClientLogon`、心跳、`PICSProductInfo` VDF 解析、`ClientGetDepotDecryptionKey`、共享 `depotfromapp` 支持）。
   - 完整实现 **Depot Binary Manifest 解析器**（`0x71F617D0` / `0x1F4812BE` / `0x1B81B817` / `0x32C415AB`），支持 **主页 `#AppID` 直连下载**、**「🔍 查正版源」分支/Depot 预览** 与 **「✅ 校验」文件完整性检查**。
   - C++17 NAPI 原生层内建 **FIPS-197 AES-256 + 官方 Meta Zstd v1.5.6（Valve `VSZa`）+ LZMA1（`VZ`）+ ZIP（`PK`）+ Steam 0-seed Adler32 + 流式 SHA-1**，支持 **中国大陆高速 SteamCache 节点优选（上海/北京/香港/东京）+ 跨区容灾 + 4 路并发分片 + 断点续传校验**。

3. **Steam Cloud（UFS）双向云存档同步**
   - 自动解析游戏 `appinfo` 中的 `ufs.savefiles` 路径规则（`WinAppDataRoaming`、`WinMyDocuments`、`WinAppDataLocal`、`GameInstall` 等）并映射至纯血鸿蒙虚拟化存档沙盒目录。
   - 通过 `ICloudService`（`EnumerateUserFiles` / `ClientFileDownload` / `ClientBeginFileUpload` → HTTP PUT → `ClientCommitFileUpload`）实现**手机端与 PC 端无缝接力存档**。
   - 内置 **三方对比（3-Way Diff）冲突检测引擎** 与 **覆盖前自动本地防丢档快照**（`snapshots/<appId>/<timestamp>/`），支持冲突时自由选择「使用云端」「上传本地」或「双份保留」。

4. **多引擎本地 Galgame 核心 & 防闪退架构（借鉴 `HSL` / `WineHua` / `HarmonyBox`）**
   - **原生防闪退守护 (`CrashGuard`)**：捕获致命信号输出 `crash.txt` + HiLog、seccomp `SIGSYS` `ENOSYS` 模拟、ArkTS 全局 `errorManager` 兜底、C++ 64 位 `statFileSize()` 绕过鸿蒙 ArkTS `fs.statSync` ≥1 GiB 限制、线程安全 **LRU 档案索引缓存** 与 **200 MB 磁盘缓存上限**。
   - **本机硬件内核探针 (`probeExecMemCapability`)**：实时安全探测本机匿名 `RWX` / `RW→RX` 执行与 `fork()` 支持状态；支持一键唤起本机 `WineHua`、本地 `fork + dlopen` Box64 运行时通道，以及 USB/局域网 `WinContainer` 全屏交互桌面。

| Galgame 引擎类别 | 典型作品 / 文件特征 | 纯血鸿蒙本地运行方式 | 云存档同步 |
| :--- | :--- | :--- | :--- |
| **TyranoBuilder / RPG Maker MV & MZ / WebGAL / HTML5** | `tyrano/`, `rpg_core.js`, `index.html` | **ArkWeb 本地沙盒拦截引擎**（100% 满帧原生运行 + JS `HarmonySteamBridge`） | ✅ 全自动双向 |
| **Kirikiri2 / KirikiriZ（吉里吉里）** | `.xp3`, `.ks`, `.scn`/`.psb`, `.tlg`（千恋万花/魔女的夜宴/NEKOPARA） | **C++17 缓存式多段 XP3 + TLG5/TLG6 图像解码 + KrkrZ PSB/KAG3 原生核心** | ✅ 全自动双向 |
| **Ren'Py** | `.rpa`（2.0/3.0）, `.rpy`, **`.rpyc`**（心跳文学部等） | **C++17 RPA 解包 + 编译版 `.rpyc` AST 原生反编译 + Ren'Py 剧本核心** | ✅ 全自动双向 |
| **Artemis Engine** | `.pfs`（pf8 SHA-1/pf6）, **`.ast`**（*ATRI* / *GINKA* / *9-nine-*） | **C++17 PFS 解包 + Artemis `.ast` Lua 剧本原生核心** | ✅ 全自动双向 |
| **ONScripter / BGI** | `.nsa`, `.sar`, `nscript.dat`, `.arc` | **C++17 NSA/LZSS & BGI ARC 解包 + 原生剧本核心** | ✅ 全自动双向 |
| **Key / SiglusEngine / Unity Windows / 加密 Windows `.exe`** | `SiglusEngine.exe`, `Scene.pck`, `UnityPlayer.dll` | **本机 Box64+Wine / WineHua 唤起**（支持 RW→RX 机型）或 **USB/局域网 WinContainer 桌面** | ✅ 手机直连同步 |

---

## 二、HarmonyOS 5.0 / 6.0 / 7.0 三版本支持矩阵

本项目同时提供 **主流 HarmonyOS 5.0**、**HarmonyOS 6.0** 与 **HarmonyOS 7.0** 三个版本配置与分支，并在运行时通过 `OsCompat.ets` 自动识别 `deviceInfo.sdkApiVersion` 启用对应系统特性：

| 版本分支 / 发行包 | 目标系统 | SDK / API 配置 | 适用 DevEco Studio |
| :--- | :--- | :--- | :--- |
| **`main`**（默认主流版） / `HarmonyGalSteam-HarmonyOS5-API12-15.zip` | **HarmonyOS 5.0 (主流)** | `compatibleSdkVersion: 5.0.0(12)` · `targetSdkVersion: 5.0.3(15)` | DevEco Studio 5.0+ |
| **`harmonyos-6`** / `HarmonyGalSteam-HarmonyOS6-API20.zip` | **HarmonyOS 6.0** | `compatibleSdkVersion: 5.0.0(12)` · `targetSdkVersion: 6.0.0(20)` | DevEco Studio 6.0+ |
| **`harmonyos-7`** / `HarmonyGalSteam-HarmonyOS7-API26.zip` | **HarmonyOS 7.0** | `compatibleSdkVersion: 6.0.0(20)` · `targetSdkVersion: 26.0.0` | DevEco Studio 7.0+ |

你也可以在任意分支下使用一键切换脚本自由切换工程版本或重新打包三版本发行包：

```bash
# 切换当前工程配置为 HarmonyOS 6.0 或 7.0
python scripts/build_harmony_variants.py --switch harmonyos6
python scripts/build_harmony_variants.py --switch harmonyos7

# 一键在 dist/ 生成 HarmonyOS 5 / 6 / 7 三个独立可打开 ZIP 工程包
python scripts/build_harmony_variants.py --pack-all
```

---

## 三、快速上手与构建步骤

详细图文级构建与真机签名说明请查阅 [docs/BUILD_AND_DEPLOY_HARMONYOS.md](docs/BUILD_AND_DEPLOY_HARMONYOS.md)。

1. **打开工程**：安装对应版本的 **DevEco Studio（5.0 / 6.0 / 7.0）**，直接 `File → Open` 打开本项目根目录（或解压对应版本的 ZIP）。
2. **自动签名**：连接你的纯血鸿蒙真机（开启开发者模式与 USB 调试），在 `File → Project Structure → Signing Configs` 勾选 **Automatically generate signature** 登录华为账号。
3. **编译运行**：点击顶部 `Run 'entry'`，DevEco Studio 将自动使用 OHOS NDK 编译 C++17 `libgalengine.so` 与 ArkTS 代码并安装 `.hap` 到手机。
4. **（可选）启动 PC Companion 伴侣**（用于局域网同步 PC Steam 已装 Galgame 或桥接 Siglus/Unity 闭源引擎）：
   ```bash
   python companion/harmony_gal_companion.py --port 8765 --token mysecret
   ```
   然后在鸿蒙 App「设置 → PC Companion」填入电脑局域网地址即可配对。

---

## 四、实机验证与自动化测试

### 1. 真机实测记录（HarmonyOS 7.0）
已使用 **DevEco Studio 26.0.1（`hvigorw 6.26.24` + OHOS NDK）** 编译并部署至真实纯血鸿蒙真机 **HUAWEI Mate 80 Pro Max（`SGT-AL10`，HarmonyOS 7.0.0.130 / API 26，`arm64-v8a`）** 完成端到端验证：
- ✅ C++17 NAPI 核心 `libgalengine.so`（`arm64-v8a`）零错误编译加载，`OsCompat` 准确识别 `HarmonyOS 7.x (API 26+)`
- ✅ Steam 现代认证 `IAuthenticationService/BeginAuthSessionViaQR/v1/` 实机直连成功并返回有效 `clientId`
- ✅ 游戏沙盒下载（`SteamDepotDownloader`）、`EngineDetector` 自动识别与横屏 C++17 `OH_NativeXComponent` + OpenGL ES 3.0 渲染管线正常出图
- ✅ 即时存档（`Q.Save`）按 Steam UFS 目录落盘，自动创建防丢档快照并完成 `SteamCloudSyncService` 同步
- ✅ ArkWeb HTML5 / WebGAL 容器与 `HarmonySteamBridge` 桥接实机运行全程零崩溃

### 2. 本机自动化测试套
无需安装 DevEco Studio，在任何装有 Node.js 22+ 与 Python 3.9+ 的电脑上均可运行完整测试套：

```bash
# 1. 直接执行 ArkTS 核心协议与多方言 VN 引擎测试（Protobuf/VDF/CM/Manifest/Cloud3Way/KAG3/RenPy/ONS）
node tests/run_all_tests.mjs

# 2. 二进制档案测试（真实生成并解包 XP3 / RPA-3.0 / NSA 档案与 Steam ACF 扫描）
python tests/test_archives.py

# 3. 鸿蒙工程完整性、NAPI 符号一致性与 5/6/7 SDK 版本合规审计
python tests/verify_project_integrity.py
```

---

## 五、开源协议与免责声明

- 本项目采用 [MIT License](LICENSE) 开源。
- 本项目为第三方开源兼容客户端与云存档工具，与 Valve Corporation（Steam）或 Huawei Technologies 无官方隶属关系。请仅用于游玩与同步您自己合法购买拥有的 Steam 游戏与存档。
