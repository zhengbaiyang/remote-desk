import UIKit
import RemoteDeskCore

public struct IOSMappedKey: Equatable, Sendable {
    public let vkCode: Int16
    public let isExtended: Bool

    public init(vkCode: Int16, isExtended: Bool = false) {
        self.vkCode = vkCode
        self.isExtended = isExtended
    }

    public var moonlightKeyCode: Int16 {
        SessionInputPolicy.toMoonlightKeyCode(Int(vkCode))
    }
}

/// Sticky modifier state for the on-screen virtual hotkey bar.
public struct IOSStickyModifiers: Equatable, Sendable {
    public var ctrl: Bool = false
    public var alt: Bool = false
    public var shift: Bool = false
    public var win: Bool = false

    public init() {}

    public var hasAny: Bool { ctrl || alt || shift || win }

    public var moonlightModifierMask: Int8 {
        var mask: UInt8 = 0
        if shift { mask |= SessionInputPolicy.modMaskShift }
        if ctrl { mask |= SessionInputPolicy.modMaskCtrl }
        if alt { mask |= SessionInputPolicy.modMaskAlt }
        if win { mask |= SessionInputPolicy.modMaskMeta }
        return Int8(bitPattern: mask)
    }

    public mutating func reset() {
        ctrl = false
        alt = false
        shift = false
        win = false
    }
}

/// Maps UIKit hardware keyboard `UIKey` / `UIKeyboardHIDUsage` and virtual toolbar keys
/// to Windows Virtual-Key (`VK_*`) codes and Moonlight modifier masks for `rd_input_key_event`.
public enum IOSKeyMapper {
    public static func mapKey(_ key: UIKey) -> IOSMappedKey? {
        mapHidUsage(key.keyCode)
    }

