import Foundation

/// Where the app keeps its files: `~/Library/Application Support/Porthole`. A test build run
/// outside the app bundle uses `Porthole-dev`, so trying things out never touches real data.
enum AppFolder {
    static let url: URL = {
        let name = Bundle.main.bundleIdentifier == nil ? "Porthole-dev" : "Porthole"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name)
    }()
}

/// Switches for trying the app out from a terminal. Two are part of the app proper and are
/// described in the README: `--debug` and `PORTHOLE_URL`. The rest exist to test it without
/// a hand on the mouse, and are left out of the release build.
enum TestHooks {
    /// A launch argument that works in every build.
    static func argument(_ name: String) -> Bool {
        CommandLine.arguments.contains(name)
    }

    /// An environment variable that works in every build.
    static func setting(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name]
    }

    /// A launch argument only test builds listen to:
    /// `--traffic` logs the traffic figure, `--pause-test` pauses and plays at the times in
    /// `PORTHOLE_PAUSE_AT`, `--picker` opens the stream picker, `--settings` opens the settings
    /// on the page named by `PORTHOLE_SETTINGS_PAGE`, `--install-yt-dlp` installs yt-dlp at once.
    static func flag(_ name: String) -> Bool {
        #if DEBUG
        return CommandLine.arguments.contains(name)
        #else
        return false
        #endif
    }

    /// An environment variable only test builds listen to: `PORTHOLE_PAUSE_AT`,
    /// `PORTHOLE_SETTINGS_PAGE`, `PORTHOLE_TRUSTED_PAUSE`, `PORTHOLE_SHOW_VOLUME`.
    static func value(_ name: String) -> String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment[name]
        #else
        return nil
        #endif
    }
}
