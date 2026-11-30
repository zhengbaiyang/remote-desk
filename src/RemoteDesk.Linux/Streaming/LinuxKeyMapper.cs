using Avalonia.Input;

namespace RemoteDesk.Linux.Streaming;

internal static class LinuxKeyMapper
{
    public static bool TryMapKey(Key key, out short vkCode, out bool isExtended)
    {
        isExtended = false;

        if (key is >= Key.A and <= Key.Z)
        {
            vkCode = (short)('A' + (key - Key.A));
            return true;
        }

        if (key is >= Key.D0 and <= Key.D9)
        {
            vkCode = (short)('0' + (key - Key.D0));
            return true;
        }

        if (key is >= Key.NumPad0 and <= Key.NumPad9)
        {
            vkCode = (short)(0x60 + (key - Key.NumPad0));
            return true;
        }

        if (key is >= Key.F1 and <= Key.F24)
        {
            vkCode = (short)(0x70 + (key - Key.F1));
            return true;
        }

        switch (key)
        {
            // Modifiers
            case Key.LeftShift:
                vkCode = 0xA0;
                return true;
            case Key.RightShift:
                vkCode = 0xA1;
                return true;
            case Key.LeftCtrl:
                vkCode = 0xA2;
                return true;
            case Key.RightCtrl:
                vkCode = 0xA3;
                isExtended = true;
                return true;
            case Key.LeftAlt:
                vkCode = 0xA4;
                return true;
            case Key.RightAlt:
                vkCode = 0xA5;
                isExtended = true;
                return true;
            case Key.LWin:
                vkCode = 0x5B;
                isExtended = true;
                return true;
            case Key.RWin:
                vkCode = 0x5C;
                isExtended = true;
                return true;
            case Key.Apps:
                vkCode = 0x5D;
                isExtended = true;
                return true;

            // Arrows & Navigation
            case Key.Left:
                vkCode = 0x25;
                isExtended = true;
                return true;
            case Key.Up:
                vkCode = 0x26;
                isExtended = true;
                return true;
            case Key.Right:
                vkCode = 0x27;
                isExtended = true;
                return true;
            case Key.Down:
                vkCode = 0x28;
                isExtended = true;
                return true;
            case Key.PageUp:
                vkCode = 0x21;
                isExtended = true;
                return true;
            case Key.PageDown:
                vkCode = 0x22;
                isExtended = true;
                return true;
            case Key.End:
                vkCode = 0x23;
                isExtended = true;
                return true;
            case Key.Home:
                vkCode = 0x24;
                isExtended = true;
                return true;
            case Key.Insert:
                vkCode = 0x2D;
                isExtended = true;
                return true;
            case Key.Delete:
                vkCode = 0x2E;
                isExtended = true;
                return true;

            // Control & Special keys
            case Key.Back:
                vkCode = 0x08;
                return true;
            case Key.Tab:
                vkCode = 0x09;
                return true;
            case Key.Clear:
                vkCode = 0x0C;
                return true;
            case Key.Return:
                vkCode = 0x0D;
                return true;
            case Key.Pause:
                vkCode = 0x13;
                return true;
            case Key.Capital:
                vkCode = 0x14;
                return true;
            case Key.Escape:
                vkCode = 0x1B;
                return true;
            case Key.Space:
                vkCode = 0x20;
                return true;
            case Key.Select:
                vkCode = 0x29;
                return true;
            case Key.PrintScreen:
                vkCode = 0x2C;
                isExtended = true;
                return true;
            case Key.Help:
                vkCode = 0x2F;
                return true;
            case Key.NumLock:
                vkCode = 0x90;
                isExtended = true;
                return true;
            case Key.Scroll:
                vkCode = 0x91;
                return true;

            // Numpad operators
            case Key.Multiply:
                vkCode = 0x6A;
                return true;
            case Key.Add:
                vkCode = 0x6B;
                return true;
            case Key.Separator:
                vkCode = 0x6C;
                return true;
            case Key.Subtract:
                vkCode = 0x6D;
                return true;
            case Key.Decimal:
                vkCode = 0x6E;
                return true;
            case Key.Divide:
                vkCode = 0x6F;
                return true;

            // OEM punctuation
            case Key.OemSemicolon:
                vkCode = 0xBA;
                return true;
            case Key.OemPlus:
                vkCode = 0xBB;
                return true;
            case Key.OemComma:
                vkCode = 0xBC;
                return true;
            case Key.OemMinus:
                vkCode = 0xBD;
                return true;
            case Key.OemPeriod:
                vkCode = 0xBE;
                return true;
            case Key.OemQuestion:
                vkCode = 0xBF;
                return true;
            case Key.OemTilde:
                vkCode = 0xC0;
                return true;
            case Key.OemOpenBrackets:
                vkCode = 0xDB;
                return true;
            case Key.OemPipe:
                vkCode = 0xDC;
                return true;
            case Key.OemCloseBrackets:
                vkCode = 0xDD;
                return true;
            case Key.OemQuotes:
                vkCode = 0xDE;
                return true;
            case Key.OemBackslash:
                vkCode = 0xE2;
                return true;

            default:
                vkCode = 0;
                return false;
        }
    }
}
