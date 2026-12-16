import AppKit

/// Answering what the window's Protect camera sees.
extension PlayerWindowController {
    /// The Protect camera this window shows, if any.
    var protectCamera: ProtectCamera? {
        ProtectClient.shared.camera(forAddress: settings.url(for: id))
    }

    /// Zooms or flashes when the event is one the window was told to answer.
    func react(to event: ProtectEvent) {
        guard let reaction = config.protectReaction,
              !reaction.kinds.isDisjoint(with: event.kinds),
              protectCamera?.id == event.camera,
              panel.isVisible, concealments.isEmpty,
              Self.currentDarkReasons().isEmpty else { return }
        let seconds = TimeInterval(max(reaction.seconds, 3))
        switch reaction.action {
        case .zoom:
            let size = config.holdZoom == .off ? HoldZoom.large : config.holdZoom
            zoom(to: size, for: seconds)
        case .flash:
            flash(for: seconds)
        }
    }

    /// Draws a pulsing frame round the picture for a while, and brings the window forward.
    func flash(for seconds: TimeInterval) {
        guard let host = panel.contentView?.layer else { return }
        log("[\(config.name)] 閃框 \(Int(seconds)) 秒")
        if flashLayer == nil {
            let frame = CALayer()
            frame.frame = host.bounds
            frame.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            frame.cornerRadius = Self.cornerRadius
            frame.borderWidth = 5
            frame.borderColor = NSColor.systemRed.cgColor
            frame.zPosition = 1000
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.25
            pulse.duration = 0.6
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            frame.add(pulse, forKey: "pulse")
            host.addSublayer(frame)
            flashLayer = frame
        }
        panel.orderFrontRegardless()
        flashEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.endFlash() }
        flashEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
    }

    func endFlash() {
        flashEnd?.cancel()
        flashEnd = nil
        flashLayer?.removeFromSuperlayer()
        flashLayer = nil
    }
}
