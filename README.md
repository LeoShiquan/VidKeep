<p align="center">
  <img src="docs/AppIcon.png" width="104" alt="VidKeep 图标">
</p>
<h1 align="center">VidKeep · 原生 macOS 视频下载器</h1>
<p align="center">macOS 13+ · Swift / AppKit · <a href="LICENSE">MIT</a> · <a href="https://leoshiquan.github.io/VidKeep/">官方使用指南</a> · <a href="README.en.md">English</a></p>
<p align="center"><strong><a href="https://github.com/LeoShiquan/VidKeep/releases/download/v1.9.2/VidKeep-1.9.2-19-macOS-arm64-Full.zip">下载 VidKeep 1.9.2 完整版（Apple 芯片）</a></strong> · <a href="https://github.com/LeoShiquan/VidKeep/releases/tag/v1.9.2">发布说明与校验值</a></p>

VidKeep 是一款免费开源的 Mac 应用，为 yt-dlp 提供简体中文图形界面。粘贴分享文案即可提取链接、去重并批量下载。也可以单独提取音频，或按起止时间截取视频，让匹配的 SRT 字幕随片段重新计时。

<p align="center">
  <img src="docs/queue.png" width="888" alt="VidKeep 下载队列，分别显示正在下载的片段、已暂停的音频和已保存字幕的视频">
  <br><sub>使用示例任务渲染的应用界面</sub>
</p>

## 下载完整版

**适用于 Apple 芯片 Mac，需 macOS 13 或更高版本。** 下载[完整版 ZIP](https://github.com/LeoShiquan/VidKeep/releases/download/v1.9.2/VidKeep-1.9.2-19-macOS-arm64-Full.zip)，解压后把 `VidKeep.app` 拖入「应用程序」。使用旧版的用户请先退出旧版，两者共用任务记录和设置。

- **无需安装依赖**　完整版内置 yt-dlp、Python 运行环境、FFmpeg、ffprobe 和 Deno，可直接处理媒体。可选加速工具 aria2c 未包含，不影响常规下载。
- **核对组件**　在「设置 → 下载组件」中点「检查下载组件」，可查看内置工具的版本和来源。检查会访问 GitHub 查询 yt-dlp 最新版本。更新内置工具时请更新整个应用。
- **首次打开**　构建 19 使用本地临时签名，未经 Apple 公证，macOS 可能阻止打开。请核对下载来源和校验值，并阅读 [Apple 关于未知开发者应用的说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。来源不明或校验不符时请勿运行。

`ThirdPartySources.zip` 提供[第三方组件源码与构建说明](THIRD_PARTY.md)，运行应用无需下载它。

## 如何使用 VidKeep

| 想做什么 | 操作 |
| --- | --- |
| 快速下载 | 在主窗口按 `⌘V`，或直接拖入链接。一次最多识别 500 条不同链接。 |
| 只保存一段 | 点「添加链接」，勾选「只保存指定片段」。默认按关键帧截取，勾选「精准截取」会重新编码。两种方式都可能先下载完整文件。 |
| 只保存音频 | 在「保存内容」中选「仅音频」，可保留原始音轨，或转换为 M4A、MP3。 |
| 导出字幕 | 选择语言，匹配的字幕以 SRT 另存。视频或音频任务遇到字幕缺失仍会保留媒体。「仅字幕」任务则会提示失败。 |
| 挑选播放列表 | 粘贴单个列表链接，勾选「读取播放列表并选择条目」，从前 500 条中挑选。 |
| 继续未完成的任务 | 重启后点「继续全部」，需要重新登录或重试的项目单独处理。默认并发 3 个，可设置为 1–5 个。 |

## 常见问题

### 怎样截取 45 秒视频并让字幕同步？

在「添加链接」里选好字幕语言，勾选「只保存指定片段」和「精准截取」，输入 `01:30` 到 `02:15`。VidKeep 会把这 45 秒内的字幕另存为 SRT。原片中 `01:33` 出现的那句话，在片段里会从 `00:03` 开始。

<details>
<summary>查看截取设置示例</summary>

<p align="center"><img src="docs/options.png" width="560" alt="添加下载面板，已选择简体中文字幕和精准截取"></p>

示例链接只用于展示界面。

</details>

### 为什么选「仅字幕」后不能指定片段？

「仅字幕」会保存整条视频的字幕。需要片段字幕时，请选择保存视频或音频，再指定时间范围和字幕语言。

### 视频下载成功了，为什么没有 SRT 文件？

请确认网站提供所选语言的字幕，且片段内有对应台词。如果网站只提供自动字幕，勾选「也保存网站提供的自动字幕」再试。VidKeep 本身不做语音转写。

## 网站、隐私与限制

常规任务由 [yt-dlp](https://github.com/yt-dlp/yt-dlp) 解析。项目另有腾讯视频标题和时长补全、爱奇艺公开内容检查，以及部分网站的网页保存入口。网站改版、地区、登录状态和来源格式都可能影响结果。项目的离线测试不代表各网站实时可用。

只保存自己拥有或已获许可的内容。请遵守来源网站的使用条款。未完成任务记录包含原始链接，可能带有临时参数。提交问题时请勿上传会话、原始日志或任务文件。详见[隐私说明](docs/PRIVACY.md)。

## 从源码构建

开发需要 Swift 6、macOS Command Line Tools 和 Python 3.9+。在 Apple 芯片 Mac 上，首次构建完整版会联网下载并校验固定版本的组件，在本机编译 FFmpeg。

```sh
make standalone
open build/VidKeep.app
```

开发时也可以使用已安装的 yt-dlp、FFmpeg 和 ffprobe，运行 `./build.command` 生成不带工具的轻量开发版。详见[构建说明](docs/DEVELOPMENT.md)。

## 开发与贡献

```sh
make unit          # Swift 单元测试，无需媒体工具
make integration   # 使用本机工具和回环端口测试下载
make check         # 开发版构建、测试、插件加载和签名检查
make package       # 生成完整版、第三方源码和校验文件，并测试内置工具
```

[开发与构建](docs/DEVELOPMENT.md) · [贡献指南](CONTRIBUTING.md) · [安全反馈](SECURITY.md) · [版本记录](CHANGELOG.md) · [外部组件](THIRD_PARTY.md)

项目自有代码采用 [MIT 许可证](LICENSE)。
