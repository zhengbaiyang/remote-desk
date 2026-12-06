import Foundation
import Darwin

public enum AgentIpcCommand: String, Codable, CaseIterable, Sendable {
    case getStatus = "get_status"
    case applyConfig = "apply_config"
    case startEasyTier = "start_easytier"
    case stopEasyTier = "stop_easytier"
    case startSunshine = "start_sunshine"
    case stopSunshine = "stop_sunshine"
    case setSecurityPin = "set_security_pin"
    case submitLocalPin = "submit_local_pin"
    case getSunshineCreds = "get_sunshine_creds"
    case setControllingState = "set_controlling_state"
    case resetSessionLocks = "reset_session_locks"
    case stopSelf = "stop_self"
}

public protocol AgentIpcProtocol: Sendable {
    func tryGetStatus(socketPathOverride: String?) async -> AgentRuntimeStatus?
    func applyConfig(_ payload: AgentApplyConfigPayload, socketPathOverride: String?) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?)
    func startEasyTier(socketPathOverride: String?) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?)
    func stopEasyTier(socketPathOverride: String?) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?)
    func startSunshine(socketPathOverride: String?) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?)
    func stopSunshine(socketPathOverride: String?) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?)
    func setSecurityPin(required: Bool, newPin: String?, socketPathOverride: String?) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?)
    func submitLocalPin(pin: String, clientName: String, socketPathOverride: String?) async -> (ok: Bool, message: String)
    func tryGetSunshineCredentials(socketPathOverride: String?) async -> AgentSunshineCredsDto?
    func trySetControllingState(isControlling: Bool, socketPathOverride: String?) async -> Bool
    func tryRequestServiceStop(socketPathOverride: String?) async -> Bool
}

/// Unix domain socket JSON IPC client used by `RemoteDeskApp` and `remotedesk-agent` CLI.
public final class AgentIpcClient: AgentIpcProtocol, @unchecked Sendable {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init() {}

    public func tryGetStatus(socketPathOverride: String? = nil) async -> AgentRuntimeStatus? {
        let resp = await send(AgentIpcRequest(command: AgentIpcCommand.getStatus.rawValue), socketPathOverride: socketPathOverride)
        guard resp.ok, let json = resp.payloadJson, let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(AgentRuntimeStatus.self, from: data)
    }

