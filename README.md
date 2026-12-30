# HarmonyGalSteam — 纯血鸿蒙 NEXT Steam Galgame 客户端与云存档引擎

[![CI Verification](https://github.com/drdevil019/HarmonyGalSteam/actions/workflows/ci.yml/badge.svg)](https://github.com/drdevil019/HarmonyGalSteam/actions/workflows/ci.yml)
![HarmonyOS](https://img.shields.io/badge/HarmonyOS-5.0%20%7C%206.0%20%7C%207.0-7C5CFF)
![ArkTS + C++17 NAPI](https://img.shields.io/badge/Stack-ArkTS%20%2B%20C%2B%2B17%20NAPI%20%2B%20GLES3-FF6B9E)
![License](https://img.shields.io/badge/License-MIT-2EE59D)

> 开发版。当前优先验证能读档、选分支、离线通关的实际游戏。识别出引擎或能提取图片，不代表能执行原版游戏逻辑。

## 先玩一部完整短篇

1. 鸿蒙 7 使用 [harmonyos-7 分支](https://github.com/drdevil019/HarmonyGalSteam/tree/harmonyos-7)。按下文步骤在 DevEco Studio 运行 entry。下载的工程 ZIP 不是安装包。
2. 首页 → **离线游戏库 → 下载原创完整版 → 游玩**。无需 Steam。下载失败可手动下载 [潮汐末班车 ZIP](https://raw.githubusercontent.com/drdevil019/HarmonyGalSteam/main/games/tide-1.zip)，在离线游戏库中选 **导入 ZIP**。不要在 Steam 商品详情中导入。
3. 断开网络，调查两处线索并操作广播台。点击存档，退出应用，重开离线游戏库，点击游玩并读档。游戏有四个结局。此作是本仓库原创短篇，不代表商业游戏兼容性。
4. 有电脑浏览器时也可将游戏 ZIP 解压，打开 tide/index.html。浏览器与 App 的进度相互独立。

## 支持范围

| 发行格式 | 实际处理 |
|---|---|
| 自包含 HTML5 ZIP | 本地安装原游戏的网页资源和脚本。支持常规 Store 或 Deflate、UTF-8 路径、最浅层唯一 index.html。上限 1 GiB 压缩、2 GiB 展开、3 万条目。不支持密码包、分卷、ZIP64 或链接。 |
| WebGAL、Tyrano、RPG Maker MV/MZ 等 | 使用作者发布的完整浏览器版本。缺少文件、依赖外网、桌面 Node 接口、平台 DRM 或专用插件的作品可能无法运行。支持入口下的相对路径和站点根路径。 |
| Steam 正版游戏 | 登录拥有该游戏的账号，下载 Windows 或通用 Depot。先核对清单和文件，再尝试启动。旧版未完成的下载和生成的体验包可能需要重新下载。 |
| 原生脚本和 PC 可执行文件 | 只实现了部分脚本语义。Ren'Py、吉里吉里、Artemis 等没有完整的桌面运行时。不保证 Windows EXE、Unity、Siglus 或加密资源可玩。不会自动用图片或示例替代。 |

## 下载来源与存档

- 可从 [itch.io 免费视觉小说](https://itch.io/games/free/genre-visual-novel)、[NovelGame](https://novelgame.jp/) 或游戏作者主页寻找明确提供离线下载的作品。使用作者的 HTTPS ZIP 直链或手动导入。商店页面、在线试玩链接和补丁不能直接安装。仅安装有权使用且信任的内容。
- 原创包有主源和备用 CDN，两个来源都需通过内置 SHA-256。自选包只校验结构、CRC 和安装内容标识，请自行核验发布者。每个包有独立的本地网页存储。完全相同的 ZIP 重复导入会复用安装，重新打包产生新的存档空间。卸载应用或清除网页数据可能丢失进度。
- 独立包没有对应的 Steam AppID。原生播放器自有 JSON 槽位也只在本机使用。旧存档按原路径保留，不自动归属账号。升级前先备份。
- 实验性 MV 存档转入仅对已从 Steam 验证安装、使用标准 RPG Maker MV 存档的游戏开放。先在云存档页同步已有 PC 槽位，手机登录同一账号游玩并保存。联网后用播放器的「导入 MV 进度」检查槽位并确认备份，再在云存档页处理冲突、核对后执行同步。仅替换已有 fileN.rpgsave 的内容，不写入全局索引、配置或新槽位，PC 的槽位预览可能仍是旧内容。插件存档、MZ、通用网页和其他游戏不能套用。尚未实测真实 Steam 账号。
- 重新下载 Steam 游戏时先写入独立暂存目录，替换已有安装会在应用沙盒保留带 previous 时间戳的旧目录。请留出足够空间。


## HarmonyOS 5.0 / 6.0 / 7.0 三版本支持矩阵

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

## 快速上手与构建步骤

详细图文级构建与真机签名说明请查阅 [docs/BUILD_AND_DEPLOY_HARMONYOS.md](docs/BUILD_AND_DEPLOY_HARMONYOS.md)。

1. **打开工程**：安装对应版本的 **DevEco Studio（5.0 / 6.0 / 7.0）**，直接 `File → Open` 打开本项目根目录（或解压对应版本的 ZIP）。
2. **自动签名**：连接你的纯血鸿蒙真机（开启开发者模式与 USB 调试），在 `File → Project Structure → Signing Configs` 勾选 **Automatically generate signature** 登录华为账号。
3. **编译运行**：点击顶部 `Run 'entry'`，DevEco Studio 将自动使用 OHOS NDK 编译 C++17 `libgalengine.so` 与 ArkTS 代码并安装 `.hap` 到手机。

## 验证范围

在仓库根目录执行下列命令。需要 Node.js 24、Python 3、g++、zlib 和 Chrome。

```bash
python3 tests/test_package.py
node tests/play_node.mjs
python3 tests/play_browser.py
python3 tests/test_archives.py
python3 tests/verify_project_integrity.py
```

主机测试使用模拟网络和鸿蒙接口、临时磁盘、真实 C++ ZIP 解压代码及浏览器。CI 不编译或签名 HAP。既往版本的启动记录无法证明当前版本能在真机通关。请在真机记录系统版本、提交号、包来源、断网后读档结果和首条错误，避免公开设备序列号和账号信息。

参阅 [实现依据和真机验收](docs/OFFLINE.md)。

## 开源协议与免责声明

- 本项目采用 [MIT License](LICENSE) 开源。
- 本项目为第三方开源兼容客户端与云存档工具，与 Valve Corporation（Steam）或 Huawei Technologies 无官方隶属关系。请仅用于游玩与同步您自己合法购买拥有的 Steam 游戏与存档。
