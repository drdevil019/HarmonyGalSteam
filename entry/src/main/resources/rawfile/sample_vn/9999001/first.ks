; HarmonyGalSteam 内置可游玩 Galgame 剧本 (Kirikiri KAG3 兼容格式)
; 可直接验证 C++ GLES3 XComponent 渲染、分支变量、Instant Save/Load 与 Steam Cloud 双向同步

*start
[bg storage="bg_sakura_evening"]
[bgm storage="bgm_sakura_wind"]
[chara_show name="sora" slot="center" storage="chara_sora"]
【苍井空音】「傍晚的樱花坡道，风轻轻吹过屏幕……欢迎来到纯血鸿蒙上的 Steam Galgame 世界！」[p]
【苍井空音】「现在屏幕上呈现的是高清场景 CG、多槽位透明立绘，以及原生 C++17 OpenGL ES 3.0 管线！」[p]
[bg storage="bg_school_morning"]
【苍井空音】「无论你在 Steam 库里收藏了 Kirikiri(.xp3/.tlg)、Ren'Py(.rpa)、ONScripter(.nsa) 还是 Tyrano/RPGM 作品，都可以在这里直接下载到本地沙盒。」[p]
【苍井空音】「接下来，你想先体验哪一项核心能力呢？」[p]
[choice text="前往和风神社与双立绘展示 + Steam 云存档测试" target="*route_cloud"]
[choice text="切换到星空夜景 CG 并了解多系统适配" target="*route_night"]
[s]

*route_cloud
[set var="chosen_route" value="cloud_sync"]
[bg storage="bg_shrine_autumn"]
[chara_show name="sora" slot="left" storage="chara_sora"]
[chara_show name="murasame" slot="right" storage="chara_murasame"]
【丛雨 (Murasame)】「哇，朱红鸟居与红叶神社场景加载成功啦！点击底部的『Q.Save』，存档就会自动写入 Steam UFS 规范目录。」[p]
【苍井空音】「如果你已绑定 Steam 账号，系统还会通过 ICloudService 自动比对 SHA-1，并在覆盖前留存本地快照，绝不丢档！」[p]
[jump target="*ending"]

*route_night
[set var="chosen_route" value="starlight_os"]
[bg storage="bg_starlight_night"]
[chara_show name="sora" slot="center" storage="chara_sora"]
【苍井空音】「看，满天繁星的观星台夜空已经切过来了！本应用原生兼容 HarmonyOS 5.0 主流版、HarmonyOS 6.0 (API 20) 以及 HarmonyOS 7.0 (API 26)。」[p]
【苍井空音】「对于 Key 社 Siglus 或 Unity 等闭源 Windows 引擎，还可以一键配对 PC Companion，在局域网转码同步或远程游玩。」[p]
[jump target="*ending"]

*ending
[unlock_achievement id="ACH_TRUE_END"]
【系统】「已解锁测试成就：樱色电波 · True End！你可以点击左上角返回游戏库，或随时测试读档回到分支前。」[p]
[end]
