import Foundation
import CryptoKit
import Darwin

public struct AgentPeerServerState: Equatable, Sendable {
    public var deviceKey: String
    public var hostname: String
    public var sunshineReady: Bool
    public var sunshinePort: Int
    public var agentAuthKey: String?
    public var securityPinRequired: Bool
    public var securityPinSalt: String?
    public var securityPinHash: String?
    public var agentVersion: String?

    public init(
        deviceKey: String,
        hostname: String,
        sunshineReady: Bool,
        sunshinePort: Int = 47989,
        agentAuthKey: String?,
        securityPinRequired: Bool = false,
        securityPinSalt: String? = nil,
        securityPinHash: String? = nil,
        agentVersion: String? = AgentIpcConstants.agentVersion
    ) {
        self.deviceKey = deviceKey
        self.hostname = hostname
        self.sunshineReady = sunshineReady
        self.sunshinePort = sunshinePort
        self.agentAuthKey = agentAuthKey
        self.securityPinRequired = securityPinRequired
        self.securityPinSalt = securityPinSalt
        self.securityPinHash = securityPinHash
        self.agentVersion = agentVersion
    }
}

public struct AgentPeerFeatureHandlers: Sendable {
    public var getClipboard: (@Sendable () async -> AgentClipboardDto)?
    public var setClipboard: (@Sendable (AgentClipboardSetRequestDto) async -> AgentClipboardSetResponseDto)?
    public var resolveUploadDirectory: (@Sendable () async -> URL)?
    public var getDisplayState: (@Sendable () async -> AgentDisplayStateDto)?
    public var applyDisplayMode: (@Sendable (AgentDisplayApplyRequestDto) async -> AgentDisplayApplyResultDto)?
    public var restoreDisplayMode: (@Sendable () async -> AgentDisplayApplyResultDto)?
    public var setPrivacyScreen: (@Sendable (Bool) async -> AgentPrivacyResultDto)?
    public var executePowerAction: (@Sendable (String) async -> AgentPowerResultDto)?
    public var onSessionEnded: (@Sendable (String) async -> Void)?

    public init(
        getClipboard: (@Sendable () async -> AgentClipboardDto)? = nil,
        setClipboard: (@Sendable (AgentClipboardSetRequestDto) async -> AgentClipboardSetResponseDto)? = nil,
        resolveUploadDirectory: (@Sendable () async -> URL)? = nil,
        getDisplayState: (@Sendable () async -> AgentDisplayStateDto)? = nil,
        applyDisplayMode: (@Sendable (AgentDisplayApplyRequestDto) async -> AgentDisplayApplyResultDto)? = nil,
        restoreDisplayMode: (@Sendable () async -> AgentDisplayApplyResultDto)? = nil,
        setPrivacyScreen: (@Sendable (Bool) async -> AgentPrivacyResultDto)? = nil,
        executePowerAction: (@Sendable (String) async -> AgentPowerResultDto)? = nil,
        onSessionEnded: (@Sendable (String) async -> Void)? = nil
    ) {
        self.getClipboard = getClipboard
        self.setClipboard = setClipboard
        self.resolveUploadDirectory = resolveUploadDirectory
        self.getDisplayState = getDisplayState
        self.applyDisplayMode = applyDisplayMode
        self.restoreDisplayMode = restoreDisplayMode
        self.setPrivacyScreen = setPrivacyScreen
        self.executePowerAction = executePowerAction
        self.onSessionEnded = onSessionEnded
    }
}

public typealias AgentSubmitPinHandler = @Sendable (_ pin: String, _ clientName: String, _ remoteIp: String?) async -> (success: Bool, message: String, errorCode: String?)

/// Lightweight HTTP/1.1 TCP server implementing all `/agent/v1/*` endpoints with HMAC-SHA256
/// verification, replay protection, and streaming file upload (<= 200MB) with SHA-256 check.
public final class AgentPeerServer: @unchecked Sendable {
    private static let maxHeaderBytes = 8192
    private static let maxBodyBytes = 32 * 1024
    private static let maxClipboardBodyBytes = 12 * 1024 * 1024
    private static let maxUploadBytes: Int64 = 200 * 1024 * 1024

