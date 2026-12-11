[简体中文](README.zh-CN.md) · English

<img src="native/Resources/AppIcon.png" width="72" alt="screen2gif app icon">

# screen2gif

Turn macOS screen activity into a GIF that's easy to share: keep the frames that change, crop away the still surroundings, and shorten the waits.

The same sample interaction, exported with keyframe mode and with smooth mode.

<img src="docs/demo/keyframe-mode.gif" width="720" alt="Keyframe mode: checking items on a launch checklist, typing Share the GIF, and adding it. Changed frames are kept, and the pointer sits on the clicked text and button.">

Keyframe mode. Changed frames are kept, and still moments are held instead of played back frame by frame.

<img src="docs/demo/smooth-mode.gif" width="720" alt="Smooth mode (beta): the same checklist interaction, with zoom following the pointer, a gradient backdrop, a rounded window, and a rendered cursor.">

Smooth mode (beta). Full frame rate, zoom that follows the cursor, a gradient backdrop, and a rendered cursor.

**[Download the macOS app · DMG · v1.7.1](https://github.com/bubble-wu/screen2gif/releases/download/v1.7.1/screen2gif-v1.7.1-macOS-arm64.dmg)** · [All releases](https://github.com/bubble-wu/screen2gif/releases) · [Download the CLI source](https://github.com/bubble-wu/screen2gif/archive/refs/heads/main.zip)

App: macOS 15+ · Apple Silicon (M1 and newer) · about 13 MB. Intel Macs can [build from source](docs/development.md). Both the app and the CLI need Node.js ≥ 18 and ffmpeg.

## What it does

- **Click to record**: full screen or a dragged region from the menu bar, start and stop with shortcuts, and export when recording stops.
- **A shorter GIF**: keep the frames that change, shorten still waits, and crop automatically, so the file stays small.
- **Export as you like**: three quality levels, an output folder, and a text or emoji watermark. Settings save themselves.
- **Hand it to a script**: the CLI turns an existing video into a GIF, and can record while a command runs.
- **Smooth mode (beta)**: Screen Studio style — full frame rate, zoom that follows the cursor, a gradient backdrop, and a rendered cursor, and an MP4 as well. Off by default; turn it on from the menu bar or 「设置…」 (Settings). Files are much larger than keyframe mode, and the look is still being refined (`convert --smooth --track <json>` renders it offline).

## Get started

1. Download and open the DMG, drag `screen2gif.app` onto `Applications` in the window, eject the disk after it finishes copying, then open the app from Applications.
2. If a dependency is missing, click 「安装缺失依赖…」 (Install missing dependencies…) in the menu. That needs [Homebrew](https://brew.sh). Or run `brew install node ffmpeg` yourself.
3. In System Settings → Privacy & Security → Screen & System Audio Recording, enable `screen2gif`. If it is not listed, click `+` and add the app, then quit and reopen it.
4. Choose 「框选区域录制…」 (Record a region…), and drag out the area. When the demo is done, click 「停止」 (Stop) on the status bar. The GIF is saved to the Desktop by default and revealed in Finder.

| Action | Default shortcut |
|---|---|
| Record the full screen | ⇧⌘6 |
| Record a region | ⇧⌘7 |
| Stop recording | ⇧⌘8 |

Quality, save location, watermark, and shortcuts are in 「设置…」 (Settings…). The app records the main display by default; another display can be chosen from the menu. A full-screen recording is cropped automatically. A region recording keeps the area you selected.

<details>
<summary>Settings window</summary>

<img src="screenshots/settings-optimized.png" width="480" alt="screen2gif settings: output location, quality, shortcuts, launch at login, and a text watermark. Rendered offscreen from the native view, with sample preferences.">

</details>

## The security prompt the first time you open it

This release is not signed with an Apple Developer ID and is not notarized. If macOS says **Apple could not verify “screen2gif” is free of malware that may harm your Mac or compromise your privacy**:

1. Confirm the download is from this repo's [Releases](https://github.com/bubble-wu/screen2gif/releases), then choose Done or Cancel.
2. Open System Settings → Privacy & Security, find the message about `screen2gif`, click Open Anyway, and then confirm Open.

These steps follow [Apple's documentation](https://support.apple.com/en-us/102445). If the message says the app will damage your computer or contains malware, stop opening it. If it says the app is damaged, download it again and check the file. See [security-prompt troubleshooting](docs/macos-app.md#安全提示排查) (Chinese).

## CLI quick start

With Node.js and ffmpeg installed, [download the source](https://github.com/bubble-wu/screen2gif/archive/refs/heads/main.zip) and unzip it, or clone the repo. There is no `npm install`.

```sh
git clone https://github.com/bubble-wu/screen2gif.git
cd screen2gif
./bin/screen2gif doctor
./bin/screen2gif record -d 8 -o demo.gif   # record for 8 seconds
./bin/screen2gif convert input.mov -o demo.gif
```

Screen Recording permission for the CLI is granted to the terminal that runs the command. Every flag is in `./bin/screen2gif --help`. Registering it as an agent skill, and automation examples, are in the [CLI docs](docs/cli.md) (Chinese).

## More

[App guide and troubleshooting](docs/macos-app.md) · [CLI flags and automation](docs/cli.md) · [Development and builds](docs/development.md) · [Agent skill](SKILL.md) · [MIT License](LICENSE)

The app, CLI, and development guides are in Chinese. The license is the MIT license.
