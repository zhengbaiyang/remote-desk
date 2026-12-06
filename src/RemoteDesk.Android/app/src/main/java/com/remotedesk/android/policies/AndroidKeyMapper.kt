package com.remotedesk.android.policies

import android.view.KeyEvent
import com.remotedesk.android.streaming.StreamSessionManager

data class AndroidMappedKey(
    val vkCode: Short,
    val isExtended: Boolean = false,
) {
    val moonlightKeyCode: Short
        get() = SessionInputPolicy.toMoonlightKeyCode(vkCode.toInt())
}

data class AndroidStickyModifiers(
    var ctrl: Boolean = false,
    var alt: Boolean = false,
    var shift: Boolean = false,
    var win: Boolean = false,
) {
    val hasAny: Boolean get() = ctrl || alt || shift || win

    val moonlightModifierMask: Byte
        get() {
            var mask = 0
            if (shift) mask = mask or SessionInputPolicy.MOD_MASK_SHIFT
            if (ctrl) mask = mask or SessionInputPolicy.MOD_MASK_CTRL
            if (alt) mask = mask or SessionInputPolicy.MOD_MASK_ALT
            if (win) mask = mask or SessionInputPolicy.MOD_MASK_META
            return mask.toByte()
        }

    fun reset() {
        ctrl = false
        alt = false
        shift = false
        win = false
    }
}

object AndroidKeyMapper {
    fun mapKeyEvent(event: KeyEvent): AndroidMappedKey? = mapKeyCode(event.keyCode)

