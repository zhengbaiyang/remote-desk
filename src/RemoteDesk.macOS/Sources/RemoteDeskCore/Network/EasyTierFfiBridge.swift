import Foundation
import Darwin

@frozen
public struct EasyTierFfiKeyValuePair {
    public var key: UnsafePointer<CChar>?
    public var value: UnsafePointer<CChar>?

    public init(key: UnsafePointer<CChar>? = nil, value: UnsafePointer<CChar>? = nil) {
        self.key = key
        self.value = value
    }
}

public enum EasyTierFfiError: Error, LocalizedError, Equatable, Sendable {
    case libraryUnavailable
    case missingSymbol(String)
    case invalidConfig(String)
    case ffiCallFailed(operation: String, code: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .libraryUnavailable:
            return "EasyTier FFI 原生静态库符号不可用。"
        case .missingSymbol(let sym):
            return "EasyTier FFI 缺少导出符号：\(sym)。"
        case .invalidConfig(let msg):
            return msg
        case .ffiCallFailed(let operation, let code, let message):
            return message.isEmpty
                ? "EasyTier FFI \(operation) 失败（错误码 \(code)）。"
                : "EasyTier FFI \(operation) 失败（错误码 \(code)）：\(message)"
        }
    }
}

public struct EasyTierNetworkInstanceInfo: Equatable, Sendable {
    public let instanceName: String
    public let running: Bool
    public let errorMessage: String?
    public let localVirtualIpv4: String?
    public let peers: [EasyTierPeerInfo]
    public let rawJson: String

    public init(
        instanceName: String,
        running: Bool,
        errorMessage: String? = nil,
        localVirtualIpv4: String? = nil,
        peers: [EasyTierPeerInfo] = [],
        rawJson: String
    ) {
        self.instanceName = instanceName
        self.running = running
        self.errorMessage = errorMessage
        self.localVirtualIpv4 = localVirtualIpv4
        self.peers = peers
        self.rawJson = rawJson
    }
}

/// Dynamic C ABI bridge for `libeasytier_ffi.a` statically linked into the iOS app
/// (or loaded explicitly for host-side testing).
public final class EasyTierFfiBridge: @unchecked Sendable {
    public static let shared = EasyTierFfiBridge()

    public static let requiredSymbols: [String] = [
        "parse_config",
        "run_network_instance",
        "retain_network_instance",
        "collect_network_infos",
        "get_error_msg",
        "free_string",
    ]

