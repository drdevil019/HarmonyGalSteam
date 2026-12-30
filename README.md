# HarmonyGalSteam — 纯血鸿蒙 NEXT Steam Galgame 客户端与云存档引擎

[![CI Verification](https://github.com/drdevil019/HarmonyGalSteam/actions/workflows/ci.yml/badge.svg)](https://github.com/drdevil019/HarmonyGalSteam/actions/workflows/ci.yml)
![HarmonyOS](https://img.shields.io/badge/HarmonyOS-5.0%20%7C%206.0%20%7C%207.0-7C5CFF)
![ArkTS + C++17 NAPI](https://img.shields.io/badge/Stack-ArkTS%20%2B%20C%2B%2B17%20NAPI%20%2B%20GLES3-FF6B9E)
![License](https://img.shields.io/badge/License-MIT-2EE59D)

**开发阶段 · 原型**　HarmonyGalSteam 是面向 HarmonyOS NEXT 的视觉小说客户端，采用 ArkTS、C++17 NAPI、OpenGL ES 和 ArkWeb。建议先用内置示例验证播放、存档和冲突处理。真实 Steam 接入与商业游戏兼容性仍需逐项验证。

## 一、目前可以验证什么

| 模块 | 已有实现 | 验证边界 |
| --- | --- | --- |
| 播放 | 两个内置示例、引擎特征识别、KAG3、Ren'Py 和 ONScripter 部分指令 | 自测覆盖脚本分支和存读档，完整引擎和商业作品需要单独适配 |
| Steam | 扫码和凭据登录、游戏库、成就查询、CM 客户端 | 尚需真实账号联调。测试和演示成就仅在本地显示 |
| Depot | 解析清单，分批并发下载，校验分片和整文件，原子替换 | 重试可复用完整且校验通过的文件，暂停会丢弃当前未完成文件。缺少所需 Depot 或不支持的资源会导致失败 |
| 云存档 | 分页清单、三方比较、覆盖前快照、冲突处理、分块上传和提交确认 | 测试使用本地模拟服务。只处理支持的 HTTPS 传输，无法校验的内容不会覆盖本地文件。自定义 JSON 存档与原游戏 PC 存档格式可能不同 |
| PC Companion | 扫描本机 Steam 安装、识别部分引擎、提供示例剧本 | 尚未实现 PC 游戏串流、全量资源转换或 PC 存档同步 |

### 升级时保留已有存档

- 离线体验与内置示例继续使用 `filesDir/saves/<appId>/`。体验模式下载的示例剧本放在 `demo_games/`。内置示例始终使用本地模拟云。
- 登录后的真实游戏使用 `filesDir/accounts/<steamId64>/saves/<appId>/`，快照保存在同一账号的 `snapshots/` 目录。旧版共享目录原样保留，程序不会自动把旧存档归给某个账号。
- 如需迁移，先备份旧目录，关闭自动同步，确认账号和游戏，再复制对应存档子目录到该账号下。不要复制 `.harmonygal_*`、临时文件或 `.phone_backup_*`。首次手动扫描时检查冲突后再执行同步。

协议字段参考 [Depot 清单](https://github.com/SteamTracking/Protobufs/blob/master/steam/content_manifest.proto) 和 [Cloud 消息定义](https://github.com/SteamTracking/Protobufs/blob/master/steam/steammessages_cloud.steamclient.proto)。更多设计说明见 [架构文档](docs/ARCHITECTURE.md)。

---

## 二、HarmonyOS 5.0 / 6.0 / 7.0 三版本支持矩阵

仓库为三个目标版本分别提供配置和分支。表中 ZIP 是源码工程，安装前还需要对应 SDK、编译和签名。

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
4. **（可选）启动 PC Companion 伴侣**（仅在可信局域网测试游戏列表，示例中的令牌请自行更换）：
   ```bash
   python companion/harmony_gal_companion.py --port 8765 --token mysecret
   ```
   在鸿蒙 App「设置 → PC Companion」填入电脑局域网地址和相同的配对令牌。

---

## 四、本机自动化验证测试

CI 使用 Node.js 24 与 Python 3.12。主机测试使用临时目录和模拟的鸿蒙系统接口、网络及原生分片接口，不访问真实 Steam 服务。还需要使用 DevEco Studio 验证 ArkTS 编译、NAPI 和真机运行。

```bash
# 1. 直接执行 ArkTS 核心协议与多方言 VN 引擎测试（Protobuf/VDF/CM/Manifest/Cloud3Way/KAG3/RenPy/ONS）
node tests/run_all_tests.mjs

# 2. Python 伴侣测试（生成并解包 XP3 / RPA-3.0 / NSA 档案与 Steam ACF 扫描）
python tests/test_archives.py

# 3. 鸿蒙工程完整性、NAPI 符号一致性与 5/6/7 SDK 版本顺序静态检查
python tests/verify_project_integrity.py
```

---

## 五、开源协议与免责声明

- 本项目采用 [MIT License](LICENSE) 开源。
- 本项目为第三方开源兼容客户端与云存档工具，与 Valve Corporation（Steam）或 Huawei Technologies 无官方隶属关系。请仅用于游玩与同步您自己合法购买拥有的 Steam 游戏与存档。
