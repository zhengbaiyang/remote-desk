import Foundation

public enum RemoteDeskError: Error, LocalizedError, Equatable, Sendable {
    case validationError(String)
    case outOfRange(String)
    case invalidData(String)
    case notFound(String)
    case unsupported(String)
    case cryptoError(String)
    case networkError(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .validationError(let msg),
             .outOfRange(let msg),
             .invalidData(let msg),
             .notFound(let msg),
             .unsupported(let msg),
             .cryptoError(let msg),
             .networkError(let msg),
             .ioError(let msg):
            return msg
        }
    }
}

public enum StreamQualityPreset: String, Codable, CaseIterable, Equatable, Sendable {
    case ultra120 = "Ultra120"
    case high2K = "High2K"
    case saver = "Saver"
    case custom = "Custom"
}

public typealias StreamPresetKind = StreamQualityPreset

public enum VideoCodecPreference: String, Codable, CaseIterable, Equatable, Sendable {
    case auto = "Auto"
    case h265 = "H265"
    case h264 = "H264"
    case av1 = "Av1"
}

public enum ControlInputMode: String, Codable, Equatable, Sendable {
    case officeFreePointer
    case gameRelativeLock
}

public struct StreamOptions: Codable, Equatable, Sendable {
    public static let minWidth = 640
    public static let maxWidth = 7680
    public static let minHeight = 480
    public static let maxHeight = 4320
    public static let minFps = 30
    public static let maxFps = 240
    public static let minBitrateMbps = 2
    public static let maxBitrateMbps = 150
    public static let minSharpeningPercent = 0
    public static let maxSharpeningPercent = 100
    public static let defaultSharpeningPercent = 30

    public var preset: StreamQualityPreset
    public var width: Int
    public var height: Int
    public var fps: Int
    public var bitrateMbps: Int
    public var codec: VideoCodecPreference
    public var hardwareDecoding: Bool
    public var fullColorRange: Bool
    public var enable10Bit: Bool
    public var enableYuv444: Bool
    public var sharpeningPercent: Int

    public init(
        preset: StreamQualityPreset,
        width: Int,
        height: Int,
        fps: Int,
        bitrateMbps: Int,
        codec: VideoCodecPreference,
        hardwareDecoding: Bool,
        fullColorRange: Bool = true,
        enable10Bit: Bool = false,
        enableYuv444: Bool = false,
        sharpeningPercent: Int = StreamOptions.defaultSharpeningPercent
    ) {
        self.preset = preset
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateMbps = bitrateMbps
        self.codec = codec
        self.hardwareDecoding = hardwareDecoding
        self.fullColorRange = fullColorRange
        self.enable10Bit = enable10Bit
        self.enableYuv444 = enableYuv444
        self.sharpeningPercent = sharpeningPercent
    }

    enum CodingKeys: String, CodingKey {
        case preset
        case width
        case height
        case fps
        case bitrateMbps
        case codec
        case hardwareDecoding
        case fullColorRange
        case enable10Bit
        case enableYuv444
        case sharpeningPercent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.preset = try c.decode(StreamQualityPreset.self, forKey: .preset)
        self.width = try c.decode(Int.self, forKey: .width)
        self.height = try c.decode(Int.self, forKey: .height)
        self.fps = try c.decode(Int.self, forKey: .fps)
        self.bitrateMbps = try c.decode(Int.self, forKey: .bitrateMbps)
        self.codec = try c.decode(VideoCodecPreference.self, forKey: .codec)
        self.hardwareDecoding = try c.decode(Bool.self, forKey: .hardwareDecoding)
        self.fullColorRange = try c.decodeIfPresent(Bool.self, forKey: .fullColorRange) ?? true
        self.enable10Bit = try c.decodeIfPresent(Bool.self, forKey: .enable10Bit) ?? false
        self.enableYuv444 = try c.decodeIfPresent(Bool.self, forKey: .enableYuv444) ?? false
        self.sharpeningPercent = try c.decodeIfPresent(Int.self, forKey: .sharpeningPercent) ?? StreamOptions.defaultSharpeningPercent
    }