    fun mapKeyCode(keyCode: Int): AndroidMappedKey? = when (keyCode) {
        // Letters A-Z -> VK 0x41..0x5A
        KeyEvent.KEYCODE_A -> AndroidMappedKey(0x41)
        KeyEvent.KEYCODE_B -> AndroidMappedKey(0x42)
        KeyEvent.KEYCODE_C -> AndroidMappedKey(0x43)
        KeyEvent.KEYCODE_D -> AndroidMappedKey(0x44)
        KeyEvent.KEYCODE_E -> AndroidMappedKey(0x45)
        KeyEvent.KEYCODE_F -> AndroidMappedKey(0x46)
        KeyEvent.KEYCODE_G -> AndroidMappedKey(0x47)
        KeyEvent.KEYCODE_H -> AndroidMappedKey(0x48)
        KeyEvent.KEYCODE_I -> AndroidMappedKey(0x49)
        KeyEvent.KEYCODE_J -> AndroidMappedKey(0x4A)
        KeyEvent.KEYCODE_K -> AndroidMappedKey(0x4B)
        KeyEvent.KEYCODE_L -> AndroidMappedKey(0x4C)
        KeyEvent.KEYCODE_M -> AndroidMappedKey(0x4D)
        KeyEvent.KEYCODE_N -> AndroidMappedKey(0x4E)
        KeyEvent.KEYCODE_O -> AndroidMappedKey(0x4F)
        KeyEvent.KEYCODE_P -> AndroidMappedKey(0x50)
        KeyEvent.KEYCODE_Q -> AndroidMappedKey(0x51)
        KeyEvent.KEYCODE_R -> AndroidMappedKey(0x52)
        KeyEvent.KEYCODE_S -> AndroidMappedKey(0x53)
        KeyEvent.KEYCODE_T -> AndroidMappedKey(0x54)
        KeyEvent.KEYCODE_U -> AndroidMappedKey(0x55)
        KeyEvent.KEYCODE_V -> AndroidMappedKey(0x56)
        KeyEvent.KEYCODE_W -> AndroidMappedKey(0x57)
        KeyEvent.KEYCODE_X -> AndroidMappedKey(0x58)
        KeyEvent.KEYCODE_Y -> AndroidMappedKey(0x59)
        KeyEvent.KEYCODE_Z -> AndroidMappedKey(0x5A)

        // Top-row digits 0-9 -> VK 0x30..0x39
        KeyEvent.KEYCODE_0 -> AndroidMappedKey(0x30)
        KeyEvent.KEYCODE_1 -> AndroidMappedKey(0x31)
        KeyEvent.KEYCODE_2 -> AndroidMappedKey(0x32)
        KeyEvent.KEYCODE_3 -> AndroidMappedKey(0x33)
        KeyEvent.KEYCODE_4 -> AndroidMappedKey(0x34)
        KeyEvent.KEYCODE_5 -> AndroidMappedKey(0x35)
        KeyEvent.KEYCODE_6 -> AndroidMappedKey(0x36)
        KeyEvent.KEYCODE_7 -> AndroidMappedKey(0x37)
        KeyEvent.KEYCODE_8 -> AndroidMappedKey(0x38)
        KeyEvent.KEYCODE_9 -> AndroidMappedKey(0x39)

        // Control & editing
        KeyEvent.KEYCODE_ENTER -> AndroidMappedKey(0x0D)
        KeyEvent.KEYCODE_ESCAPE -> AndroidMappedKey(0x1B)
        KeyEvent.KEYCODE_DEL -> AndroidMappedKey(0x08) // Backspace
        KeyEvent.KEYCODE_TAB -> AndroidMappedKey(0x09)
        KeyEvent.KEYCODE_SPACE -> AndroidMappedKey(0x20)
        KeyEvent.KEYCODE_CAPS_LOCK -> AndroidMappedKey(0x14)

        // Punctuation
        KeyEvent.KEYCODE_MINUS -> AndroidMappedKey(0xBD)
        KeyEvent.KEYCODE_EQUALS -> AndroidMappedKey(0xBB)
        KeyEvent.KEYCODE_LEFT_BRACKET -> AndroidMappedKey(0xDB)
        KeyEvent.KEYCODE_RIGHT_BRACKET -> AndroidMappedKey(0xDD)
        KeyEvent.KEYCODE_BACKSLASH -> AndroidMappedKey(0xDC)
        KeyEvent.KEYCODE_SEMICOLON -> AndroidMappedKey(0xBA)
        KeyEvent.KEYCODE_APOSTROPHE -> AndroidMappedKey(0xDE)
        KeyEvent.KEYCODE_GRAVE -> AndroidMappedKey(0xC0)
        KeyEvent.KEYCODE_COMMA -> AndroidMappedKey(0xBC)
        KeyEvent.KEYCODE_PERIOD -> AndroidMappedKey(0xBE)
        KeyEvent.KEYCODE_SLASH -> AndroidMappedKey(0xBF)

        // Function keys F1-F12
        KeyEvent.KEYCODE_F1 -> AndroidMappedKey(0x70)
        KeyEvent.KEYCODE_F2 -> AndroidMappedKey(0x71)
        KeyEvent.KEYCODE_F3 -> AndroidMappedKey(0x72)
        KeyEvent.KEYCODE_F4 -> AndroidMappedKey(0x73)
        KeyEvent.KEYCODE_F5 -> AndroidMappedKey(0x74)
        KeyEvent.KEYCODE_F6 -> AndroidMappedKey(0x75)
        KeyEvent.KEYCODE_F7 -> AndroidMappedKey(0x76)
        KeyEvent.KEYCODE_F8 -> AndroidMappedKey(0x77)
        KeyEvent.KEYCODE_F9 -> AndroidMappedKey(0x78)
        KeyEvent.KEYCODE_F10 -> AndroidMappedKey(0x79)
        KeyEvent.KEYCODE_F11 -> AndroidMappedKey(0x7A)
        KeyEvent.KEYCODE_F12 -> AndroidMappedKey(0x7B)

        // System & navigation
        KeyEvent.KEYCODE_SYSRQ -> AndroidMappedKey(0x2C, isExtended = true)
        KeyEvent.KEYCODE_SCROLL_LOCK -> AndroidMappedKey(0x91)
        KeyEvent.KEYCODE_BREAK -> AndroidMappedKey(0x13)
        KeyEvent.KEYCODE_INSERT -> AndroidMappedKey(0x2D, isExtended = true)
        KeyEvent.KEYCODE_MOVE_HOME -> AndroidMappedKey(0x24, isExtended = true)
        KeyEvent.KEYCODE_PAGE_UP -> AndroidMappedKey(0x21, isExtended = true)
        KeyEvent.KEYCODE_FORWARD_DEL -> AndroidMappedKey(0x2E, isExtended = true)
        KeyEvent.KEYCODE_MOVE_END -> AndroidMappedKey(0x23, isExtended = true)
        KeyEvent.KEYCODE_PAGE_DOWN -> AndroidMappedKey(0x22, isExtended = true)
        KeyEvent.KEYCODE_DPAD_RIGHT -> AndroidMappedKey(0x27, isExtended = true)
        KeyEvent.KEYCODE_DPAD_LEFT -> AndroidMappedKey(0x25, isExtended = true)
        KeyEvent.KEYCODE_DPAD_DOWN -> AndroidMappedKey(0x28, isExtended = true)
        KeyEvent.KEYCODE_DPAD_UP -> AndroidMappedKey(0x26, isExtended = true)
        KeyEvent.KEYCODE_MENU -> AndroidMappedKey(0x5D, isExtended = true)

        // Numpad
        KeyEvent.KEYCODE_NUM_LOCK -> AndroidMappedKey(0x90, isExtended = true)
        KeyEvent.KEYCODE_NUMPAD_DIVIDE -> AndroidMappedKey(0x6F, isExtended = true)
        KeyEvent.KEYCODE_NUMPAD_MULTIPLY -> AndroidMappedKey(0x6A)
        KeyEvent.KEYCODE_NUMPAD_SUBTRACT -> AndroidMappedKey(0x6D)
        KeyEvent.KEYCODE_NUMPAD_ADD -> AndroidMappedKey(0x6B)
        KeyEvent.KEYCODE_NUMPAD_ENTER -> AndroidMappedKey(0x0D, isExtended = true)
        KeyEvent.KEYCODE_NUMPAD_1 -> AndroidMappedKey(0x61)
        KeyEvent.KEYCODE_NUMPAD_2 -> AndroidMappedKey(0x62)
        KeyEvent.KEYCODE_NUMPAD_3 -> AndroidMappedKey(0x63)
        KeyEvent.KEYCODE_NUMPAD_4 -> AndroidMappedKey(0x64)
        KeyEvent.KEYCODE_NUMPAD_5 -> AndroidMappedKey(0x65)
        KeyEvent.KEYCODE_NUMPAD_6 -> AndroidMappedKey(0x66)
        KeyEvent.KEYCODE_NUMPAD_7 -> AndroidMappedKey(0x67)
        KeyEvent.KEYCODE_NUMPAD_8 -> AndroidMappedKey(0x68)
        KeyEvent.KEYCODE_NUMPAD_9 -> AndroidMappedKey(0x69)
        KeyEvent.KEYCODE_NUMPAD_0 -> AndroidMappedKey(0x60)
        KeyEvent.KEYCODE_NUMPAD_DOT -> AndroidMappedKey(0x6E)

        // Modifiers
        KeyEvent.KEYCODE_SHIFT_LEFT -> AndroidMappedKey(0xA0)
        KeyEvent.KEYCODE_SHIFT_RIGHT -> AndroidMappedKey(0xA1)
        KeyEvent.KEYCODE_CTRL_LEFT -> AndroidMappedKey(0xA2)
        KeyEvent.KEYCODE_CTRL_RIGHT -> AndroidMappedKey(0xA3, isExtended = true)
        KeyEvent.KEYCODE_ALT_LEFT -> AndroidMappedKey(0xA4)
        KeyEvent.KEYCODE_ALT_RIGHT -> AndroidMappedKey(0xA5, isExtended = true)
        KeyEvent.KEYCODE_META_LEFT -> AndroidMappedKey(0x5B, isExtended = true)
        KeyEvent.KEYCODE_META_RIGHT -> AndroidMappedKey(0x5C, isExtended = true)

        else -> null
    }

