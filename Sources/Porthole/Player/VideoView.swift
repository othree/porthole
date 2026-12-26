import AppKit
import AVFoundation
import GridSnap
import StreamSource
import WebKit

/// Shows the video with rounded corners, a status message on top, and handles dragging.
final class VideoView: NSView {
    weak var controller: PlayerWindowController?
    private let displayLayer: AVSampleBufferDisplayLayer
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let infoBackground = NSView()
    /// The speaker button in the top right corner. Shown while the mouse is over a window that has sound.
    let volumeControl = VolumeOverlay()
    /// The pause button in the top left corner. Shown while the mouse is over the window, and
    /// all the time while paused, so a still picture is not mistaken for a live one.
    private let pauseButton = NSButton()
    /// The round backing of the pause button. A plain view, because a button's own layer is not reliably square.
    private let pauseBacking = NSView()
    var onTogglePause: (() -> Void)?
    private var pauseAvailable = false
    private var isPaused = false
    private var soundAvailable = false
    private var mouseInside = false
    private var webView: NSView?
    private var playerLayer: CALayer?
    private var posterLayer: CALayer?
    private var message: String?
    private var status: StreamController.Status = .needsSetup

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        wantsLayer = true
        guard let layer else { return }
        layer.cornerRadius = PlayerWindowController.cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.borderWidth = 0.5
        layer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        layer.addSublayer(displayLayer)

