import AppKit

enum VolumeIcon {
    /// The speaker symbol for a volume from 0 to 1.
    static func name(volume: Double, muted: Bool) -> String {
        if muted || volume <= 0 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    static func image(volume: Double, muted: Bool) -> NSImage? {
        NSImage(systemSymbolName: name(volume: volume, muted: muted), accessibilityDescription: muted ? L("已靜音") : L("音量"))
    }
}

/// The volume control inside a video window: a speaker button in the top right corner.
/// Clicking it mutes or unmutes; pointing at it slides a volume slider out to its left.
final class VolumeOverlay: NSView {
    /// Called when the speaker button is clicked.
    var onToggleMute: (() -> Void)?
    /// Called while the slider is dragged, with a value from 0 to 1.
    var onVolume: ((Double) -> Void)?

    private static let height: CGFloat = 24
    private static let expandedWidth: CGFloat = 112
    private let button = NSButton()
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private var widthConstraint: NSLayoutConstraint!
    private var collapseTimer: Timer?
    private var isExpanded = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        // Dark controls on any picture, like the system's video player.
        appearance = NSAppearance(named: .darkAqua)
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = Self.height / 2
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false

        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .white
        button.target = self
        button.action = #selector(toggle)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)

        slider.controlSize = .mini
        slider.isContinuous = true
        slider.target = self
        slider.setAccessibilityLabel(L("音量"))
        slider.action = #selector(slid)
        slider.alphaValue = 0
        slider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(slider)

        widthConstraint = widthAnchor.constraint(equalToConstant: Self.height)
        NSLayoutConstraint.activate([
            widthConstraint,
            heightAnchor.constraint(equalToConstant: Self.height),
            // The button stays put at the right end; the slider appears to its left.
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: Self.height),
            button.heightAnchor.constraint(equalToConstant: Self.height),
            slider.trailingAnchor.constraint(equalTo: button.leadingAnchor),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),
            slider.widthAnchor.constraint(equalToConstant: Self.expandedWidth - Self.height - 10),
        ])
        update(volume: 0, muted: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Shows the given state. The slider sits at zero while muted. A window that yielded its sound
    /// to another shows a faint silent speaker, which asks for the sound back.
    func update(volume: Double, muted: Bool, yielded: Bool = false) {
        let silent = muted || yielded
        button.image = VolumeIcon.image(volume: volume, muted: silent)
        button.alphaValue = yielded ? 0.45 : 1
        let label = yielded ? L("聲音讓給了別的視窗，按一下要回來") : muted ? L("取消靜音") : L("靜音")
        button.toolTip = label
        button.setAccessibilityLabel(label)
        // Do not fight the user's drag on the slider. A button held for something else, such as
        // holding the window to enlarge it while turning the wheel, is no drag of the slider.
        if !isDraggingSlider {
            slider.doubleValue = silent ? 0 : volume
        }
    }

    @objc private func toggle() {
        onToggleMute?()
    }

    @objc private func slid() {
        onVolume?(slider.doubleValue)
    }

    /// Whether the event being handled is the mouse pressing or dragging the slider.
    private var isDraggingSlider: Bool {
        guard isExpanded, let event = NSApp.currentEvent, event.window === window,
              [.leftMouseDown, .leftMouseDragged].contains(event.type)
        else { return false }
        return slider.frame.contains(convert(event.locationInWindow, from: nil))
    }

    // MARK: - Expanding on hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        collapseTimer?.invalidate()
        setExpanded(true)
    }

    override func mouseExited(with event: NSEvent) {
        // A short grace period, so brushing past the edge does not snap it shut.
        collapseTimer?.invalidate()
        collapseTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            self?.collapseUnlessDragging()
        }
    }

    private func collapseUnlessDragging() {
        guard NSEvent.pressedMouseButtons == 0 else {
            collapseTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                self?.collapseUnlessDragging()
            }
            return
        }
        // The mouse may have come back while the timer ran.
        if let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { return }
        setExpanded(false)
    }

    /// Opens the slider for a moment, to show a change made some other way (the scroll wheel).
    func showBriefly() {
        collapseTimer?.invalidate()
        setExpanded(true)
        collapseTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            self?.collapseUnlessDragging()
        }
    }

    /// Opens the slider without the mouse, for screenshots (`PORTHOLE_SHOW_VOLUME=expanded`).
    func expandForScreenshot() {
        setExpanded(true)
    }

    /// Closes the slider right away, for when the whole control is hidden.
    func collapse() {
        collapseTimer?.invalidate()
        setExpanded(false)
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.allowsImplicitAnimation = true
            widthConstraint.animator().constant = expanded ? Self.expandedWidth : Self.height
            slider.animator().alphaValue = expanded ? 1 : 0
            superview?.layoutSubtreeIfNeeded()
        }
    }
}

/// The volume row in a window's menu: a speaker button that mutes, a slider, and the level in percent.
final class VolumeMenuItem: NSMenuItem {
    private let onToggleMute: () -> (volume: Double, muted: Bool)
    private let onVolume: (Double) -> (volume: Double, muted: Bool)
    private let button = NSButton()
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let percent = NSTextField(labelWithString: "")

    /// - Parameters:
    ///   - leading: where menu titles start, so the row lines up with the items around it.
    ///   - onToggleMute: toggles mute and returns the new state.
    ///   - onVolume: sets the volume and returns the new state.
    init(
        volume: Double, muted: Bool, leading: CGFloat,
        onToggleMute: @escaping () -> (volume: Double, muted: Bool),
        onVolume: @escaping (Double) -> (volume: Double, muted: Bool)
    ) {
        self.onToggleMute = onToggleMute
        self.onVolume = onVolume
        super.init(title: L("音量"), action: nil, keyEquivalent: "")

        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .labelColor
        button.target = self
        button.action = #selector(toggle)

        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.setAccessibilityLabel(L("音量"))
        slider.action = #selector(slid)

        percent.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        percent.textColor = .secondaryLabelColor
        percent.alignment = .right

        let row = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 30))
        for view in [button, slider, percent] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            // The symbol is narrower than its button; pull it left so the glyph itself lines up with the titles.
            button.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: leading - 2),
            button.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22),
            slider.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: 6),
            slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            percent.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: 8),
            percent.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            percent.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            percent.widthAnchor.constraint(equalToConstant: 36),
        ])
        row.autoresizingMask = [.width]
        view = row
        show(volume: volume, muted: muted, moveSlider: true)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func show(volume: Double, muted: Bool, moveSlider: Bool) {
        button.image = VolumeIcon.image(volume: volume, muted: muted)
        button.toolTip = muted ? L("取消靜音") : L("靜音")
        button.setAccessibilityLabel(muted ? L("取消靜音") : L("靜音"))
        percent.stringValue = muted ? L("靜音##state") : "\(Int((volume * 100).rounded()))%"
        if moveSlider {
            slider.doubleValue = muted ? 0 : volume
        }
    }

    @objc private func toggle() {
        let state = onToggleMute()
        show(volume: state.volume, muted: state.muted, moveSlider: true)
    }

    @objc private func slid() {
        let state = onVolume(slider.doubleValue)
        show(volume: state.volume, muted: state.muted, moveSlider: false)
    }
}
