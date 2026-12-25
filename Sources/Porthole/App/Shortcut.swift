import AppKit
import Carbon.HIToolbox

/// A key with modifiers, as Carbon's hot keys take it.
struct Shortcut: Codable, Equatable, Hashable {
    /// A virtual key code (`kVK_…`): the key's place on the keyboard, whatever the layout.
    var keyCode: Int
    /// Carbon modifier bits: `cmdKey`, `optionKey`, `controlKey`, `shiftKey`.
    var modifiers: UInt32

    static let allModifiers = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    /// Read from a key press. Nil for a key that cannot be a shortcut on its own:
    /// one with no command, option or control, unless it is a function key.
    init?(event: NSEvent) {
        self.init(keyCode: Int(event.keyCode), flags: event.modifierFlags)
    }

    init?(keyCode: Int, flags: NSEvent.ModifierFlags) {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        // Shift alone would take a capital letter away from every app.
        let strong = modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
        guard strong || Self.functionKeys[keyCode] != nil else { return nil }
        guard !Self.modifierKeys.contains(keyCode) else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(keyCode: Int, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// As macOS writes shortcuts: modifiers in the order ⌃⌥⇧⌘, then the key.
    var text: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    /// The key as a menu item's key equivalent, so the menu shows the shortcut. Nil for keys a menu cannot show.
    var menuKey: String? {
        if let function = Self.functionKeys[keyCode] {
            return String(UnicodeScalar(UInt16(NSF1FunctionKey) + UInt16(function - 1)).map(Character.init) ?? " ")
        }
        if let arrow = Self.arrowKeys[keyCode] {
            return String(Character(UnicodeScalar(UInt16(arrow))!))
        }
        let name = Self.typedCharacter(keyCode)
        return name?.count == 1 ? name?.lowercased() : nil
    }

    static func keyName(_ code: Int) -> String {
        if let function = functionKeys[code] { return "F\(function)" }
        if let name = specialKeys[code] { return name }
        return typedCharacter(code)?.uppercased() ?? "#\(code)"
    }

    /// What the key types in the current keyboard layout, or an ASCII one when the current one is not.
    private static func typedCharacter(_ code: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &characters)
            guard status == noErr, length > 0 else { return nil }
            let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    private static let functionKeys: [Int: Int] = [
        kVK_F1: 1, kVK_F2: 2, kVK_F3: 3, kVK_F4: 4, kVK_F5: 5, kVK_F6: 6, kVK_F7: 7, kVK_F8: 8, kVK_F9: 9, kVK_F10: 10,
        kVK_F11: 11, kVK_F12: 12, kVK_F13: 13, kVK_F14: 14, kVK_F15: 15, kVK_F16: 16, kVK_F17: 17, kVK_F18: 18,
        kVK_F19: 19, kVK_F20: 20,
    ]

    private static let arrowKeys: [Int: Int] = [
        kVK_LeftArrow: NSLeftArrowFunctionKey, kVK_RightArrow: NSRightArrowFunctionKey,
        kVK_UpArrow: NSUpArrowFunctionKey, kVK_DownArrow: NSDownArrowFunctionKey,
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
    ]

    private static let modifierKeys: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function,
    ]
}

/// What a shortcut of the app does.
enum HotKeyAction: String, CaseIterable, Codable {
    case toggleAll, toggleCameras, pauseAll

    var title: String {
        switch self {
        case .toggleAll: L("暫時隱藏或顯示全部視窗")
        case .toggleCameras: L("暫時隱藏或顯示攝影機視窗")
        case .pauseAll: L("全部暫停或恢復播放")
        }
    }

    var defaultShortcut: Shortcut {
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        switch self {
        case .toggleAll: return Shortcut(keyCode: kVK_ANSI_H, modifiers: modifiers)
        case .toggleCameras: return Shortcut(keyCode: kVK_ANSI_C, modifiers: modifiers)
        case .pauseAll: return Shortcut(keyCode: kVK_ANSI_P, modifiers: modifiers)
        }
    }
}
