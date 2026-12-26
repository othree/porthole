# Developing Porthole

How to build, test and change Porthole. What the app does and how to use it is in [README.md](README.md). Notes for AI coding agents are in [AGENTS.md](AGENTS.md).

## Requirements

- macOS 15 or later
- Xcode with Swift 6 or later (the package builds in the Swift 5 language mode)
- ffmpeg, only for the test stream script
- Python 3, for the scripts

There are no third-party dependencies.

## Build, run, test

```sh
swift build                       # debug build: .build/debug/Porthole
swift test                        # unit tests
Scripts/build-app.sh              # release build, signed ad hoc: build/Porthole.app
Scripts/build-app.sh --run        # build, quit the running copy, update /Applications if installed there, and open it
Scripts/build-app.sh --install    # build, put the app in /Applications and open it
Scripts/build-app.sh --universal  # build for Apple silicon and Intel, as for a release
```

A debug build run outside the app bundle keeps its data in `~/Library/Application Support/Porthole-dev` and its preferences in the `Porthole` defaults domain, apart from the installed app (`local.porthole.app`). To start a debug run from nothing:

```sh
defaults delete Porthole; rm -rf ~/Library/Application\ Support/Porthole-dev
```

## Layout

| Path | What it holds |
| --- | --- |
| `Sources/GridSnap` | The widget grid: sizes, positions, snapping. No UI. |
| `Sources/MQTTKit` | A small MQTT 3.1.1 client (quality of service 0), for Home Assistant. No UI. |
| `Sources/RTSPKit` | The RTSP client: RTSP, SDP, RTP depacketizing for H.264 and H.265. No UI. |
| `Sources/StreamSource` | Reading addresses and lists, and deciding what plays next. No UI. |
| `Sources/Porthole` | The app: windows (AppKit), settings (SwiftUI), yt-dlp, Protect, Home Assistant, the menu bar. |
| `Sources/rtsp-probe` | A command-line check that a stream can be received and decoded. |
| `Resources/` | `Info.plist`, icons, and the translations (`*.lproj`). |
| `Scripts/` | Building the app, the test stream, icons, translations. |
| `Tests/` | Unit tests (Swift Testing) for the libraries and the app's model code. |

The app itself, in `Sources/Porthole`:

| Folder | What it holds |
| --- | --- |
| `App/` | Starting and quitting (`AppDelegate`), and in its extensions the windows, the menus, the commands from outside (shortcuts, `porthole://`, Home Assistant) and the test hooks. Installing, uninstalling, media keys, traffic. |
| `Player/` | One window and what it plays. `PlayerWindow.swift` holds the state; each `PlayerWindow+….swift` is one concern: playback, lists of streams, pausing, sound, layout, recovery. |
| `Settings/` | What is stored (`SettingsStore`, `WindowConfig`, `Preferences`) and the settings window: `SettingsModel` with one extension per subject, `SettingsView` with one per page. |
| `Services/` | What the app talks to: yt-dlp, UniFi Protect, Home Assistant, and the network's state. |
| `Support/` | The log, translations, private files, and the test hooks' switches. |

Design notes and the history of decisions are in [PLAN.md](PLAN.md) (in Chinese).

## Where things are kept at run time

| Path (under `~/Library/Application Support/Porthole/`) | What it holds |
| --- | --- |
| `streams.json` | Each window's address text. Mode 600: a camera address alone gives access to the camera. |
| `protect.json` | The UniFi Protect console address and API key. Mode 600. |
| `homeassistant.json` | The MQTT broker, user and password, and the topics announced to it. Mode 600. |
| `images/` | Downloaded pictures, named by a hash of their address. Removed after 90 days unused. |
| `posters/` | Each window's last picture, shown while the next launch connects. |
| `bin/yt-dlp` | The yt-dlp the app downloaded and checked against its published SHA-256. |
| `logs/` | The log, at most two files of 1 MB. Never holds full addresses. |

Everything else is in the app's preferences (`defaults read local.porthole.app`).

## Settings pages

The settings follow Apple's Human Interface Guidelines for [settings](https://developer.apple.com/design/human-interface-guidelines/settings) and [layout](https://developer.apple.com/design/human-interface-guidelines/layout). For a new option:

