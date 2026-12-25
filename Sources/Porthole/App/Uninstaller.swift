import AppKit
import ServiceManagement
import WebKit

/// Clearing what the app keeps to be quick, and taking away everything it keeps.
enum Uninstaller {
    /// The name the system files the app's own folders under: its bundle id, or for a build run
    /// outside a bundle, its process name, so a test build never touches the real app's files.
    private static var id: String { Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName }

    private static func library(_ path: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").appendingPathComponent(path)
    }

    /// Kept only to show things sooner: downloaded pictures, the pictures windows were last showing,
    /// and web caches. Fetched or made again as needed.
    static var cacheFolders: [URL] {
        [AppFolder.url.appendingPathComponent("images"), AppFolder.url.appendingPathComponent("posters"), library("Caches/\(id)")]
    }

    /// Everything the app keeps outside its bundle, apart from the preferences.
    static var everything: [URL] {
        [
            AppFolder.url,
            library("Caches/\(id)"),
            library("WebKit/\(id)"),
            library("HTTPStorages/\(id)"),
            library("HTTPStorages/\(id).binarycookies"),
            library("Saved Application State/\(id).savedState"),
        ]
    }

    /// Bytes taken on disk by these files and folders.
    static func size(of urls: [URL]) -> Int64 {
        var total: Int64 = 0
        // Web caches link one file under several names: each is counted once, as Finder and du do.
        var seen = Set<NSObject>()
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .fileResourceIdentifierKey]
        func add(_ item: URL) {
            guard let values = try? item.resourceValues(forKeys: keys), values.isDirectory != true else { return }
            if let identity = values.fileResourceIdentifier as? NSObject, !seen.insert(identity).inserted { return }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        for url in urls {
            add(url)
            let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
            while let item = items?.nextObject() as? URL { add(item) }
        }
        return total
    }

    static func text(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Removes the caches; settings, addresses, keys, the log and yt-dlp stay. Calls back with the bytes freed.
    static func clearCaches(completion: @escaping (Int64) -> Void) {
        let freed = size(of: cacheFolders)
        URLCache.shared.removeAllCachedResponses()
        for url in cacheFolders { try? FileManager.default.removeItem(at: url) }
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            log(L("清除快取，釋出 %@", text(freed)))
            completion(freed)
        }
    }

    /// Asks, then removes every file, preference, keychain item and login item of the app,
    /// moves the app to the Trash and quits. `prepare` stops the windows first.
    static func confirmAndUninstall(prepare: () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = L("解除安裝 Porthole？")
        let total = text(size(of: everything))
        alert.informativeText = L("會刪除所有視窗設定、串流網址、Protect 金鑰、快取的圖片與畫面、記錄檔和 yt-dlp（共 %@），取消登入時啟動，再把 Porthole 移到垃圾桶並結束。這無法復原。", total)
        alert.addButton(withTitle: L("解除安裝"))
        alert.addButton(withTitle: L("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        // PORTHOLE_UNINSTALL answers yes without asking, for testing.
        guard TestHooks.value("PORTHOLE_UNINSTALL") != nil || alert.runModal() == .alertFirstButtonReturn else { return }

        log(L("解除安裝"))
        prepare()
        LogFile.stop()
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
        Keychain.removeAll()
        // The entities in Home Assistant go too, if it can be reached.
        let group = DispatchGroup()
        group.enter()
        var left = false
        let leave = {
            guard !left else { return }
            left = true
            group.leave()
        }
        HomeAssistantLink.shared.withdraw(completion: leave)
        // A broker that does not take the goodbye does not hold this up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: leave)
        group.enter()
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
            group.leave()
        }
        group.notify(queue: .main) {
            for url in everything { try? FileManager.default.removeItem(at: url) }
            UserDefaults.standard.removePersistentDomain(forName: id)
            UserDefaults.standard.synchronize()
            // The preferences daemon writes the emptied file back some seconds later, after the app
            // is gone: a shell left behind removes it once that is done.
            let leftover = Process()
            leftover.executableURL = URL(fileURLWithPath: "/bin/sh")
            leftover.arguments = ["-c", "sleep 15; rm -f \"$1\"", "sh", library("Preferences/\(id).plist").path]
            try? leftover.run()
            // Not through the usual quit, which would write the windows' pictures and the log again.
            let bundle = Bundle.main.bundleURL
            guard bundle.pathExtension == "app" else { exit(0) }
            NSWorkspace.shared.recycle([bundle]) { _, _ in exit(0) }
        }
    }
}
