# 开发与构建

在装有 Swift 6 工具链的 Mac 上操作。运行目标系统为 macOS 13+，构建机还需满足所选工具链的要求。工程使用 Swift 5 语言模式，不含远程 Swift 包依赖。开发可直接在 Xcode 中打开 [Package.swift](../Package.swift)。

## 构建与运行

```sh
swift --version
python3 --version
./build.command
open build/VidKeep.app
```

`swift build` 可编译两个可执行目标。`./build.command` 还会打包图标、插件、许可文件与辅助程序，先签名辅助程序，再签名并校验整个应用。验证网站插件时请使用完整的应用包。

默认输出是 `build/VidKeep.app`。脚本可以更新自己在默认目录生成的构建。传入自定义输出目录时，如果其中已存在同名应用，脚本会停止。应用标识符沿用 `local.cunpian.Downloader`，以便沿用已有的设置和历史。调试时先退出其他副本。

### 选择构建方式

| 命令 | 用途 | 工具来源 |
| --- | --- | --- |
| `./build.command` | 本地开发 | 从 `/usr/local/bin`、`/opt/homebrew/bin`、`/opt/local/bin` 或 `~/.local/bin` 读取已安装组件 |
| `make standalone` | 生成内置工具的 Apple 芯片版应用 | 按[固定版本清单](../Scripts/tools.lock.json)下载并校验，再用[编译脚本](../Scripts/build-ffmpeg.sh)构建 FFmpeg 与 ffprobe |
| `make package` | 制作完整应用 ZIP 和配套组件源码，测试内置工具 | 同上，打包后运行独立组件和下载测试 |

三个命令会更新同一份 `build/VidKeep.app`。轻量版如使用 Homebrew，可运行 `brew install yt-dlp ffmpeg`，组件缺失时先用 `command -v yt-dlp ffmpeg ffprobe` 确认位置。完整版使用 `Contents/Resources/bin/` 内的工具，缺少必需程序时提示重新解压。可选加速工具 aria2c 可从外部路径读取。

首次构建完整版需要网络和数分钟编译时间。下载缓存放在 `.build/bundle-input/`，编译日志为 `.build/media/build.log`。下载文件会对照 SHA-256 清单验证。重建时还会核对编译产物的缓存摘要。构建所需的 Ninja、Meson 和 pkgconf 只在临时目录使用，不安装到系统。可用 `JOBS=4 make standalone` 调整并发。

## 代码结构

| 路径 | 职责 |
| --- | --- |
| [Sources/VidKeep/App](../Sources/VidKeep/App) | AppKit 窗口、队列视图、播放列表选择、安装组件检测和本地播放器 |
| [Sources/VidKeep/Downloads](../Sources/VidKeep/Downloads) | 链接提取、任务调度、进度、续传、媒体校验、字幕与历史记录 |
| [Sources/VidKeep/Sites](../Sources/VidKeep/Sites) | WebKit 登录窗口、会话存储、站点页面处理 |
| [Sources/IQiyiPublicMetadata](../Sources/IQiyiPublicMetadata) | 独立的 WebKit 辅助进程，检查公开页面的元数据 |
| [Resources/plugins](../Resources/plugins) | yt-dlp 加载的腾讯视频和爱奇艺插件 |
| [Tests](../Tests) | Swift Testing 用例、集成测试、应用包检查 |

从界面到最终文件，链接经 `LinkInput` 解析后进入 `DownloadQueue`。`DownloadEngine` 对接媒体工具，`MediaValidation` 检查音视频轨道与解码结果。字幕请求与媒体下载分开处理。`DownloadQueueArchive` 保存未完成任务，`DownloadTaskStore` 负责部分媒体和续传记录。

## 本地验证

```sh
make unit
make integration
python3 Tests/run.py clip pause
python3 Tests/check_bundle.py build/VidKeep.app
```

- **单元测试**覆盖文案、重复链接、数量限制、时间格式、任务归档与模拟播放器数据。`make unit` 直接运行 `swift test`。使用独立的 Command Line Tools 时，包清单会为测试目标补充 Swift Testing 宏的搜索路径。
- **集成测试**使用 Python 3.9+、yt-dlp、FFmpeg（含 libx264、libmp3lame 和 AAC）与 ffprobe。测试在临时目录生成 3 秒样片，通过 `127.0.0.1` 随机端口提供给下载引擎。默认运行 17 个场景，也可以像上面那样只运行指定场景。`only-missing` 和 `broken` 应当进入失败状态，末尾的 `All selected checks passed` 表示符合预期。
- **包检查**通过虚构的媒体元数据验证 yt-dlp 能发现两个插件，检查辅助程序会拒绝不相关的域名，并校验应用签名。它不登录或下载真实站点的内容。

`make check` 连续执行构建、单元测试、完整集成测试和包检查。[GitHub Actions](../.github/workflows/ci.yml) 也使用这个入口。测试不覆盖所有 UI 交互、真实登录和线上站点变更。

## 制作与检查完整应用包

```sh
make package
cd dist
shasum -a 256 -c *.zip.sha256
```

运行时只需要 `*-macOS-arm64-Full.zip`。同时提供 `*-ThirdPartySources.zip` 供查阅组件源码与编译脚本。内置工具测试将媒体工具复制进临时测试应用，隔离用户目录和命令搜索路径，并在 Swift 中核对实际可执行文件位置。也可对自行解压后的应用单独运行以下命令。

```sh
python3 Tests/check_bundle.py build/VidKeep.app --standalone
python3 Tests/run.py --bundle build/VidKeep.app
```

文件名来自 [Info.plist](../Resources/Info.plist) 中的版本号、构建号以及当前处理器架构。脚本只产生本地 ZIP 与校验文件，不会上传。临时签名适用于本地测试，外部分发需另行规划 Developer ID 签名与公证。

对外发布前请核对版本和[变更记录](../CHANGELOG.md)，用干净目录重建并跑完测试，检查[外部组件](../THIRD_PARTY.md)与图标来源，使用已获许可的样片手动确认界面、登录清除和目标站点可用性。公开问题反馈入口时，也请准备私密安全反馈渠道。