    public typealias FnParseConfig = @convention(c) (UnsafePointer<CChar>?) -> Int32
    public typealias FnRunNetworkInstance = @convention(c) (UnsafePointer<CChar>?) -> Int32
    public typealias FnRetainNetworkInstance = @convention(c) (UnsafePointer<UnsafePointer<CChar>?>?, UInt) -> Int32
    public typealias FnCollectNetworkInfos = @convention(c) (UnsafeMutableRawPointer?, UInt) -> Int32
    public typealias FnGetErrorMsg = @convention(c) (UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Void
    public typealias FnFreeString = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
    public typealias FnCallJsonRpc = @convention(c) (
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?,
        UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32

    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var ownsHandle = false
    private var loadedLabel: String?
    private var _activeConfig: EasyTierNoTunConfig?
    private var _running = false

    private var fnParseConfig: FnParseConfig?
    private var fnRunNetworkInstance: FnRunNetworkInstance?
    private var fnRetainNetworkInstance: FnRetainNetworkInstance?
    private var fnCollectNetworkInfos: FnCollectNetworkInfos?
    private var fnGetErrorMsg: FnGetErrorMsg?
    private var fnFreeString: FnFreeString?
    private var fnCallJsonRpc: FnCallJsonRpc?

    public init() {}

    deinit {
        lock.lock()
        let h = handle
        let shouldClose = ownsHandle
        handle = nil
        ownsHandle = false
        lock.unlock()
        if shouldClose, let h {
            dlclose(h)
        }
    }

    public var isAvailable: Bool {
        (try? ensureLoaded()) != nil
    }

    public var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handle != nil
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _running
    }

    public var currentLoadedSource: String? {
        lock.lock()
        defer { lock.unlock() }
        return loadedLabel
    }

    public var currentConfig: EasyTierNoTunConfig? {
        lock.lock()
        defer { lock.unlock() }
        return _activeConfig
    }

    public var supportsJsonRpcHotPatch: Bool {
        guard (try? ensureLoaded()) != nil else { return false }
        lock.lock()
        defer { lock.unlock() }
        return fnCallJsonRpc != nil
    }

    /// Returns true when `next` differs from `existing` solely in `portForwards`
    /// so `api.config.ConfigRpcService/patch_config` can hot-reload targets without restarting EasyTier.
    public static func canHotPatchPortForwards(
        from existing: EasyTierNoTunConfig,
        to next: EasyTierNoTunConfig
    ) -> Bool {
        existing.instanceName == next.instanceName
            && existing.hostname == next.hostname
            && existing.networkName == next.networkName
            && existing.networkSecret == next.networkSecret
            && existing.virtualIpv4 == next.virtualIpv4
            && existing.peerUrls == next.peerUrls
            && existing.enableEncryption == next.enableEncryption
            && existing.latencyFirst == next.latencyFirst
            && existing.listeners == next.listeners
    }

    public func ensureLoaded(explicitPath: String? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        if handle != nil { return }

        var candidates: [(ptr: UnsafeMutableRawPointer, label: String, shouldClose: Bool)] = []
        if let explicitPath, !explicitPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let h = dlopen(explicitPath, RTLD_NOW | RTLD_LOCAL) {
                candidates.append((h, explicitPath, true))
            }
        }
        if let mainHandle = dlopen(nil, RTLD_NOW) {
            candidates.append((mainHandle, "dlopen(nil)", true))
        }
        if let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2) {
            candidates.append((rtldDefault, "RTLD_DEFAULT", false))
        }

        var lastError: Error?
        for candidate in candidates {
            do {
                try resolveAllSymbolsLocked(from: candidate.ptr)
                handle = candidate.ptr
                ownsHandle = candidate.shouldClose
                loadedLabel = candidate.label
                return
            } catch {
                if candidate.shouldClose {
                    dlclose(candidate.ptr)
                }
                lastError = error
            }
        }