    public static func mapHidUsage(_ usage: UIKeyboardHIDUsage) -> IOSMappedKey? {
        switch usage {
        // Letters A-Z (HID 0x04...0x1D -> VK 0x41...0x5A)
        case .keyboardA: return IOSMappedKey(vkCode: 0x41)
        case .keyboardB: return IOSMappedKey(vkCode: 0x42)
        case .keyboardC: return IOSMappedKey(vkCode: 0x43)
        case .keyboardD: return IOSMappedKey(vkCode: 0x44)
        case .keyboardE: return IOSMappedKey(vkCode: 0x45)
        case .keyboardF: return IOSMappedKey(vkCode: 0x46)
        case .keyboardG: return IOSMappedKey(vkCode: 0x47)
        case .keyboardH: return IOSMappedKey(vkCode: 0x48)
        case .keyboardI: return IOSMappedKey(vkCode: 0x49)
        case .keyboardJ: return IOSMappedKey(vkCode: 0x4A)
        case .keyboardK: return IOSMappedKey(vkCode: 0x4B)
        case .keyboardL: return IOSMappedKey(vkCode: 0x4C)
        case .keyboardM: return IOSMappedKey(vkCode: 0x4D)
        case .keyboardN: return IOSMappedKey(vkCode: 0x4E)
        case .keyboardO: return IOSMappedKey(vkCode: 0x4F)
        case .keyboardP: return IOSMappedKey(vkCode: 0x50)
        case .keyboardQ: return IOSMappedKey(vkCode: 0x51)
        case .keyboardR: return IOSMappedKey(vkCode: 0x52)
        case .keyboardS: return IOSMappedKey(vkCode: 0x53)
        case .keyboardT: return IOSMappedKey(vkCode: 0x54)
        case .keyboardU: return IOSMappedKey(vkCode: 0x55)
        case .keyboardV: return IOSMappedKey(vkCode: 0x56)
        case .keyboardW: return IOSMappedKey(vkCode: 0x57)
        case .keyboardX: return IOSMappedKey(vkCode: 0x58)
        case .keyboardY: return IOSMappedKey(vkCode: 0x59)
        case .keyboardZ: return IOSMappedKey(vkCode: 0x5A)

        // Top-row digits
        case .keyboard1: return IOSMappedKey(vkCode: 0x31)
        case .keyboard2: return IOSMappedKey(vkCode: 0x32)
        case .keyboard3: return IOSMappedKey(vkCode: 0x33)
        case .keyboard4: return IOSMappedKey(vkCode: 0x34)
        case .keyboard5: return IOSMappedKey(vkCode: 0x35)
        case .keyboard6: return IOSMappedKey(vkCode: 0x36)
        case .keyboard7: return IOSMappedKey(vkCode: 0x37)
        case .keyboard8: return IOSMappedKey(vkCode: 0x38)
        case .keyboard9: return IOSMappedKey(vkCode: 0x39)
        case .keyboard0: return IOSMappedKey(vkCode: 0x30)

        // Control & editing
        case .keyboardReturnOrEnter: return IOSMappedKey(vkCode: 0x0D)
        case .keyboardEscape: return IOSMappedKey(vkCode: 0x1B)
        case .keyboardDeleteOrBackspace: return IOSMappedKey(vkCode: 0x08)
        case .keyboardTab: return IOSMappedKey(vkCode: 0x09)
        case .keyboardSpacebar: return IOSMappedKey(vkCode: 0x20)
        case .keyboardCapsLock: return IOSMappedKey(vkCode: 0x14)

        // Punctuation
        case .keyboardHyphen: return IOSMappedKey(vkCode: 0xBD)
        case .keyboardEqualSign: return IOSMappedKey(vkCode: 0xBB)
        case .keyboardOpenBracket: return IOSMappedKey(vkCode: 0xDB)
        case .keyboardCloseBracket: return IOSMappedKey(vkCode: 0xDD)
        case .keyboardBackslash: return IOSMappedKey(vkCode: 0xDC)
        case .keyboardSemicolon: return IOSMappedKey(vkCode: 0xBA)
        case .keyboardQuote: return IOSMappedKey(vkCode: 0xDE)
        case .keyboardGraveAccentAndTilde: return IOSMappedKey(vkCode: 0xC0)
        case .keyboardComma: return IOSMappedKey(vkCode: 0xBC)
        case .keyboardPeriod: return IOSMappedKey(vkCode: 0xBE)
        case .keyboardSlash: return IOSMappedKey(vkCode: 0xBF)
        case .keyboardNonUSBackslash: return IOSMappedKey(vkCode: 0xE2)

        // Function keys F1-F20
        case .keyboardF1: return IOSMappedKey(vkCode: 0x70)
        case .keyboardF2: return IOSMappedKey(vkCode: 0x71)
        case .keyboardF3: return IOSMappedKey(vkCode: 0x72)
        case .keyboardF4: return IOSMappedKey(vkCode: 0x73)
        case .keyboardF5: return IOSMappedKey(vkCode: 0x74)
        case .keyboardF6: return IOSMappedKey(vkCode: 0x75)
        case .keyboardF7: return IOSMappedKey(vkCode: 0x76)
        case .keyboardF8: return IOSMappedKey(vkCode: 0x77)
        case .keyboardF9: return IOSMappedKey(vkCode: 0x78)
        case .keyboardF10: return IOSMappedKey(vkCode: 0x79)
        case .keyboardF11: return IOSMappedKey(vkCode: 0x7A)
        case .keyboardF12: return IOSMappedKey(vkCode: 0x7B)
        case .keyboardF13: return IOSMappedKey(vkCode: 0x7C)
        case .keyboardF14: return IOSMappedKey(vkCode: 0x7D)
        case .keyboardF15: return IOSMappedKey(vkCode: 0x7E)
        case .keyboardF16: return IOSMappedKey(vkCode: 0x7F)
        case .keyboardF17: return IOSMappedKey(vkCode: 0x80)
        case .keyboardF18: return IOSMappedKey(vkCode: 0x81)
        case .keyboardF19: return IOSMappedKey(vkCode: 0x82)
        case .keyboardF20: return IOSMappedKey(vkCode: 0x83)

        // System & navigation
        case .keyboardPrintScreen: return IOSMappedKey(vkCode: 0x2C, isExtended: true)
        case .keyboardScrollLock: return IOSMappedKey(vkCode: 0x91)
        case .keyboardPause: return IOSMappedKey(vkCode: 0x13)
        case .keyboardInsert: return IOSMappedKey(vkCode: 0x2D, isExtended: true)
        case .keyboardHome: return IOSMappedKey(vkCode: 0x24, isExtended: true)
        case .keyboardPageUp: return IOSMappedKey(vkCode: 0x21, isExtended: true)
        case .keyboardDeleteForward: return IOSMappedKey(vkCode: 0x2E, isExtended: true)
        case .keyboardEnd: return IOSMappedKey(vkCode: 0x23, isExtended: true)
        case .keyboardPageDown: return IOSMappedKey(vkCode: 0x22, isExtended: true)
        case .keyboardRightArrow: return IOSMappedKey(vkCode: 0x27, isExtended: true)
        case .keyboardLeftArrow: return IOSMappedKey(vkCode: 0x25, isExtended: true)
        case .keyboardDownArrow: return IOSMappedKey(vkCode: 0x28, isExtended: true)
        case .keyboardUpArrow: return IOSMappedKey(vkCode: 0x26, isExtended: true)
        case .keyboardApplication: return IOSMappedKey(vkCode: 0x5D, isExtended: true)

        // Numpad
        case .keypadNumLock: return IOSMappedKey(vkCode: 0x90, isExtended: true)
        case .keypadSlash: return IOSMappedKey(vkCode: 0x6F, isExtended: true)
        case .keypadAsterisk: return IOSMappedKey(vkCode: 0x6A)
        case .keypadHyphen: return IOSMappedKey(vkCode: 0x6D)
        case .keypadPlus: return IOSMappedKey(vkCode: 0x6B)
        case .keypadEnter: return IOSMappedKey(vkCode: 0x0D, isExtended: true)
        case .keypad1: return IOSMappedKey(vkCode: 0x61)
        case .keypad2: return IOSMappedKey(vkCode: 0x62)
        case .keypad3: return IOSMappedKey(vkCode: 0x63)
        case .keypad4: return IOSMappedKey(vkCode: 0x64)
        case .keypad5: return IOSMappedKey(vkCode: 0x65)
        case .keypad6: return IOSMappedKey(vkCode: 0x66)
        case .keypad7: return IOSMappedKey(vkCode: 0x67)
        case .keypad8: return IOSMappedKey(vkCode: 0x68)
        case .keypad9: return IOSMappedKey(vkCode: 0x69)
        case .keypad0: return IOSMappedKey(vkCode: 0x60)
        case .keypadPeriod: return IOSMappedKey(vkCode: 0x6E)

        // Modifiers
        case .keyboardLeftShift: return IOSMappedKey(vkCode: 0xA0)
        case .keyboardRightShift: return IOSMappedKey(vkCode: 0xA1)
        case .keyboardLeftControl: return IOSMappedKey(vkCode: 0xA2)
        case .keyboardRightControl: return IOSMappedKey(vkCode: 0xA3, isExtended: true)
        case .keyboardLeftAlt: return IOSMappedKey(vkCode: 0xA4)
        case .keyboardRightAlt: return IOSMappedKey(vkCode: 0xA5, isExtended: true)
        case .keyboardLeftGUI: return IOSMappedKey(vkCode: 0x5B, isExtended: true)
        case .keyboardRightGUI: return IOSMappedKey(vkCode: 0x5C, isExtended: true)

        default:
            return nil
        }
    }

