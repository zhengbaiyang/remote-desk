import Foundation
import CoreGraphics

public struct MappedWindowsKey: Equatable, Sendable {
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

#if os(macOS)
/// Maps macOS hardware virtual key codes (`CGKeyCode` / Carbon kVK_*) and modifier flags
/// to Windows Virtual-Key (VK_*) codes and Moonlight modifier masks.
public enum MacKeyMapper {
    public static func mapKeyCode(_ keyCode: CGKeyCode) -> MappedWindowsKey? {
        switch keyCode {
        // Letters (ANSI layout virtual key codes)
        case 0x00: return MappedWindowsKey(vkCode: 0x41) // A
        case 0x0B: return MappedWindowsKey(vkCode: 0x42) // B
        case 0x08: return MappedWindowsKey(vkCode: 0x43) // C
        case 0x02: return MappedWindowsKey(vkCode: 0x44) // D
        case 0x0E: return MappedWindowsKey(vkCode: 0x45) // E
        case 0x03: return MappedWindowsKey(vkCode: 0x46) // F
        case 0x05: return MappedWindowsKey(vkCode: 0x47) // G
        case 0x04: return MappedWindowsKey(vkCode: 0x48) // H
        case 0x22: return MappedWindowsKey(vkCode: 0x49) // I
        case 0x26: return MappedWindowsKey(vkCode: 0x4A) // J
        case 0x28: return MappedWindowsKey(vkCode: 0x4B) // K
        case 0x25: return MappedWindowsKey(vkCode: 0x4C) // L
        case 0x2E: return MappedWindowsKey(vkCode: 0x4D) // M
        case 0x2D: return MappedWindowsKey(vkCode: 0x4E) // N
        case 0x1F: return MappedWindowsKey(vkCode: 0x4F) // O
        case 0x23: return MappedWindowsKey(vkCode: 0x50) // P
        case 0x0C: return MappedWindowsKey(vkCode: 0x51) // Q
        case 0x0F: return MappedWindowsKey(vkCode: 0x52) // R
        case 0x01: return MappedWindowsKey(vkCode: 0x53) // S
        case 0x11: return MappedWindowsKey(vkCode: 0x54) // T
        case 0x20: return MappedWindowsKey(vkCode: 0x55) // U
        case 0x09: return MappedWindowsKey(vkCode: 0x56) // V
        case 0x0D: return MappedWindowsKey(vkCode: 0x57) // W
        case 0x07: return MappedWindowsKey(vkCode: 0x58) // X
        case 0x10: return MappedWindowsKey(vkCode: 0x59) // Y
        case 0x06: return MappedWindowsKey(vkCode: 0x5A) // Z

        // Top-row digits
        case 0x1D: return MappedWindowsKey(vkCode: 0x30) // 0
        case 0x12: return MappedWindowsKey(vkCode: 0x31) // 1
        case 0x13: return MappedWindowsKey(vkCode: 0x32) // 2
        case 0x14: return MappedWindowsKey(vkCode: 0x33) // 3
        case 0x15: return MappedWindowsKey(vkCode: 0x34) // 4
        case 0x17: return MappedWindowsKey(vkCode: 0x35) // 5
        case 0x16: return MappedWindowsKey(vkCode: 0x36) // 6
        case 0x1A: return MappedWindowsKey(vkCode: 0x37) // 7
        case 0x1C: return MappedWindowsKey(vkCode: 0x38) // 8
        case 0x19: return MappedWindowsKey(vkCode: 0x39) // 9

        // OEM Punctuation
        case 0x18: return MappedWindowsKey(vkCode: 0xBB) // Equal / Plus
        case 0x1B: return MappedWindowsKey(vkCode: 0xBD) // Minus
        case 0x21: return MappedWindowsKey(vkCode: 0xDB) // LeftBracket
        case 0x1E: return MappedWindowsKey(vkCode: 0xDD) // RightBracket
        case 0x2A: return MappedWindowsKey(vkCode: 0xDC) // Backslash
        case 0x29: return MappedWindowsKey(vkCode: 0xBA) // Semicolon
        case 0x27: return MappedWindowsKey(vkCode: 0xDE) // Quote
        case 0x2B: return MappedWindowsKey(vkCode: 0xBC) // Comma
        case 0x2F: return MappedWindowsKey(vkCode: 0xBE) // Period
        case 0x2C: return MappedWindowsKey(vkCode: 0xBF) // Slash
        case 0x32: return MappedWindowsKey(vkCode: 0xC0) // Grave / Tilde
        case 0x0A: return MappedWindowsKey(vkCode: 0xE2) // ISO Section / OEM Backslash

        // Control & Editing keys
        case 0x24: return MappedWindowsKey(vkCode: 0x0D) // Return
        case 0x30: return MappedWindowsKey(vkCode: 0x09) // Tab
        case 0x31: return MappedWindowsKey(vkCode: 0x20) // Space
        case 0x33: return MappedWindowsKey(vkCode: 0x08) // Delete (Backspace)
        case 0x35: return MappedWindowsKey(vkCode: 0x1B) // Escape
        case 0x39: return MappedWindowsKey(vkCode: 0x14) // CapsLock

        // Modifiers
        case 0x38: return MappedWindowsKey(vkCode: 0xA0) // Left Shift
        case 0x3C: return MappedWindowsKey(vkCode: 0xA1) // Right Shift
        case 0x3B: return MappedWindowsKey(vkCode: 0xA2) // Left Control
        case 0x3E: return MappedWindowsKey(vkCode: 0xA3, isExtended: true) // Right Control
        case 0x3A: return MappedWindowsKey(vkCode: 0xA4) // Left Option -> Left Alt
        case 0x3D: return MappedWindowsKey(vkCode: 0xA5, isExtended: true) // Right Option -> Right Alt
        case 0x37: return MappedWindowsKey(vkCode: 0x5B, isExtended: true) // Left Command -> Left Win
        case 0x36: return MappedWindowsKey(vkCode: 0x5C, isExtended: true) // Right Command -> Right Win

        // Function keys F1-F20
        case 0x7A: return MappedWindowsKey(vkCode: 0x70) // F1
        case 0x78: return MappedWindowsKey(vkCode: 0x71) // F2
        case 0x63: return MappedWindowsKey(vkCode: 0x72) // F3
        case 0x76: return MappedWindowsKey(vkCode: 0x73) // F4
        case 0x60: return MappedWindowsKey(vkCode: 0x74) // F5
        case 0x61: return MappedWindowsKey(vkCode: 0x75) // F6
        case 0x62: return MappedWindowsKey(vkCode: 0x76) // F7
        case 0x64: return MappedWindowsKey(vkCode: 0x77) // F8
        case 0x65: return MappedWindowsKey(vkCode: 0x78) // F9
        case 0x6D: return MappedWindowsKey(vkCode: 0x79) // F10
        case 0x67: return MappedWindowsKey(vkCode: 0x7A) // F11
        case 0x6F: return MappedWindowsKey(vkCode: 0x7B) // F12
        case 0x69: return MappedWindowsKey(vkCode: 0x7C) // F13
        case 0x6B: return MappedWindowsKey(vkCode: 0x7D) // F14
        case 0x71: return MappedWindowsKey(vkCode: 0x7E) // F15
        case 0x6A: return MappedWindowsKey(vkCode: 0x7F) // F16
        case 0x40: return MappedWindowsKey(vkCode: 0x80) // F17
        case 0x4F: return MappedWindowsKey(vkCode: 0x81) // F18
        case 0x50: return MappedWindowsKey(vkCode: 0x82) // F19
        case 0x5A: return MappedWindowsKey(vkCode: 0x83) // F20

        // Navigation & Arrows
        case 0x72: return MappedWindowsKey(vkCode: 0x2D, isExtended: true) // Help / Insert
        case 0x73: return MappedWindowsKey(vkCode: 0x24, isExtended: true) // Home
        case 0x74: return MappedWindowsKey(vkCode: 0x21, isExtended: true) // PageUp
        case 0x75: return MappedWindowsKey(vkCode: 0x2E, isExtended: true) // ForwardDelete
        case 0x77: return MappedWindowsKey(vkCode: 0x23, isExtended: true) // End
        case 0x79: return MappedWindowsKey(vkCode: 0x22, isExtended: true) // PageDown
        case 0x7B: return MappedWindowsKey(vkCode: 0x25, isExtended: true) // LeftArrow
        case 0x7C: return MappedWindowsKey(vkCode: 0x27, isExtended: true) // RightArrow
        case 0x7D: return MappedWindowsKey(vkCode: 0x28, isExtended: true) // DownArrow
        case 0x7E: return MappedWindowsKey(vkCode: 0x26, isExtended: true) // UpArrow

        // Numpad
        case 0x52: return MappedWindowsKey(vkCode: 0x60) // Keypad0
        case 0x53: return MappedWindowsKey(vkCode: 0x61) // Keypad1
        case 0x54: return MappedWindowsKey(vkCode: 0x62) // Keypad2
        case 0x55: return MappedWindowsKey(vkCode: 0x63) // Keypad3
        case 0x56: return MappedWindowsKey(vkCode: 0x64) // Keypad4
        case 0x57: return MappedWindowsKey(vkCode: 0x65) // Keypad5
        case 0x58: return MappedWindowsKey(vkCode: 0x66) // Keypad6
        case 0x59: return MappedWindowsKey(vkCode: 0x67) // Keypad7
        case 0x5B: return MappedWindowsKey(vkCode: 0x68) // Keypad8
        case 0x5C: return MappedWindowsKey(vkCode: 0x69) // Keypad9
        case 0x41: return MappedWindowsKey(vkCode: 0x6E) // KeypadDecimal
        case 0x43: return MappedWindowsKey(vkCode: 0x6A) // KeypadMultiply
        case 0x45: return MappedWindowsKey(vkCode: 0x6B) // KeypadPlus
        case 0x47: return MappedWindowsKey(vkCode: 0x90, isExtended: true) // KeypadClear / NumLock
        case 0x4B: return MappedWindowsKey(vkCode: 0x6F, isExtended: true) // KeypadDivide
        case 0x4C: return MappedWindowsKey(vkCode: 0x0D, isExtended: true) // KeypadEnter
        case 0x4E: return MappedWindowsKey(vkCode: 0x6D) // KeypadMinus
        case 0x51: return MappedWindowsKey(vkCode: 0xBB) // KeypadEquals

        default:
            return nil
        }
    }

