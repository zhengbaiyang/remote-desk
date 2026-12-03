import Foundation

public enum SessionShortcutAction: Equatable, Sendable {
    case none
    case releasePointerLock
    case toggleInputMode
    case toggleFullscreen
    case disconnectSession
    case toggleHelpOverlay
}

public enum SessionInputPolicy {
    public static let vkTab = 0x09
    public static let vkShift = 0x10
    public static let vkControl = 0x11
    public static let vkMenu = 0x12
    public static let vkPause = 0x13
    public static let vkEscape = 0x1B
    public static let vkLWin = 0x5B
    public static let vkRWin = 0x5C
    public static let vkApps = 0x5D
    public static let vkF11 = 0x7A
    public static let vkLShift = 0xA0
    public static let vkRShift = 0xA1
    public static let vkLControl = 0xA2
    public static let vkRControl = 0xA3
    public static let vkLMenu = 0xA4
    public static let vkRMenu = 0xA5
    public static let vkProcessKey = 0xE5
    public static let moonlightKeyPrefix = 0x8000

    public static let rawKeyBreakFlag: UInt16 = 0x01
    public static let rawKeyE0Flag: UInt16 = 0x02
    public static let rawKeyE1Flag: UInt16 = 0x04
    public static let rawKeyboardOverrunCode: UInt16 = 0xFF

    public static let modMaskShift: UInt8 = 0x01
    public static let modMaskCtrl: UInt8 = 0x02
    public static let modMaskAlt: UInt8 = 0x04
    public static let modMaskMeta: UInt8 = 0x08
    public static let modMaskExtended: UInt8 = 0x10

    public static func normalizeVirtualKey(vkCode: Int, scanCode: UInt32, isExtended: Bool) -> Int16 {
        if vkCode == vkShift {
            return Int16(scanCode == 0x36 ? vkRShift : vkLShift)
        }
        if vkCode == vkControl {
            return Int16(isExtended ? vkRControl : vkLControl)
        }
        if vkCode == vkMenu {
            return Int16(isExtended ? vkRMenu : vkLMenu)
        }
        return Int16(vkCode & 0xFF)
    }

    public static func tryNormalizeRawKeyboardEvent(
        vKey: UInt16,
        makeCode: UInt16,
        flags: UInt16
    ) -> (normalizedVk: Int16, isDown: Bool, isExtended: Bool)? {
        if vKey == 0 || vKey == rawKeyboardOverrunCode || makeCode == rawKeyboardOverrunCode {
            return nil
        }

        let isDown = (flags & rawKeyBreakFlag) == 0
        let isE0 = (flags & rawKeyE0Flag) != 0
        let isE1 = (flags & rawKeyE1Flag) != 0

        if Int(vKey) == vkPause || (isE1 && makeCode == 0x1D) {
            return (Int16(vkPause), isDown, false)
        }

        let normalizedVk = normalizeVirtualKey(vkCode: Int(vKey), scanCode: UInt32(makeCode), isExtended: isE0)
        let isExtended = Int(vKey) != vkShift && isE0
        return (normalizedVk, isDown, isExtended)
    }

    public static func shouldIgnoreKeyInOfficeMode(vkCode: Int, isPointerLocked: Bool) -> Bool {
        !isPointerLocked && (vkCode == vkLWin || vkCode == vkRWin)
    }

    public static func buildMapVirtualKeyScanCode(scanCode: UInt32, isExtended: Bool) -> UInt32 {
        if scanCode == 0 { return 0 }
        return isExtended ? (0xE000 | (scanCode & 0xFF)) : (scanCode & 0xFF)
    }

    public static func toMoonlightKeyCode(_ vkCode: Int) -> Int16 {
        Int16(bitPattern: UInt16(moonlightKeyPrefix | (vkCode & 0xFF)))
    }

    public static func isLocalOsEscapeKey(vkCode: Int, altDown: Bool) -> Bool {
        altDown && (vkCode == vkTab || vkCode == vkEscape)
    }

