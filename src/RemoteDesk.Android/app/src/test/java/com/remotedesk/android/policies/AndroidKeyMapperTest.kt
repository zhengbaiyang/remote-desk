package com.remotedesk.android.policies

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidKeyMapperTest {
    @Test
    fun mapsLettersDigitsAndFunctionKeys() {
        val a = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_A)
        assertNotNull(a)
        assertEquals(0x41.toShort(), a!!.vkCode)
        assertFalse(a.isExtended)
        assertEquals(0x8041.toShort(), a.moonlightKeyCode)

        val zero = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_0)
        assertEquals(0x30.toShort(), zero!!.vkCode)

        val f12 = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_F12)
        assertEquals(0x7B.toShort(), f12!!.vkCode)
    }

    @Test
    fun mapsExtendedNavigationAndModifiers() {
        val left = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_DPAD_LEFT)
        assertEquals(0x25.toShort(), left!!.vkCode)
        assertTrue(left.isExtended)

        val del = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_FORWARD_DEL)
        assertEquals(0x2E.toShort(), del!!.vkCode)
        assertTrue(del.isExtended)

        val backspace = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_DEL)
        assertEquals(0x08.toShort(), backspace!!.vkCode)
        assertFalse(backspace.isExtended)

        val rCtrl = AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_CTRL_RIGHT)
        assertEquals(0xA3.toShort(), rCtrl!!.vkCode)
        assertTrue(rCtrl.isExtended)

        assertNull(AndroidKeyMapper.mapKeyCode(KeyEvent.KEYCODE_UNKNOWN))
    }

    @Test
    fun buildsMoonlightModifierMasksAndStickyState() {
        val meta = KeyEvent.META_CTRL_MASK or KeyEvent.META_SHIFT_MASK
        val mask = AndroidKeyMapper.moonlightModifiers(meta, isExtended = true).toInt() and 0xFF
        assertEquals(
            SessionInputPolicy.MOD_MASK_CTRL or SessionInputPolicy.MOD_MASK_SHIFT or SessionInputPolicy.MOD_MASK_EXTENDED,
            mask,
        )

        val sticky = AndroidStickyModifiers(ctrl = true, alt = true)
        assertTrue(sticky.hasAny)
        assertEquals(
            (SessionInputPolicy.MOD_MASK_CTRL or SessionInputPolicy.MOD_MASK_ALT).toByte(),
            sticky.moonlightModifierMask,
        )
        sticky.reset()
        assertFalse(sticky.hasAny)
        assertEquals(0.toByte(), sticky.moonlightModifierMask)
    }

    @Test
    fun mapsAsciiCharsToVkCodes() {
        assertEquals(0x41.toShort(), AndroidKeyMapper.asciiVkCode('a'))
        assertEquals(0x5A.toShort(), AndroidKeyMapper.asciiVkCode('Z'))
        assertEquals(0xBD.toShort(), AndroidKeyMapper.asciiVkCode('-'))
        assertEquals(0x0D.toShort(), AndroidKeyMapper.asciiVkCode('\n'))
        assertNull(AndroidKeyMapper.asciiVkCode('中'))
    }
}
