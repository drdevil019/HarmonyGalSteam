; HarmonyGalSteam 内置可游玩 Galgame 剧本 (Kirikiri KAG3 兼容格式)
; 可直接验证 C++ GLES3 XComponent 渲染、分支变量、Instant Save/Load 与 Steam Cloud 双向同步

*start
[bg storage="bg_sakura_evening"]
[bgm storage="bgm_sakura_wind"]
[chara_show name="sora" slot="center" storage="sora_smile"]
【苍井空音】「傍晚的樱花坡道，风轻轻吹过屏幕……欢迎来到纯血鸿蒙上的 Steam Galgame 世界！」[p]
【苍井空音】「你现在看到的背景光效正由原生 C++17 OpenGL ES 3.0 管线通过 XComponent 渲染。」[p]
[bg storage="bg_school_morning"]
【苍井空音】「无论你在 Steam 库里收藏了 Kirikiri(.xp3)、Ren'Py(.rpa)、ONScripter(.nsa) 还是 Tyrano/RPGM 作品，都可以在这里直接下载到本地沙盒。」[p]
【苍井空音】「接下来，你想先体验哪一项核心能力呢？」[p]
[choice text="测试分支变量与 Steam 云存档同步" target="*route_cloud"]
[choice text="切换到星空夜景 CG 并了解多系统适配" target="*route_night"]
[s]

*route_cloud
[set var="chosen_route" value="cloud_sync"]
[bg storage="bg_sakura_evening"]
【苍井空音】「好眼光！现在点击底部的『快速存档』，存档会自动写入符合 Steam UFS 路径规范的沙盒目录。」[p]
【苍井空音】「如果你已绑定 Steam 账号，系统还会通过 ICloudService 自动比对 SHA-1，并在覆盖前留存本地快照，绝不丢档！」[p]
[jump target="*ending"]

*route_night
[set var="chosen_route" value="starlight_os"]
[bg storage="bg_starlight_night"]
【苍井空音】「看，夜空已经切过来了！本应用原生兼容 HarmonyOS 5.0 主流版、HarmonyOS 6.0 (API 20) 以及 HarmonyOS 7.0 (API 26)。」[p]
【苍井空音】「对于 Key 社 Siglus 或 Unity 等闭源 Windows 引擎，还可以一键配对 PC Companion，在局域网转码同步或远程游玩。」[p]
[jump target="*ending"]

*ending
[unlock_achievement id="ACH_TRUE_END"]
【系统】「已解锁测试成就：樱色电波 · True End！你可以点击右上角返回游戏库，或随时测试读档回到分支前。」[p]
[end]
