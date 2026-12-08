# 直播示波器 LiveScopes

在 iPhone 上看别人直播（抖音 / 快手）的时候，实时看波形图、矢量示波器、直方图，像达芬奇调色里的示波器一样判断曝光和色彩。

iOS 不让一个 App 在别的 App 上画悬浮窗，所以做法是：**本 App 自己播流、自己从解码帧里实时算示波器**，示波器以可拖动的悬浮面板盖在播放画面上。

## 功能

- **首页**：粘贴直播间链接或直接粘贴播放地址（HLS .m3u8、MP4 都行）；最近看过的记录。
- **抖音链接解析**：复用已验证的解析核心（`douyin-parser.js`，和「抖音原画地址」插件同一份逻辑）：WKWebView 读 `__pace_f` → `roomStore.roomInfo` → `origin.main.hls`，优先取 H.264 路。
- **快手链接解析**：按开源项目 go-olive/olive 公开的页面数据结构实现（`liveroom.playList[].liveStream.playUrls[].adaptationSet.representation[].url`），WKWebView 加载真实房间页提取，优先挑 HLS（.m3u8）地址，没有再退 MP4。**这条路没有拿真实直播间跑通过，是实验功能**，失败时直接粘贴 .m3u8 地址最稳。
- **播放**：AVPlayer + AVPlayerItemVideoOutput 取帧（每秒约 10 帧），帧缩放到 320 宽再算示波器，不卡。内置播放器只支持 HLS（.m3u8）和 MP4，RTMP、FLV、DASH 暂不支持，贴了会给一句话原因。
- **示波器**（CPU 实时算）：
  - 亮度波形图，可切换 RGB 分量 Parade，带 0–100 IRE 刻度；
  - 矢量示波器，带肤色线和 R/G/B/C/M/Y 目标圈；
  - 直方图，亮度 / RGB 可切换；
  - 伪彩色、斑马纹开关，直接叠在画面上；
  - 两个数字：高光溢出占比（亮度 ≥250）、暗部死黑占比（亮度 ≤5），超 2% 标红。
- **悬浮面板**：每块示波器一块可拖动面板，标题栏拖动移动，右下角把手拖动改大小，点标题切换种类，可收起、可关闭；一键恢复达芬奇式布局（波形在下、矢量在右）；冻结帧按钮。
- **智能建议**：App 自己按示波器数字给一句话建议，比如“高光溢出了 6%，亮的地方已经死白了，建议降一点曝光”“画面有点发红，红色多了，建议减一点红”，最多 3 条，最严重的在最前面。
- **信号**：播放器顶部一排小数字：分辨率、帧率、码率、丢帧、流畅/卡顿，约 2 秒刷新一次；1080p 档码率低于 2Mbps 时，建议里会多一句“码率偏低，全景容易糊”。
- 界面中文，深色主题。零第三方依赖。

## 智能建议（按数字算，不看图）

示波器只画图不够直观，所以 App 多了一步：每秒拿最新一帧算出来的数字（高光溢出占比、死黑占比、平均亮度、平均 R/G/B、平均饱和度、肤色偏离），按几条写死的规则翻成大白话建议。

- **过曝**：高光溢出超 5% 报严重，超 2% 报注意，都带具体百分比。
- **过暗**：死黑超 5% 报严重；整体平均亮度低于 45 报偏暗。
- **偏色**：红比蓝高 15 以上报“红色多了”，蓝高了报“蓝色多了”，绿、暖黄同理；要求主导色同时压过另外两个通道，免得把暖黄光错报成偏红。
- **饱和**：颜色太艳 / 太灰淡都报一句。
- **肤色**：矢量示波器上人脸肤色明显偏离肤色线时报“偏红”或“偏黄”，不明显不报。
- 全部正常时只显示“曝光和色彩都正常”。

**先说清楚**：这是按数字算的规则建议，不是 AI 看图，也不认识画面内容；阈值留得比较宽，宁可少报，也不在正常画面上乱报。**建议只是建议，最后以你自己的判断为准**。播放器模式在“智能建议”面板里看（可拖动、可收起，底部“加面板”里能重新打开）；悬浮模式在小窗右下角看最严重的那一条。

## 悬浮示波器（实验）：开着抖音也能看

播放器模式是本 App 自己播流；悬浮模式反过来：**你正常开抖音、快手或者桌面，系统录屏抓整个手机屏幕，广播扩展实时算示波器，画中画小窗浮在任何 App 上面**。原理是 ReplayKit Broadcast Upload Extension + `AVPictureInPictureVideoCallViewController` + `AVSampleBufferDisplayLayer`（已有上架 App 用同款原理实现）。

### 怎么用

1. 首页点“悬浮示波器”，先选好小窗里显示哪种示波器（默认波形+矢量+溢出数字的组合图）。
2. 点大绿按钮“点这里开始抓屏”，在弹出的系统列表里选“直播示波器”，就开始抓整个手机屏幕；第一帧画面一到，小窗自己浮起来，不用再点别的。
3. 切到抖音、快手或者桌面，小窗就浮在上面了，可以拖到屏幕四角；点小窗上的 × 收起。
4. 不想看了：点顶部红色条（或灵动岛）→ 停止录屏。App 里停不掉录屏，这是系统规定的。
5. 列表里没有“直播示波器”：去控制中心长按录屏按钮选它。

