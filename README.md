<p align="center">
  <img src="docs/AppIcon.png" width="104" alt="VidKeep 图标">
</p>
<h1 align="center">VidKeep</h1>
<p align="center"><strong>在 Mac 上保存视频、音频和带字幕的片段</strong></p>
<p align="center">macOS 13+ · Swift / AppKit · <a href="LICENSE">MIT</a> · <a href="README.en.md">English</a></p>
<p align="center"><strong><a href="https://github.com/LeoShiquan/VidKeep/releases/download/v1.9.2/VidKeep-1.9.2-19-macOS-arm64-Full.zip">下载 VidKeep 1.9.2 完整版（Apple 芯片）</a></strong> · <a href="https://github.com/LeoShiquan/VidKeep/releases/tag/v1.9.2">发布说明与校验值</a></p>

把分享文案粘贴到 VidKeep，自动提取链接、去重并排队下载。只需要一小段？填好起止时间，VidKeep 会把匹配的字幕裁到同一段，并把时间轴对齐到片段开头。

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

## 从源码构建

开发需要 Swift 6、macOS Command Line Tools 和 Python 3.9+。在 Apple 芯片 Mac 上，首次构建完整版会联网下载并校验固定版本的组件，在本机编译 FFmpeg。

```sh
make standalone
open build/VidKeep.app
```

开发时也可以使用已安装的 yt-dlp、FFmpeg 和 ffprobe，运行 `./build.command` 生成不带工具的轻量开发版。详见[构建说明](docs/DEVELOPMENT.md)。

## 用起来

| 想做什么 | 操作 |
| --- | --- |
| 快速下载 | 在主窗口按 `⌘V`，或直接拖入链接。一次最多识别 500 条不同链接。 |
| 只保存一段 | 点「添加链接」，勾选「只保存指定片段」。默认按关键帧截取，勾选「精准截取」会重新编码。两种方式都可能先下载完整文件。 |
| 只保存音频 | 在「保存内容」中选「仅音频」，可保留原始音轨，或转换为 M4A、MP3。 |
| 导出字幕 | 选择语言，匹配的字幕以 SRT 另存。视频或音频任务遇到字幕缺失仍会保留媒体。「仅字幕」任务则会提示失败。 |
| 挑选播放列表 | 粘贴单个列表链接，勾选「读取播放列表并选择条目」，从前 500 条中挑选。 |
| 继续未完成的任务 | 重启后点「继续全部」，需要重新登录或重试的项目单独处理。默认并发 3 个，可设置为 1–5 个。 |

<details>
<summary>查看示例 · 截取 01:30 到 02:15 并保存中文字幕</summary>

<p align="center"><img src="docs/options.png" width="560" alt="添加下载面板，已选择简体中文字幕和精准截取"></p>

示例链接只用于展示界面。网站需要提供对应字幕，VidKeep 不会自行转写。

</details>

## 网站、隐私与限制

常规任务由 [yt-dlp](https://github.com/yt-dlp/yt-dlp) 解析。项目另有腾讯视频标题和时长补全、爱奇艺公开内容检查，以及部分网站的网页保存入口。网站改版、地区、登录状态和来源格式都可能影响结果。项目的离线测试不代表各网站实时可用。

只保存自己拥有或已获许可的内容。请遵守来源网站的使用条款。未完成任务记录包含原始链接，可能带有临时参数。提交问题时请勿上传会话、原始日志或任务文件。详见[隐私说明](docs/PRIVACY.md)。

## 开发与贡献

```sh
make unit          # Swift 单元测试，无需媒体工具
make integration   # 使用本机工具和回环端口测试下载
make check         # 开发版构建、测试、插件加载和签名检查
make package       # 生成完整版、第三方源码和校验文件，并测试内置工具
```

[开发与构建](docs/DEVELOPMENT.md) · [贡献指南](CONTRIBUTING.md) · [安全反馈](SECURITY.md) · [版本记录](CHANGELOG.md) · [外部组件](THIRD_PARTY.md)

项目自有代码采用 [MIT 许可证](LICENSE)。