    public static func fromPreset(_ preset: StreamQualityPreset) -> StreamOptions {
        switch preset {
        case .ultra120:
            return StreamOptions(preset: .ultra120, width: 1920, height: 1080, fps: 120, bitrateMbps: 45, codec: .h265, hardwareDecoding: true, fullColorRange: true, enable10Bit: false, enableYuv444: false, sharpeningPercent: defaultSharpeningPercent)
        case .high2K:
            return StreamOptions(preset: .high2K, width: 2560, height: 1440, fps: 60, bitrateMbps: 35, codec: .h265, hardwareDecoding: true, fullColorRange: true, enable10Bit: false, enableYuv444: false, sharpeningPercent: defaultSharpeningPercent)
        case .saver:
            return StreamOptions(preset: .saver, width: 1920, height: 1080, fps: 60, bitrateMbps: 12, codec: .h264, hardwareDecoding: true, fullColorRange: true, enable10Bit: false, enableYuv444: false, sharpeningPercent: 20)
        case .custom:
            return StreamOptions(preset: .custom, width: 2560, height: 1440, fps: 60, bitrateMbps: 35, codec: .h265, hardwareDecoding: true, fullColorRange: true, enable10Bit: false, enableYuv444: false, sharpeningPercent: defaultSharpeningPercent)
        }
    }

    public static func create(
        preset: StreamQualityPreset,
        width: Int,
        height: Int,
        fps: Int,
        bitrateMbps: Int,
        codec: VideoCodecPreference,
        hardwareDecoding: Bool,
        fullColorRange: Bool = true,
        enable10Bit: Bool = false,
        enableYuv444: Bool = false,
        sharpeningPercent: Int = StreamOptions.defaultSharpeningPercent
    ) throws -> StreamOptions {
        try StreamOptions(
            preset: preset,
            width: width,
            height: height,
            fps: fps,
            bitrateMbps: bitrateMbps,
            codec: codec,
            hardwareDecoding: hardwareDecoding,
            fullColorRange: fullColorRange,
            enable10Bit: enable10Bit,
            enableYuv444: enableYuv444,
            sharpeningPercent: sharpeningPercent
        ).validate()
    }

    public static func normalize(_ options: StreamOptions?) -> StreamOptions {
        guard let options else {
            return fromPreset(.high2K)
        }
        return StreamOptions(
            preset: options.preset,
            width: min(max(options.width, minWidth), maxWidth),
            height: min(max(options.height, minHeight), maxHeight),
            fps: min(max(options.fps, minFps), maxFps),
            bitrateMbps: min(max(options.bitrateMbps, minBitrateMbps), maxBitrateMbps),
            codec: options.codec,
            hardwareDecoding: options.hardwareDecoding,
            fullColorRange: options.fullColorRange,
            enable10Bit: options.enable10Bit,
            enableYuv444: options.enableYuv444,
            sharpeningPercent: min(max(options.sharpeningPercent, minSharpeningPercent), maxSharpeningPercent)
        )
    }

    @discardableResult
    public func validate() throws -> StreamOptions {
        if width < Self.minWidth || width > Self.maxWidth {
            throw RemoteDeskError.outOfRange("分辨率宽度必须在 \(Self.minWidth) 到 \(Self.maxWidth) 之间。")
        }
        if height < Self.minHeight || height > Self.maxHeight {
            throw RemoteDeskError.outOfRange("分辨率高度必须在 \(Self.minHeight) 到 \(Self.maxHeight) 之间。")
        }
        if fps < Self.minFps || fps > Self.maxFps {
            throw RemoteDeskError.outOfRange("帧率必须在 \(Self.minFps) 到 \(Self.maxFps) FPS 之间。")
        }
        if bitrateMbps < Self.minBitrateMbps || bitrateMbps > Self.maxBitrateMbps {
            throw RemoteDeskError.outOfRange("码率必须在 \(Self.minBitrateMbps) 到 \(Self.maxBitrateMbps) Mbps 之间。")
        }
        if sharpeningPercent < Self.minSharpeningPercent || sharpeningPercent > Self.maxSharpeningPercent {
            throw RemoteDeskError.outOfRange("锐化强度必须在 \(Self.minSharpeningPercent) 到 \(Self.maxSharpeningPercent) 之间。")
        }
        return self
    }

