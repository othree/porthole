import AppKit
import ServiceManagement
import SwiftUI

// The app itself: its language, starting at login, yt-dlp, its caches and removing it.
extension SettingsModel {
    var language: Binding<AppLanguage> {
        Binding(
            get: { AppLanguage.current },
            set: { [self] value in
                guard value != AppLanguage.current else { return }
                AppLanguage.choose(value)
                languageChanged()
            }
        )
    }

    var canLaunchAtLogin: Bool { Bundle.main.bundleIdentifier != nil }
    var launchAtLogin: Bool { canLaunchAtLogin && SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) {
        objectWillChange.send()
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = L("登入時啟動設定失敗：%@", error.localizedDescription)
        }
    }

    var ytdlpInstalled: Bool { YTDLP.shared.locate() != nil }

    var ytdlpStatus: String {
        if ytdlpBusy { return L("處理中…") }
        guard let tool = YTDLP.shared.locate() else { return L("尚未安裝") }
        return YTDLP.shared.isManaged ? L("已安裝（app 自己的副本）") : L("使用系統的 %@", tool.path)
    }

    /// Reads yt-dlp's version and when it was last checked for an update.
    func refreshYTDLP() {
        let checked = Preferences.ytdlpLastUpdate
        ytdlpChecked = checked.timeIntervalSince1970 > 0
            ? DateFormatter.localizedString(from: checked, dateStyle: .medium, timeStyle: .short) : nil
        YTDLP.shared.version { [weak self] in self?.ytdlpVersion = $0 }
    }

    func installOrUpdateYTDLP() {
        ytdlpBusy = true
        if ytdlpInstalled {
            YTDLP.shared.update { [weak self] succeeded in
                self?.ytdlpBusy = false
                self?.refreshYTDLP()
                self?.message = succeeded ? L("yt-dlp 已是最新或已更新") : L("yt-dlp 沒有更新，詳細原因請看「除錯訊息」")
            }
        } else {
            YTDLP.shared.install { [weak self] error in
                self?.ytdlpBusy = false
                self?.refreshYTDLP()
                self?.message = error.map { L("yt-dlp 安裝失敗：%@", $0) } ?? L("yt-dlp 已安裝")
            }
        }
    }

    func measureCaches() {
        DispatchQueue.global(qos: .utility).async {
            let text = Uninstaller.text(Uninstaller.size(of: Uninstaller.cacheFolders))
            DispatchQueue.main.async { self.cacheSize = text }
        }
    }

    func clearCaches() {
        Uninstaller.clearCaches { [weak self] _ in self?.measureCaches() }
    }

    func uninstall() {
        Uninstaller.confirmAndUninstall { (NSApp.delegate as? AppDelegate)?.prepareForUninstall() }
    }
}
