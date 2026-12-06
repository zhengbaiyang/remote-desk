import Foundation

public struct ViewportRect: Equatable, Sendable {
    public let offsetX: Int
    public let offsetY: Int
    public let drawWidth: Int
    public let drawHeight: Int

    public init(offsetX: Int, offsetY: Int, drawWidth: Int, drawHeight: Int) {
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.drawWidth = drawWidth
        self.drawHeight = drawHeight
    }
}

public enum StreamViewportMapper {
    public static let codecMaskH264: UInt32 = 0x0001
    public static let codecMaskHevc: UInt32 = 0x0002
    public static let codecMaskAv1: UInt32 = 0x0004
    public static let codecMaskHevc10Bit: UInt32 = 0x0010
    public static let codecMaskAv110Bit: UInt32 = 0x0020
    public static let codecMaskH264444: UInt32 = 0x0040
    public static let codecMaskHevc444: UInt32 = 0x0080
    public static let codecMaskAv1444: UInt32 = 0x0100

    public static let nativePrefCodecAuto: Int = 0
    public static let nativePrefCodecH264: Int = 1
    public static let nativePrefCodecHevc: Int = 2
    public static let nativePrefCodecAv1: Int = 3

    public static func computeLetterboxRect(
        hostWidth: Int,
        hostHeight: Int,
        streamWidth: Int,
        streamHeight: Int
    ) -> ViewportRect {
        if hostWidth <= 0 || hostHeight <= 0 || streamWidth <= 0 || streamHeight <= 0 {
            return ViewportRect(offsetX: 0, offsetY: 0, drawWidth: max(1, hostWidth), drawHeight: max(1, hostHeight))
        }

        let hostAspect = Double(hostWidth) / Double(hostHeight)
        let streamAspect = Double(streamWidth) / Double(streamHeight)

        var drawW = hostWidth
        var drawH = hostHeight
        var offX = 0
        var offY = 0

        if hostAspect > streamAspect {
            drawH = hostHeight
            drawW = min(max(Int((Double(hostHeight) * streamAspect).rounded()), 1), hostWidth)
            offX = (hostWidth - drawW) / 2
        } else if hostAspect < streamAspect {
            drawW = hostWidth
            drawH = min(max(Int((Double(hostWidth) / streamAspect).rounded()), 1), hostHeight)
            offY = (hostHeight - drawH) / 2
        }

        return ViewportRect(offsetX: offX, offsetY: offY, drawWidth: drawW, drawHeight: drawH)
    }

    public static func mapClientToStream(
        clientX: Double,
        clientY: Double,
        hostWidth: Int,
        hostHeight: Int,
        streamWidth: Int,
        streamHeight: Int
    ) -> (streamX: Int16, streamY: Int16) {
        let rect = computeLetterboxRect(
            hostWidth: hostWidth,
            hostHeight: hostHeight,
            streamWidth: streamWidth,
            streamHeight: streamHeight
        )
        let relX = min(max(clientX - Double(rect.offsetX), 0.0), Double(rect.drawWidth))
        let relY = min(max(clientY - Double(rect.offsetY), 0.0), Double(rect.drawHeight))

        let sx = Int((relX / Double(rect.drawWidth) * Double(streamWidth)).rounded())
        let sy = Int((relY / Double(rect.drawHeight) * Double(streamHeight)).rounded())

        let clampedX = min(max(sx, 0), max(1, streamWidth - 1))
        let clampedY = min(max(sy, 0), max(1, streamHeight - 1))
        return (Int16(clampedX), Int16(clampedY))
    }

    public static func resolveEffectiveCodec(
        requested: VideoCodecPreference,
        supportedMask: UInt32
    ) -> (nativeCodecId: Int, effectiveCodec: VideoCodecPreference, fellBackToH264: Bool) {
        let hasHevc = (supportedMask & codecMaskHevc) != 0
        let hasAv1 = (supportedMask & codecMaskAv1) != 0

        switch requested {
        case .av1:
            if hasAv1 { return (nativePrefCodecAv1, .av1, false) }
            if hasHevc { return (nativePrefCodecHevc, .h265, false) }
            return (nativePrefCodecH264, .h264, true)
        case .h265:
            if hasHevc { return (nativePrefCodecHevc, .h265, false) }
            return (nativePrefCodecH264, .h264, true)
        case .h264:
            return (nativePrefCodecH264, .h264, false)
        case .auto:
            if hasHevc { return (nativePrefCodecHevc, .h265, false) }
            return (nativePrefCodecH264, .h264, false)
        }
    }

    public static func formatCapabilitySummary(_ supportedMask: UInt32) -> String {
        var codecs = ["H.264"]
        if (supportedMask & codecMaskHevc) != 0 { codecs.append("HEVC") }
        if (supportedMask & codecMaskAv1) != 0 { codecs.append("AV1") }

        var features: [String] = []
        if (supportedMask & (codecMaskHevc10Bit | codecMaskAv110Bit)) != 0 {
            features.append("10-bit")
        }
        if (supportedMask & (codecMaskH264444 | codecMaskHevc444 | codecMaskAv1444)) != 0 {
            features.append("4:4:4")
        }

        let baseText = "本机解码支持：\(codecs.joined(separator: " / "))"
        return features.isEmpty ? baseText : "\(baseText)（\(features.joined(separator: " · "))）"
    }

    public static func normalizeEvenResolution(width: Int, height: Int) -> (width: Int, height: Int) {
        let clampedW = min(max(width, StreamOptions.minWidth), StreamOptions.maxWidth)
        let clampedH = min(max(height, StreamOptions.minHeight), StreamOptions.maxHeight)
        return (clampedW & ~1, clampedH & ~1)
    }
}
