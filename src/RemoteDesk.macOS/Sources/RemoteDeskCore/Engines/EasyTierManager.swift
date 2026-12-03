import Foundation
import Darwin

public enum EasyTierManager {
    public static let coreExecutableName = "easytier-core"
    public static let cliExecutableName = "easytier-cli"
    public static let defaultRpcPortal = "127.0.0.1:15888"

    public static let connectionTypeSelf = "本机"
    public static let connectionTypeP2P = "直连 (P2P)"
    public static let connectionTypeRelay = "中继 (Relay)"
    public static let connectionTypeUnknown = "未知"

    private static let fallbackHostname = "remotedesk-node"
    private static let maxHostnameLength = 63

    public static func findCoreExecutable(selectedPath: String? = nil, managedPath: String? = nil) -> String? {
        if EngineManager.isExecutableFile(selectedPath) { return selectedPath }
        if EngineManager.isExecutableFile(managedPath) { return managedPath }

        let userManaged = AgentIpcConstants.getUserApplicationSupportDirectory()
            .appendingPathComponent("engines/easytier/\(coreExecutableName)").path
        let systemManaged = AgentIpcConstants.getSystemApplicationSupportDirectory()
            .appendingPathComponent("engines/easytier/\(coreExecutableName)").path

        let candidates: [String] = [
            systemManaged,
            userManaged,
            "/opt/homebrew/bin/\(coreExecutableName)",
            "/usr/local/bin/\(coreExecutableName)",
            "/usr/bin/\(coreExecutableName)",
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(coreExecutableName)").path,
        ]

        if let found = candidates.first(where: { EngineManager.isExecutableFile($0) }) {
            return found
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for rawDir in pathEnv.split(separator: ":") {
                let dir = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !dir.isEmpty else { continue }
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(coreExecutableName).path
                if EngineManager.isExecutableFile(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    public static func findCliExecutable(coreExecutablePath: String?) -> String? {
        guard let coreExecutablePath, !coreExecutablePath.isEmpty else { return nil }
        let dir = URL(fileURLWithPath: coreExecutablePath).deletingLastPathComponent()
        let cliPath = dir.appendingPathComponent(cliExecutableName).path
        return EngineManager.isExecutableFile(cliPath) ? cliPath : nil
    }

    public static func buildCoreArguments(config: EasyTierConfig, hostName: String? = nil) throws -> [String] {
        let validated = try EasyTierConfig.validate(config)
        var args: [String] = [
            "--network-name", validated.networkName,
            "--network-secret", validated.networkSecret,
        ]

        if validated.autoAssignIpv4 || (validated.virtualIpv4?.isEmpty ?? true) {
            args.append("-d")
        } else if let v4 = validated.virtualIpv4 {
            args.append("-i")
            args.append(v4)
        }

        for peerUrl in validated.getEffectivePeerUrls() {
            args.append("-p")
            args.append(peerUrl)
        }

        let effectiveHost = hostName ?? ProcessInfo.processInfo.hostName
        args.append("--hostname")
        args.append(sanitizeHostname(effectiveHost))
        args.append("--rpc-portal")
        args.append(defaultRpcPortal)
        return args
    }

    public static func pidFileURL(stateDirectory: URL? = nil) -> URL {
        (stateDirectory ?? ProcessSingletonGuard.defaultStateDirectoryURL())
            .appendingPathComponent("easytier.pid")
    }

    public static func lockFileURL(stateDirectory: URL? = nil) -> URL {
        (stateDirectory ?? ProcessSingletonGuard.defaultStateDirectoryURL())
            .appendingPathComponent("easytier.lock")
    }

    public static func runningEasyTierPids(
        stateDirectory: URL? = nil,
        matchPidFileByProcessName: Bool = true
    ) -> [pid_t] {
        ProcessSingletonGuard.collectActivePids(
            processName: coreExecutableName,
            pidFileURL: pidFileURL(stateDirectory: stateDirectory),
            matchPidFileByProcessName: matchPidFileByProcessName
        )
    }

    public static func isMeshRunning(stateDirectory: URL? = nil) -> Bool {
        !runningEasyTierPids(stateDirectory: stateDirectory).isEmpty
    }

    @discardableResult
    public static func startMesh(
        coreExecutable: String,
        config: EasyTierConfig,
        stateDirectory: URL? = nil,
        matchSystemProcessName: Bool = true
    ) throws -> Bool {
        guard EngineManager.isExecutableFile(coreExecutable) else {
            throw RemoteDeskError.notFound("找不到 EasyTier 核心程序（\(coreExecutableName)）。")
        }
        let args = try buildCoreArguments(config: config)
        let lockURL = lockFileURL(stateDirectory: stateDirectory)
        let pidURL = pidFileURL(stateDirectory: stateDirectory)

        return try ProcessSingletonGuard.withExclusiveLock(lockURL: lockURL) {
            let existingPids: [pid_t]
            if matchSystemProcessName {
                existingPids = runningEasyTierPids(stateDirectory: stateDirectory, matchPidFileByProcessName: true)
            } else if let recorded = ProcessSingletonGuard.readPidFile(at: pidURL),
                      ProcessSingletonGuard.isPidAlive(recorded) {
                existingPids = [recorded]
            } else {
                existingPids = []
            }

            if !existingPids.isEmpty {
                let recorded = ProcessSingletonGuard.readPidFile(at: pidURL)
                let keeper = (recorded != nil && existingPids.contains(recorded!)) ? recorded! : existingPids[0]
                let duplicates = existingPids.filter { $0 != keeper }
                if !duplicates.isEmpty {
                    ProcessSingletonGuard.terminatePids(duplicates, graceSeconds: 1.5)
                }
                ProcessSingletonGuard.writePidFile(keeper, to: pidURL)
                return true
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: coreExecutable)
            proc.currentDirectoryURL = URL(fileURLWithPath: coreExecutable).deletingLastPathComponent()
            proc.arguments = args
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            ProcessSingletonGuard.writePidFile(proc.processIdentifier, to: pidURL)
            return true
        }
    }

    @discardableResult
    public static func stopMesh(
        stateDirectory: URL? = nil,
        matchSystemProcessName: Bool = true
    ) -> Bool {
        let lockURL = lockFileURL(stateDirectory: stateDirectory)
        let pidURL = pidFileURL(stateDirectory: stateDirectory)

        return (try? ProcessSingletonGuard.withExclusiveLock(lockURL: lockURL) {
            var pids: [pid_t] = []
            if matchSystemProcessName {
                pids = runningEasyTierPids(stateDirectory: stateDirectory, matchPidFileByProcessName: false)
            } else if let recorded = ProcessSingletonGuard.readPidFile(at: pidURL),
                      ProcessSingletonGuard.isPidAlive(recorded) {
                pids = [recorded]
            }
            if !pids.isEmpty {
                ProcessSingletonGuard.terminatePids(pids, graceSeconds: 2.0)
            }
            ProcessSingletonGuard.removePidFile(at: pidURL)
            if matchSystemProcessName {
                return runningEasyTierPids(stateDirectory: stateDirectory).isEmpty
            }
            return true
        }) ?? false
    }

    public static func isCurrentProcessElevated() -> Bool {
        geteuid() == 0
    }

    public static func isRelayOnlyPeer(_ peer: EasyTierPeerInfo) -> Bool {
        if peer.isSelf || !peer.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return peer.hostname.localizedCaseInsensitiveContains("relay") ||
               peer.hostname.localizedCaseInsensitiveContains("server")
    }

    public static func queryStatus(coreExecutable: String?, config: EasyTierConfig) async -> EasyTierStatus {
        let resolvedCore = EngineManager.isExecutableFile(coreExecutable) ? coreExecutable : nil
        let installed = resolvedCore != nil
        let running = isMeshRunning()
        let netName = config.networkName.trimmingCharacters(in: .whitespacesAndNewlines)
        let networkName = netName.isEmpty ? nil : netName
        let pUrl = config.peerUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let peerUrl = pUrl.isEmpty ? nil : pUrl

        if !installed && !running {
            return EasyTierStatus(
                installed: false,
                running: false,
                coreExecutablePath: nil,
                virtualIpv4: nil,
                networkName: networkName,
                peerUrl: peerUrl,
                peers: [],
                detailMessage: "尚未安装 EasyTier 引擎"
            )
        }

        if !running {
            return EasyTierStatus(
                installed: installed,
                running: false,
                coreExecutablePath: resolvedCore,
                virtualIpv4: nil,
                networkName: networkName,
                peerUrl: peerUrl,
                peers: [],
                detailMessage: "EasyTier 组网未启动"
            )
        }

        guard let cliPath = findCliExecutable(coreExecutablePath: resolvedCore) else {
            return EasyTierStatus(
                installed: installed,
                running: true,
                coreExecutablePath: resolvedCore,
                virtualIpv4: nil,
                networkName: networkName,
                peerUrl: peerUrl,
                peers: [],
                detailMessage: "EasyTier 运行中（未找到 easytier-cli，无法读取节点列表）"
            )
        }

        guard let stdout = runCliQuery(cliPath: cliPath), !stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return EasyTierStatus(
                installed: installed,
                running: true,
                coreExecutablePath: resolvedCore,
                virtualIpv4: nil,
                networkName: networkName,
                peerUrl: peerUrl,
                peers: [],
                detailMessage: "EasyTier 运行中，正在等待节点同步..."
            )
        }

        let peers = parsePeersJson(stdout)
        let localIpv4 = tryExtractLocalIpv4(peers)
        let remotePeerCount = peers.filter { !$0.isSelf }.count
        let needsElevation = localIpv4 == nil && !isCurrentProcessElevated()

        let detail: String
        if let localIpv4 {
            if remotePeerCount == 0 && peerUrl != nil {
                detail = "虚拟网卡就绪（本机 \(localIpv4)），但暂未连上中继或远端节点，请检查网络/代理或等待 WS 备用通道重连"
            } else {
                detail = "已连接虚拟网段（本机 \(localIpv4)，共 \(peers.count) 个节点）"
            }
        } else if needsElevation {
            detail = "EasyTier 运行中但未能分配虚拟 IP：macOS 创建 utun 虚拟网卡需要管理员权限，请启用后台 LaunchDaemon 守护服务。"
        } else if !peers.isEmpty {
            detail = "EasyTier 运行中（发现 \(peers.count) 个节点，正在等待虚拟 IP 就绪）"
        } else {
            detail = "EasyTier 运行中，等待节点加入"
        }

        return EasyTierStatus(
            installed: installed,
            running: true,
            coreExecutablePath: resolvedCore,
            virtualIpv4: localIpv4,
            networkName: networkName,
            peerUrl: peerUrl,
            peers: peers,
            detailMessage: detail,
            needsElevationWarning: needsElevation
        )
    }

    public static func parsePeersJson(_ json: String) -> [EasyTierPeerInfo] {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let items: [[String: Any]]
        if let arr = parsed as? [[String: Any]] {
            items = arr
        } else if let obj = parsed as? [String: Any], let arr = obj["peers"] as? [[String: Any]] {
            items = arr
        } else {
            return []
        }

        var peers: [EasyTierPeerInfo] = []
        for item in items {
            let hostname = normalizeDashString(
                (item["hostname"] as? String) ??
                (item["host_name"] as? String) ??
                (item["name"] as? String)
            )
            let rawIpv4 = normalizeDashString(
                (item["ipv4"] as? String) ??
                (item["virtual_ipv4"] as? String) ??
                (item["virtualIpv4"] as? String)
            )
            let virtualIpv4 = stripCidrSuffix(rawIpv4)
            let (connectionType, isSelf) = parseConnectionType(item)
            let latencyMs = parseLatencyMs(item)
            let proto = normalizeDashString(
                (item["tunnel_proto"] as? String) ??
                (item["protocol"] as? String) ??
                (item["proto"] as? String)
            )
            peers.append(EasyTierPeerInfo(
                hostname: hostname,
                virtualIpv4: virtualIpv4,
                connectionType: connectionType,
                latencyMs: latencyMs,
                protocolName: proto,
                isSelf: isSelf
            ))
        }
        return peers
    }

    public static func tryExtractLocalIpv4(_ peers: [EasyTierPeerInfo]) -> String? {
        for peer in peers where peer.isSelf {
            let ip = stripCidrSuffix(normalizeDashString(peer.virtualIpv4))
            if !ip.isEmpty { return ip }
        }
        return nil
    }

    public static func sanitizeHostname(_ rawHostname: String?) -> String {
        guard let rawHostname, !rawHostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fallbackHostname
        }
        var out = ""
        var prevDash = false
        for ch in rawHostname.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let ascii = ch.asciiValue,
               (ascii >= 0x30 && ascii <= 0x39) || (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A) || ch == "_" || ch == "." {
                out.append(ch)
                prevDash = false
            } else if ch == "-" || ch.isWhitespace {
                if !out.isEmpty && !prevDash {
                    out.append("-")
                    prevDash = true
                }
            }
            if out.count >= maxHostnameLength { break }
        }
        let cleaned = out.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if cleaned.isEmpty || cleaned.first == "-" {
            return fallbackHostname
        }
        return cleaned
    }

    // MARK: - Private Parsing Helpers

    private static func runCliQuery(cliPath: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.currentDirectoryURL = URL(fileURLWithPath: cliPath).deletingLastPathComponent()
        proc.arguments = ["-p", defaultRpcPortal, "-o", "json", "peer"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        do {
            try proc.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(2.0)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    private static func parseConnectionType(_ item: [String: Any]) -> (String, Bool) {
        if let isSelf = item["is_self"] as? Bool, isSelf {
            return (connectionTypeSelf, true)
        }
        if let costStr = item["cost"] as? String {
            return classifyCostString(costStr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let costNum = item["cost"] as? Int {
            switch costNum {
            case 0: return (connectionTypeSelf, true)
            case 1: return (connectionTypeP2P, false)
            case let x where x > 1: return (connectionTypeRelay, false)
            default: return (connectionTypeUnknown, false)
            }
        }
        if let fallback = (item["connection_type"] as? String) ?? (item["type"] as? String) {
            return classifyCostString(fallback.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (connectionTypeUnknown, false)
    }

    private static func classifyCostString(_ text: String) -> (String, Bool) {
        if text.isEmpty || text == "-" { return (connectionTypeUnknown, false) }
        if text.caseInsensitiveCompare("local") == .orderedSame ||
           text.caseInsensitiveCompare("self") == .orderedSame ||
           text == connectionTypeSelf {
            return (connectionTypeSelf, true)
        }
        if text.localizedCaseInsensitiveContains("p2p") ||
           text.localizedCaseInsensitiveContains("direct") ||
           text.contains("直连") {
            return (connectionTypeP2P, false)
        }
        if text.localizedCaseInsensitiveContains("relay") ||
           text.contains("中继") {
            return (connectionTypeRelay, false)
        }
        if let n = Int(text) {
            switch n {
            case 0: return (connectionTypeSelf, true)
            case 1: return (connectionTypeP2P, false)
            case let x where x > 1: return (connectionTypeRelay, false)
            default: return (connectionTypeUnknown, false)
            }
        }
        return (connectionTypeUnknown, false)
    }

    private static func parseLatencyMs(_ item: [String: Any]) -> Double? {
        for key in ["lat_ms", "latency_ms", "latencyMs"] {
            guard let val = item[key] else { continue }
            if let num = val as? Double, num.isFinite && num >= 0 {
                return num
            }
            if let num = val as? Int, num >= 0 {
                return Double(num)
            }
            if let str = val as? String {
                var raw = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty || raw == "-" { return nil }
                if raw.lowercased().hasSuffix("ms") {
                    raw = String(raw.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let parsed = Double(raw), parsed.isFinite && parsed >= 0 {
                    return parsed
                }
                return nil
            }
        }
        return nil
    }

    private static func normalizeDashString(_ value: String?) -> String {
        guard let value else { return "" }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "-" ? "" : trimmed
    }

    private static func stripCidrSuffix(_ ipv4: String) -> String {
        guard !ipv4.isEmpty else { return "" }
        if let slash = ipv4.firstIndex(of: "/") {
            return String(ipv4[..<slash]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ipv4
    }
}
