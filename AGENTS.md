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
