import AppKit

/// The three ways of using the mouse on a window that can each be given an action.
enum MouseGesture: CaseIterable {
    case click, doubleClick, hold

    var title: String {
        switch self {
        case .click: L("單擊")
        case .doubleClick: L("雙擊")
        case .hold: L("長按")
        }
    }
}

/// What a click, a double-click or a hold on a window does.
enum MouseAction: String, Codable, CaseIterable {
    case none
    /// Opens an app, a URL or a file as set up on the mouse page; with nothing set up,
    /// a list opens its picker and a YouTube window its page.
    case open
    case picker
    /// While held: shows the window larger.
    case zoom
    /// While held: plays the sound without changing the window's mute setting.
    case listen
    case pause
    case sound
    case next
    case reconnect
    case fill

    var title: String {
        switch self {
        case .none: L("不做事")
        case .open: L("開啟 app、網址或檔案")
        case .picker: L("開選台視窗")
        case .zoom: L("暫時放大")
        case .listen: L("按住時聽聲音")
        case .pause: L("播放／暫停")
        case .sound: L("聲音開／關")
        case .next: L("下一個串流")
        case .reconnect: L("重新連線")
        case .fill: L("切換填滿／完整顯示")
        }
    }

    /// Zooming and listening last as long as the button is down, so only a hold can do them.
    static func choices(for gesture: MouseGesture) -> [MouseAction] {
        allCases.filter { gesture == .hold || ($0 != .zoom && $0 != .listen) }
    }
}

// MARK: - Carrying out a mouse action

extension PlayerWindowController {
    /// A press let go without moving the window. A single click waits until it cannot be the
    /// start of a double-click, but only when a double-click does something.
    func clicked(count: Int) {
        let config = config
        switch count {
        case 1:
            guard config.onClick != .none else { return }
            pendingClick?.cancel()
            guard config.onDoubleClick != .none else { return perform(config.onClick, for: .click) }
            let work = DispatchWorkItem { [weak self] in
                self?.pendingClick = nil
                self?.perform(config.onClick, for: .click)
            }
            pendingClick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
        case 2:
            pendingClick?.cancel()
            pendingClick = nil
            perform(config.onDoubleClick, for: .doubleClick)
        default:
            break
        }
    }

    /// The button has been down, without moving, long enough to count as a hold.
    func beginHold() {
        zoomTimer = nil
        guard dragStart != nil, !dragMoved, frameBeforeZoom == nil else { return }
        holdActive = true
        let action = config.onHold
        if action == .zoom || action == .listen { log(L("[%@] 長按：%@", config.name, action.title)) }
        switch action {
        case .zoom: enlarge(to: (config.holdZoom == .off ? HoldZoom.large : config.holdZoom).cells ?? (6, 3))
        case .listen: setListening(true)
        default: perform(action, for: .hold)
        }
    }

    /// The button came up after a hold. Returns whether there was one, so the release is not also a click.
    func endHold() -> Bool {
        zoomTimer?.cancel()
        zoomTimer = nil
        let zoomed = endZoom()
        if listening { setListening(false) }
        defer { holdActive = false }
        return holdActive || zoomed
    }

    func perform(_ action: MouseAction, for gesture: MouseGesture) {
        guard action != .none else { return }
        log(L("[%@] %@：%@", config.name, gesture.title, action.title))
        switch action {
        case .none, .zoom, .listen:
            break
        case .open:
            openAction()
        case .picker:
            if hasChoices { showPicker() } else { log(L("[%@] 只有一個串流，沒有選台可開", config.name)) }
        case .pause:
            togglePause()
        case .sound:
            guard hasSound else { return log(L("[%@] 這個視窗沒有聲音", config.name)) }
            toggleMute()
            videoView.volumeControl.showBriefly()
        case .next:
            if choices.count > 1 { step(by: 1) } else { log(L("[%@] 只有一個串流，沒有下一個", config.name)) }
        case .reconnect:
            reconnect()
        case .fill:
            settings.update(id) { $0.fillMode = $0.fillMode == .fill ? .fit : .fill }
            applyFillMode()
        }
    }

    /// Drops what a press left going: a click waiting for a second one, an enlargement, listening.
    /// For when the window goes away or the screen goes dark in the middle of a press.
    func cancelMouse() {
        pendingClick?.cancel()
        pendingClick = nil
        zoomTimer?.cancel()
        zoomTimer = nil
        endZoom(animated: false)
        if listening { setListening(false) }
        holdActive = false
    }

    /// Plays the sound while the button is held, without touching the saved mute setting.
    func setListening(_ on: Bool) {
        guard hasSound || !on else { return }
        listening = on
        applyVolume()
    }
}
