namespace RemoteDesk;

internal readonly record struct ViewportRect(
    int OffsetX,
    int OffsetY,
    int DrawWidth,
    int DrawHeight);

internal static class StreamViewportMapper
{
    public const uint CodecMaskH264 = 0x0001u;
    public const uint CodecMaskHevc = 0x0002u;
    public const uint CodecMaskAv1 = 0x0004u;
    public const uint CodecMaskHevc10Bit = 0x0010u;
    public const uint CodecMaskAv110Bit = 0x0020u;
    public const uint CodecMaskH264444 = 0x0040u;
    public const uint CodecMaskHevc444 = 0x0080u;
    public const uint CodecMaskAv1444 = 0x0100u;

    public const int NativePrefCodecAuto = 0;
    public const int NativePrefCodecH264 = 1;
    public const int NativePrefCodecHevc = 2;
    public const int NativePrefCodecAv1 = 3;

    public static ViewportRect ComputeLetterboxRect(int hostWidth, int hostHeight, int streamWidth, int streamHeight)
    {
        if (hostWidth <= 0 || hostHeight <= 0 || streamWidth <= 0 || streamHeight <= 0)
            return new ViewportRect(0, 0, Math.Max(1, hostWidth), Math.Max(1, hostHeight));

        var hostAspect = (double)hostWidth / hostHeight;
        var streamAspect = (double)streamWidth / streamHeight;

        var drawW = hostWidth;
        var drawH = hostHeight;
        var offX = 0;
        var offY = 0;

        if (hostAspect > streamAspect)
        {
            drawH = hostHeight;
            drawW = Math.Clamp((int)Math.Round(hostHeight * streamAspect), 1, hostWidth);
            offX = (hostWidth - drawW) / 2;
        }
        else if (hostAspect < streamAspect)
        {
            drawW = hostWidth;
            drawH = Math.Clamp((int)Math.Round(hostWidth / streamAspect), 1, hostHeight);
            offY = (hostHeight - drawH) / 2;
        }

        return new ViewportRect(offX, offY, drawW, drawH);
    }

    public static (short StreamX, short StreamY) MapClientToStream(
        double clientX,
        double clientY,
        int hostWidth,
        int hostHeight,
        int streamWidth,
        int streamHeight)
    {
        var rect = ComputeLetterboxRect(hostWidth, hostHeight, streamWidth, streamHeight);
        var relX = Math.Clamp(clientX - rect.OffsetX, 0.0, rect.DrawWidth);
        var relY = Math.Clamp(clientY - rect.OffsetY, 0.0, rect.DrawHeight);

        var sx = (int)Math.Round(relX / rect.DrawWidth * streamWidth);
        var sy = (int)Math.Round(relY / rect.DrawHeight * streamHeight);

        return (
            (short)Math.Clamp(sx, 0, Math.Max(1, streamWidth - 1)),
            (short)Math.Clamp(sy, 0, Math.Max(1, streamHeight - 1)));
    }

    public static (int NativeCodecId, VideoCodecPreference EffectiveCodec, bool FellBackToH264) ResolveEffectiveCodec(
        VideoCodecPreference requested,
        uint supportedMask)
    {
        var hasHevc = (supportedMask & CodecMaskHevc) != 0;
        var hasAv1 = (supportedMask & CodecMaskAv1) != 0;

        return requested switch
        {
            VideoCodecPreference.Av1 when hasAv1 => (NativePrefCodecAv1, VideoCodecPreference.Av1, false),
            VideoCodecPreference.Av1 when hasHevc => (NativePrefCodecHevc, VideoCodecPreference.H265, false),
            VideoCodecPreference.Av1 => (NativePrefCodecH264, VideoCodecPreference.H264, true),

            VideoCodecPreference.H265 when hasHevc => (NativePrefCodecHevc, VideoCodecPreference.H265, false),
            VideoCodecPreference.H265 => (NativePrefCodecH264, VideoCodecPreference.H264, true),

            VideoCodecPreference.H264 => (NativePrefCodecH264, VideoCodecPreference.H264, false),

            _ when hasHevc => (NativePrefCodecHevc, VideoCodecPreference.H265, false),
            _ => (NativePrefCodecH264, VideoCodecPreference.H264, false),
        };
    }

    public static string FormatCapabilitySummary(uint supportedMask)
    {
        var codecs = new List<string> { "H.264" };
        if ((supportedMask & CodecMaskHevc) != 0) codecs.Add("HEVC");
        if ((supportedMask & CodecMaskAv1) != 0) codecs.Add("AV1");

        var features = new List<string>();
        if ((supportedMask & (CodecMaskHevc10Bit | CodecMaskAv110Bit)) != 0)
            features.Add("10-bit");
        if ((supportedMask & (CodecMaskH264444 | CodecMaskHevc444 | CodecMaskAv1444)) != 0)
            features.Add("4:4:4");

        var baseText = $"本机解码支持：{string.Join(" / ", codecs)}";
        return features.Count > 0
            ? $"{baseText}（{string.Join(" · ", features)}）"
            : baseText;
    }

    public static (int Width, int Height) NormalizeEvenResolution(int width, int height)
    {
        var clampedW = Math.Clamp(width, StreamOptions.MinWidth, StreamOptions.MaxWidth);
        var clampedH = Math.Clamp(height, StreamOptions.MinHeight, StreamOptions.MaxHeight);
        return (clampedW & ~1, clampedH & ~1);
    }
}
