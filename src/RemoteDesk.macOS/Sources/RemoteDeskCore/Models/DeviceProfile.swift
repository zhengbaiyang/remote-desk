import Foundation
import Darwin

public struct DeviceProfile: Codable, Equatable, Sendable {
    public static let defaultStreamAppName = "Desktop"

    public let name: String
    public let hostAddress: String
    public let stream: StreamOptions
    public let streamAppName: String

    public var supportsStream: Bool { !hostAddress.isEmpty }

    public init(
        name: String,
        hostAddress: String,
        stream: StreamOptions? = nil,
        streamAppName: String? = nil
    ) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || trimmedName.count > 40 || Self.containsControlCharacter(trimmedName) {
            throw RemoteDeskError.validationError("请输入 1 到 40 个字符的电脑名称。")
        }

        let normalizedHost = try Self.validateHostAddress(hostAddress)
        let normalizedStream = try (stream ?? StreamOptions.fromPreset(.high2K)).validate()
        let normalizedAppName = try Self.normalizeStreamAppName(streamAppName)

        self.name = trimmedName
        self.hostAddress = normalizedHost
        self.stream = normalizedStream
        self.streamAppName = normalizedAppName
    }

    enum CodingKeys: String, CodingKey {
        case name
        case hostAddress
        case stream
        case streamAppName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let name = try c.decode(String.self, forKey: .name)
        let hostAddress = try c.decode(String.self, forKey: .hostAddress)
        let stream = try c.decodeIfPresent(StreamOptions.self, forKey: .stream)
        let streamAppName = try c.decodeIfPresent(String.self, forKey: .streamAppName)
        try self.init(name: name, hostAddress: hostAddress, stream: stream, streamAppName: streamAppName)
    }

    public static func create(
        name: String,
        hostAddress: String,
        stream: StreamOptions? = nil,
        streamAppName: String? = nil
    ) throws -> DeviceProfile {
        try DeviceProfile(name: name, hostAddress: hostAddress, stream: stream, streamAppName: streamAppName)
    }

    public static func validateHostAddress(_ hostAddress: String?) throws -> String {
        guard let hostAddress else {
            throw RemoteDeskError.validationError("请输入有效的主机 IP 地址或域名。")
        }
        if containsControlCharacter(hostAddress) {
            throw RemoteDeskError.validationError("主机地址不能包含控制字符。")
        }

        let trimmed = hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.count > 253 {
            throw RemoteDeskError.validationError("请输入有效的主机 IP 地址或域名。")
        }
        if trimmed.first == "-" || trimmed.contains(where: { $0.isWhitespace }) {
            throw RemoteDeskError.validationError("主机地址不能包含空白字符或以连字符开头。")
        }

        if isValidIPv4(trimmed) || isValidIPv6(trimmed) || isValidHostname(trimmed) {
            return trimmed
        }

        throw RemoteDeskError.validationError("请输入有效的 IPv4、IPv6 或主机名（禁止包含特殊字符）。")
    }

    public static func normalizeStreamAppName(_ streamAppName: String?) throws -> String {
        guard let streamAppName else {
            return defaultStreamAppName
        }
        if containsControlCharacter(streamAppName) {
            throw RemoteDeskError.validationError("串流应用名称不能包含控制字符。")
        }
        let trimmed = streamAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.count > 64 || trimmed.first == "-" {
            throw RemoteDeskError.validationError("串流应用名称需为 1 到 64 个字符，且不能以连字符开头。")
        }
        return trimmed
    }

    public static func formatHostForUri(_ host: String) throws -> String {
        let validated = try validateHostAddress(host)
        return validated.contains(":") ? "[\(validated)]" : validated
    }

    public static func containsControlCharacter(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v < 0x20 || (v >= 0x7F && v <= 0x9F)
        }
    }

    public static func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty && part.count <= 3 else { return false }
            guard part.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else { return false }
            if part.count > 1 && part.first == "0" { return false }
            guard UInt8(part) != nil else { return false }
        }
        return true
    }

    public static func isValidIPv6(_ value: String) -> Bool {
        guard value.contains(":") else { return false }
        guard !value.contains("%") else { return false } // Disallow scope IDs
        for scalar in value.unicodeScalars {
            let v = scalar.value
            let isHex = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
            if !isHex && v != 0x3A && v != 0x2E { // ':' or '.'
                return false
            }
        }
        var addr = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    public static func isValidHostname(_ value: String) -> Bool {
        guard !value.isEmpty, value.first != ".", value.last != "." else { return false }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }

        var allNumeric = true
        for label in labels {
            guard !label.isEmpty && label.count <= 63 else { return false }
            guard let first = label.unicodeScalars.first, let last = label.unicodeScalars.last else { return false }
            guard isAsciiLetterOrDigit(first) && isAsciiLetterOrDigit(last) else { return false }

            for scalar in label.unicodeScalars {
                if !isAsciiLetterOrDigit(scalar) && scalar.value != 0x2D { // '-'
                    return false
                }
                if !isAsciiDigit(scalar) {
                    allNumeric = false
                }
            }
        }

        if allNumeric { return false }
        if labels.count > 1, let lastLabel = labels.last, lastLabel.unicodeScalars.allSatisfy(isAsciiDigit) {
            return false
        }
        return true
    }

    private static func isAsciiDigit(_ s: UnicodeScalar) -> Bool {
        s.value >= 0x30 && s.value <= 0x39
    }

    private static func isAsciiLetterOrDigit(_ s: UnicodeScalar) -> Bool {
        isAsciiDigit(s) || (s.value >= 0x41 && s.value <= 0x5A) || (s.value >= 0x61 && s.value <= 0x7A)
    }
}