    public static func moonlightModifiers(from flags: UIKeyModifierFlags, isExtended: Bool = false) -> Int8 {
        var mods: UInt8 = 0
        if flags.contains(.shift) { mods |= SessionInputPolicy.modMaskShift }
        if flags.contains(.control) { mods |= SessionInputPolicy.modMaskCtrl }
        if flags.contains(.alternate) { mods |= SessionInputPolicy.modMaskAlt }
        if flags.contains(.command) { mods |= SessionInputPolicy.modMaskMeta }
        if isExtended { mods |= SessionInputPolicy.modMaskExtended }
        return Int8(bitPattern: mods)
    }

    public static func sendVirtualKeyTap(
        session: NativeStreamSession?,
        vkCode: Int16,
        isExtended: Bool = false,
        modifiers: Int8 = 0
    ) {
        guard let session, session.isStarted else { return }
        let moonlightCode = SessionInputPolicy.toMoonlightKeyCode(Int(vkCode))
        var modBits = UInt8(bitPattern: modifiers)
        if isExtended {
            modBits |= SessionInputPolicy.modMaskExtended
        }
        let finalMods = Int8(bitPattern: modBits)
        session.sendKeyEvent(vkCode: moonlightCode, keyAction: StreamCoreBridge.keyDown, modifiers: finalMods)
        session.sendKeyEvent(vkCode: moonlightCode, keyAction: StreamCoreBridge.keyUp, modifiers: finalMods)
    }