    public static func resolveShortcut(
        vkCode: Int,
        isKeyDown: Bool,
        ctrlDown: Bool,
        altDown: Bool,
        shiftDown: Bool,
        isPointerLocked: Bool
    ) -> SessionShortcutAction {
        guard isKeyDown else { return .none }

        if vkCode == Int(Character("Q").asciiValue!) && ctrlDown && altDown && shiftDown {
            return .disconnectSession
        }
        if vkCode == Int(Character("G").asciiValue!) && ctrlDown && altDown && !shiftDown {
            return .toggleInputMode
        }
        if vkCode == Int(Character("F").asciiValue!) && ctrlDown && altDown && !shiftDown {
            return .toggleFullscreen
        }
        if vkCode == Int(Character("H").asciiValue!) && ctrlDown && altDown && !shiftDown {
            return .toggleHelpOverlay
        }
        if vkCode == vkF11 && !ctrlDown && !altDown && !shiftDown {
            return .toggleFullscreen
        }
        if isPointerLocked && ctrlDown && altDown && !shiftDown &&
           [vkControl, vkLControl, vkRControl, vkMenu, vkLMenu, vkRMenu].contains(vkCode) {
            return .releasePointerLock
        }

        return .none
    }

    public static func shouldForwardSystemKeyToRemote(vkCode: Int, altDown: Bool, isPointerLocked: Bool) -> Bool {
        _ = altDown
        guard isPointerLocked else { return false }
        return vkCode == vkLWin || vkCode == vkRWin || vkCode == vkApps
    }

    public static func shouldAutoLockOnModeSwitch(fromToolbarButton: Bool, cursorInsideVideoViewport: Bool) -> Bool {
        !fromToolbarButton && cursorInsideVideoViewport
    }
}

public struct SessionModifierState: Equatable, Sendable {
    private static let bitLShift: UInt8 = 1 << 0
    private static let bitRShift: UInt8 = 1 << 1
    private static let bitLCtrl: UInt8 = 1 << 2
    private static let bitRCtrl: UInt8 = 1 << 3
    private static let bitLAlt: UInt8 = 1 << 4
    private static let bitRAlt: UInt8 = 1 << 5
    private static let bitLWin: UInt8 = 1 << 6
    private static let bitRWin: UInt8 = 1 << 7

    private var bits: UInt8 = 0

    public init() {}

    public var isShiftDown: Bool { (bits & (Self.bitLShift | Self.bitRShift)) != 0 }
    public var isCtrlDown: Bool { (bits & (Self.bitLCtrl | Self.bitRCtrl)) != 0 }
    public var isAltDown: Bool { (bits & (Self.bitLAlt | Self.bitRAlt)) != 0 }
    public var isMetaDown: Bool { (bits & (Self.bitLWin | Self.bitRWin)) != 0 }

    public mutating func update(normalizedVk: Int, isDown: Bool) {
        let mask: UInt8
        switch normalizedVk {
        case SessionInputPolicy.vkLShift: mask = Self.bitLShift
        case SessionInputPolicy.vkRShift: mask = Self.bitRShift
        case SessionInputPolicy.vkLControl: mask = Self.bitLCtrl
        case SessionInputPolicy.vkRControl: mask = Self.bitRCtrl
        case SessionInputPolicy.vkLMenu: mask = Self.bitLAlt
        case SessionInputPolicy.vkRMenu: mask = Self.bitRAlt
        case SessionInputPolicy.vkLWin: mask = Self.bitLWin
        case SessionInputPolicy.vkRWin: mask = Self.bitRWin
        default: return
        }
        if isDown {
            bits |= mask
        } else {
            bits &= ~mask
        }
    }

    public mutating func reset() {
        bits = 0
    }

    public func toMoonlightModifiers(isExtended: Bool) -> Int8 {
        var mods: UInt8 = 0
        if isShiftDown { mods |= SessionInputPolicy.modMaskShift }
        if isCtrlDown { mods |= SessionInputPolicy.modMaskCtrl }
        if isAltDown { mods |= SessionInputPolicy.modMaskAlt }
        if isMetaDown { mods |= SessionInputPolicy.modMaskMeta }
        if isExtended { mods |= SessionInputPolicy.modMaskExtended }
        return Int8(bitPattern: mods)
    }
}