        statusLabel.alignment = .center
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = NSColor.white.withAlphaComponent(0.75)
        statusLabel.maximumNumberOfLines = 4
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])

        // The stream details, in the bottom left corner.
        infoBackground.wantsLayer = true
        infoBackground.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        infoBackground.layer?.cornerRadius = 6
        infoBackground.isHidden = true
        infoBackground.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        infoLabel.textColor = .white
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        infoBackground.addSubview(infoLabel)
        addSubview(infoBackground)
        NSLayoutConstraint.activate([
            infoBackground.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            infoBackground.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            infoBackground.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9),
            infoLabel.leadingAnchor.constraint(equalTo: infoBackground.leadingAnchor, constant: 6),
            infoLabel.trailingAnchor.constraint(equalTo: infoBackground.trailingAnchor, constant: -6),
            infoLabel.topAnchor.constraint(equalTo: infoBackground.topAnchor, constant: 3),
            infoLabel.bottomAnchor.constraint(equalTo: infoBackground.bottomAnchor, constant: -3),
        ])
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pauseButton.isBordered = false
        pauseButton.imagePosition = .imageOnly
        pauseButton.imageScaling = .scaleNone
        pauseButton.contentTintColor = .white
        pauseButton.target = self
        pauseButton.action = #selector(pauseClicked)
        pauseButton.translatesAutoresizingMaskIntoConstraints = false
        pauseBacking.wantsLayer = true
        pauseBacking.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        pauseBacking.layer?.cornerRadius = 12
        pauseBacking.layer?.cornerCurve = .circular
        pauseBacking.layer?.masksToBounds = true
        pauseBacking.layer?.borderWidth = 0.5
        pauseBacking.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        pauseBacking.alphaValue = 0
        pauseBacking.isHidden = true
        pauseBacking.translatesAutoresizingMaskIntoConstraints = false
        pauseBacking.addSubview(pauseButton)
        addSubview(pauseBacking)
        NSLayoutConstraint.activate([
            pauseBacking.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            pauseBacking.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            pauseBacking.widthAnchor.constraint(equalToConstant: 24),
            pauseBacking.heightAnchor.constraint(equalToConstant: 24),
            pauseButton.centerXAnchor.constraint(equalTo: pauseBacking.centerXAnchor),
            pauseButton.centerYAnchor.constraint(equalTo: pauseBacking.centerYAnchor),
            pauseButton.widthAnchor.constraint(equalToConstant: 24),
            pauseButton.heightAnchor.constraint(equalToConstant: 24),
        ])
        setPause(available: false, paused: false)

        volumeControl.alphaValue = 0
        volumeControl.isHidden = true
        addSubview(volumeControl)
        NSLayoutConstraint.activate([
            volumeControl.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            volumeControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Shows a web view instead of the camera picture, or goes back to the camera with nil.
    func setWebView(_ view: NSView?) {
        guard view !== webView else { return }
        webView?.removeFromSuperview()
        webView = view
        if let view {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view, positioned: .below, relativeTo: statusLabel)
        }
        refresh()
    }

    /// Shows the system player's picture instead of the camera picture, or removes it with nil.
    func setPlayerLayer(_ newLayer: CALayer?) {
        guard newLayer !== playerLayer else { return }
        playerLayer?.removeFromSuperlayer()
        playerLayer = newLayer
        if let newLayer, let layer {
            newLayer.frame = bounds
            layer.insertSublayer(newLayer, above: displayLayer)
        }
        refresh()
    }

    /// Shows a still picture in place of the video, for a window that started paused. Nil removes it.
    func setPoster(_ image: CGImage?) {
        if let image {
            let poster = posterLayer ?? CALayer()
            poster.contents = image
            poster.contentsGravity = displayLayer.videoGravity == .resizeAspectFill ? .resizeAspectFill : .resizeAspect
            poster.masksToBounds = true
            poster.frame = bounds
            if posterLayer == nil {
                layer?.insertSublayer(poster, above: displayLayer)
                posterLayer = poster
            }
        } else {
            posterLayer?.removeFromSuperlayer()
            posterLayer = nil
        }
        refresh()
    }

    /// Shows a message in place of the camera status, for sources that are not cameras. Nil removes it.
    func showMessage(_ text: String?) {
        message = text
        refresh()
    }

    // Clicks never reach the web page: the whole window is a drag handle, like the camera view.
    // The volume control is the one exception.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if volumeControl.alphaValue > 0, hit === volumeControl || hit.isDescendant(of: volumeControl) {
            return hit
        }
        if pauseBacking.alphaValue > 0, hit === pauseButton || hit === pauseBacking {
            return pauseButton
        }
        return self
    }

    @objc private func pauseClicked() {
        onTogglePause?()
    }

    /// Says whether what is playing can be paused, and whether it is.
    func setPause(available: Bool, paused: Bool) {
        pauseAvailable = available
        isPaused = paused
        pauseButton.image = NSImage(
            systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: paused ? L("播放") : L("暫停")
        )?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        pauseButton.toolTip = paused ? L("播放（跳到最新）") : L("暫停")
        // Said by VoiceOver as what pressing does.
        pauseButton.setAccessibilityLabel(paused ? L("播放") : L("暫停"))
        updateVolumeControl()
    }

    /// Shows a line of stream details in the corner, or hides it when given nil.
    func showInfo(_ text: String?) {
        infoLabel.stringValue = text ?? ""
        infoBackground.isHidden = text == nil
    }

    /// Says whether what is playing has sound, which decides whether the volume control can appear.
    func setSoundAvailable(_ available: Bool) {
        soundAvailable = available
        // For screenshots: show the control as if the mouse were over the window.
        if available, let mode = TestHooks.value("PORTHOLE_SHOW_VOLUME") {
            mouseInside = true
            if mode == "expanded" {
                volumeControl.expandForScreenshot()
            }
        }
        updateVolumeControl()
    }

    private func updateVolumeControl() {
        let visible = soundAvailable && mouseInside
        let pauseVisible = pauseAvailable && (mouseInside || isPaused)
        if !visible {
            volumeControl.collapse()
        }
        // Faded-out controls are hidden too, so VoiceOver does not find them.
        if visible { volumeControl.isHidden = false }
        if pauseVisible { pauseBacking.isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            volumeControl.animator().alphaValue = visible ? 1 : 0
            pauseBacking.animator().alphaValue = pauseVisible ? 1 : 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            if self.volumeControl.alphaValue == 0 { self.volumeControl.isHidden = true }
            if self.pauseBacking.alphaValue == 0 { self.pauseBacking.isHidden = true }
        })
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        mouseInside = true
        updateVolumeControl()
    }

    override func mouseExited(with event: NSEvent) {
        // While the slider is being dragged the mouse may wander outside; stay until it is released.
        guard NSEvent.pressedMouseButtons == 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let window = self.window else { return }
                if !self.bounds.contains(self.convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                    self.mouseExited(with: event)
                }
            }
            return
        }
        mouseInside = false
        updateVolumeControl()
    }

    func show(_ status: StreamController.Status) {
        self.status = status
        refresh()
    }

    private func refresh() {
        let covered = webView != nil || playerLayer != nil
        // The poster is a background: text goes on top of it, and it is dimmed to keep the text readable.
        let hasPoster = posterLayer != nil
        defer { posterLayer?.opacity = statusLabel.isHidden ? 1 : 0.4 }
        displayLayer.isHidden = covered || hasPoster || message != nil
        if let message {
            statusLabel.stringValue = message
            statusLabel.isHidden = false
            return
        }
        // A poster with nothing under way says "paused" by itself.
        let waiting = status != .playing && status != .paused && status != .needsSetup
        guard !covered, !hasPoster || waiting else {
            statusLabel.isHidden = true
            return
        }
        switch status {
        case .needsSetup:
            statusLabel.stringValue = L("尚未設定網址\n按右鍵選「設定此視窗…」")
        case .connecting:
            statusLabel.stringValue = L("連線中…")
        case .playing:
            statusLabel.stringValue = ""
        case .paused:
            statusLabel.stringValue = L("已暫停")
        case .retrying(let message):
            statusLabel.stringValue = message + L("\n稍後自動重試")
        }
        statusLabel.isHidden = status == .playing
        // Dim the last frame while there is no live picture.
        displayLayer.opacity = status == .playing ? 1 : 0.35
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        playerLayer?.frame = bounds
        posterLayer?.frame = bounds
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        // The glide after a flick on the trackpad is not the person turning the volume: it goes on
        // after the fingers have left, and would turn the sound on in a window they only clicked.
        guard event.momentumPhase.isEmpty else { return }
        // A trackpad reports many small steps, a wheel a few big ones.
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 400 : event.scrollingDeltaY / 20
        // Scrolling down turns the volume up, as asked for by the person who uses it.
        controller?.scrolled(by: Double(-step))
    }

    override func mouseDown(with event: NSEvent) {
        controller?.dragBegan(with: event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.dragContinued(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let moved = controller?.dragEnded() ?? false
        if !moved {
            controller?.clicked(count: event.clickCount)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.makeMenu?()
    }
}
