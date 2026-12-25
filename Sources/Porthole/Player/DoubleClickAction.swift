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

    /// The confirmation, in one line: the address or file, or the app when there is none.
    var question: String {
        let text = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (Self.interpret(argument), appName) {
        case (.none, let app): return L("要開啟 %@ 嗎？", app ?? "")
        case (.arguments, let app?): return L("要開啟 %@ 嗎？", "\(app) \(text)")
        // Only an endless address is shortened, keeping where it goes and how it ends.
        default: return L("要開啟 %@ 嗎？", text.count > 120 ? "\(text.prefix(80))…\(text.suffix(30))" : text)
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
        let target = (appName ?? L("預設 app")) + (profile == nil ? "" : L("（指定 profile）"))
        switch Self.interpret(argument) {
        case .none: return L("開啟 %@", target)
        case .open: return L("用 %@ 開啟網址或檔案", target)
        case .arguments(let list): return L("啟動 %@，帶 %@ 個參數", target, list.count)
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
            if Self.handOver(arguments, to: app, onError: onError) { return }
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
            onError(L("這段文字不是網址也不是檔案，需要先選擇一個 app"))
        }
    }
}

extension DoubleClickAction {
    /// When the browser is already running, starts its executable directly with the arguments.
    /// The new copy only passes them to the running one and quits, and going around Launch Services
    /// saves the time it spends setting up a second copy of the app, with its Dock icon. Then the
    /// running browser is brought to the front, where the page was opened.
    ///
    /// When the browser is not running this does nothing and returns false: the copy started here
    /// would become the browser itself, as a child of Porthole, and macOS would ask permissions
    /// such as the camera's in Porthole's name.
    static func handOver(_ arguments: [String], to app: URL, onError: @escaping (String) -> Void) -> Bool {
        guard let bundle = Bundle(url: app), let identifier = bundle.bundleIdentifier,
              let executable = bundle.executableURL,
              let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first
        else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let started = Date()
        process.terminationHandler = { process in
            let seconds = Date().timeIntervalSince(started)
            DispatchQueue.main.async {
                if process.terminationStatus == 0 {
                    running.activate()
                    log(String(format: LFormat("開啟：%.2f 秒交給 %@"), seconds, running.localizedName ?? L("瀏覽器")))
                } else if process.terminationReason == .exit {
                    onError(L("瀏覽器沒有接手（結束碼 %@）", process.terminationStatus))
                }
            }
        }
        do {
            try process.run()
        } catch {
            return false
        }
        // A browser that never hands over would leave this copy running; it is not waited on.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            if process.isRunning {
                process.terminate()
                onError(L("瀏覽器 15 秒沒有接手"))
            }
        }
        return true
    }
}

/// A user profile of Chrome or a browser built on it.
struct BrowserProfile: Identifiable, Equatable, Codable {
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

    /// What is known about a browser's profiles.
    struct Lookup {
        var profiles: [BrowserProfile] = []
        /// For a known browser whose list could not be read and was never read before: why not.
        var problem: String?
        /// The list is the one remembered from an earlier reading, because the file cannot be read now.
        var remembered = false
    }

    /// The file a browser keeps its profile list in. Nil for apps that are not a known browser.
    static func localState(forAppAt appPath: String?) -> (bundleID: String, file: URL)? {
        guard let appPath, let bundleID = Bundle(path: appPath)?.bundleIdentifier,
              let folder = dataFolders[bundleID]
        else { return nil }
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder).appendingPathComponent("Local State")
        return (bundleID, file)
    }

    private static var reported = Set<String>()

    private static var remembered: [String: [BrowserProfile]] {
        get { Preferences.browserProfiles.flatMap { try? JSONDecoder().decode([String: [BrowserProfile]].self, from: $0) } ?? [:] }
        set { Preferences.browserProfiles = try? JSONEncoder().encode(newValue) }
    }

    /// Reads the list if macOS lets it; otherwise falls back on the list remembered from the
    /// last time the user handed the file over.
    static func lookup(forAppAt appPath: String?) -> Lookup {
        guard let (bundleID, file) = localState(forAppAt: appPath) else { return Lookup() }
        do {
            let profiles = parse(localState: try Data(contentsOf: file))
            guard !profiles.isEmpty else { return Lookup(problem: L("這個瀏覽器的設定檔裡找不到 profile 清單。")) }
            if remembered[bundleID] != profiles {
                remembered[bundleID] = profiles
            }
            return Lookup(profiles: profiles)
        } catch {
            if let saved = remembered[bundleID], !saved.isEmpty {
                return Lookup(profiles: saved, remembered: true)
            }
            // The settings ask again on every redraw; say it once.
            if reported.insert(bundleID).inserted {
                log(L("讀不到 %@：%@", file.path, error.localizedDescription))
            }
            return Lookup(problem: L("macOS 不讓 app 直接讀其他 app 的資料，所以還沒有這個瀏覽器的 profile 清單。"))
        }
    }

    /// Asks the user to hand over the browser's "Local State" file in an open panel. Picking
    /// a file there is what lets this app read it: that one file, this one time. The list is
    /// then remembered, so it need not be read again. Returns an error message, or nil.
    static func readWithPermission(forAppAt appPath: String?) -> String? {
        guard let (bundleID, file) = localState(forAppAt: appPath) else { return L("這個 app 不是支援的瀏覽器") }
        let panel = NSOpenPanel()
        let filter = OnlyFile(name: file.lastPathComponent)
        panel.delegate = filter
        panel.directoryURL = file.deletingLastPathComponent()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = L("選擇「%@」檔案，讓 Porthole 讀取 profile 清單。只會讀這一個檔案裡的 profile 名稱。", file.lastPathComponent)
        panel.prompt = L("讀取")
        // The panel holds its delegate weakly, and nothing below mentions `filter`: without
        // this an optimised build may let it go before the panel is even shown.
        let answer = withExtendedLifetime(filter) { panel.runModal() }
        guard answer == .OK, let picked = panel.url else { return nil }
        do {
            let profiles = parse(localState: try Data(contentsOf: picked))
            guard !profiles.isEmpty else { return L("這個檔案裡沒有 profile 清單") }
            remembered[bundleID] = profiles
            return nil
        } catch {
            return L("還是讀不到：%@", error.localizedDescription)
        }
    }

    /// Lets only the one file be picked in the open panel; folders stay open for getting to it.
    private final class OnlyFile: NSObject, NSOpenSavePanelDelegate {
        let name: String
        init(name: String) { self.name = name }

        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            url.hasDirectoryPath || url.lastPathComponent == name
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
