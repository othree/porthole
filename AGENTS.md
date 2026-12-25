# Notes for AI coding agents

Porthole is a native macOS menu-bar app (Swift package, AppKit with SwiftUI settings) that shows cameras, YouTube streams, pictures and web pages in widget-like windows. Read [DEVELOPMENT.md](DEVELOPMENT.md) for the build, the layout, the launch options and the translation workflow; [README.md](README.md) for what the app does.

## Commands

```sh
swift build                        # must succeed with no new warnings
swift test                         # all suites must pass
python3 Scripts/l10n.py check      # every text has English and Japanese translations
Scripts/build-app.sh --run         # release build; replaces the installed copy and relaunches it
```

## Rules

- **Privacy.** Stream addresses, the Protect API key and the MQTT password are secrets: a camera address alone gives access to the camera. Never log, print or commit a full address or key; logs name the window and the host only. Do not read the person's `streams.json`, `protect.json` or `homeassistant.json`, and do not print their addresses when inspecting preferences.
- **Text.** Every string a person can see, log lines included, goes through `L("Traditional Chinese text", args...)`, then gets English and Japanese entries in `Resources/{en,ja}.lproj/Localizable.strings`. Use `##context` in the key when the same Chinese needs different translations. Run `Scripts/l10n.py check`.
- **Docs.** When behaviour a person notices changes, update `README.md`, `README.zh-TW.md` and `README.ja.md` together. Developer-facing changes (scripts, launch options, layout) go in `DEVELOPMENT.md`.
- **Code.** Comments and identifiers in English; comments say why, not what. No third-party dependencies. Keep the libraries free of UI. Settings that are stored must still decode settings saved by older versions (see `WindowConfig.init(from:)`); add a test when you rename or reinterpret a stored field.
- **Testing changes in the app.** Use the debug build with the debug-only launch options in DEVELOPMENT.md (`--log-stdout`, `PORTHOLE_URL`, `PORTHOLE_MOUSE`, `PORTHOLE_SNAPSHOT`, `PORTHOLE_WINDOW_SNAPSHOT` and others); most work with the screen off. Use `Scripts/test-stream.py` instead of a real camera. Afterwards clean up: `defaults delete Porthole; rm -rf ~/Library/Application\ Support/Porthole-dev`, and stop only the processes you started.
- **The installed app** (`/Applications/Porthole.app`, defaults domain `local.porthole.app`) is the person's own, in daily use. Change its settings only when asked.
- **Git.** Do not commit `REVIEW.md` (local review notes). Do not push unless asked.

## Structure

Keep the code sorted as you go, so it never needs a big clean-up. The folders are described in DEVELOPMENT.md.

- **Put new code where its subject is**: `App/`, `Player/`, `Settings/`, `Services/` or `Support/`. Nothing goes directly in `Sources/Porthole`.
- **One subject per file**, named after it. A type that has nothing to do with the rest of a file gets its own file.
- **Large types are split into extensions by concern**: `PlayerWindow+Pause.swift`, `SettingsView+Display.swift`, `SettingsModel+Groups.swift`. A new concern is a new extension file; a new settings page is a new `SettingsView+….swift`.
- **`AppDelegate.swift` only starts and quits the app.** Windows, menus and commands go in its extensions. Launching is a list of named steps: add a step, not lines to an existing one.
- **Test hooks** (`PORTHOLE_…`, `--…`) go in `AppDelegate+TestHooks.swift`, never among the app's own code, and in the table in DEVELOPMENT.md.
- **Sizes to watch**: at about 400 lines a file, or 60 lines a function, look for a split before adding more. A few older files are over; do not make them longer without reason.
- **State that belongs together becomes a type** (`TrafficMeter`, `VolumeFader`) rather than more variables on `AppDelegate` or `PlayerWindowController`.
- **`private` unless another file needs it.**
- **Moving code and changing behaviour are separate commits.** For a move, compare the code and the settings pictures (`PORTHOLE_SNAPSHOT`) before and after.
- **Do not restart playback for a change that does not need it.** Before calling `reconnect()`, `startSource()` or `play()`, check whether what is playing can go on (see `addressChanged()`).
