<p align="center"><img src="docs/AppIcon.png" width="104" alt="VidKeep icon"></p>
<h1 align="center">VidKeep · Native macOS video downloader</h1>
<p align="center">macOS 13+ · Swift / AppKit · <a href="LICENSE">MIT</a> · <a href="https://leoshiquan.github.io/VidKeep/en/">Official user guide</a> · <a href="README.md">简体中文</a></p>
<p align="center"><strong><a href="https://github.com/LeoShiquan/VidKeep/releases/download/v1.9.2/VidKeep-1.9.2-19-macOS-arm64-Full.zip">Download VidKeep 1.9.2 for Apple silicon</a></strong> · <a href="https://github.com/LeoShiquan/VidKeep/releases/tag/v1.9.2">Release notes and checksums</a></p>

VidKeep is a free, open-source Mac app with a Simplified Chinese graphical interface for yt-dlp. Paste shared text to extract links, remove duplicates and queue batch downloads. You can also extract audio or set a start and end time to save a video clip with matching SRT subtitles retimed to the clip.

<p align="center"><img src="docs/queue.png" width="888" alt="The download queue with three example jobs"><br><sub>Native interface with sample data. The app currently uses Simplified Chinese.</sub></p>

## Install on Apple silicon

Choose the archive ending in `macOS-arm64-Full.zip` for macOS 13 or later. Quit any previous copy, unpack the ZIP, and drag VidKeep into Applications. It includes yt-dlp with its private Python runtime, FFmpeg, ffprobe and Deno. Homebrew and separate runtime installations are unnecessary. The optional aria2c accelerator is external.

Build 19 uses an ad-hoc signature and has not been notarized by Apple. macOS may block the first launch of a downloaded copy. Check the source and SHA-256 checksum, and review [Apple’s guidance on apps from unknown developers](https://support.apple.com/guide/mac-help/mh40616/mac). The accompanying `ThirdPartySources.zip` contains [dependency sources and build information](THIRD_PARTY.md) and is unnecessary for running the app.

## Using VidKeep

- Press `⌘V` for a quick download. Paste up to 500 unique URLs in one batch.
- Select **添加链接** to [choose a clip](docs/options.png), a subtitle language, an audio format or playlist entries. Accurate clipping re-encodes the media. Clipping may require downloading the entire source.
- Save MP4 video, original audio, M4A, MP3 or standalone SRT files. Missing optional captions won't discard a successful media download.
- Pause, resume or retry tasks. After relaunching, select **继续全部** to resume eligible tasks. The default concurrency is three, adjustable from one to five.

## Frequently asked questions

### How do I save a 45-second clip with synced subtitles?

In **添加链接** (Add Links), select a subtitle language, enable **只保存指定片段** (Save a clip) and **精准截取** (Accurate clipping), then enter `01:30` and `02:15`. VidKeep saves matching captions as a separate SRT file. A line that starts at `01:33` in the original now starts at `00:03`.

### Why are the time fields disabled in subtitles-only mode?

**仅字幕** (Subtitles only) saves the full subtitle track. To get captions for a specific segment, choose video or audio, set the clip range and select a subtitle language.

### Why did I get a video without an SRT file?

Check that the site offers captions in the selected language and that some lines fall within the clip. If the site only offers automatic captions, enable **也保存网站提供的自动字幕** (Include automatic captions) and try again. VidKeep does not transcribe audio.

## Site support and privacy

Site support varies with the installed [yt-dlp](https://github.com/yt-dlp/yt-dlp) version, regional availability and account permissions. The included tests use local fixtures. Only save content you own or have permission to download, and follow the site's terms.

Pending tasks store the full original URL locally. Avoid sharing signed URLs, cookies, private logs or queue files. See [privacy](docs/PRIVACY.md) and [security reporting](SECURITY.md).

## Build from source

Use a Mac with Swift 6, Command Line Tools and Python 3.9+. On Apple silicon, the first standalone build downloads pinned components, checks their SHA-256 hashes and compiles FFmpeg locally.

```sh
make standalone
open build/VidKeep.app
```

For a smaller developer build, install `yt-dlp` and `ffmpeg` (including ffprobe) and run `./build.command`. The developer build looks for external tools. Both builds share settings and pending tasks.

## Development

`make unit` runs Swift tests. `make integration` generates local media and runs downloads over loopback. `make check` also builds the app, loads the plugins and verifies signing. `make package` packages the Apple silicon standalone app and corresponding third-party sources with checksums, then verifies the bundled tools.

[Development notes](docs/DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [MIT license](LICENSE)