    public func applyConfig(
        _ payload: AgentApplyConfigPayload,
        socketPathOverride: String? = nil
    ) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        let payloadJson = (try? encoder.encode(payload)).flatMap { String(data: $0, encoding: .utf8) }
        return await sendAndParseStatus(command: .applyConfig, payloadJson: payloadJson, socketPathOverride: socketPathOverride)
    }

    public func startEasyTier(socketPathOverride: String? = nil) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        await sendAndParseStatus(command: .startEasyTier, payloadJson: nil, socketPathOverride: socketPathOverride)
    }

    public func stopEasyTier(socketPathOverride: String? = nil) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        await sendAndParseStatus(command: .stopEasyTier, payloadJson: nil, socketPathOverride: socketPathOverride)
    }

    public func startSunshine(socketPathOverride: String? = nil) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        await sendAndParseStatus(command: .startSunshine, payloadJson: nil, socketPathOverride: socketPathOverride)
    }

    public func stopSunshine(socketPathOverride: String? = nil) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        await sendAndParseStatus(command: .stopSunshine, payloadJson: nil, socketPathOverride: socketPathOverride)
    }

    public func setSecurityPin(
        required: Bool,
        newPin: String?,
        socketPathOverride: String? = nil
    ) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        let payload = AgentSetSecurityPinPayload(required: required, newPin: newPin)
        let payloadJson = (try? encoder.encode(payload)).flatMap { String(data: $0, encoding: .utf8) }
        return await sendAndParseStatus(command: .setSecurityPin, payloadJson: payloadJson, socketPathOverride: socketPathOverride)
    }

    public func submitLocalPin(
        pin: String,
        clientName: String,
        socketPathOverride: String? = nil
    ) async -> (ok: Bool, message: String) {
        let payload = AgentSubmitLocalPinPayload(pin: pin, clientName: clientName)
        let payloadJson = (try? encoder.encode(payload)).flatMap { String(data: $0, encoding: .utf8) }
        let resp = await send(
            AgentIpcRequest(command: AgentIpcCommand.submitLocalPin.rawValue, payloadJson: payloadJson),
            timeoutSeconds: 18,
            socketPathOverride: socketPathOverride
        )
        return resp.ok
            ? (true, resp.payloadJson ?? "Sunshine 已完成配对。")
            : (false, resp.error ?? "本地配对失败。")
    }

    public func tryGetSunshineCredentials(socketPathOverride: String? = nil) async -> AgentSunshineCredsDto? {
        let resp = await send(AgentIpcRequest(command: AgentIpcCommand.getSunshineCreds.rawValue), socketPathOverride: socketPathOverride)
        guard resp.ok, let json = resp.payloadJson, let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(AgentSunshineCredsDto.self, from: data)
    }

    public func trySetControllingState(isControlling: Bool, socketPathOverride: String? = nil) async -> Bool {
        await trySetControllingState(
            isControlling: isControlling,
            ownerPid: isControlling ? Int32(getpid()) : nil,
            leaseTtlSeconds: isControlling ? PeerSessionLeaseTracker.defaultLeaseTtlSeconds : nil,
            sessionId: nil,
            socketPathOverride: socketPathOverride
        )
    }

    public func trySetControllingState(
        isControlling: Bool,
        ownerPid: Int32?,
        leaseTtlSeconds: Int64?,
        sessionId: String?,
        socketPathOverride: String? = nil
    ) async -> Bool {
        let payload = AgentSetControllingStatePayload(
            isControlling: isControlling,
            ownerPid: ownerPid,
            leaseTtlSeconds: leaseTtlSeconds,
            sessionId: sessionId
        )
        let payloadJson = (try? encoder.encode(payload)).flatMap { String(data: $0, encoding: .utf8) }
        let resp = await send(
            AgentIpcRequest(command: AgentIpcCommand.setControllingState.rawValue, payloadJson: payloadJson),
            socketPathOverride: socketPathOverride
        )
        return resp.ok
    }

    public func tryResetSessionLocks(socketPathOverride: String? = nil) async -> Bool {
        let resp = await send(
            AgentIpcRequest(command: AgentIpcCommand.resetSessionLocks.rawValue),
            socketPathOverride: socketPathOverride
        )
        return resp.ok
    }

    public func tryRequestServiceStop(socketPathOverride: String? = nil) async -> Bool {
        let resp = await send(AgentIpcRequest(command: AgentIpcCommand.stopSelf.rawValue), socketPathOverride: socketPathOverride)
        return resp.ok
    }

    public func send(
        _ request: AgentIpcRequest,
        timeoutSeconds: Int = 5,
        socketPathOverride: String? = nil
    ) async -> AgentIpcResponse {
        let candidates = resolveCandidateSocketPaths(socketPathOverride: socketPathOverride)
        if candidates.isEmpty {
            return AgentIpcResponse(ok: false, error: "后台守护服务未运行或未找到 IPC 套接字。")
        }

        var lastFailure: AgentIpcResponse? = nil
        for path in candidates {
            let (connected, response) = await Task.detached { [encoder, decoder] in
                Self.sendSync(socketPath: path, request: request, timeoutSeconds: timeoutSeconds, encoder: encoder, decoder: decoder)
            }.value
            if connected {
                return response
            }
            lastFailure = response
        }

        return lastFailure ?? AgentIpcResponse(ok: false, error: "后台守护服务未运行或未找到 IPC 套接字。")
    }

    private func sendAndParseStatus(
        command: AgentIpcCommand,
        payloadJson: String?,
        socketPathOverride: String?
    ) async -> (ok: Bool, status: AgentRuntimeStatus?, error: String?) {
        let resp = await send(AgentIpcRequest(command: command.rawValue, payloadJson: payloadJson), socketPathOverride: socketPathOverride)
        guard resp.ok else {
            return (false, nil, resp.error ?? "守护服务操作失败。")
        }
        guard let json = resp.payloadJson, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (true, nil, nil)
        }
        guard let data = json.data(using: .utf8),
              let status = try? decoder.decode(AgentRuntimeStatus.self, from: data) else {
            return (false, nil, "守护服务返回了无效的状态 JSON，请重启后台守护服务。")
        }
        return (true, status, nil)
    }

    private func resolveCandidateSocketPaths(socketPathOverride: String?) -> [String] {
        if let override = socketPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return [override]
        }
        let fm = FileManager.default
        var candidates: [String] = []
        let sys = AgentIpcConstants.getAgentSocketPath(isSystemService: true)
        if fm.fileExists(atPath: sys) { candidates.append(sys) }
        let user = AgentIpcConstants.getAgentSocketPath(isSystemService: false)
        if fm.fileExists(atPath: user) { candidates.append(user) }
        return candidates
    }

    private static func sendSync(
        socketPath: String,
        request: AgentIpcRequest,
        timeoutSeconds: Int,
        encoder: JSONEncoder,
        decoder: JSONDecoder
    ) -> (connected: Bool, response: AgentIpcResponse) {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return (false, AgentIpcResponse(ok: false, error: "创建 IPC 套接字失败。"))
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: max(1, timeoutSeconds), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            return (false, AgentIpcResponse(ok: false, error: "IPC 套接字路径过长。"))
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            for i in 0..<pathBytes.count {
                rawPtr[i] = pathBytes[i]
            }
            rawPtr[pathBytes.count] = 0
        }

        let connectRc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRc == 0 else {
            return (false, AgentIpcResponse(ok: false, error: "无法连接后台守护服务（errno \(errno)）。"))
        }

        guard var reqData = try? encoder.encode(request) else {
            return (true, AgentIpcResponse(ok: false, error: "序列化 IPC 请求失败。"))
        }
        reqData.append(0x0A) // newline delimiter

        reqData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < reqData.count {
                let n = Darwin.send(fd, base.advanced(by: sent), reqData.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }

        var respData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n > 0 {
                respData.append(contentsOf: buf[0..<n])
                if respData.count > 4 * 1024 * 1024 { break }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        guard !respData.isEmpty else {
            return (true, AgentIpcResponse(ok: false, error: "守护服务未返回有效响应。"))
        }

        if let parsed = try? decoder.decode(AgentIpcResponse.self, from: respData) {
            return (true, parsed)
        }
        return (true, AgentIpcResponse(ok: false, error: "守护服务响应格式异常，请稍后重试或重启守护服务。"))
    }
}