    public static func sendVirtualKeyWithStickyModifiers(
        session: NativeStreamSession?,
        vkCode: Int16,
        isExtended: Bool = false,
        sticky: inout IOSStickyModifiers
    ) {
        guard let session, session.isStarted else { return }
        var modBits = UInt8(bitPattern: sticky.moonlightModifierMask)
        if isExtended {
            modBits |= SessionInputPolicy.modMaskExtended
        }
        let mods = Int8(bitPattern: modBits)

        if sticky.ctrl {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0xA2), keyAction: StreamCoreBridge.keyDown, modifiers: mods)
        }
        if sticky.alt {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0xA4), keyAction: StreamCoreBridge.keyDown, modifiers: mods)
        }
        if sticky.shift {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0xA0), keyAction: StreamCoreBridge.keyDown, modifiers: mods)
        }
        if sticky.win {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0x5B), keyAction: StreamCoreBridge.keyDown, modifiers: Int8(bitPattern: modBits | SessionInputPolicy.modMaskExtended))
        }

        let moonlightCode = SessionInputPolicy.toMoonlightKeyCode(Int(vkCode))
        session.sendKeyEvent(vkCode: moonlightCode, keyAction: StreamCoreBridge.keyDown, modifiers: mods)
        session.sendKeyEvent(vkCode: moonlightCode, keyAction: StreamCoreBridge.keyUp, modifiers: mods)

        if sticky.win {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0x5B), keyAction: StreamCoreBridge.keyUp, modifiers: Int8(bitPattern: modBits & ~SessionInputPolicy.modMaskMeta))
        }
        if sticky.shift {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0xA0), keyAction: StreamCoreBridge.keyUp, modifiers: 0)
        }
        if sticky.alt {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0xA4), keyAction: StreamCoreBridge.keyUp, modifiers: 0)
        }
        if sticky.ctrl {
            session.sendKeyEvent(vkCode: SessionInputPolicy.toMoonlightKeyCode(0xA2), keyAction: StreamCoreBridge.keyUp, modifiers: 0)
        }
        sticky.reset()
    }

    public static func sendTextWithStickyModifiers(
        session: NativeStreamSession?,
        text: String,
        sticky: inout IOSStickyModifiers
    ) {
        guard let session, session.isStarted, !text.isEmpty else { return }
        if sticky.hasAny, text.count == 1, let scalar = text.unicodeScalars.first, let vk = asciiVkCode(for: scalar) {
            sendVirtualKeyWithStickyModifiers(session: session, vkCode: vk, isExtended: false, sticky: &sticky)
            return
        }
        if sticky.hasAny {
            sticky.reset()
        }
        session.sendUtf8Text(text)
    }

    public static func asciiVkCode(for scalar: UnicodeScalar) -> Int16? {
        let v = scalar.value
        if v >= 0x61 && v <= 0x7A { return Int16(v - 0x20) } // a-z -> A-Z
        if v >= 0x41 && v <= 0x5A { return Int16(v) }        // A-Z
        if v >= 0x30 && v <= 0x39 { return Int16(v) }        // 0-9
        switch v {
        case 0x20: return 0x20 // Space
        case 0x09: return 0x09 // Tab
        case 0x0D, 0x0A: return 0x0D // Enter
        case 0x2D: return 0xBD // -
        case 0x3D: return 0xBB // =
        case 0x5B: return 0xDB // [
        case 0x5D: return 0xDD // ]
        case 0x5C: return 0xDC // \
        case 0x3B: return 0xBA // ;
        case 0x27: return 0xDE // '
        case 0x60: return 0xC0 // `
        case 0x2C: return 0xBC // ,
        case 0x2E: return 0xBE // .
        case 0x2F: return 0xBF // /
        default: return nil
        }
    }
}