    /// Converts macOS `CGEventFlags` to Moonlight modifier mask bits.
    public static func moonlightModifiers(from flags: CGEventFlags, isExtended: Bool = false) -> Int8 {
        var mods: UInt8 = 0
        if flags.contains(.maskShift) { mods |= SessionInputPolicy.modMaskShift }
        if flags.contains(.maskControl) { mods |= SessionInputPolicy.modMaskCtrl }
        if flags.contains(.maskAlternate) { mods |= SessionInputPolicy.modMaskAlt }
        if flags.contains(.maskCommand) { mods |= SessionInputPolicy.modMaskMeta }
        if isExtended { mods |= SessionInputPolicy.modMaskExtended }
        return Int8(bitPattern: mods)
    }

    /// Determines whether a macOS modifier keyCode is currently pressed according to `CGEventFlags`.
    public static func isModifierPressed(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool? {
        switch keyCode {
        case 0x38, 0x3C: return flags.contains(.maskShift)
        case 0x3B, 0x3E: return flags.contains(.maskControl)
        case 0x3A, 0x3D: return flags.contains(.maskAlternate)
        case 0x37, 0x36: return flags.contains(.maskCommand)
        case 0x39: return flags.contains(.maskAlphaShift)
        default: return nil
        }
    }
}
#endif