    private let getState: @Sendable () -> AgentPeerServerState
    private let submitPinCallback: AgentSubmitPinHandler
    private let featureHandlers: AgentPeerFeatureHandlers
    public let sessionTracker: PeerSessionLeaseTracker
    private let hmacAuth = AgentHmacAuth()

    private let stateLock = NSLock()
    private var listenFd: Int32 = -1
    private var _boundPort: Int = 0
    private var isRunning = false
    private let acceptQueue = DispatchQueue(label: "com.remotedesk.agentpeerserver.accept", qos: .userInitiated)

    public var boundPort: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _boundPort
    }

    public init(
        getState: @escaping @Sendable () -> AgentPeerServerState,
        submitPinCallback: @escaping AgentSubmitPinHandler,
        featureHandlers: AgentPeerFeatureHandlers = AgentPeerFeatureHandlers(),
        sessionTracker: PeerSessionLeaseTracker = PeerSessionLeaseTracker()
    ) {
        self.getState = getState
        self.submitPinCallback = submitPinCallback
        self.featureHandlers = featureHandlers
        self.sessionTracker = sessionTracker
    }

    deinit {
        stop()
    }

    public func start(bindHost: String = "0.0.0.0", port: Int = AgentIpcConstants.defaultAgentPort) throws {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return
        }

        let isIPv6 = bindHost.contains(":")
        let fd = Darwin.socket(isIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            stateLock.unlock()
            throw RemoteDeskError.networkError("创建 AgentPeerServer TCP 套接字失败（errno \(errno)）。")
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        let bindResult: Int32
        if isIPv6 {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = UInt16(port).bigEndian
            _ = bindHost.withCString { inet_pton(AF_INET6, $0, &addr.sin6_addr) }
            bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(port).bigEndian
            if bindHost == "0.0.0.0" {
                addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
            } else {
                _ = bindHost.withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
            }
            bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            stateLock.unlock()
            throw RemoteDeskError.networkError("绑定端口 \(bindHost):\(port) 失败（errno \(err)）。")
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            stateLock.unlock()
            throw RemoteDeskError.networkError("监听端口 \(port) 失败（errno \(err)）。")
        }

        // Retrieve actual bound port (crucial when port == 0).
        var actualPort = port
        if isIPv6 {
            var sin6 = sockaddr_in6()
            var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
            if withUnsafeMutablePointer(to: &sin6, {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(fd, $0, &len)
                }
            }) == 0 {
                actualPort = Int(UInt16(bigEndian: sin6.sin6_port))
            }
        } else {
            var sin = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            if withUnsafeMutablePointer(to: &sin, {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(fd, $0, &len)
                }
            }) == 0 {
                actualPort = Int(UInt16(bigEndian: sin.sin_port))
            }
        }

        listenFd = fd
        _boundPort = actualPort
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
        _boundPort = 0
        isRunning = false
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    private func acceptLoop(listenFd: Int32) {
        while true {
            var clientAddr = sockaddr_storage()
            var clientLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFd, $0, &clientLen)
                }
            }

            if clientFd < 0 {
                stateLock.lock()
                let stillRunning = isRunning
                stateLock.unlock()
                if !stillRunning { break }
                if errno == EINTR { continue }
                break
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 120, tv_usec: 0)
            setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            let remoteIp = extractIpString(from: &clientAddr)
            Task.detached { [weak self] in
                defer { Darwin.close(clientFd) }
                await self?.handleConnection(fd: clientFd, remoteIp: remoteIp)
            }
        }
    }

    private func handleConnection(fd: Int32, remoteIp: String?) async {
        let reader = SocketBufferedReader(fd: fd)
        guard let headerData = reader.readUntilCRLFCRLF(maxBytes: Self.maxHeaderBytes), !headerData.isEmpty,
              let headerText = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .ascii) else {
            return
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: ErrorPayload(error: "BAD_REQUEST", message: "无效的 HTTP 请求。"))
            return
        }

        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: ErrorPayload(error: "BAD_REQUEST", message: "请求行格式无效。"))
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path: String
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
        } else {
            path = rawTarget
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let state = getState()
        guard let authKey = state.agentAuthKey, !authKey.isEmpty else {
            writeJsonResponse(fd: fd, status: 401, reason: "Unauthorized", payload: ErrorPayload(error: "AGENT_UNCONFIGURED", message: "被控节点尚未绑定同账号认证密钥。"))
            return
        }

        if method == "POST" && path == "/agent/v1/files/upload" {
            await handleFileUpload(fd: fd, reader: reader, headers: headers, authKey: authKey, path: path)
            return
        }

        let maxAllowedBody = (method == "POST" && path == "/agent/v1/clipboard")
            ? Self.maxClipboardBodyBytes
            : Self.maxBodyBytes

        var contentLength = 0
        if let rawLen = headers["content-length"] {
            guard let parsedLen = Int(rawLen), parsedLen >= 0, parsedLen <= maxAllowedBody else {
                writeJsonResponse(fd: fd, status: 413, reason: "Payload Too Large", payload: ErrorPayload(error: "PAYLOAD_TOO_LARGE", message: "请求体过大或长度无效。"))
                return
            }
            contentLength = parsedLen
        }

        let body: Data
        if contentLength > 0 {
            guard let exact = reader.readExact(count: contentLength) else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: ErrorPayload(error: "INCOMPLETE_BODY", message: "请求体读取不完整。"))
                return
            }
            body = exact
        } else {
            body = Data()
        }

        guard verifyHeaders(headers: headers, authKey: authKey, method: method, path: path, bodyHashHex: nil, body: body) else {
            writeJsonResponse(fd: fd, status: 401, reason: "Unauthorized", payload: ErrorPayload(error: "INVALID_SIGNATURE", message: "同账号签名校验失败或已过期。"))
            return
        }

        let decoder = JSONDecoder()

        if method == "GET" && path == "/agent/v1/info" {
            let snap = sessionTracker.getSnapshot()
            let info = AgentPeerInfoDto(
                deviceKey: state.deviceKey,
                hostname: state.hostname,
                sunshineReady: state.sunshineReady,
                sunshinePort: state.sunshinePort,
                securityPinRequired: state.securityPinRequired,
                agentVersion: state.agentVersion ?? AgentIpcConstants.agentVersion,
                isBeingControlled: snap.isBeingControlled,
                isControllingOther: snap.isControllingOther,
                controlledByName: snap.controlledByName
            )
            writeJsonResponse(fd: fd, status: 200, reason: "OK", payload: info)
            return
        }

        if method == "POST" && path == "/agent/v1/session/claim" {
            guard let req = try? decoder.decode(AgentSessionClaimRequestDto.self, from: body),
                  !req.sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentSessionClaimResponseDto(ok: false, error: "INVALID_SESSION", message: "远控会话标识无效。"))
                return
            }
            let decision = sessionTracker.tryClaim(
                sessionId: req.sessionId,
                controllerDeviceKey: req.controllerDeviceKey,
                controllerName: req.controllerName
            )
            writeJsonResponse(
                fd: fd,
                status: decision.ok ? 200 : 409,
                reason: decision.ok ? "OK" : "Conflict",
                payload: AgentSessionClaimResponseDto(ok: decision.ok, error: decision.errorCode, message: decision.message)
            )
            return
        }

        if method == "POST" && path == "/agent/v1/session/release" {
            var releasedSessionId: String? = nil
            if let req = try? decoder.decode(AgentSessionReleaseRequestDto.self, from: body) {
                let sid = req.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
                if sessionTracker.release(sessionId: sid) {
                    releasedSessionId = sid
                }
            }
            if let releasedSessionId, !sessionTracker.getSnapshot().isBeingControlled {
                if let onEnded = featureHandlers.onSessionEnded {
                    await onEnded(releasedSessionId)
                } else {
                    if let setPrivacy = featureHandlers.setPrivacyScreen {
                        _ = await setPrivacy(false)
                    }
                    if let restoreDisplay = featureHandlers.restoreDisplayMode {
                        _ = await restoreDisplay()
                    }
                }
            }
            writeJsonResponse(fd: fd, status: 200, reason: "OK", payload: AgentSessionClaimResponseDto(ok: true, error: nil, message: "已释放远控会话。"))
            return
        }

        if method == "POST" && path == "/agent/v1/pair" {
            let snap = sessionTracker.getSnapshot()
            if snap.isControllingOther {
                writeJsonResponse(fd: fd, status: 409, reason: "Conflict", payload: AgentPairResponseDto(ok: false, error: "HOST_IS_CONTROLLING", message: "目标设备当前正在远控其他设备，暂不可被远控。"))
                return
            }
            if snap.isBeingControlled {
                writeJsonResponse(fd: fd, status: 409, reason: "Conflict", payload: AgentPairResponseDto(ok: false, error: "HOST_BEING_CONTROLLED", message: "目标设备当前正被「\(snap.controlledByName ?? "其他设备")」远控，暂不可配对或连接。"))
                return
            }

            guard let pairReq = try? decoder.decode(AgentPairRequestDto.self, from: body) else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentPairResponseDto(ok: false, error: "INVALID_PIN", message: "PIN 码必须为 4 位数字。"))
                return
            }
            let trimmedPin = pairReq.pin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedPin.count == 4 && trimmedPin.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentPairResponseDto(ok: false, error: "INVALID_PIN", message: "PIN 码必须为 4 位数字。"))
                return
            }

            if state.securityPinRequired {
                guard let providedSecPin = pairReq.securityPin, !providedSecPin.isEmpty else {
                    writeJsonResponse(fd: fd, status: 403, reason: "Forbidden", payload: AgentPairResponseDto(ok: false, error: "SECURITY_PIN_REQUIRED", message: "目标电脑已开启独立安全密码验证，请输入安全密码。"))
                    return
                }
                guard SecurityPinHasher.verifyPin(providedSecPin, saltHex: state.securityPinSalt, expectedHashHex: state.securityPinHash) else {
                    writeJsonResponse(fd: fd, status: 403, reason: "Forbidden", payload: AgentPairResponseDto(ok: false, error: "INVALID_SECURITY_PIN", message: "独立安全密码错误，请核对后重试。"))
                    return
                }
            }

            let (ok, msg, errCode) = await submitPinCallback(trimmedPin, pairReq.clientName, remoteIp)
            if ok {
                writeJsonResponse(fd: fd, status: 200, reason: "OK", payload: AgentPairResponseDto(ok: true, error: nil, message: msg))
            } else {
                writeJsonResponse(fd: fd, status: 502, reason: "Bad Gateway", payload: AgentPairResponseDto(ok: false, error: errCode ?? "SUNSHINE_PAIR_FAILED", message: msg))
            }
            return
        }

        if method == "GET" && path == "/agent/v1/clipboard" {
            guard let handler = featureHandlers.getClipboard else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: ErrorPayload(error: "NOT_IMPLEMENTED", message: "当前节点未启用剪贴板协同。"))
                return
            }
            let clip = await handler()
            writeJsonResponse(fd: fd, status: 200, reason: "OK", payload: clip)
            return
        }

        if method == "POST" && path == "/agent/v1/clipboard" {
            guard let handler = featureHandlers.setClipboard else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: AgentClipboardSetResponseDto(ok: false, error: "NOT_IMPLEMENTED", message: "当前节点未启用剪贴板协同。"))
                return
            }
            guard let clipReq = try? decoder.decode(AgentClipboardSetRequestDto.self, from: body),
                  clipReq.kind == "text" || clipReq.kind == "image" else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentClipboardSetResponseDto(ok: false, error: "INVALID_CLIPBOARD", message: "无效的剪贴板数据类型。"))
                return
            }
            let res = await handler(clipReq)
            writeJsonResponse(fd: fd, status: res.ok ? 200 : 400, reason: res.ok ? "OK" : "Bad Request", payload: res)
            return
        }

        if method == "GET" && path == "/agent/v1/display" {
            guard let handler = featureHandlers.getDisplayState else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: ErrorPayload(error: "NOT_IMPLEMENTED", message: "当前节点不支持显示器控制。"))
                return
            }
            let display = await handler()
            writeJsonResponse(fd: fd, status: 200, reason: "OK", payload: display)
            return
        }

        if method == "POST" && path == "/agent/v1/display/apply" {
            guard let handler = featureHandlers.applyDisplayMode else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: AgentDisplayApplyResultDto(ok: false, changed: false, error: "NOT_IMPLEMENTED", message: "当前节点不支持分辨率自动匹配。"))
                return
            }
            guard let req = try? decoder.decode(AgentDisplayApplyRequestDto.self, from: body),
                  req.width > 0 && req.height > 0 && req.refreshRate > 0 else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentDisplayApplyResultDto(ok: false, changed: false, error: "INVALID_DISPLAY_MODE", message: "分辨率或刷新率参数无效。"))
                return
            }
            let res = await handler(req)
            writeJsonResponse(fd: fd, status: res.ok ? 200 : 500, reason: res.ok ? "OK" : "Internal Server Error", payload: res)
            return
        }

        if method == "POST" && path == "/agent/v1/display/restore" {
            guard let handler = featureHandlers.restoreDisplayMode else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: AgentDisplayApplyResultDto(ok: false, changed: false, error: "NOT_IMPLEMENTED", message: "当前节点不支持分辨率还原。"))
                return
            }
            let res = await handler()
            writeJsonResponse(fd: fd, status: res.ok ? 200 : 500, reason: res.ok ? "OK" : "Internal Server Error", payload: res)
            return
        }

        if method == "POST" && path == "/agent/v1/privacy" {
            guard let handler = featureHandlers.setPrivacyScreen else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: AgentPrivacyResultDto(ok: false, enabled: false, error: "NOT_IMPLEMENTED", message: "当前节点不支持防窥黑屏。"))
                return
            }
            guard let req = try? decoder.decode(AgentPrivacyRequestDto.self, from: body) else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentPrivacyResultDto(ok: false, enabled: false, error: "INVALID_REQUEST", message: "防窥黑屏参数无效。"))
                return
            }
            let res = await handler(req.enabled)
            writeJsonResponse(fd: fd, status: res.ok ? 200 : 400, reason: res.ok ? "OK" : "Bad Request", payload: res)
            return
        }

        if method == "POST" && path == "/agent/v1/power" {
            let req = try? decoder.decode(AgentPowerRequestDto.self, from: body)
            let action = req?.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard ["lock", "restart", "shutdown", "cancel_shutdown"].contains(action) else {
                writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentPowerResultDto(ok: false, action: req?.action ?? "", error: "INVALID_POWER_ACTION", message: "不支持的电源操作类型。"))
                return
            }
            guard let handler = featureHandlers.executePowerAction else {
                writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: AgentPowerResultDto(ok: false, action: action, error: "NOT_IMPLEMENTED", message: "当前节点未启用远程电源控制。"))
                return
            }
            let res = await handler(action)
            writeJsonResponse(fd: fd, status: res.ok ? 200 : 500, reason: res.ok ? "OK" : "Internal Server Error", payload: res)
            return
        }

        writeJsonResponse(fd: fd, status: 404, reason: "Not Found", payload: ErrorPayload(error: "NOT_FOUND", message: "未知的节点控制接口。"))
    }

    private func handleFileUpload(
        fd: Int32,
        reader: SocketBufferedReader,
        headers: [String: String],
        authKey: String,
        path: String
    ) async {
        guard let rawLen = headers["content-length"],
              let contentLength = Int64(rawLen), contentLength >= 0 else {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentFileUploadResultDto(ok: false, error: "INVALID_LENGTH", message: "缺少有效的 Content-Length 请求头。"))
            return
        }

        if contentLength > Self.maxUploadBytes {
            writeJsonResponse(fd: fd, status: 413, reason: "Payload Too Large", payload: AgentFileUploadResultDto(ok: false, error: "FILE_TOO_LARGE", message: "单文件大小不能超过 200 MB。"))
            return
        }

        guard let encodedName = headers[AgentHmacAuth.headerFileName.lowercased()],
              let rawDeclaredSha = headers[AgentHmacAuth.headerFileSha256.lowercased()] else {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentFileUploadResultDto(ok: false, error: "MISSING_FILE_HEADERS", message: "缺少文件名或 SHA-256 校验头。"))
            return
        }

        let sanitizedName: String
        do {
            guard let nameBytes = Data(base64Encoded: encodedName.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let decodedName = String(data: nameBytes, encoding: .utf8) else {
                throw RemoteDeskError.validationError("文件名 Base64 无效。")
            }
            sanitizedName = try FileTransferPathHelper.sanitizeFileName(decodedName)
        } catch {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentFileUploadResultDto(ok: false, error: "INVALID_FILENAME", message: "文件名编码或路径格式无效。"))
            return
        }

        let declaredSha256 = rawDeclaredSha.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard CryptoHexHelpers.isLowerHex(declaredSha256, expectedLength: 64) else {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentFileUploadResultDto(ok: false, error: "INVALID_SHA256", message: "SHA-256 摘要格式无效。"))
            return
        }

        // Authenticate against declared body SHA-256 BEFORE writing any bytes to disk.
        guard verifyHeaders(headers: headers, authKey: authKey, method: "POST", path: path, bodyHashHex: declaredSha256, body: nil) else {
            writeJsonResponse(fd: fd, status: 401, reason: "Unauthorized", payload: AgentFileUploadResultDto(ok: false, error: "INVALID_SIGNATURE", message: "文件上传签名校验失败。"))
            return
        }

        guard let resolveDir = featureHandlers.resolveUploadDirectory else {
            writeJsonResponse(fd: fd, status: 501, reason: "Not Implemented", payload: AgentFileUploadResultDto(ok: false, error: "NOT_IMPLEMENTED", message: "当前节点未配置文件接收目录。"))
            return
        }

        let uploadDir = await resolveDir()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: uploadDir, withIntermediateDirectories: true)
        } catch {
            writeJsonResponse(fd: fd, status: 500, reason: "Internal Server Error", payload: AgentFileUploadResultDto(ok: false, error: "IO_ERROR", message: "无法创建文件接收目录。"))
            return
        }

        let tempURL = uploadDir.appendingPathComponent(".rd-upload-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).tmp")
        defer { try? fm.removeItem(at: tempURL) }

        guard fm.createFile(atPath: tempURL.path, contents: nil, attributes: nil),
              let fileHandle = try? FileHandle(forWritingTo: tempURL) else {
            writeJsonResponse(fd: fd, status: 500, reason: "Internal Server Error", payload: AgentFileUploadResultDto(ok: false, error: "IO_ERROR", message: "无法创建临时上传文件。"))
            return
        }

        var hasher = SHA256()
        var remaining = contentLength
        var incomplete = false

        do {
            while remaining > 0 {
                let toRead = Int(min(Int64(64 * 1024), remaining))
                guard let chunk = reader.readChunk(maxCount: toRead), !chunk.isEmpty else {
                    incomplete = true
                    break
                }
                hasher.update(data: chunk)
                try fileHandle.write(contentsOf: chunk)
                remaining -= Int64(chunk.count)
            }
            try fileHandle.synchronize()
            try fileHandle.close()
        } catch {
            try? fileHandle.close()
            writeJsonResponse(fd: fd, status: 500, reason: "Internal Server Error", payload: AgentFileUploadResultDto(ok: false, error: "IO_ERROR", message: "写入上传文件失败。"))
            return
        }

        if incomplete {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentFileUploadResultDto(ok: false, error: "INCOMPLETE_BODY", message: "文件传输中断，接收字节数不足。"))
            return
        }

        let actualShaData = Data(hasher.finalize())
        guard let expectedShaData = CryptoHexHelpers.fromHex(declaredSha256),
              CryptoHexHelpers.constantTimeEqual(actualShaData, expectedShaData) else {
            writeJsonResponse(fd: fd, status: 400, reason: "Bad Request", payload: AgentFileUploadResultDto(ok: false, error: "CHECKSUM_MISMATCH", message: "文件 SHA-256 校验不一致，已丢弃损坏文件。"))
            return
        }

        do {
            let finalURL = try FileTransferPathHelper.resolveUniqueTargetURL(in: uploadDir, sanitizedFileName: sanitizedName)
            try fm.moveItem(at: tempURL, to: finalURL)
            let actualShaHex = CryptoHexHelpers.toLowerHex(actualShaData)
            writeJsonResponse(
                fd: fd,
                status: 200,
                reason: "OK",
                payload: AgentFileUploadResultDto(
                    ok: true,
                    fileName: finalURL.lastPathComponent,
                    savedPath: finalURL.path,
                    sizeBytes: contentLength,
                    sha256: actualShaHex,
                    error: nil,
                    message: "文件已保存至 \(finalURL.path)"
                )
            )
        } catch {
            writeJsonResponse(fd: fd, status: 500, reason: "Internal Server Error", payload: AgentFileUploadResultDto(ok: false, error: "MOVE_FAILED", message: "保存文件失败：\(error.localizedDescription)"))
        }
    }

    private func verifyHeaders(
        headers: [String: String],
        authKey: String,
        method: String,
        path: String,
        bodyHashHex: String?,
        body: Data?
    ) -> Bool {
        guard let rawTs = headers[AgentHmacAuth.headerTimestamp.lowercased()],
              let ts = Int64(rawTs),
              let nonce = headers[AgentHmacAuth.headerNonce.lowercased()],
              let sig = headers[AgentHmacAuth.headerSignature.lowercased()] else {
            return false
        }

        if let bodyHashHex {
            return hmacAuth.verifySignatureFromBodyHash(
                authKey: authKey,
                method: method,
                path: path,
                timestamp: ts,
                nonce: nonce,
                bodySha256Hex: bodyHashHex,
                providedSignatureHex: sig
            )
        }
        return hmacAuth.verifySignature(
            authKey: authKey,
            method: method,
            path: path,
            timestamp: ts,
            nonce: nonce,
            body: body ?? Data(),
            providedSignatureHex: sig
        )
    }

    private struct ErrorPayload: Encodable {
        let error: String
        let message: String
    }

    private func writeJsonResponse<T: Encodable>(fd: Int32, status: Int, reason: String, payload: T) {
        let jsonBytes = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
        let header = "HTTP/1.1 \(status) \(reason)\r\n" +
            "Content-Type: application/json; charset=utf-8\r\n" +
            "Content-Length: \(jsonBytes.count)\r\n" +
            "Connection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(jsonBytes)
        writeAll(fd: fd, data: full)
    }

    private func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                sent += n
            }
        }
    }

    private func extractIpString(from storage: inout sockaddr_storage) -> String? {
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if storage.ss_family == sa_family_t(AF_INET) {
            return withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                    var addr = sin.pointee.sin_addr
                    return inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count)).map { String(cString: $0) }
                }
            }
        } else if storage.ss_family == sa_family_t(AF_INET6) {
            return withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                    var addr = sin6.pointee.sin6_addr
                    return inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count)).map { String(cString: $0) }
                }
            }
        }
        return nil
    }
}

