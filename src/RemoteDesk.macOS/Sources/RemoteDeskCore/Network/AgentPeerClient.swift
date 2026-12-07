import Foundation
import CryptoKit

public final class AgentPeerClient: @unchecked Sendable {
    public static let maxUploadBytes: Int64 = 200 * 1024 * 1024
    private static let defaultRequestTimeout: TimeInterval = 8.0
    private static let defaultUploadTimeout: TimeInterval = 120.0

    private let session: URLSession
    private let ownsSession: Bool
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(urlSession: URLSession? = nil) {
        if let urlSession {
            self.session = urlSession
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            config.timeoutIntervalForRequest = Self.defaultUploadTimeout
            config.timeoutIntervalForResource = Self.defaultUploadTimeout
            self.session = URLSession(configuration: config)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    public func getInfo(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        timeoutOverride: TimeInterval? = nil
    ) async -> (ok: Bool, info: AgentPeerInfoDto?, error: String?) {
        do {
            let baseUrl = try buildBaseUrl(targetHost: targetHost, agentPort: agentPort)
            let path = "/agent/v1/info"
            let req = try buildSignedRequest(
                method: "GET",
                baseUrl: baseUrl,
                path: path,
                bodyData: Data(),
                authKey: agentAuthKey,
                timeout: timeoutOverride ?? Self.defaultRequestTimeout
            )
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return (false, nil, "目标节点返回了无效的 HTTP 响应。")
            }
            guard (200...299).contains(http.statusCode) else {
                return (false, nil, extractErrorMessage(from: data, statusCode: http.statusCode))
            }
            if let info = try? decoder.decode(AgentPeerInfoDto.self, from: data) {
                return (true, info, nil)
            }
            return (false, nil, "目标节点返回了无效的状态响应。")
        } catch let err as URLError where err.code == .timedOut {
            return (false, nil, "无法连接目标节点控制服务（连接超时）。")
        } catch {
            return (false, nil, "无法连接目标节点控制服务（\(error.localizedDescription)）。")
        }
    }

    public func submitPairPin(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        pin: String,
        clientName: String,
        securityPin: String? = nil
    ) async -> AgentPairResponseDto {
        do {
            let baseUrl = try buildBaseUrl(targetHost: targetHost, agentPort: agentPort)
            let path = "/agent/v1/pair"
            let bodyData = try encoder.encode(AgentPairRequestDto(pin: pin, clientName: clientName, securityPin: securityPin))
            let req = try buildSignedRequest(
                method: "POST",
                baseUrl: baseUrl,
                path: path,
                bodyData: bodyData,
                authKey: agentAuthKey,
                timeout: 22.0
            )
            let (data, resp) = try await session.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let parsed = try? decoder.decode(AgentPairResponseDto.self, from: data) {
                return parsed
            }
            if (200...299).contains(statusCode) {
                return AgentPairResponseDto(ok: true, error: nil, message: "配对请求已完成。")
            }
            return AgentPairResponseDto(ok: false, error: "HTTP_\(statusCode)", message: "目标节点返回错误（HTTP \(statusCode)）。")
        } catch {
            return AgentPairResponseDto(ok: false, error: "NETWORK_ERROR", message: "无法连接到目标节点的自动配对服务：\(error.localizedDescription)")
        }
    }

    public func claimSession(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        sessionId: String,
        controllerDeviceKey: String,
        controllerName: String,
        timeoutOverride: TimeInterval? = nil
    ) async -> AgentSessionClaimResponseDto {
        do {
            let baseUrl = try buildBaseUrl(targetHost: targetHost, agentPort: agentPort)
            let path = "/agent/v1/session/claim"
            let bodyData = try encoder.encode(AgentSessionClaimRequestDto(
                sessionId: sessionId,
                controllerDeviceKey: controllerDeviceKey,
                controllerName: controllerName
            ))
            let req = try buildSignedRequest(
                method: "POST",
                baseUrl: baseUrl,
                path: path,
                bodyData: bodyData,
                authKey: agentAuthKey,
                timeout: timeoutOverride ?? Self.defaultRequestTimeout
            )
            let (data, resp) = try await session.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if statusCode == 404 {
                return AgentSessionClaimResponseDto(ok: true, error: nil, message: nil, unsupported: true)
            }
            let parsed = try? decoder.decode(AgentSessionClaimResponseDto.self, from: data)
            if statusCode == 409 {
                return AgentSessionClaimResponseDto(
                    ok: false,
                    error: parsed?.error ?? "HOST_BUSY",
                    message: parsed?.message ?? "目标设备当前处于远控占用状态。"
                )
            }
            if !(200...299).contains(statusCode) {
                return AgentSessionClaimResponseDto(
                    ok: false,
                    error: parsed?.error ?? "HTTP_\(statusCode)",
                    message: parsed?.message ?? extractErrorMessage(from: data, statusCode: statusCode)
                )
            }
            return parsed ?? AgentSessionClaimResponseDto(ok: true)
        } catch {
            return AgentSessionClaimResponseDto(ok: false, error: "NETWORK_ERROR", message: "无法确认目标设备会话状态：\(error.localizedDescription)")
        }
    }

    public func releaseSession(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        sessionId: String
    ) async {
        _ = await sendSignedJson(
            method: "POST",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/session/release",
            payload: AgentSessionReleaseRequestDto(sessionId: sessionId),
            agentAuthKey: agentAuthKey,
            timeout: 4.0,
            responseType: AgentSessionClaimResponseDto.self
        )
    }

    public func getClipboard(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String
    ) async -> (ok: Bool, clipboard: AgentClipboardDto?, error: String?) {
        let result: (Bool, AgentClipboardDto?, String?) = await sendSignedJson(
            method: "GET",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/clipboard",
            payload: Optional<EmptyBody>.none,
            agentAuthKey: agentAuthKey,
            timeout: Self.defaultRequestTimeout,
            responseType: AgentClipboardDto.self
        )
        return result
    }

    public func setClipboard(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        payload: AgentClipboardSetRequestDto
    ) async -> AgentClipboardSetResponseDto {
        let (ok, data, err) = await sendSignedJson(
            method: "POST",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/clipboard",
            payload: payload,
            agentAuthKey: agentAuthKey,
            timeout: 15.0,
            responseType: AgentClipboardSetResponseDto.self
        )
        return data ?? AgentClipboardSetResponseDto(ok: ok, sha256: nil, error: ok ? nil : "NETWORK_ERROR", message: err)
    }

    public func uploadFile(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        localFileURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> AgentFileUploadResultDto {
        let fm = FileManager.default
        guard fm.fileExists(atPath: localFileURL.path) else {
            return AgentFileUploadResultDto(ok: false, error: "FILE_NOT_FOUND", message: "找不到要发送的本地文件。")
        }

        do {
            let attrs = try fm.attributesOfItem(atPath: localFileURL.path)
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            if fileSize > Self.maxUploadBytes {
                return AgentFileUploadResultDto(ok: false, error: "FILE_TOO_LARGE", message: "单次发送文件不能超过 200 MB。")
            }

            let baseUrl = try buildBaseUrl(targetHost: targetHost, agentPort: agentPort)
            let path = "/agent/v1/files/upload"
            let sanitizedLeaf = try FileTransferPathHelper.sanitizeFileName(localFileURL.lastPathComponent)
            let encodedName = Data(sanitizedLeaf.utf8).base64EncodedString()

            // Streaming SHA-256 computation so large files don't blow memory.
            let sha256Hex = try computeStreamingSha256(fileURL: localFileURL)

            let ts = Int64(Date().timeIntervalSince1970)
            let nonce = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(12))
            let sig = AgentHmacAuth.computeSignatureFromBodyHash(
                authKey: agentAuthKey,
                method: "POST",
                path: path,
                timestamp: ts,
                nonce: nonce,
                bodySha256Hex: sha256Hex
            )

            guard let url = URL(string: baseUrl + path) else {
                return AgentFileUploadResultDto(ok: false, error: "INVALID_URL", message: "上传目标地址无效。")
            }

            var req = URLRequest(url: url, timeoutInterval: Self.defaultUploadTimeout)
            req.httpMethod = "POST"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")
            req.setValue("\(ts)", forHTTPHeaderField: AgentHmacAuth.headerTimestamp)
            req.setValue(nonce, forHTTPHeaderField: AgentHmacAuth.headerNonce)
            req.setValue(sig, forHTTPHeaderField: AgentHmacAuth.headerSignature)
            req.setValue(encodedName, forHTTPHeaderField: AgentHmacAuth.headerFileName)
            req.setValue(sha256Hex, forHTTPHeaderField: AgentHmacAuth.headerFileSha256)

            progress?(0)
            let (data, resp) = try await session.upload(for: req, fromFile: localFileURL)
            progress?(100)

            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let parsed = try? decoder.decode(AgentFileUploadResultDto.self, from: data) {
                return parsed
            }
            if (200...299).contains(statusCode) {
                return AgentFileUploadResultDto(ok: true, fileName: sanitizedLeaf, sizeBytes: fileSize, sha256: sha256Hex)
            }
            return AgentFileUploadResultDto(
                ok: false,
                error: "HTTP_\(statusCode)",
                message: extractErrorMessage(from: data, statusCode: statusCode)
            )
        } catch {
            return AgentFileUploadResultDto(ok: false, error: "UPLOAD_FAILED", message: "发送文件失败：\(error.localizedDescription)")
        }
    }

    public func getDisplayState(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String
    ) async -> (ok: Bool, display: AgentDisplayStateDto?, error: String?) {
        await sendSignedJson(
            method: "GET",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/display",
            payload: Optional<EmptyBody>.none,
            agentAuthKey: agentAuthKey,
            timeout: Self.defaultRequestTimeout,
            responseType: AgentDisplayStateDto.self
        )
    }

    public func applyDisplayMode(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        width: Int,
        height: Int,
        refreshRate: Int,
        sessionId: String? = nil,
        timeoutOverride: TimeInterval? = nil
    ) async -> AgentDisplayApplyResultDto {
        let (ok, data, err) = await sendSignedJson(
            method: "POST",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/display/apply",
            payload: AgentDisplayApplyRequestDto(width: width, height: height, refreshRate: refreshRate, sessionId: sessionId),
            agentAuthKey: agentAuthKey,
            timeout: timeoutOverride ?? Self.defaultRequestTimeout,
            responseType: AgentDisplayApplyResultDto.self
        )
        return data ?? AgentDisplayApplyResultDto(ok: ok, changed: false, error: ok ? nil : "NETWORK_ERROR", message: err)
    }

    public func restoreDisplayMode(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        timeoutOverride: TimeInterval? = nil
    ) async -> AgentDisplayApplyResultDto {
        let (ok, data, err) = await sendSignedJson(
            method: "POST",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/display/restore",
            payload: EmptyBody(),
            agentAuthKey: agentAuthKey,
            timeout: timeoutOverride ?? Self.defaultRequestTimeout,
            responseType: AgentDisplayApplyResultDto.self
        )
        return data ?? AgentDisplayApplyResultDto(ok: ok, changed: false, error: ok ? nil : "NETWORK_ERROR", message: err)
    }

    public func setPrivacyScreen(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        enabled: Bool
    ) async -> AgentPrivacyResultDto {
        let (ok, data, err) = await sendSignedJson(
            method: "POST",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/privacy",
            payload: AgentPrivacyRequestDto(enabled: enabled),
            agentAuthKey: agentAuthKey,
            timeout: Self.defaultRequestTimeout,
            responseType: AgentPrivacyResultDto.self
        )
        return data ?? AgentPrivacyResultDto(ok: ok, enabled: enabled, error: ok ? nil : "NETWORK_ERROR", message: err)
    }

    public func executePowerAction(
        targetHost: String,
        agentPort: Int,
        agentAuthKey: String,
        action: String
    ) async -> AgentPowerResultDto {
        let (ok, data, err) = await sendSignedJson(
            method: "POST",
            targetHost: targetHost,
            agentPort: agentPort,
            path: "/agent/v1/power",
            payload: AgentPowerRequestDto(action: action),
            agentAuthKey: agentAuthKey,
            timeout: Self.defaultRequestTimeout,
            responseType: AgentPowerResultDto.self
        )
        return data ?? AgentPowerResultDto(ok: ok, action: action, error: ok ? nil : "NETWORK_ERROR", message: err)
    }

    // MARK: - Helpers

    private struct EmptyBody: Encodable {}

    private func sendSignedJson<P: Encodable, R: Decodable>(
        method: String,
        targetHost: String,
        agentPort: Int,
        path: String,
        payload: P?,
        agentAuthKey: String,
        timeout: TimeInterval,
        responseType: R.Type
    ) async -> (Bool, R?, String?) {
        do {
            let baseUrl = try buildBaseUrl(targetHost: targetHost, agentPort: agentPort)
            let bodyData = try payload.map { try encoder.encode($0) } ?? Data()
            let req = try buildSignedRequest(
                method: method,
                baseUrl: baseUrl,
                path: path,
                bodyData: bodyData,
                authKey: agentAuthKey,
                timeout: timeout
            )
            let (data, resp) = try await session.data(for: req)
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = try? decoder.decode(R.self, from: data)
            if !(200...299).contains(statusCode) {
                return (false, parsed, extractErrorMessage(from: data, statusCode: statusCode))
            }
            if let parsed {
                return (true, parsed, nil)
            }
            return (false, nil, "目标节点返回了无效的响应数据。")
        } catch {
            return (false, nil, "请求节点接口失败：\(error.localizedDescription)")
        }
    }

    private func buildBaseUrl(targetHost: String, agentPort: Int) throws -> String {
        let formattedHost = try DeviceProfile.formatHostForUri(targetHost)
        return "http://\(formattedHost):\(agentPort)"
    }

    private func buildSignedRequest(
        method: String,
        baseUrl: String,
        path: String,
        bodyData: Data,
        authKey: String,
        timeout: TimeInterval
    ) throws -> URLRequest {
        let ts = Int64(Date().timeIntervalSince1970)
        let nonce = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(12))
        let sig = AgentHmacAuth.computeSignature(
            authKey: authKey,
            method: method,
            path: path,
            timestamp: ts,
            nonce: nonce,
            body: bodyData
        )

        guard let url = URL(string: baseUrl + path) else {
            throw RemoteDeskError.validationError("无效的节点接口 URL：\(baseUrl + path)")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("\(ts)", forHTTPHeaderField: AgentHmacAuth.headerTimestamp)
        req.setValue(nonce, forHTTPHeaderField: AgentHmacAuth.headerNonce)
        req.setValue(sig, forHTTPHeaderField: AgentHmacAuth.headerSignature)
        if !bodyData.isEmpty {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
        }
        return req
    }

    private func extractErrorMessage(from data: Data, statusCode: Int) -> String {
        if let parsed = try? decoder.decode(AgentPairResponseDto.self, from: data),
           let msg = parsed.message, !msg.isEmpty {
            return msg
        }
        return "目标节点返回错误（HTTP \(statusCode)）。"
    }

    private func computeStreamingSha256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return CryptoHexHelpers.toLowerHex(Data(hasher.finalize()))
    }
}
