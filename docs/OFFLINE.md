# 本地游戏运行与验收

## 参考实现

- [SlayTheAmethystModded 的 Steam 下载服务](https://github.com/ModinMobileSTS/SlayTheAmethystModded/blob/main/app/src/main/java/io/stamethyst/backend/steam/SteamStsJarDownloadService.kt) 选择适用于该游戏运行时的桌面 JAR，检查账号的 Depot 访问权。[构建配置](https://github.com/ModinMobileSTS/SlayTheAmethystModded/blob/main/app/build.gradle.kts) 对运行时边界做检查。
- [Sts2MobileLauncher 的下载记录](https://github.com/ModinMobileSTS/Sts2MobileLauncher/blob/main/android/src/com/godot/game/steam/download/SteamPayloadCheckpoint.kt) 与[启动准备](https://github.com/ModinMobileSTS/Sts2MobileLauncher/blob/main/android/src/com/godot/game/GameLaunchPreparationManager.java) 分开。界面显示过进度不能证明磁盘内容完整。本项目在恢复时验证真实文件，并在所有所选 Depot 校验完毕后才提交安装。
- [DroidDeck 运行环境](https://github.com/Droid-Deck/DroidDeck/blob/main/docs/development/game-environment.md) 依赖平台兼容层。鸿蒙工程没有打包同等的 Windows 运行环境。这里选择能由 ArkWeb 执行的发行包，播放作者的原脚本与资源。[Ren'Py 网页导出说明](https://renpy.org/doc/html/web.html) 也区分了网页构建和桌面发行版。
- [ArkWeb 资源响应](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/arkts-basic-components-web-webresourceresponse/) 支持传入文件句柄。拦截器按游戏建立独立来源，禁止本地任意文件访问。第三方网页不会获得内置演示的原生代理。
- [Steam Cloud 配置](https://partner.steamgames.com/doc/features/cloud) 由游戏控制。手机自有进度没有通用的 PC 格式。只应在已有独立备份时试验标准 MV 槽位。云端变动或目录歧义会中止导入。

## 测试步骤

1. 首次安装原创包，记录下载结果。断网并关闭应用，重新进入离线游戏库，确认插画、文字和选项能加载。
2. 先询问回信，再留下地址。调查站台与潮位。在调频页保存，结束进程，重启后读档。选 274、三次短闪、前往北岛，确认得到第三结局。
3. 读回同一存档，选留下，确认得到第四结局。两次调错和报到站时间分别对应第一、第二结局。回到标题应显示 4/4。
4. 重复导入同一个包，确认进度仍在。用截断包和错误下载页重试，确认不会替换正常安装。测试小屏、切后台、横竖屏和存储空间不足。
5. 不要用演示账号验证 Steam。先从小型、自有、无外部依赖的网页引擎游戏开始。记录 AppID、Depot、引擎、入口、启动结果和存读档结果。未通过的项目请分别记录为未下载、无入口、渲染失败或剧情错误。

## 限制

ZIP 安装使用后台线程，按 32 KiB 块解压。路径检查和 CRC 不能判断作者身份，也无法提前判断每条剧情引用的资源是否齐全。内存和闪退率需要实机长期观测。对大批量文件，目录扫描和失败后的清理仍可能耗时。项目不抓取商业移植站内容，不提供绕过授权的下载或解密流程。