private final class SocketBufferedReader {
    private let fd: Int32
    private var buffer = Data()
    private var offset = 0

    init(fd: Int32) {
        self.fd = fd
    }

    func readUntilCRLFCRLF(maxBytes: Int) -> Data? {
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        while true {
            if let range = buffer.range(of: delimiter, options: [], in: offset..<buffer.count) {
                let header = buffer.subdata(in: offset..<range.lowerBound)
                offset = range.upperBound
                compactIfNeeded()
                return header
            }
            if buffer.count - offset >= maxBytes {
                return nil
            }
            guard fillBuffer(maxRead: min(4096, maxBytes - (buffer.count - offset))) else {
                return nil
            }
        }
    }

    func readExact(count: Int) -> Data? {
        var result = Data(capacity: count)
        while result.count < count {
            let needed = count - result.count
            guard let chunk = readChunk(maxCount: needed), !chunk.isEmpty else {
                return nil
            }
            result.append(chunk)
        }
        return result
    }

    func readChunk(maxCount: Int) -> Data? {
        if offset < buffer.count {
            let available = buffer.count - offset
            let take = min(available, maxCount)
            let chunk = buffer.subdata(in: offset..<(offset + take))
            offset += take
            compactIfNeeded()
            return chunk
        }
        var tmp = [UInt8](repeating: 0, count: min(maxCount, 64 * 1024))
        while true {
            let n = Darwin.recv(fd, &tmp, tmp.count, 0)
            if n > 0 {
                return Data(tmp[0..<n])
            }
            if n < 0 && errno == EINTR { continue }
            return nil
        }
    }

    private func fillBuffer(maxRead: Int) -> Bool {
        var tmp = [UInt8](repeating: 0, count: max(1, maxRead))
        while true {
            let n = Darwin.recv(fd, &tmp, tmp.count, 0)
            if n > 0 {
                buffer.append(contentsOf: tmp[0..<n])
                return true
            }
            if n < 0 && errno == EINTR { continue }
            return false
        }
    }

    private func compactIfNeeded() {
        if offset > 0 && offset == buffer.count {
            buffer.removeAll(keepingCapacity: true)
            offset = 0
        } else if offset > 8192 {
            buffer.removeSubrange(0..<offset)
            offset = 0
        }
    }
}
