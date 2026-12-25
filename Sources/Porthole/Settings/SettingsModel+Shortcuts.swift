import AppKit
import Carbon.HIToolbox

// The global shortcuts, and recording a new one.
extension SettingsModel {
    var hotKeysEnabled: Bool { store.hotKeysEnabled }

    func shortcut(for action: HotKeyAction) -> Shortcut? { store.shortcut(for: action) }

    func startRecording(_ action: HotKeyAction) {
        stopRecording()
        recording = action
        recordingHint = nil
        // The app's own shortcuts let go of their keys, so pressing one records it.
        hotKeysChanged()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordKey(event)
            return nil
        }
    }

    func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard recording != nil else { return }
        recording = nil
        hotKeysChanged()
    }

    private func recordKey(_ event: NSEvent) {
        guard let action = recording else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Escape alone stops recording; delete alone takes the shortcut away.
        if flags.isEmpty, Int(event.keyCode) == kVK_Escape { return stopRecording() }
        if flags.isEmpty, [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode)) {
            setShortcut(nil, for: action)
            return stopRecording()
        }
        guard let shortcut = Shortcut(event: event) else {
            recordingHint = L("要加上 ⌘、⌥ 或 ⌃ 其中一個（F1–F20 可以單獨使用）")
            return
        }
        setShortcut(shortcut, for: action)
        stopRecording()
    }

    func setShortcut(_ shortcut: Shortcut?, for action: HotKeyAction) {
        objectWillChange.send()
        store.setShortcut(shortcut, for: action)
        hotKeysChanged()
    }

    func resetShortcuts() {
        objectWillChange.send()
        store.resetShortcuts()
        hotKeysChanged()
    }
}
