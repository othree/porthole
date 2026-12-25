import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

// What a window reports about itself: for the menu, the debug window and the traffic totals.

extension PlayerWindowController {
    /// Whether what is playing comes from the local network rather than the internet.
    var isLocalNetwork: Bool {
        if case .rtsp(let url, _) = current.source, let host = url.host { return StreamSource.isLocalHost(host) }
        return false
    }

    /// For a camera: how many bytes of video arrived so far, from which the caller works out a rate.
    var cameraBytesReceived: Int64? {
        guard panel.isVisible, !isPaused, player == nil, case .rtsp = current.source, stream.status == .playing else { return nil }
        return stream.stats.totalBytes
    }

    /// For YouTube in the system player: the bitrate of the quality being played. The download
    /// itself comes in bursts and runs ahead of playback, so its momentary speed says little.
    var playerMbps: Double? {
        // A paused stream uses no bandwidth.
        guard panel.isVisible, !isPaused, let item = player?.currentItem else { return nil }
        return max(item.accessLog()?.events.last?.indicatedBitrate ?? 0, 0) / 1_000_000
    }

    /// The window's state as a symbol and a few words, for the list in the menu bar menu.
    /// The symbols show a state, so they avoid the pause and play shapes that the menu's
    /// commands ("pause all", "resume all") use: a crossed-out waveform for paused, a
    /// sleeping moon for paused until the window can be seen again.
    var statusBadge: (symbol: String, text: String) {
        guard panel.isVisible else {
            if !config.hidden, let reason = concealments.min(by: { $0.rawValue < $1.rawValue }) {
                return ("eye.slash", reason.text)
            }
            return ("eye.slash", L("已隱藏"))
        }
        if userPaused { return ("waveform.slash", L("已暫停")) }
        if schedulePaused { return ("clock", L("播放時段外，暫停中")) }
        if autoPaused { return ("moon.zzz", darkReasons.isEmpty ? L("看不到視窗，自動暫停中") : L("螢幕看不到，自動暫停中")) }
        if waitingForNetwork { return ("wifi.slash", L("等待網路連線")) }
        if stillImage != nil {
            if webLoadFailed { return ("exclamationmark.triangle", L("圖片載入失敗，稍後重試")) }
            return isSlideshow ? ("photo.on.rectangle", L("輪播圖片")) : ("photo", L("顯示圖片"))
        }
        if webLoadFailed { return ("exclamationmark.triangle", L("網頁載入失敗，稍後重試")) }
        if idle { return ("exclamationmark.triangle", L("沒有可播放的串流")) }
        if let player {
            return player.timeControlStatus == .playing ? ("play.fill", L("播放中")) : ("hourglass", L("緩衝中"))
        }
        if webView != nil { return ("play.fill", youtubeMode == nil ? L("顯示網頁") : L("播放中")) }
        if case .rtsp = current.source {
            switch stream.status {
            case .playing: return ("play.fill", L("播放中"))
            case .connecting: return ("hourglass", L("連線中"))
            case .retrying: return ("exclamationmark.triangle", L("連線失敗，等待重試"))
            case .paused: return ("waveform.slash", L("已暫停"))
            case .needsSetup: return ("questionmark.circle", L("尚未設定"))
            }
        }
        if case .empty = current.source, !inPlaylist { return ("questionmark.circle", L("尚未設定")) }
        return ("hourglass", L("準備中"))
    }

    /// One line describing what the window is playing, for the debug window.
    func summary() -> String {
        if userPaused {
            return L("%@：已暫停", config.name)
        }
        if schedulePaused {
            return L("%@：播放時段外，暫停中", config.name)
        }
        if autoPaused {
            return L("%@：%@，自動暫停中", config.name, darkReasons.isEmpty ? L("看不到視窗") : L("螢幕看不到"))
        }
        if waitingForNetwork {
            return L("%@：等待網路連線", config.name)
        }
        if idle || (inPlaylist && current.source == .empty) {
            return L("%@：沒有播放中的串流（清單 %@ 個）", config.name, choices.count)
        }
        switch current.source {
        case .youtube:
            guard let player, let item = player.currentItem, youtubeMode == .native else {
                return L("%@：YouTube（%@）", config.name, youtubeMode?.title ?? L("查詢中"))
            }
            let size = item.presentationSize
            // The bitrate the stream is encoded at, not the speed of the connection.
            let mbps = max(item.accessLog()?.events.last?.indicatedBitrate ?? 0, 0) / 1_000_000
            return String(format: LFormat("%@：YouTube（系統播放器）· %d×%d · %.2f Mbps"),
                          config.name, Int(size.width), Int(size.height), mbps)
        case .web(let url) where stillImage == nil: return L("%@：網頁 %@", config.name, url.host ?? "")
        case .image(let url), .web(let url):
            let size = stillImage?.image.map { " · \(Int($0.size.width))×\(Int($0.size.height))" } ?? ""
            return L("%@：圖片 %@%@", config.name, url.isFileURL ? url.lastPathComponent : url.host ?? "", size)
        default: return stream.summary()
        }
    }
}