    fun moonlightModifiers(metaState: Int, isExtended: Boolean = false): Byte {
        var mods = 0
        if ((metaState and KeyEvent.META_SHIFT_MASK) != 0) mods = mods or SessionInputPolicy.MOD_MASK_SHIFT
        if ((metaState and KeyEvent.META_CTRL_MASK) != 0) mods = mods or SessionInputPolicy.MOD_MASK_CTRL
        if ((metaState and KeyEvent.META_ALT_MASK) != 0) mods = mods or SessionInputPolicy.MOD_MASK_ALT
        if ((metaState and KeyEvent.META_META_MASK) != 0) mods = mods or SessionInputPolicy.MOD_MASK_META
        if (isExtended) mods = mods or SessionInputPolicy.MOD_MASK_EXTENDED
        return mods.toByte()
    }

    fun sendVirtualKeyTap(
        session: StreamSessionManager?,
        vkCode: Short,
        isExtended: Boolean = false,
        modifiers: Byte = 0,
    ) {
        if (session == null || !session.isStarted) return
        val moonlightCode = SessionInputPolicy.toMoonlightKeyCode(vkCode.toInt())
        var modBits = modifiers.toInt() and 0xFF
        if (isExtended) {
            modBits = modBits or SessionInputPolicy.MOD_MASK_EXTENDED
        }
        val finalMods = modBits.toByte()
        session.sendKeyEvent(moonlightCode, StreamSessionManager.KEY_DOWN, finalMods)
        session.sendKeyEvent(moonlightCode, StreamSessionManager.KEY_UP, finalMods)
    }