    public var resolutionArgument: String { "\(width)x\(height)" }
    public var bitrateKbps: Int { bitrateMbps * 1000 }

    public var codecArgument: String {
        switch codec {
        case .auto: return "auto"
        case .h264: return "H.264"
        case .h265: return "HEVC"
        case .av1: return "AV1"
        }
    }

    public var decoderArgument: String { hardwareDecoding ? "hardware" : "software" }
}

public struct StreamMetrics: Codable, Equatable, Sendable {
    public var receivedFps: Double
    public var renderedFps: Double
    public var decodeTimeMs: Double
    public var rttMs: UInt32
    public var rttVarianceMs: UInt32
    public var bitrateKbps: UInt32
    public var droppedFrames: UInt32
    public var videoWidth: Int
    public var videoHeight: Int
    public var activeCodec: Int
    public var hwAccelerated: Bool
    public var activeBitDepth: Int
    public var activeChroma444: Bool
    public var activeFullRange: Bool
    public var activeHdr: Bool
    public var rendererShader: Bool

    public init(
        receivedFps: Double = 0,
        renderedFps: Double = 0,
        decodeTimeMs: Double = 0,
        rttMs: UInt32 = 0,
        rttVarianceMs: UInt32 = 0,
        bitrateKbps: UInt32 = 0,
        droppedFrames: UInt32 = 0,
        videoWidth: Int = 0,
        videoHeight: Int = 0,
        activeCodec: Int = StreamViewportMapper.nativePrefCodecH264,
        hwAccelerated: Bool = false,
        activeBitDepth: Int = 8,
        activeChroma444: Bool = false,
        activeFullRange: Bool = false,
        activeHdr: Bool = false,
        rendererShader: Bool = false
    ) {
        self.receivedFps = receivedFps
        self.renderedFps = renderedFps
        self.decodeTimeMs = decodeTimeMs
        self.rttMs = rttMs
        self.rttVarianceMs = rttVarianceMs
        self.bitrateKbps = bitrateKbps
        self.droppedFrames = droppedFrames
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.activeCodec = activeCodec
        self.hwAccelerated = hwAccelerated
        self.activeBitDepth = activeBitDepth
        self.activeChroma444 = activeChroma444
        self.activeFullRange = activeFullRange
        self.activeHdr = activeHdr
        self.rendererShader = rendererShader
    }

    public var codecDisplayName: String {
        switch activeCodec {
        case StreamViewportMapper.nativePrefCodecAv1: return "AV1"
        case StreamViewportMapper.nativePrefCodecHevc: return "HEVC"
        default: return "H.264"
        }
    }

    public var qualitySummaryTag: String {
        let depth = activeBitDepth == 10 ? "10bit" : "8bit"
        let chroma = activeChroma444 ? "4:4:4" : "4:2:0"
        let range = activeFullRange ? "Full" : "Limited"
        let hdr = activeHdr ? " · HDR" : ""
        let render = hwAccelerated ? "HW" : "SW"
        return "\(depth) \(chroma) \(range)\(hdr) · \(render)"
    }
}

public enum RemoteSessionState: Equatable, Sendable {
    case idle
    case connecting(stage: String)
    case connected
    case poorConnection
    case reconnecting(reason: String)
    case disconnected(errorCode: Int, message: String)
    case failed(message: String)
}
