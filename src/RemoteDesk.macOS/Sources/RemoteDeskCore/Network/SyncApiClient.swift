import Foundation

public final class SyncApiClient: @unchecked Sendable {
    private static let defaultTimeout: TimeInterval = 10.0

    private let customSession: URLSession?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(urlSession: URLSession? = nil) {
        self.customSession = urlSession
    }

    public static func normalizeServerUrl(_ rawUrl: String?) throws -> String {
        guard let rawUrl, !rawUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SyncApiError.invalidServerUrl("请输入同步服务器地址（例如 https://203.0.113.10:11020）。")
        }

        var trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains("://") {
            trimmed = "https://" + trimmed
        }

        guard var comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = comps.host, !host.isEmpty else {
            throw SyncApiError.invalidServerUrl("同步服务器地址无效，请输入合法的 https:// 或 http:// 地址。")
        }

        comps.scheme = scheme
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        comps.query = nil
        comps.fragment = nil

        guard let normalized = comps.url?.absoluteString else {
            throw SyncApiError.invalidServerUrl("同步服务器地址无效，请输入合法的 https:// 或 http:// 地址。")
        }
        return normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
    }

    public func checkHealth(
        serverUrl: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = true
    ) async throws -> (health: SyncHealthResponse, observedThumbprint: String?) {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let (payload, observed): (SyncHealthResponse, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "GET",
            path: "/api/v1/health",
            token: nil,
            bodyData: nil,
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return (payload, observed)
    }

    public func register(
        serverUrl: String,
        username: String,
        password: String,
        inviteCode: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = true
    ) async throws -> SyncAuthResult {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let body = RegisterBody(username: username, password: password, inviteCode: inviteCode)
        let (dto, observed): (AuthWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "POST",
            path: "/api/v1/auth/register",
            token: nil,
            bodyData: try encoder.encode(body),
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return SyncAuthResult(token: dto.token, user: dto.user, meshConfig: dto.meshConfig, observedCertThumbprint: observed)
    }

    public func login(
        serverUrl: String,
        username: String,
        password: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = true
    ) async throws -> SyncAuthResult {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let body = LoginBody(username: username, password: password)
        let (dto, observed): (AuthWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "POST",
            path: "/api/v1/auth/login",
            token: nil,
            bodyData: try encoder.encode(body),
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return SyncAuthResult(token: dto.token, user: dto.user, meshConfig: dto.meshConfig, observedCertThumbprint: observed)
    }

    public func logout(
        serverUrl: String,
        sessionToken: String,
        expectedThumbprint: String?
    ) async throws {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let _: (OkWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "POST",
            path: "/api/v1/auth/logout",
            token: sessionToken,
            bodyData: Data("{}".utf8),
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: false
        )
    }

    public func getProfile(
        serverUrl: String,
        sessionToken: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = false
    ) async throws -> SyncProfileResult {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let (dto, observed): (ProfileWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "GET",
            path: "/api/v1/account/profile",
            token: sessionToken,
            bodyData: nil,
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return SyncProfileResult(user: dto.user, meshConfig: dto.meshConfig, observedCertThumbprint: observed)
    }

    public func checkinDevice(
        serverUrl: String,
        sessionToken: String,
        requestBody: SyncCheckinRequest,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = false
    ) async throws -> SyncCheckinResult {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let (dto, observed): (CheckinWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "POST",
            path: "/api/v1/devices/checkin",
            token: sessionToken,
            bodyData: try encoder.encode(requestBody),
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return SyncCheckinResult(
            device: dto.device,
            devices: dto.devices,
            serverTimeUtc: dto.serverTimeUtc,
            observedCertThumbprint: observed
        )
    }

    public func checkinController(
        serverUrl: String,
        sessionToken: String,
        requestBody: SyncCheckinRequest,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = false
    ) async throws -> SyncCheckinResult {
        var controllerBody = requestBody
        controllerBody.sunshineReady = false
        controllerBody.controllable = false
        controllerBody.deviceRole = "controller"
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let (dto, observed): (CheckinWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "POST",
            path: "/api/v1/controllers/checkin",
            token: sessionToken,
            bodyData: try encoder.encode(controllerBody),
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return SyncCheckinResult(
            device: dto.device,
            devices: dto.devices,
            serverTimeUtc: dto.serverTimeUtc,
            observedCertThumbprint: observed
        )
    }

    public func getDevices(
        serverUrl: String,
        sessionToken: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = false
    ) async throws -> SyncDevicesResult {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let (dto, _): (SyncDevicesResult, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "GET",
            path: "/api/v1/devices",
            token: sessionToken,
            bodyData: nil,
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return dto
    }

    public func renameDevice(
        serverUrl: String,
        sessionToken: String,
        deviceId: String,
        newName: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = false
    ) async throws -> SyncedDeviceInfo {
        let cleanId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            throw RemoteDeskError.validationError("设备 ID 不能为空。")
        }
        let escapedId = cleanId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanId
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let body = RenameDeviceBody(name: newName)
        let (dto, _): (DeviceWrapWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "PATCH",
            path: "/api/v1/devices/\(escapedId)",
            token: sessionToken,
            bodyData: try encoder.encode(body),
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return dto.device
    }

    @discardableResult
    public func deleteDevice(
        serverUrl: String,
        sessionToken: String,
        deviceId: String,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool = false
    ) async throws -> [SyncedDeviceInfo]? {
        let cleanId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            throw RemoteDeskError.validationError("设备 ID 不能为空。")
        }
        let escapedId = cleanId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanId
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        let (dto, _): (DeleteDeviceWireDto, String?) = try await sendJson(
            baseUrl: baseUrl,
            method: "DELETE",
            path: "/api/v1/devices/\(escapedId)",
            token: sessionToken,
            bodyData: nil,
            expectedThumbprint: expectedThumbprint,
            allowTrustOnFirstUse: allowTrustOnFirstUse
        )
        return dto.devices
    }

    public func acquireRemoteSession(
        serverUrl: String,
        sessionToken: String,
        sessionId: String,
        controllerDeviceKey: String,
        targetDeviceKey: String,
        expectedThumbprint: String?
    ) async throws -> SyncSessionLeaseResult {
        try await sendSessionLease(
            serverUrl: serverUrl,
            sessionToken: sessionToken,
            path: "/api/v1/sessions/acquire",
            bodyData: try encoder.encode(SessionAcquireBody(
                sessionId: sessionId,
                controllerDeviceKey: controllerDeviceKey,
                targetDeviceKey: targetDeviceKey
            )),
            expectedThumbprint: expectedThumbprint
        )
    }

    public func heartbeatRemoteSession(
        serverUrl: String,
        sessionToken: String,
        sessionId: String,
        controllerDeviceKey: String,
        targetDeviceKey: String,
        expectedThumbprint: String?
    ) async throws -> SyncSessionLeaseResult {
        try await sendSessionLease(
            serverUrl: serverUrl,
            sessionToken: sessionToken,
            path: "/api/v1/sessions/heartbeat",
            bodyData: try encoder.encode(SessionAcquireBody(
                sessionId: sessionId,
                controllerDeviceKey: controllerDeviceKey,
                targetDeviceKey: targetDeviceKey
            )),
            expectedThumbprint: expectedThumbprint
        )
    }

    public func releaseRemoteSession(
        serverUrl: String,
        sessionToken: String,
        sessionId: String,
        controllerDeviceKey: String,
        expectedThumbprint: String?
    ) async throws -> SyncSessionLeaseResult {
        try await sendSessionLease(
            serverUrl: serverUrl,
            sessionToken: sessionToken,
            path: "/api/v1/sessions/release",
            bodyData: try encoder.encode(SessionReleaseBody(
                sessionId: sessionId,
                controllerDeviceKey: controllerDeviceKey
            )),
            expectedThumbprint: expectedThumbprint
        )
    }

    private func sendSessionLease(
        serverUrl: String,
        sessionToken: String,
        path: String,
        bodyData: Data,
        expectedThumbprint: String?
    ) async throws -> SyncSessionLeaseResult {
        let baseUrl = try Self.normalizeServerUrl(serverUrl)
        do {
            let (dto, _): (SessionLeaseWireDto, String?) = try await sendJson(
                baseUrl: baseUrl,
                method: "POST",
                path: path,
                token: sessionToken,
                bodyData: bodyData,
                expectedThumbprint: expectedThumbprint,
                allowTrustOnFirstUse: false
            )
            return SyncSessionLeaseResult(
                ok: dto.ok,
                unsupportedByServer: false,
                errorCode: nil,
                message: nil,
                devices: dto.devices,
                serverTimeUtc: dto.serverTimeUtc
            )
        } catch let SyncApiError.apiError(statusCode, errorCode, message) where statusCode == 409 {
            return SyncSessionLeaseResult(
                ok: false,
                unsupportedByServer: false,
                errorCode: errorCode,
                message: message,
                devices: nil,
                serverTimeUtc: 0
            )
        } catch let SyncApiError.apiError(statusCode, _, _) where statusCode == 404 {
            return SyncSessionLeaseResult(
                ok: true,
                unsupportedByServer: true,
                errorCode: nil,
                message: nil,
                devices: nil,
                serverTimeUtc: 0
            )
        }
    }

    private func sendJson<T: Decodable>(
        baseUrl: String,
        method: String,
        path: String,
        token: String?,
        bodyData: Data?,
        expectedThumbprint: String?,
        allowTrustOnFirstUse: Bool
    ) async throws -> (T, String?) {
        guard let url = URL(string: baseUrl + path) else {
            throw SyncApiError.invalidServerUrl("无效的请求地址：\(baseUrl + path)")
        }

        var request = URLRequest(url: url, timeoutInterval: Self.defaultTimeout)
        request.httpMethod = method
        if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let bodyData {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }

        let delegate: TofuTlsPinningDelegate?
        let session: URLSession
        let ownsSession: Bool

        if let customSession {
            session = customSession
            delegate = nil
            ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = Self.defaultTimeout
            config.timeoutIntervalForResource = Self.defaultTimeout
            config.connectionProxyDictionary = [:]
            let d = TofuTlsPinningDelegate(expectedThumbprint: expectedThumbprint, allowTrustOnFirstUse: allowTrustOnFirstUse)
            delegate = d
            session = URLSession(configuration: config, delegate: d, delegateQueue: nil)
            ownsSession = true
        }

        defer {
            if ownsSession {
                session.invalidateAndCancel()
            }
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if let mismatch = delegate?.mismatch {
                throw SyncApiError.certificateMismatch(
                    expectedThumbprint: mismatch.expected,
                    actualThumbprint: mismatch.actual
                )
            }
            throw error
        }

        guard let httpResp = response as? HTTPURLResponse else {
            throw SyncApiError.invalidResponse("同步服务器返回了无效的 HTTP 响应。")
        }

        if !(200...299).contains(httpResp.statusCode) {
            let errDto = try? decoder.decode(ErrorWireDto.self, from: data)
            throw SyncApiError.apiError(
                statusCode: httpResp.statusCode,
                errorCode: errDto?.error ?? "HTTP_\(httpResp.statusCode)",
                message: errDto?.message ?? "同步服务器返回错误（HTTP \(httpResp.statusCode)）。"
            )
        }

        do {
            let parsed = try decoder.decode(T.self, from: data)
            return (parsed, delegate?.observedThumbprint)
        } catch {
            throw SyncApiError.invalidResponse("同步服务器返回了无效的数据格式。")
        }
    }

    private struct RegisterBody: Encodable { let username: String; let password: String; let inviteCode: String }
    private struct LoginBody: Encodable { let username: String; let password: String }
    private struct RenameDeviceBody: Encodable { let name: String }
    private struct SessionAcquireBody: Encodable { let sessionId: String; let controllerDeviceKey: String; let targetDeviceKey: String }
    private struct SessionReleaseBody: Encodable { let sessionId: String; let controllerDeviceKey: String }
    private struct ErrorWireDto: Decodable { let error: String?; let message: String? }
    private struct OkWireDto: Decodable { let ok: Bool }
    private struct DeleteDeviceWireDto: Decodable { let ok: Bool; let devices: [SyncedDeviceInfo]?; let serverTimeUtc: Int64? }
    private struct AuthWireDto: Decodable { let token: String; let user: AccountUserInfo; let meshConfig: AccountMeshConfig }
    private struct ProfileWireDto: Decodable { let user: AccountUserInfo; let meshConfig: AccountMeshConfig }
    private struct CheckinWireDto: Decodable { let device: SyncedDeviceInfo; let devices: [SyncedDeviceInfo]; let serverTimeUtc: Int64 }
    private struct DeviceWrapWireDto: Decodable { let device: SyncedDeviceInfo }
    private struct SessionLeaseWireDto: Decodable { let ok: Bool; let devices: [SyncedDeviceInfo]?; let serverTimeUtc: Int64 }
}
