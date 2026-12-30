; HarmonyGalSteam — Interactive Kirikiri KAG3 Demo Chapter (Audio + Effects + Branching)
*start
[bg storage="bg_shrine_autumn"]
[bgm storage="bgm_shrine_autumn"]
[chara_show name="murasame" slot="center" storage="chara_murasame"]
【丛雨】「欢迎来到穗织的神社！现在你听到的和风旋律与打字机对白，均由鸿蒙原生 AVPlayer 多轨音频与 C++17 引擎实时驱动。」[p]
[playse storage="se_chime"]
【丛雨】「无论是真正在 Steam 下载的 Kirikiri (.xp3 / .ks / .scn PSB)、Ren'Py (.rpa / .rpy) 还是 ONScripter (nscript.dat / .nsa)，都会像在 PC 上一样完整解码背景 CG、透明立绘、BGM、语音与分支剧情。」[p]
[quake]
【丛雨】「咦？刚刚震动了一下——屏幕震动、闪光转场、自动播放、快进、上滑回看、下滑隐藏 UI、16:9 原比例切换以及 12 槽位 Steam Cloud 云存档全都已经就绪了哦！」[p]
[choice text="🌸 前往樱花坡道（体验双立绘与 BGM 切换）" target="*sakura_route"]
[choice text="🌌 前往星光观测台（体验闪光转场与夜空 CG）" target="*night_route"]
[choice text="☕ 去星光咖啡馆坐一会儿（体验成就解锁）" target="*cafe_route"]
[s]

*sakura_route
[flash]
[bg storage="bg_sakura_evening"]
[bgm storage="bgm_sakura_evening"]
[chara_hide_all]
[chara_show name="murasame" slot="left" storage="chara_murasame"]
[chara_show name="sora" slot="right" storage="chara_sora"]
【空】「黄昏的樱花坡道真美呢。你看，多角色同屏时，正在说话的角色会自动高亮，非发言角色则会柔和压暗，和电脑版 Galgame 的演出细节一致。」[p]
【丛雨】「而且你随时可以点击顶部“⚙ 设置”调整文字速度、BGM/语音/音效音量，或者点击“🖼 鉴赏”全屏浏览已解包的原版 CG！」[p]
[unlock_achievement id="ACH_SAKURA_PROMISE"]
[jump target="*ending"]

*night_route
[fadeout]
[bg storage="bg_starlight_night"]
[bgm storage="bgm_sakura_evening"]
[chara_hide_all]
[chara_show name="sora" slot="center" storage="chara_sora"]
【空】「夜空下的观测台非常安静。现在试试点击右下角 Q.Save，存档会立刻写入本地槽位并自动与你的 Steam Cloud (UFS) 双向同步。」[p]
[unlock_achievement id="ACH_STARLIGHT_VOW"]
[jump target="*ending"]

*cafe_route
[flash]
[bg storage="bg_cafe_interior"]
[bgm storage="bgm_sakura_evening"]
[chara_hide_all]
[chara_show name="miu" slot="center" storage="chara_miu"]
【美羽】「欢迎光临星光咖啡馆！如果你电脑上已经装好了 Steam 里的 Galgame，也可以直接把游戏文件导入手机，或在详情页点击“下载”从 Steam CDN 拉取完整数据。」[p]
[unlock_achievement id="ACH_CAFE_REGULAR"]
[jump target="*ending"]

*ending
[bg storage="bg_school_morning"]
[chara_hide_all]
[chara_show name="murasame" slot="left" storage="chara_murasame"]
[chara_show name="miu" slot="right" storage="chara_miu"]
【系统】「交互体验章节已完结。你可以读取刚才的存档，或返回游戏库下载/导入你在 Steam 上拥有的完整 Galgame 作品！」[p]
[end]