### 实现方式

- `LiveScopesBroadcast` target（Bundle ID `com.example.livescopes.broadcast`）：`SampleHandler` 收屏幕帧，下采样到 320 宽，复用 `ScopeEngine` 算示波器，画成 480×360 的组合图写进 App Group 共享容器，发 Darwin 通知。最多每 0.2 秒处理一帧（约 5fps），忙就跳过，扩展内存很严。
- 主 App：`FloatingScopesManager` 定时读共享容器里的最新图，转成 `CMSampleBuffer` 喂给 `AVSampleBufferDisplayLayer`，画中画浮在任何 App 上面。**切后台时不拆画中画控制器**（已知坑，拆了小窗会在划回桌面那一刻消失）。
- 扩展和主 App 用 App Groups（`group.com.example.livescopes`）+ Darwin 通知同步，两个 target 的 entitlements 共用同一个 Group。

### 先说清楚的限制（实验功能）

1. **没在真机上跑通过**：广播扩展 + 画中画整条链路、延迟、稳定性、后台保活，都待真机验证。Linux 上没有 Xcode，从未编译过。
2. **App Groups 是关键**：免费证书下 App Groups 能不能用还没验证过——如果一直没画面、状态卡在“等抓屏”，很可能就是 App Groups 没过。表现就是小窗一直黑屏或没画面；播放器模式不受影响。
3. 小窗画面每秒约 5 帧，延迟大概零点几秒，看曝光色彩够用，别当逐帧对表用。
4. 录屏要一直开着，比平时费电；录屏时手机顶部会一直显示红色条。
5. 抓的是整个屏幕：抖音快手的画面能抓；有版权保护的视频 App 会抓到黑屏，这是系统限制。
6. 签名注意：Xcode 里两个 target 都要勾上 App Groups（`group.com.example.livescopes`），Bundle ID 默认是 `com.example.livescopes` / `com.example.livescopes.broadcast`，免费账号提示被占用就改成你自己的。云端编的未签名 IPA 用 SideStore / AltStore 安装时也要看 App Groups 有没有被保留下来。

## 在 Mac 上打开编译（Xcode 16+）

1. 把 `live-scopes-app` 整个文件夹传到 Mac。
2. 双击 `LiveScopes.xcodeproj` 打开（Xcode 16 或更新）。
3. 顶部选你的 iPhone（先用数据线连上，并在手机上信任电脑）。
4. 左侧点工程 → LiveScopes target → Signing & Capabilities，勾上 Automatically manage signing，Team 选你的免费 Apple ID。
   - Bundle ID 默认是 `com.example.livescopes`；免费账号第一次编可能会提示 Bundle ID 已被占用，改成你自己的（比如 `com.你的名字.livescopes`）就行。
   - **悬浮模式还要做一步**：LiveScopes 和 LiveScopesBroadcast 两个 target 的 Signing & Capabilities 里都加上 App Groups，勾上 `group.com.example.livescopes`（改了 Bundle ID 前缀的话，Group 名不用改，两个 target 用同一个就行）。
5. 点 ▶ 运行，手机上点“信任开发者”就能打开。
   - 免费 Apple ID 签的 App 有效期 7 天，到期用 Xcode 再装一次。

## 一键编未签名 IPA（Mac）

```bash
chmod +x build-ipa.sh && ./build-ipa.sh
```

生成 `build/LiveScopes-unsigned.ipa`，用 SideStore / AltStore / 爱思助手安装（和装 SpeedIsland 一样的流程，用免费 Apple ID 签）。

## GitHub 云端编译（不用 Mac）

`github-build/build-ipa.yml` 是 GitHub Actions workflow：把工程推到 GitHub 仓库，Actions 里手动运行（Run workflow），产物 `LiveScopes-unsigned-ipa` 就是未签名 IPA，下载后同样用 SideStore / AltStore 安装。

注意：仓库里已有 `Bob-King-Home/muse` 用的推送脚本和流程可以参考（`~/workspace/douyin-stream-app/github-build/`），但旧 GitHub 密钥已失效，需要先在安全表单里提交新的 PAT（repo + workflow 权限）才能推送。

## 先说清楚的限制

1. **抖音的播放地址会过期**（签名有时效，主播下播流就停）。播着播着断了，返回重新解析一次。
2. **快手解析没实测过**：按公开结构写的实现，没拿真实直播间跑通过。失败时 App 会明说，不会编假地址；直接粘贴 .m3u8 地址最稳。
3. **播放格式**：内置播放器只支持 HLS（.m3u8）和 MP4，RTMP、FLV、DASH 暂不支持；贴了不支持的地址会给一句话原因，不会没反应。
4. **示波器看的是压缩后的画面**：从平台拉到的流已经压过一次，判断曝光色彩够用，但不是摄像机原始信号，别当调色监看的绝对标准。
5. **伪彩色是近似配色**，不是校准过的监看标准。
6. 提取第三方平台直播流地址的 App，上 App Store 审核有被拒风险；先走自己侧载用。