- Every page is one `Form` with `.formStyle(.grouped)`, under tabs with the `TabBar` modifier. No margins or heights of its own: the form supplies them, which is what keeps the pages alike.
- A row is a label on the left and its control or value on the right: `Toggle`, `Picker`, `TextField` with a title, or `LabeledContent`.
- A button that acts on a row's value goes in that row. A destructive button gets a section of its own.
- Help goes in the section's footer with `footnote(...)`, or `caption(...)` inside a row: small grey text, no box or icon. Keep it to a line or two; the rest goes in `footnote(..., more: ...)`, behind a question mark.
- Options take effect at once. Only a window's name, addresses and what it opens wait for Save and Connect, so the General page has no such button.

## Translations

The interface is in Traditional Chinese, English and Japanese, following the language macOS chooses for the app.

- In code, every piece of text a person can see, log lines included, goes through `L(...)`, with the Traditional Chinese text as the key: `L("重新連線")`. A key with arguments uses `%@`: `L("[%@] 開始播放", name)`. A literal percent sign is `%%`.
- When the same Chinese needs different translations in different places, add a context after `##`: `L("一般##window-level")`. A format for `String(format:)`, with `%d` or `%.1f`, is looked up with `LFormat("…")` instead. The part before `##` is what shows when there is no translation.
- The translations are in `Resources/en.lproj/Localizable.strings` and `Resources/ja.lproj/Localizable.strings`. `Resources/zh-Hant.lproj` holds no strings: the keys are the Chinese text. A translation may reorder arguments with `%1$@`, `%2$@`.
- `InfoPlist.strings` in each `.lproj` translates the local network permission text.
- `python3 Scripts/l10n.py check` lists keys without a translation, translations no code uses, and translations whose arguments do not match. Run it after changing text; it exits non-zero when something is wrong.
- `Scripts/build-app.sh` copies the `.lproj` folders into the app. A debug build reads them only when they sit next to the executable: `cp -R Resources/*.lproj .build/debug/`. To try a language: `.build/debug/Porthole -AppleLanguages '(ja)'`.

## A test stream without a camera

```sh
Scripts/test-stream.py                     # colour bars at rtsp://127.0.0.1:8554/test
Scripts/test-stream.py --codec h265
Scripts/test-stream.py --input clip.mp4    # loops the first 20 seconds of a file
Scripts/test-stream.py --port 8555         # a second stream for a second window
Scripts/test-stream.py --width 640         # another resolution, for multi-quality cameras
```

It needs ffmpeg, accepts connections from this Mac only, and takes a few seconds before it serves.

## Debugging

- **Debug Log** in the menu shows each window's connection steps, codec, resolution, frame rate and bitrate. Launching with `--debug` opens it at once.
- The log is also written to `~/Library/Application Support/Porthole/logs/`.
- `swift run rtsp-probe 'rtsp://host:7447/alias' 5` prints the codec, resolution and how many frames were decoded in 5 seconds.

### Launch options

These work in every build:

| Option | Effect |
| --- | --- |
| `--debug` | Opens the debug log at launch. |
| `PORTHOLE_URL=a,b` | Uses these addresses, one per window in order, instead of the saved ones, for one run. |

These work in debug builds only, for testing without clicking (several also work with the screen off):

