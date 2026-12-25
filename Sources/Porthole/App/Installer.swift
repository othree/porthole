import AppKit
import ServiceManagement

/// Makes sure only one copy of the app runs, so there is one menu bar icon and one set of windows.
enum SingleInstance {
    /// Posted by a second copy on its way out, so the running one can show itself.
    static let activateNotification = Notification.Name("local.porthole.app.activate")
    /// Passed to the copy started after a move to the Applications folder, which has to wait for the old one to quit.
    static let afterInstallArgument = "--after-install"

    private static func others() -> [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// Returns false when another copy is running and this one should quit.
    /// A test build outside an app bundle is never counted.
    static func claim() -> Bool {
        if CommandLine.arguments.contains(afterInstallArgument) {
            // The copy that started this one is quitting; give it a moment.
            let deadline = Date().addingTimeInterval(8)
            while !others().isEmpty, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        guard !others().isEmpty else { return true }
        DistributedNotificationCenter.default().postNotificationName(
            activateNotification, object: nil, userInfo: nil, deliverImmediately: true
        )
        return false
    }
}

/// Offers to move the app into the Applications folder, where it survives a rebuild and
/// where "launch at login" keeps pointing at the right place.
enum Installer {
    static let destination = URL(fileURLWithPath: "/Applications/Porthole.app")

    static var isInstalled: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    /// After a move, turns "launch at login" back on for the app's new place.
    static func restoreLoginItem() {
        guard Preferences.restoreLoginItem else { return }
        Preferences.restoreLoginItem = false
        do {
            try SMAppService.mainApp.register()
            log(L("已在新位置重新設定登入時啟動"))
        } catch {
            log(L("登入時啟動設定失敗：%@", error.localizedDescription))
        }
    }

    /// Asks, unless the app is already installed, is a test build, or the user said not to ask again.
    /// Returns true when the app was moved and this copy is about to quit.
    static func offerIfNeeded() -> Bool {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app",
              !isInstalled, !Preferences.installDeclined
        else { return false }
        return offer()
    }

    /// Asks whether to move the app, and does it.
    @discardableResult
    static func offer() -> Bool {
        let replacing = FileManager.default.fileExists(atPath: destination.path)
        let alert = NSAlert()
        alert.messageText = L("要把 Porthole 移到「應用程式」資料夾嗎？")
        alert.informativeText = L("目前的位置：%@\n\n", Bundle.main.bundleURL.deletingLastPathComponent().path)
            + (replacing ? L("「應用程式」裡已經有一份 Porthole，會被這一份取代。") : L("移動後會從新位置重新啟動。"))
            + L("設定和視窗位置都會保留。")
        alert.addButton(withTitle: L("移到「應用程式」"))
        alert.addButton(withTitle: L("不要移動"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("不要再問")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            Preferences.installDeclined = true
        }
        guard response == .alertFirstButtonReturn else { return false }

        let source = Bundle.main.bundleURL
        let files = FileManager.default
        do {
            // Copy first, under another name. If that fails, the copy already there is untouched.
            let staged = destination.deletingLastPathComponent()
                .appendingPathComponent(".Porthole-\(UUID().uuidString).app")
            try files.copyItem(at: source, to: staged)
            do {
                if replacing {
                    _ = try files.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try files.moveItem(at: staged, to: destination)
                }
            } catch {
                try? files.removeItem(at: staged)
                throw error
            }
        } catch {
            let failed = NSAlert()
            failed.messageText = L("無法移到「應用程式」資料夾")
            failed.informativeText = error.localizedDescription
            failed.runModal()
            return false
        }

        // "Launch at login" is tied to the app's place: take it along.
        if SMAppService.mainApp.status == .enabled {
            Preferences.restoreLoginItem = true
            try? SMAppService.mainApp.unregister()
        }
        try? files.removeItem(at: source)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [SingleInstance.afterInstallArgument]
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) { _, _ in
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.quit(nil) ?? NSApp.terminate(nil) }
        }
        return true
    }
}
