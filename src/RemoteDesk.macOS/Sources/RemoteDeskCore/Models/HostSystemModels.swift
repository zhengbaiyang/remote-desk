import Foundation

public struct LocalNetworkInfo: Codable, Equatable, Sendable {
    public var hostName: String
    public var ipv4Addresses: [String]
    public var ipv6Addresses: [String]

    public init(hostName: String, ipv4Addresses: [String], ipv6Addresses: [String]) {
        self.hostName = hostName
        self.ipv4Addresses = ipv4Addresses
        self.ipv6Addresses = ipv6Addresses
    }
}

public struct GpuEncoderInfo: Codable, Equatable, Sendable {
    public var adapterName: String
    public var vendor: String
    public var encoderName: String

    public init(adapterName: String, vendor: String, encoderName: String) {
        self.adapterName = adapterName
        self.vendor = vendor
        self.encoderName = encoderName
    }
}

public struct HostStatus: Codable, Equatable, Sendable {
    public var sunshineInstalled: Bool
    public var sunshineRunning: Bool
    public var sunshineServiceRegistered: Bool
    public var sunshineExecutablePath: String?

    public init(
        sunshineInstalled: Bool,
        sunshineRunning: Bool,
        sunshineServiceRegistered: Bool,
        sunshineExecutablePath: String? = nil
    ) {
        self.sunshineInstalled = sunshineInstalled
        self.sunshineRunning = sunshineRunning
        self.sunshineServiceRegistered = sunshineServiceRegistered
        self.sunshineExecutablePath = sunshineExecutablePath
    }
}

public struct MacPermissionStatus: Codable, Equatable, Sendable {
    public var screenRecordingGranted: Bool
    public var accessibilityGranted: Bool
    public var localNetworkLikelyAllowed: Bool

    public var allHostPermissionsGranted: Bool {
        screenRecordingGranted && accessibilityGranted
    }

    public init(
        screenRecordingGranted: Bool,
        accessibilityGranted: Bool,
        localNetworkLikelyAllowed: Bool = true
    ) {
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
        self.localNetworkLikelyAllowed = localNetworkLikelyAllowed
    }
}

public struct HostSystemInfo: Codable, Equatable, Sendable {
    public var hostName: String
    public var osVersion: String
    public var architecture: MacCpuArchitecture
    public var network: LocalNetworkInfo
    public var gpuEncoders: [GpuEncoderInfo]
    public var permissions: MacPermissionStatus

    public init(
        hostName: String,
        osVersion: String,
        architecture: MacCpuArchitecture = .current,
        network: LocalNetworkInfo,
        gpuEncoders: [GpuEncoderInfo],
        permissions: MacPermissionStatus
    ) {
        self.hostName = hostName
        self.osVersion = osVersion
        self.architecture = architecture
        self.network = network
        self.gpuEncoders = gpuEncoders
        self.permissions = permissions
    }
}