| Option | Effect |
| --- | --- |
| `--log-stdout` | Also prints the log to standard output. |
| `--ignore-screen` | Plays even while the screen is off or locked. |
| `--settings`, `PORTHOLE_SETTINGS_PAGE=general\|shortcuts\|connections\|app\|source\|display\|mouse` | Opens the settings on that page. `PORTHOLE_SETTINGS_HEIGHT` sets the window's height. |
| `PORTHOLE_SNAPSHOT=path.png` | With `--settings`: draws the settings window into a picture. |
| `PORTHOLE_WINDOW_SNAPSHOT=folder:5,10` | Draws each window into `folder/windowN-5.png` and so on at those seconds. |
| `PORTHOLE_RECORD=toggleAll\|toggleCameras\|pauseAll` | With `--settings`: starts recording that shortcut. |
| `PORTHOLE_PICK=open\|camera-id` | With `--settings`: opens the Protect camera picker, or picks that camera. |
| `--picker` | Opens every window's stream picker. |
| `PORTHOLE_EDIT="3:=address 20:+address"` | Replaces (`=`) the first window's address, or adds a line to it (`+`), and saves, at those seconds. |
| `PORTHOLE_WIDGETS="5:150 12:0"` | Acts as if the desktop had widgets with cells of that many points (0: none) from those seconds on. |
| `PORTHOLE_OPEN="5:porthole://pause/all 9:porthole://resume/all"` | Runs `porthole://` commands at those seconds. |
| `PORTHOLE_MOUSE="5:click 8:double 12:hold"` | Clicks, double-clicks or holds (for 2 s) the first window. Also `enlarge` (as from its menu), `speaker` (its mute button), `pause`, `pick` (the stream already on, from the list), `fill` (switches the fill mode), `move` and `movefree` (a slow drag with ⌘ or ⌥ down), and `quiet` or `loud` (its slider). |
| `PORTHOLE_CLEAR_CACHES=seconds` | Clears the caches after that many seconds. |
| `--sound-log` | Logs which window is heard, and every window's play and sound state, whenever it changes. |
| `PORTHOLE_DROP=seconds:menu\|settings:path,path` | Drops files or addresses on the menu bar icon (through a pasteboard) or on the settings window's list of windows after that many seconds. Real drags still need a person. |
| `PORTHOLE_UNINSTALL=seconds` | Uninstalls without asking after that many seconds. A test build removes only its own files (`Porthole-dev`, and `Porthole` under `~/Library/Caches`, `WebKit`, `HTTPStorages` and `Preferences`), never the installed app's. |
| `PORTHOLE_HOLD=from,to` | Holds every window between those seconds. |
| `--pause-test`, `PORTHOLE_PAUSE_AT=a,b` | Pauses every window at `a` seconds and plays again at `b`. |
| `PORTHOLE_TRUSTED_PAUSE=seconds` | How long a pause may last before a YouTube stream is reloaded (60 by default). |
| `PORTHOLE_DARK=from,to` | Acts as if the screen were locked between those seconds. |
| `PORTHOLE_OFFLINE=from,to` | Acts as if there were no network between those seconds. |
| `PORTHOLE_NETCHANGE=seconds` | Acts as if the network changed then. |
| `PORTHOLE_CRASH_AT=seconds` | Crashes on purpose, to test what the next launch says. |
| `PORTHOLE_MENU=seconds` | Opens the menu bar menu then, for 6 seconds, for screenshots. `seconds:window` opens the first window's own menu. |
| `PORTHOLE_SHOW_VOLUME=1\|expanded` | Shows the volume control as if the pointer were over the window; `expanded` opens its slider. |
| `--traffic` | Logs the traffic figure. |
| `--install-yt-dlp` | Installs yt-dlp at once. |

Preferences for a debug run can be written directly. The window list is JSON in the `windows` key:

```sh
defaults write Porthole windows -data $(printf '[{"id":"6F0C2B1E-1111-4C3A-9A51-0D3C6B7A1E01","name":"Test","muted":true}]' | xxd -p | tr -d '\n')
PORTHOLE_URL=rtsp://127.0.0.1:8554/test .build/debug/Porthole --log-stdout
```

## Releases

```sh
Scripts/build-app.sh --universal                  # Apple silicon and Intel, signed ad hoc
ditto -c -k --keepParent build/Porthole.app build/Porthole-0.1.0.zip
git tag -a v0.1.0 -m "Porthole 0.1.0" && git push origin v0.1.0
gh release create v0.1.0 build/Porthole-0.1.0.zip --title "Porthole 0.1.0" --notes-file notes.md
```

Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` first. Use `ditto`, not `zip`, so the bundle's signature and attributes survive. The app is signed ad hoc and not notarized, which needs a paid Apple Developer ID; the README tells people how to open it the first time.

## Icons

```sh
swift Scripts/make-icon.swift logo.jpeg          # app icon → Resources/AppIcon.icns
swift Scripts/make-tray-icon.swift tray.jpeg     # menu bar icon → Resources/TrayIcon*.png
```

The prompts the images were generated from are in [logo-prompt.md](logo-prompt.md) and [tray-icon-prompt.md](tray-icon-prompt.md).

## Documentation

`README.md`, `README.zh-TW.md` and `README.ja.md` are for people using the app and say the same things; change all three together. This file is for people changing the code.
