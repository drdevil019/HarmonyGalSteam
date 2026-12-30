# HarmonyGalSteam 纯血鸿蒙 NEXT 编译、签名与真机部署指南

## 一、环境准备（按你的目标系统选择）

| 目标手机系统 | 推荐 DevEco Studio 版本 | 对应发行包 / GitHub 分支 |
| :--- | :--- | :--- |
| **HarmonyOS 5.0（主流 API 12–15）** | DevEco Studio 5.0.x | `main` 分支 或 `HarmonyGalSteam-HarmonyOS5-API12-15.zip` |
| **HarmonyOS 6.0（API 20）** | DevEco Studio 6.0.x | `harmonyos-6` 分支 或 `HarmonyGalSteam-HarmonyOS6-API20.zip` |
| **HarmonyOS 7.0（API 26.0.0）** | DevEco Studio 7.0.x | `harmonyos-7` 分支 或 `HarmonyGalSteam-HarmonyOS7-API26.zip` |

> **提示**：如果你只下载了 `main` 分支，也可以直接运行 `python scripts/build_harmony_variants.py --switch harmonyos6`（或 `harmonyos7`）一键原地切换配置。

## 二、DevEco Studio 一键编译与真机安装

1. 启动 DevEco Studio，点击 **Open**，选择解压后的工程根目录（包含 `build-profile.json5` 与 `entry/` 的目录）。
2. 等待右下角 `Sync` 自动完成（首次打开会自动同步 `ohpm` 与 CMake NDK 工具链）。
3. **开启手机开发者模式**：
   - 在鸿蒙手机上进入 `设置 → 关于本机`，连续点击「软件版本」7 次开启开发者模式。
   - 进入 `设置 → 系统 → 开发者选项`，打开 **USB 调试**，用数据线连接电脑并在手机上点击「信任此设备」。
4. **配置自动调试签名**：
   - 在 DevEco Studio 打开 `File → Project Structure → Project → Signing Configs`。
   - 勾选 **Automatically generate signature**，按提示登录华为开发者账号，IDE 会自动生成 `.p12`、`.cer`、`.p7b` 调试证书（DevEco Studio 5/6 写入 `build-profile.json5`，DevEco Studio 26.0.1 / HarmonyOS 7 写入 `.sign/sign-config.json5`，两者均已配置 `.gitignore` 防止私钥泄露）。
5. **编译安装 `.hap`**：
   - 顶部工具栏目标设备选择你的纯血鸿蒙手机，点击绿色 ▶ **Run 'entry'** 按钮。
   - Hvigor 将先调用 CMake 编译 `arm64-v8a` 的 `libgalengine.so`，再编译 ArkTS 打包签名成 `entry-default-signed.hap` 并自动推送安装到手机。

## 三、常见问题与进阶玩法

### 1. 如何导入社区编译的外部引擎 `.so` 插件（如 `krkrsdl3` / `renpy-ohos`）？
如果部分加密较强的 Kirikiri 或复杂 Python 逻辑的 Ren'Py 游戏需要完整外部引擎内核：
1. 将编译好的 `arm64-v8a` 动态库（如 `libkrkrsdl3.so`）通过 `hdc file send` 放入应用沙盒：
   ```bash
   hdc file send libkrkrsdl3.so /data/app/el2/100/base/com.harmonygal.steam/haps/entry/files/plugins/libkrkrsdl3.so
   ```
2. 在 App 内开启 `preferExternalSoPlugin` 并指定路径即可通过 `dlopen` 挂载。

### 2. 如何使用 PC Companion 游玩 Key 社（Siglus）/ Unity Windows 作品？
1. 在安装有 Steam 的 Windows 电脑上运行：
   ```bash
   python companion/harmony_gal_companion.py --port 8765
   ```
2. 确保手机与电脑处于同一 Wi-Fi 局域网（或 Tailscale/ZeroTier 组网）。
3. 在鸿蒙 App「设置 → PC Companion」填入 `http://<电脑局域网IP>:8765` 并点击「测试连接 Companion」。
4. 连接成功后可拉取转码剧本包或桥接运行，同时存档依然由手机端 Steam Cloud 引擎双向同步。

### 3. Steam 扫码 / 登录网络提示超时怎么办？
Steam `api.steampowered.com` 与 CM WebSocket (`wss://cmp1-*.steamserver.net:443`) 在部分直连网络可能波动，确保手机网络可正常访问 Steam 社区/WebAPI；如仅想先测试鸿蒙端引擎与存档功能，可在登录页底部点击 **「跳过登录 · 进入离线沙盒体验」** 立即游玩内置测试篇。
