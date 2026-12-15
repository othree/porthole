import AppKit

/// What a double-click on a video window does: open an app, optionally with a URL,
/// a file, or command-line arguments.
struct DoubleClickAction: Codable, Equatable {
    /// Path of the app bundle. Nil means the default app for the URL or file.
    var appPath: String?
    /// A URL, a file path, or command-line arguments for the app.
    var argument = ""
    /// For Chrome and its relatives: the folder name of the profile to open in, such as "Profile 1".
    var profile: String?
    /// Ask before running. Optional so that settings saved before this existed still load.
    var confirm: Bool?

    /// What the action will do, for the confirmation question.
    var explanation: String {
        let text = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (appName, text.isEmpty) {
        case (let app?, true): return "開啟 \(app)"
        case (let app?, false): return "用 \(app) 開啟：\n\(text)"
        case (nil, _): return "開啟：\n\(text)"
        }
    }

    var isEmpty: Bool {
        appPath == nil && argument.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var appName: String? {
        appPath.map { FileManager.default.displayName(atPath: $0) }
    }

    var appIcon: NSImage? {
        appPath.map { NSWorkspace.shared.icon(forFile: $0) }
    }

    /// For the log. Leaves out the argument, which may be a private URL.
    var summary: String {
        let target = (appName ?? "預設 app") + (profile == nil ? "" : "（指定 profile）")
        switch Self.interpret(argument) {
        case .none: return "開啟 \(target)"
        case .open: return "用 \(target) 開啟網址或檔案"
        case .arguments(let list): return "啟動 \(target)，帶 \(list.count) 個參數"
        }
    }

    enum Interpretation: Equatable {
        case none
        /// Something to open: a URL with a scheme, or an existing file.
        case open(URL)
        /// Words passed to the app as command-line arguments.
        case arguments([String])
    }

    /// Decides what the text means. `fileExists` is a parameter so this can be reasoned about without a disk.
    static func interpret(
        _ text: String,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Interpretation {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }

        let path = (trimmed as NSString).expandingTildeInPath
        if path.hasPrefix("/"), fileExists(path) {
            return .open(URL(fileURLWithPath: path))
        }
        // A URL needs a scheme and no spaces: "https://…", "rtsp://…", "unifi-protect://…".
        if !trimmed.contains(" "), let url = URL(string: trimmed), let scheme = url.scheme,
           scheme.count > 1, trimmed.contains(":") {
            return .open(url)
        }
        return .arguments(splitArguments(trimmed))
    }

    /// Splits on spaces; double or single quotes keep a phrase together.
    static func splitArguments(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        for character in text {
            if let open = quote {
                if character == open {
                    quote = nil
                } else {
                    current.append(character)
                }
            } else if character == "\"" || character == "'" {
                quote = character
                hasToken = true
            } else if character == " " {
                if hasToken {
                    result.append(current)
                    current = ""
                    hasToken = false
                }
            } else {
                current.append(character)
                hasToken = true
            }
        }
        if hasToken {
            result.append(current)
        }
        return result
    }

    /// Runs the action. `onError` is called on the main thread when macOS could not open it.
    func run(onError: @escaping (String) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        let appURL = appPath.map { URL(fileURLWithPath: $0) }
        let report: (Error?) -> Void = { error in
            guard let error else { return }
            DispatchQueue.main.async { onError(error.localizedDescription) }
        }

        // A profile is chosen with a command-line switch, so the URL has to travel as an argument too.
        // Chrome hands both to the copy that is already running and opens the page in that profile.
        if let profile, let app = appURL {
            var arguments = ["--profile-directory=\(profile)"]
            switch Self.interpret(argument) {
            case .none: break
            case .open(let url): arguments.append(url.isFileURL ? url.path : url.absoluteString)
            case .arguments(let list): arguments += list
            }
            configuration.arguments = arguments
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in report(error) }
            return
        }

        switch (Self.interpret(argument), appURL) {
        case (.none, nil):
            break
        case (.none, let app?):
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in report(error) }
        case (.open(let url), let app?):
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration) { _, error in report(error) }
        case (.open(let url), nil):
            NSWorkspace.shared.open(url, configuration: configuration) { _, error in report(error) }
        case (.arguments(let list), let app?):
            configuration.arguments = list
            // An app that is already running ignores new arguments, so start another copy.
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in report(error) }
        case (.arguments, nil):
            onError("這段文字不是網址也不是檔案，需要先選擇一個 app")
        }
    }
}

/// A user profile of Chrome or a browser built on it.
struct BrowserProfile: Identifiable, Equatable {
    /// The profile's folder name, which is what the browser's command-line switch takes.
    var directory: String
    /// The name shown in the browser's profile menu.
    var name: String

    var id: String { directory }

    /// Where each supported browser keeps its profiles, inside ~/Library/Application Support.
    private static let dataFolders = [
        "com.google.Chrome": "Google/Chrome",
        "com.google.Chrome.beta": "Google/Chrome Beta",
        "com.google.Chrome.dev": "Google/Chrome Dev",
        "com.google.Chrome.canary": "Google/Chrome Canary",
        "org.chromium.Chromium": "Chromium",
        "com.microsoft.edgemac": "Microsoft Edge",
        "com.brave.Browser": "BraveSoftware/Brave-Browser",
        "com.vivaldi.Vivaldi": "Vivaldi",
    ]

    /// The profiles of the browser at `appPath`. Empty for other apps and for browsers with no profile list.
    static func profiles(forAppAt appPath: String?) -> [BrowserProfile] {
        lookup(forAppAt: appPath).profiles
    }

    /// Whether the app is a browser this knows how to pick a profile for.
    static func isBrowser(appAt appPath: String?) -> Bool {
        guard let appPath, let bundleID = Bundle(path: appPath)?.bundleIdentifier else { return false }
        return dataFolders[bundleID] != nil
    }

    /// The profiles, and for a known browser whose list could not be read, why not.
    static func lookup(forAppAt appPath: String?) -> (profiles: [BrowserProfile], problem: String?) {
        guard let appPath, let bundleID = Bundle(path: appPath)?.bundleIdentifier,
              let folder = dataFolders[bundleID]
        else { return ([], nil) }
        let state = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder).appendingPathComponent("Local State")
        do {
            let profiles = parse(localState: try Data(contentsOf: state))
            return (profiles, profiles.isEmpty ? "在 \(state.path) 裡找不到 profile 清單" : nil)
        } catch {
            return ([], "讀不到 \(state.path)：\(error.localizedDescription)")
        }
    }

    /// Reads the profile list out of the browser's "Local State" file.
    static func parse(localState data: Data) -> [BrowserProfile] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any]
        else { return [] }
        return cache.compactMap { directory, value in
            guard let info = value as? [String: Any] else { return nil }
            return BrowserProfile(directory: directory, name: info["name"] as? String ?? directory)
        }
        // "Default" first, then "Profile 1", "Profile 2", … in numeric order.
        .sorted { $0.directory.compare($1.directory, options: .numeric) == .orderedAscending }
    }
}