/// Reusable Unix domain socket JSON IPC server for `macos-agent` daemon and unit tests.
public final class AgentIpcServer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (AgentIpcRequest) async -> AgentIpcResponse

    public let socketPath: String
    private let handler: RequestHandler
    private let stateLock = NSLock()
    private var listenFd: Int32 = -1
    private var isRunning = false
    private let acceptQueue = DispatchQueue(label: "com.remotedesk.agentipc.accept", qos: .userInitiated)

    public init(socketPath: String, handler: @escaping RequestHandler) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start(socketPermissions: mode_t = 0o660) throws {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return
        }

        let dir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            stateLock.unlock()
            throw RemoteDeskError.ioError("创建 Unix IPC 监听套接字失败（errno \(errno)）。")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            stateLock.unlock()
            throw RemoteDeskError.validationError("Unix IPC 套接字路径过长：\(socketPath)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            for i in 0..<pathBytes.count { rawPtr[i] = pathBytes[i] }
            rawPtr[pathBytes.count] = 0
        }

        let bindRc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRc == 0 else {
            let err = errno
            Darwin.close(fd)
            stateLock.unlock()
            throw RemoteDeskError.ioError("绑定 Unix IPC 套接字失败（errno \(err)）。")
        }

        _ = chmod(socketPath, socketPermissions)

        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            stateLock.unlock()
            throw RemoteDeskError.ioError("监听 Unix IPC 套接字失败（errno \(err)）。")
        }

        listenFd = fd
        isRunning = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFd: fd)
        }
    }

    public func stop() {
        stateLock.lock()
        let fd = listenFd
        listenFd = -1
        isRunning = false
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        try? FileManager.default.removeItem(atPath: socketPath)
    }

    private func acceptLoop(listenFd: Int32) {
        while true {
            let clientFd = Darwin.accept(listenFd, nil, nil)
            if clientFd < 0 {
                stateLock.lock()
                let running = isRunning
                stateLock.unlock()
                if !running { break }
                if errno == EINTR { continue }
                break
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 20, tv_usec: 0)
            setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            Task.detached { [weak self] in
                defer { Darwin.close(clientFd) }
                await self?.handleClient(fd: clientFd)
            }
        }
    }

    private func handleClient(fd: Int32) async {
        var reqData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while reqData.count < 1024 * 1024 {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n > 0 {
                reqData.append(contentsOf: buf[0..<n])
                if reqData.contains(0x0A) { break }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        let response: AgentIpcResponse
        if let lineEnd = reqData.firstIndex(of: 0x0A) {
            let lineData = reqData.prefix(upTo: lineEnd)
            if let req = try? JSONDecoder().decode(AgentIpcRequest.self, from: lineData) {
                response = await handler(req)
            } else {
                response = AgentIpcResponse(ok: false, error: "无效的 IPC 请求 JSON。")
            }
        } else if !reqData.isEmpty, let req = try? JSONDecoder().decode(AgentIpcRequest.self, from: reqData) {
            response = await handler(req)
        } else {
            response = AgentIpcResponse(ok: false, error: "IPC 请求为空。")
        }

        let respData = (try? JSONEncoder().encode(response)) ?? Data("{\"ok\":false}".utf8)
        respData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < respData.count {
                let n = Darwin.send(fd, base.advanced(by: sent), respData.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