    fun sendVirtualKeyWithStickyModifiers(
        session: StreamSessionManager?,
        vkCode: Short,
        isExtended: Boolean = false,
        sticky: AndroidStickyModifiers,
    ) {
        if (session == null || !session.isStarted) return
        var modBits = sticky.moonlightModifierMask.toInt() and 0xFF
        if (isExtended) {
            modBits = modBits or SessionInputPolicy.MOD_MASK_EXTENDED
        }
        val mods = modBits.toByte()

        if (sticky.ctrl) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LCONTROL),
                StreamSessionManager.KEY_DOWN,
                mods,
            )
        }
        if (sticky.alt) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LMENU),
                StreamSessionManager.KEY_DOWN,
                mods,
            )
        }
        if (sticky.shift) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LSHIFT),
                StreamSessionManager.KEY_DOWN,
                mods,
            )
        }
        if (sticky.win) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LWIN),
                StreamSessionManager.KEY_DOWN,
                (modBits or SessionInputPolicy.MOD_MASK_EXTENDED).toByte(),
            )
        }

        val moonlightCode = SessionInputPolicy.toMoonlightKeyCode(vkCode.toInt())
        session.sendKeyEvent(moonlightCode, StreamSessionManager.KEY_DOWN, mods)
        session.sendKeyEvent(moonlightCode, StreamSessionManager.KEY_UP, mods)

        if (sticky.win) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LWIN),
                StreamSessionManager.KEY_UP,
                (modBits and SessionInputPolicy.MOD_MASK_META.inv()).toByte(),
            )
        }
        if (sticky.shift) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LSHIFT),
                StreamSessionManager.KEY_UP,
                0,
            )
        }
        if (sticky.alt) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LMENU),
                StreamSessionManager.KEY_UP,
                0,
            )
        }
        if (sticky.ctrl) {
            session.sendKeyEvent(
                SessionInputPolicy.toMoonlightKeyCode(SessionInputPolicy.VK_LCONTROL),
                StreamSessionManager.KEY_UP,
                0,
            )
        }
        sticky.reset()
    }

    fun sendTextWithStickyModifiers(
        session: StreamSessionManager?,
        text: String,
        sticky: AndroidStickyModifiers,
    ) {
        if (session == null || !session.isStarted || text.isEmpty()) return
        if (sticky.hasAny && text.length == 1) {
            val vk = asciiVkCode(text[0])
            if (vk != null) {
                sendVirtualKeyWithStickyModifiers(session, vk, isExtended = false, sticky = sticky)
                return
            }
        }
        if (sticky.hasAny) {
            sticky.reset()
        }
        session.sendUtf8Text(text)
    }

    fun asciiVkCode(ch: Char): Short? {
        val v = ch.code
        if (v in 0x61..0x7A) return (v - 0x20).toShort()
        if (v in 0x41..0x5A) return v.toShort()
        if (v in 0x30..0x39) return v.toShort()
        return when (v) {
            0x20 -> 0x20.toShort() // Space
            0x09 -> 0x09.toShort() // Tab
            0x0D, 0x0A -> 0x0D.toShort() // Enter
            0x2D -> 0xBD.toShort() // -
            0x3D -> 0xBB.toShort() // =
            0x5B -> 0xDB.toShort() // [
            0x5D -> 0xDD.toShort() // ]
            0x5C -> 0xDC.toShort() // \
            0x3B -> 0xBA.toShort() // ;
            0x27 -> 0xDE.toShort() // '
            0x60 -> 0xC0.toShort() // `
            0x2C -> 0xBC.toShort() // ,
            0x2E -> 0xBE.toShort() // .
            0x2F -> 0xBF.toShort() // /
            else -> null
        }
    }
}
