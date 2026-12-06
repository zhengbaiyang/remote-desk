package com.remotedesk.android.policies

object SessionInputPolicy {
    const val VK_TAB = 0x09
    const val VK_SHIFT = 0x10
    const val VK_CONTROL = 0x11
    const val VK_MENU = 0x12
    const val VK_PAUSE = 0x13
    const val VK_ESCAPE = 0x1B
    const val VK_LWIN = 0x5B
    const val VK_RWIN = 0x5C
    const val VK_APPS = 0x5D
    const val VK_F11 = 0x7A
    const val VK_LSHIFT = 0xA0
    const val VK_RSHIFT = 0xA1
    const val VK_LCONTROL = 0xA2
    const val VK_RCONTROL = 0xA3
    const val VK_LMENU = 0xA4
    const val VK_RMENU = 0xA5

    const val MOONLIGHT_KEY_PREFIX = 0x8000

    const val MOD_MASK_SHIFT: Int = 0x01
    const val MOD_MASK_CTRL: Int = 0x02
    const val MOD_MASK_ALT: Int = 0x04
    const val MOD_MASK_META: Int = 0x08
    const val MOD_MASK_EXTENDED: Int = 0x10

    fun toMoonlightKeyCode(vkCode: Int): Short =
        (MOONLIGHT_KEY_PREFIX or (vkCode and 0xFF)).toShort()
}
