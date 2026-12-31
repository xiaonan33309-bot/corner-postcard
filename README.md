# 街角明信片 · Corner Postcard

拍一处街角，在 iPhone 本机画成动画风格的明信片，选一个版式，写几句话分享出去，或者放到大家的街角地图上。画画在本机完成，原始照片不上传。

## 怎么用

1. **首页是街角地图**：「世界」是大家放上来的明信片，也有自己的；「我拍的」只有自己的，存在本机。范围按附近有多少张自动决定，附近没有就去最近的街角。点一张打开它，可以收藏、分享、导航、举报、屏蔽。放大到街区时地图自动变成 3D，缩小变平；点两下定位，地图跟着手机转；「导航」把路线画在地图上，再转到苹果地图听语音。
2. **拍照**：相机页像系统相机：上面是闪光灯、AI 构图开关和前后摄像头，画面下面一排是变焦、拉正、对焦、曝光、色温、色彩。画面上不画任何东西。左下「从相册选」，右下回到打卡册。
3. **显影**：照片先存在本机，再画成动画风格，同时按照片写一句默认留言（中文界面）。画失败或 App 被关掉，照片都还在，可以重画、存照片或不要了。画好的每张自动存进打卡册，编号 No.1、No.2……
4. **选版式和分享**：六个正面版式：风景印、留白、拍立得、航空信、车票、纯画面。每张都盖本 App 的邮戳。写几句话、地点和署名后分享，或者存明信片、画面、原图。
5. **放到街角地图**：离开新明信片时问一次，之后随时可以从明信片页或打卡册放上去、更新、撤回。只上传成品明信片，地点只到街区或城市。上传前在本机检查文字和画面。
6. **打卡册**：明信片按月份和地点排好。**我的**：旅人证、放上去的、收藏的、屏蔽的、画画模型、帮助和隐私政策。

每个页面左上角都有写明去处的出口（「地图」「关闭」「取消」）。

## 街角地图

CloudKit 公共数据库 `iCloud.dev.streetroam.walk`，结构和审核方法见 `ci/cloudkit/README.md`。被停用的旅人号列在 streetroam-support 的 `moderation.json`。

## 模型

都在 `App/Resources`，在本机运行。`App/Models/ModelCatalog.swift` 列出每个模型包；有新版本时首页会提示下载（发布在 streetroam-support 的 GitHub Releases），没网时用 App 里自带的版本。

- `AnimeStudent`：照片画成动画（从 FLUX.2 klein 蒸馏，训练工具不在本仓库）。
- `AnimeSharpen`：Real-ESRGAN anime x4，把画面放大到分享尺寸，线条清楚（BSD-3-Clause，许可证随附）。
- `MessageEncoder` / `MessageDecoder` / `MessageVocab`：按照片写默认留言。照片里有人时不用模型，从 `App/Postcard/PlaceWords.swift` 选一句只写地点和心情的话，不评论长相。
- `PictureCheckNet`：放上地图前检查画面（Marqo nsfw-image-detection-384，Apache-2.0，许可证随附），只在本机运行。
- `animeturbo`（下载）：较新的 iPhone 可选的精细画风；画不出来时自动换回 `AnimeStudent`。
- `ViewAdjustNet`：AI 构图的取景模型，还没有内置，以后可以作为更新下载；没有它时 AI 构图只用规则。

联网只用于：街角地图、用苹果的系统服务查地点名和路线、检查和下载模型更新。

## 字体

`App/Resources/Fonts`，均为 SIL OFL 1.1，许可证随附：街角楷体 Corner Kai（留言和中文标签）、Mrs Saint Delafield（签名）、Cormorant Garamond（日期）、Oswald（数字）。

Corner Kai 是霞鹜文楷屏幕阅读版的子集：保留全部常用汉字、假名、2350 个常用韩文音节、拉丁字母和符号，去掉罕用的扩展区汉字，体积从 26 MB 降到 15 MB；去掉的字由系统字体显示。按 OFL，修改版不能沿用保留字体名，所以改名。用 `ci/subset_kai_font.py` 从原字体重新生成。

## 在 iPhone 上运行

在 Mac 上用 Xcode 打开 **StreetRoam.xcodeproj**，选方案 **StreetRoam**，在 Signing & Capabilities 选自己的 Team。部署下限 iOS 17.0，Bundle ID `dev.streetroam.walk`。模拟器没有相机，按「拍照」会用内置示例街景。

增删文件后运行 `python3 ci/generate_xcodeproj.py` 重新生成工程文件。

## 云端测试

`iOS build and tests`（`.github/workflows/ios.yml`）手动启动：

- **平时**：`tests` 用默认的 `changed`，只跑和改动有关的测试，对应关系在 `ci/changed_tests.py`。只想重跑某几项时填 `only`。
- **合并前**：`tests` 选 `all`，跑全套。
- **一次只排一种 Mac**：同一分支的第二次运行会等前一次结束，不要为了抢 Mac 换一种再排。不用 Intel Mac，那里太慢，测试会失败。
- **排不到 Mac**：不用管。`retry-without-mac.yml` 会隔 30、60、120 分钟自动重试同一次运行；分支有新提交或新运行时就停。

## 版权

代码和自带模型的版权归作者所有，公开仅供查看，未授权复制、修改或再发布。第三方字体、模型和图片按各自随附的许可证。训练照片的作者和许可见 `credits/`。