        throw lastError ?? EasyTierFfiError.libraryUnavailable
    }

    public func parseConfig(_ toml: String) throws {
        try ensureLoaded()
        lock.lock()
        defer { lock.unlock() }
        guard let fn = fnParseConfig else {
            throw EasyTierFfiError.missingSymbol("parse_config")
        }
        let rc = toml.withCString { fn($0) }
        if rc != 0 {
            throw EasyTierFfiError.ffiCallFailed(
                operation: "parse_config",
                code: rc,
                message: readLastErrorMessageLocked()
            )
        }
    }

    public func start(config: EasyTierNoTunConfig) throws {
        let validated = try config.validated()
        let toml = validated.toToml()
        try ensureLoaded()

        lock.lock()
        defer { lock.unlock() }
        guard let fnParse = fnParseConfig else {
            throw EasyTierFfiError.missingSymbol("parse_config")
        }
        guard let fnRun = fnRunNetworkInstance else {
            throw EasyTierFfiError.missingSymbol("run_network_instance")
        }

        let parseRc = toml.withCString { fnParse($0) }
        if parseRc != 0 {
            throw EasyTierFfiError.ffiCallFailed(
                operation: "parse_config",
                code: parseRc,
                message: readLastErrorMessageLocked()
            )
        }

        // Stop any existing instance before launching so port_forward bindings are cleanly replaced.
        _ = retainInstancesLocked([])

        let runRc = toml.withCString { fnRun($0) }
        if runRc != 0 {
            _running = false
            throw EasyTierFfiError.ffiCallFailed(
                operation: "run_network_instance",
                code: runRc,
                message: readLastErrorMessageLocked()
            )
        }

        _activeConfig = validated
        _running = true
    }

    public func stop() throws {
        lock.lock()
        let alreadyLoaded = handle != nil
        lock.unlock()

        if !alreadyLoaded {
            if !isAvailable {
                lock.lock()
                _activeConfig = nil
                _running = false
                lock.unlock()
                return
            }
        }

        lock.lock()
        defer { lock.unlock() }
        let rc = retainInstancesLocked([])
        _activeConfig = nil
        _running = false
        if rc != 0 {
            throw EasyTierFfiError.ffiCallFailed(
                operation: "retain_network_instance",
                code: rc,
                message: readLastErrorMessageLocked()
            )
        }
    }

    /// Hot-patches `[[port_forward]]` rules on the running EasyTier instance via `call_json_rpc`
    /// (`api.config.ConfigRpcService` / `patch_config`) without restarting the instance or resetting DHCP/peers.
    public func patchPortForwards(
        _ rules: [EasyTierPortForwardRule],
        instanceName: String? = nil
    ) throws {
        try ensureLoaded()
        lock.lock()
        defer { lock.unlock() }

        let targetInstance = instanceName
            ?? _activeConfig?.instanceName
            ?? EasyTierNoTunConfigBuilder.defaultInstanceName
        try patchPortForwardsLocked(rules, instanceName: targetInstance)
        if var active = _activeConfig {
            active.portForwards = rules
            _activeConfig = active
        }
    }

    /// Starts EasyTier or hot-patches `[[port_forward]]` in-place when already running with identical
    /// network identity/peers/IP configuration. Avoids cold restarts (and DHCP re-bootstrap stalls).
    public func startOrHotPatch(config: EasyTierNoTunConfig) throws {
        let validated = try config.validated()
        try ensureLoaded()

        lock.lock()
        let isCurrentlyRunning = _running
        let existing = _activeConfig
        let hasRpc = fnCallJsonRpc != nil
        if isCurrentlyRunning,
           let existing,
           Self.canHotPatchPortForwards(from: existing, to: validated) {
            if existing.portForwards == validated.portForwards {
                lock.unlock()
                return
            }
            if hasRpc {
                do {
                    try patchPortForwardsLocked(validated.portForwards, instanceName: validated.instanceName)
                    _activeConfig = validated
                    lock.unlock()
                    return
                } catch {
                    // Fall through to clean cold restart if the underlying Rust instance is no longer ready.
                }
            }
        }
        lock.unlock()

        try start(config: validated)
    }

    /// Reconfigures EasyTier no-tun `[[port_forward]]` rules for the selected target host.
    /// Hot-patches listeners in-place via JSON-RPC when already running with the same mesh config,
    /// falling back to a full restart only when required.
    public func reconfigure(
        forTargetVirtualIp targetVirtualIp: String?,
        sunshinePort: Int = EasyTierNoTunConfigBuilder.defaultSunshinePort,
        agentPort: Int = EasyTierNoTunConfigBuilder.defaultAgentPort,
        extraRtspPort: Int? = nil,
        meshConfig: AccountMeshConfig? = nil,
        assignedVirtualIp: String? = nil,
        hostname: String? = nil
    ) throws {
        lock.lock()
        let existing = _activeConfig
        lock.unlock()

        let nextConfig: EasyTierNoTunConfig
        if let meshConfig {
            nextConfig = try EasyTierNoTunConfigBuilder.build(
                meshConfig: meshConfig,
                assignedVirtualIp: assignedVirtualIp ?? existing?.virtualIpv4,
                targetVirtualIp: targetVirtualIp,
                sunshinePort: sunshinePort,
                agentPort: agentPort,
                extraRtspPort: extraRtspPort,
                hostname: hostname ?? existing?.hostname,
                instanceName: existing?.instanceName ?? EasyTierNoTunConfigBuilder.defaultInstanceName
            )
        } else if var updated = existing {
            if let assignedVirtualIp {
                let trimmed = assignedVirtualIp.trimmingCharacters(in: .whitespacesAndNewlines)
                updated.virtualIpv4 = trimmed.isEmpty ? nil : trimmed
            }
            if let hostname {
                updated.hostname = EasyTierPeerHelpers.sanitizeHostname(hostname)
            }
            if let rawTarget = targetVirtualIp?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty {
                updated.portForwards = try EasyTierNoTunConfigBuilder.defaultPortForwards(
                    targetVirtualIp: rawTarget,
                    sunshinePort: sunshinePort,
                    agentPort: agentPort,
                    extraRtspPort: extraRtspPort
                )
            } else {
                updated.portForwards = []
            }
            nextConfig = try updated.validated()
        } else {
            throw EasyTierFfiError.invalidConfig("尚未启动 EasyTier 实例且未提供账户组网配置。")
        }

        try startOrHotPatch(config: nextConfig)
    }

    /// C ABI `struct KeyValuePair { const char* key; const char* value; };` layout.
    public static let keyValuePairKeyOffset = 0
    public static let keyValuePairValueOffset = MemoryLayout<UnsafePointer<CChar>?>.stride
    public static let keyValuePairStride = MemoryLayout<UnsafePointer<CChar>?>.stride * 2
    public static let keyValuePairAlignment = MemoryLayout<UnsafePointer<CChar>?>.alignment

    public static func unpackKeyValuePair(from rawPtr: UnsafeRawPointer, atIndex index: Int) -> EasyTierFfiKeyValuePair {
        let baseOffset = index * keyValuePairStride
        let keyPtr = rawPtr.load(fromByteOffset: baseOffset + keyValuePairKeyOffset, as: UnsafePointer<CChar>?.self)
        let valuePtr = rawPtr.load(fromByteOffset: baseOffset + keyValuePairValueOffset, as: UnsafePointer<CChar>?.self)
        return EasyTierFfiKeyValuePair(key: keyPtr, value: valuePtr)
    }

    public func collectNetworkInfos(maxInstances: Int = 16) throws -> [EasyTierNetworkInstanceInfo] {
        try ensureLoaded()
        lock.lock()
        defer { lock.unlock() }

        guard let fnCollect = fnCollectNetworkInfos else {
            throw EasyTierFfiError.missingSymbol("collect_network_infos")
        }
        guard let fnFree = fnFreeString else {
            throw EasyTierFfiError.missingSymbol("free_string")
        }

        let capacity = max(1, maxInstances)
        let rawBuffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: Self.keyValuePairStride * capacity,
            alignment: Self.keyValuePairAlignment
        )
        defer { rawBuffer.deallocate() }
        rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)

        let rc = fnCollect(rawBuffer.baseAddress, UInt(capacity))

        if rc < 0 {
            throw EasyTierFfiError.ffiCallFailed(
                operation: "collect_network_infos",
                code: rc,
                message: readLastErrorMessageLocked()
            )
        }

        guard let basePtr = rawBuffer.baseAddress else {
            return []
        }

        let count = min(Int(rc), capacity)
        var results: [EasyTierNetworkInstanceInfo] = []
        results.reserveCapacity(count)

        for i in 0..<count {
            let pair = Self.unpackKeyValuePair(from: UnsafeRawPointer(basePtr), atIndex: i)
            defer {
                if let k = pair.key {
                    fnFree(UnsafeMutablePointer(mutating: k))
                }
                if let v = pair.value {
                    fnFree(UnsafeMutablePointer(mutating: v))
                }
            }
            let instanceName = pair.key.map { String(cString: $0) } ?? ""
            let rawJson = pair.value.map { String(cString: $0) } ?? "{}"
            let parsed = EasyTierPeerHelpers.parseRunningInfoJson(rawJson)
            results.append(EasyTierNetworkInstanceInfo(
                instanceName: instanceName,
                running: parsed.running,
                errorMessage: parsed.errorMessage,
                localVirtualIpv4: parsed.localVirtualIpv4,
                peers: parsed.peers,
                rawJson: rawJson
            ))
        }

        return results
    }

    // MARK: - Private Helpers

    private func resolveAllSymbolsLocked(from h: UnsafeMutableRawPointer) throws {
        fnParseConfig = try resolveSymbol(h, "parse_config", as: FnParseConfig.self)
        fnRunNetworkInstance = try resolveSymbol(h, "run_network_instance", as: FnRunNetworkInstance.self)
        fnRetainNetworkInstance = try resolveSymbol(h, "retain_network_instance", as: FnRetainNetworkInstance.self)
        fnCollectNetworkInfos = try resolveSymbol(h, "collect_network_infos", as: FnCollectNetworkInfos.self)
        fnGetErrorMsg = try resolveSymbol(h, "get_error_msg", as: FnGetErrorMsg.self)
        fnFreeString = try resolveSymbol(h, "free_string", as: FnFreeString.self)
        fnCallJsonRpc = try? resolveSymbol(h, "call_json_rpc", as: FnCallJsonRpc.self)
    }

    private func patchPortForwardsLocked(
        _ rules: [EasyTierPortForwardRule],
        instanceName: String
    ) throws {
        guard let fnRpc = fnCallJsonRpc else {
            throw EasyTierFfiError.missingSymbol("call_json_rpc")
        }
        guard let fnFree = fnFreeString else {
            throw EasyTierFfiError.missingSymbol("free_string")
        }

        let payloadJson = try EasyTierNoTunConfigBuilder.buildPortForwardPatchJson(
            rules: rules,
            instanceName: instanceName
        )

        var outResponse: UnsafePointer<CChar>? = nil
        let rc: Int32 = "api.config.ConfigRpcService".withCString { servicePtr in
            "patch_config".withCString { methodPtr in
                payloadJson.withCString { payloadPtr in
                    fnRpc(servicePtr, methodPtr, nil, payloadPtr, &outResponse)
                }
            }
        }
        if let responsePtr = outResponse {
            fnFree(UnsafeMutablePointer(mutating: responsePtr))
        }
        if rc != 0 {
            throw EasyTierFfiError.ffiCallFailed(
                operation: "call_json_rpc(patch_config)",
                code: rc,
                message: readLastErrorMessageLocked()
            )
        }
    }

    private func resolveSymbol<T>(_ h: UnsafeMutableRawPointer, _ name: String, as type: T.Type) throws -> T {
        guard let sym = dlsym(h, name) else {
            throw EasyTierFfiError.missingSymbol(name)
        }
        return unsafeBitCast(sym, to: T.self)
    }

    private func retainInstancesLocked(_ instanceNames: [String]) -> Int32 {
        guard let fnRetain = fnRetainNetworkInstance else {
            return -1
        }
        if instanceNames.isEmpty {
            // Pass a valid non-null aligned stack pointer when length == 0 so Rust slice::from_raw_parts never sees NULL.
            var dummy: UnsafePointer<CChar>? = nil
            return withUnsafePointer(to: &dummy) { ptr in
                fnRetain(ptr, 0)
            }
        }

        let cStrings: [UnsafeMutablePointer<CChar>?] = instanceNames.map { strdup($0) }
        defer {
            for ptr in cStrings {
                if let ptr { free(ptr) }
            }
        }
        let constPtrs: [UnsafePointer<CChar>?] = cStrings.map { UnsafePointer($0) }
        return constPtrs.withUnsafeBufferPointer { bufPtr in
            fnRetain(bufPtr.baseAddress, UInt(bufPtr.count))
        }
    }

    private func readLastErrorMessageLocked() -> String {
        guard let fnErr = fnGetErrorMsg else { return "" }
        var outPtr: UnsafePointer<CChar>? = nil
        fnErr(&outPtr)
        guard let outPtr else { return "" }
        return String(cString: outPtr).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
