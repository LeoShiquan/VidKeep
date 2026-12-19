# 第三方程序与源码

VidKeep 自有代码使用 [MIT 许可证](LICENSE)。完整版通过独立进程调用下列程序。各组件保留其上游许可证。源码开发版默认使用用户安装的程序。

| 完整版组件 | 版本与用途 | 上游与许可 |
| --- | --- | --- |
| yt-dlp | 2026.12.12，解析媒体、播放列表和字幕 | [官方 macOS 目录版](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12) · [主项目与打包组件许可](https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/THIRD_PARTY_LICENSES.txt) |
| FFmpeg、ffprobe | 9.1，处理与校验媒体 | [FFmpeg 源码](https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz) · [许可说明](https://ffmpeg.org/legal.html)。本构建启用 GPL，适用 GPL-2.0-or-later |
| x264 | b35605a，H.264 编码 | [VideoLAN](https://code.videolan.org/videolan/x264/-/tree/b35605ace3ddf7c1a5d67a2eb553f034aef41d55) · GPL |
| LAME | 4.1，MP3 编码 | [LAME](https://lame.sourceforge.io/) · LGPL |
| dav1d | 1.5.5，AV1 解码 | [VideoLAN](https://code.videolan.org/videolan/dav1d/-/tree/1.5.5) · BSD-2-Clause |
| Deno | 2.9.8，yt-dlp 的 JavaScript 运行环境 | [官方 Apple 芯片版](https://github.com/denoland/deno/releases/tag/v2.9.8) · [MIT 许可](https://github.com/denoland/deno/blob/v2.9.8/LICENSE.md) |

yt-dlp 使用官方目录版，主程序更名为 `yt-dlp`，保留随附的 Python、EJS 和依赖。完整第三方许可见应用内 `Contents/Resources/bin/_internal/THIRD_PARTY_LICENSES.txt`。Deno 沿用上游二进制和签名。FFmpeg 与 ffprobe 从未修改的源码编译，静态链接 x264、LAME、dav1d，链接系统自带框架。`Contents/Resources/ThirdParty/` 包含各项许可、版本清单和编译脚本。

## 获取配套源码

完整应用 ZIP 的同一分发目录提供 `VidKeep-1.9.2-19-ThirdPartySources.zip`。其中包含 FFmpeg、x264、LAME、dav1d、yt-dlp、Mutagen 源码，FFmpeg 构建工具和脚本。解压后按 `README.txt` 重建 FFmpeg。项目仓库的 `Scripts/tools.lock.json` 和应用内同名文件列明固定下载地址和 SHA-256。另见 [yt-dlp 发行构建脚本](https://github.com/yt-dlp/yt-dlp/tree/2026.12.12/.github/workflows) 与 [Deno 源码](https://github.com/denoland/deno/tree/v2.9.8)。

发布者请将配套源码 ZIP 和完整版 ZIP 一起提供在同一下载页面，并保留应用中的许可文本。更新组件后请同步核对来源、构建选项与许可。

## 可选外部组件

[aria2c](https://github.com/aria2/aria2/blob/master/COPYING) 可为部分 HTTP 下载加速，未随应用分发。常规下载无需安装它。
