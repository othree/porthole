import AppKit
import Carbon.HIToolbox

/// Keyboard shortcuts that work whichever app is in front. Carbon's hot keys need no
/// permission from the user, unlike watching every key press.
final class HotKeys {
    nonisolated(unsafe) private static var actions: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var handlerInstalled = false
    private var refs: [EventHotKeyRef] = []

    /// Replaces the registered shortcuts with these. An empty list turns them all off.
    /// Returns the ones that could not be had: another app, or macOS, holds the same keys.
    @discardableResult
    func register(_ list: [(Shortcut, () -> Void)]) -> Set<Shortcut> {
        unregister()
        Self.installHandler()
        var failed: Set<Shortcut> = []
        for (index, (shortcut, action)) in list.enumerated() {
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(shortcut.keyCode), shortcut.modifiers, EventHotKeyID(signature: 0x5054_484C, id: id), // "PTHL"
                GetApplicationEventTarget(), 0, &ref
            )
            if status == noErr, let ref {
                refs.append(ref)
                Self.actions[id] = action
            } else {
                failed.insert(shortcut)
                log(L("快捷鍵 %@ 無法使用，可能被其他 app 佔用了", shortcut.text))
            }
        }
        return failed
    }

    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        Self.actions = [:]
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async { HotKeys.actions[id.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
