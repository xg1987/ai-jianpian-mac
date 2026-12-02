# AI剪片 Mac 个人版

针对 Apple 芯片 Mac 的本地剪辑器，基于 Editroom 源码开发。新工程默认 9:16，语音识别默认使用简体中文。各台 Mac 独立保存工程和缓存。

运行 `scripts/build-personal.sh` 构建个人版，产物为 `build/AI剪片 Mac.app`。本地脚本使用 Swift 和 macOS 26.5 SDK，采用临时签名。将应用复制到个人应用程序目录即可运行，原项目的发布脚本只适用于上游。打开工程后，在“剪辑”菜单使用“识别并添加字幕”或“自动剪停顿”。

## 个人版在线更新

首次安装或从 0.1.30 及更早版本迁移，请在 Apple 芯片 Mac（macOS 14 或以上）用有权限的 GitHub 账号打开[个人版最新正式发布](https://github.com/xg1987/ai-jianpian-mac/releases/latest)，下载签名的 ZIP，解压后把 App 拖进“应用程序”。此后在 App 中点“检查更新”，多台 Mac 读取同一个私有发布渠道。

App 可以沿用已登录的 GitHub CLI。新电脑也可以在“设置 → 更新 → 配置更新访问”中设置细粒度令牌，仅选择本仓库并赋予 Contents 只读权限。App 验证权限后将它保存在该 Mac 的钥匙串中。

发布个人版时，先构建并运行 `scripts/stage-personal-update.py`。在本仓库创建新版本的发布草稿，将生成的 `appcast.xml` 和同一构建的 `AIJianpian-构建号.zip` 原样上传。核对签名和附件后将草稿发布为最新正式版本，各台 Mac 会读取该版本。

## 上游项目说明

<p align="center"><img src="docs/icon.png" width="128" alt="Editroom icon"></p>

# Editroom

Fast and powerful video editing for Mac. Free, open source, and always yours.

Editroom has the pro editing tools you need — color grading, speed ramps, transitions, audio mixing, loudness targets and exports in any shape — in a 7.5 MB app that plays 4K in realtime, with no proxies or buffering. Say what you want and watch Claude, ChatGPT or your Mac cut it for you.

Because it's open source, you can download the Xcode project and add, remove, or modify any feature to fit your workflow.

![Editroom](docs/screenshot.webp)

## Installation

Download the latest release from [GitHub Releases](https://github.com/robbietilton/Editroom/releases/latest), open the DMG and drag Editroom to Applications. Editroom checks for updates itself (Editroom › Check for Updates…).

## Features

### Editing
- Sharp from edit to export in 4K, in realtime: no lag, buffering, or proxies
- Opens any format: iPhone, Canon, Sony, Nikon and Fuji footage, and files macOS can't open itself (MXF, MKV, WebM…)
- Markers and in/out points, to mark the moments that matter and work on or export just part of your edit
- Split, ripple delete, close gaps, detach audio, duplicate, freeze frame and reverse
- Text and solids, on as many video and audio tracks as you need
- Editable keyboard shortcuts

### Color
- Color grading: load your own LUTs or pick a look, then fine-tune exposure, contrast, white balance and saturation
- Copy a grade from one clip and paste it onto others

### Speed and transitions
- Speed ramps: slow down part of a clip, then ease back to normal speed
- Dissolve, dip to black or wipe between clips
- Fade picture and sound in and out, with a choice of curves

### Audio
- Cut to the beat: cuts land on the beat of your music automatically
- Solo, mute and set levels per track, with meters and waveforms
- Even out audio levels across clips

### Export
- Loudness targets: export at the right level for YouTube, podcasts or broadcast (-14 LUFS and others), no audio know-how needed
- Export any shape: turn one edit into vertical, square or portrait, and choose what stays in frame

### Find any moment
- Search for what's in a clip: people, places and things (beach, car, night, laughing, dog…)
- Every clip is transcribed, so you can search what was said

### Magic
Say what you want, and watch it get cut. Type a request like *"Make an intro montage from the best moments. Cut to the beat. Slow-mo on @birthday-party when cake is thrown"* and pick who does the work:

- **Claude** — uses your Claude plan, through the Claude app
- **ChatGPT** — uses your ChatGPT plan, through ChatGPT or Codex
- **Local** — runs entirely on your Mac with Apple's on-device model, with nothing sent anywhere

Mention a clip with `@` or point at the playhead with `@playhead`. Every Magic edit can be undone.

### Works with AI agents
- Claude and ChatGPT can edit an open project directly over MCP, with their own cursor on the timeline. Connect them in Settings › Magic; no API keys needed.

## Requirements

- macOS 14 or later on a Mac with Apple silicon
- Magic's Local option needs Apple Intelligence (macOS 26 or later)
- Magic's Claude and ChatGPT options need the Claude app, or ChatGPT / Codex, signed in to your plan
- Xcode 26 or later (to build from source)

## Building

Open `Editroom.xcodeproj` and run the **Editroom** scheme.

## Releasing

`scripts/release.sh` builds a Release version, signs it with Developer ID, notarizes and staples it, and packages it into `dist/Editroom-<version>.dmg`. `scripts/publish.sh` then creates the GitHub Release and updates the Sparkle feed (`appcast.xml`).

They need, all kept outside this repository:

- a **Developer ID Application** certificate in the login keychain
- notarization credentials saved with `xcrun notarytool store-credentials "editroom-notary" …`
- the Sparkle signing key in the login keychain (`generate_keys --account editroom`)
- [`create-dmg`](https://github.com/create-dmg/create-dmg) (`brew install create-dmg`) and [`gh`](https://cli.github.com)

## License

MIT — see [LICENSE](LICENSE).

Editroom includes [FFmpeg](https://ffmpeg.org) 9.1, licensed under the GNU LGPL 2.1 or later, which it runs as a separate program to open formats macOS can't. See [Vendor/ffmpeg](Vendor/ffmpeg/README.md) for its source and build options. Updates are handled by [Sparkle](https://sparkle-project.org) (MIT).
