#if os(macOS)
import Foundation
import Darwin

public struct SunshinePinSubmitResult: Equatable, Sendable {
    public let success: Bool
    public let isUnauthorized: Bool
    public let isUnreachable: Bool
    public let message: String

    public init(success: Bool, isUnauthorized: Bool, isUnreachable: Bool, message: String) {
        self.success = success
        self.isUnauthorized = isUnauthorized
        self.isUnreachable = isUnreachable
        self.message = message
    }
}

public struct SunshinePendingPairing: Equatable, Sendable {
    public let id: String
    public let name: String?
    public let address: String?

    public init(id: String, name: String? = nil, address: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
    }
}

public struct SunshinePendingPairingsQueryResult: Equatable, Sendable {
    public let supported: Bool
    public let isUnauthorized: Bool
    public let isUnreachable: Bool
    public let pairings: [SunshinePendingPairing]

    public init(supported: Bool, isUnauthorized: Bool, isUnreachable: Bool, pairings: [SunshinePendingPairing]) {
        self.supported = supported
        self.isUnauthorized = isUnauthorized
        self.isUnreachable = isUnreachable
        self.pairings = pairings
    }
}

public struct SunshineSelfHealResult: Equatable, Sendable {
    public let success: Bool
    public let message: String
    public let sunshineRestarted: Bool

    public init(success: Bool, message: String, sunshineRestarted: Bool = false) {
        self.success = success
        self.message = message
        self.sunshineRestarted = sunshineRestarted
    }
}

public enum SunshineManager {
    public static let defaultAdminUser = "remotedesk"
    public static let defaultControlPort = 47990
    public static let defaultStreamPort = 47989
    public static let webUiUrl = "https://localhost:47990"

    public static func isManagedSunshinePath(_ sunshineExecutable: String?) -> Bool {
        guard let sunshineExecutable, !sunshineExecutable.isEmpty else { return false }
        let normalized = sunshineExecutable.replacingOccurrences(of: "\\", with: "/")
        return normalized.localizedCaseInsensitiveContains("/remotedesk/engines/")
    }

    public static func findSunshineExecutable(selectedPath: String? = nil, managedPath: String? = nil) -> String? {
        if EngineManager.isExecutableFile(selectedPath) { return selectedPath }
        if EngineManager.isExecutableFile(managedPath) { return managedPath }

        let userSupport = AgentIpcConstants.getUserApplicationSupportDirectory()
        let systemSupport = AgentIpcConstants.getSystemApplicationSupportDirectory()

        let candidates: [String] = [
            userSupport.appendingPathComponent("engines/sunshine/Sunshine.app/Contents/MacOS/Sunshine").path,
            userSupport.appendingPathComponent("engines/sunshine/sunshine").path,
            systemSupport.appendingPathComponent("engines/sunshine/Sunshine.app/Contents/MacOS/Sunshine").path,
            systemSupport.appendingPathComponent("engines/sunshine/sunshine").path,
            "/Applications/Sunshine.app/Contents/MacOS/Sunshine",
            "/Applications/Sunshine.app/Contents/MacOS/sunshine",
            "/opt/homebrew/bin/sunshine",
            "/usr/local/bin/sunshine",
        ]

        if let found = candidates.first(where: { EngineManager.isExecutableFile($0) }) {
            return found
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for rawDir in pathEnv.split(separator: ":") {
                let dir = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !dir.isEmpty else { continue }
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent("sunshine").path
                if EngineManager.isExecutableFile(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    public static func resolveConfigURL(sunshineExecutable: String, configPathOverride: String? = nil) throws -> URL {
        if let override = configPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return URL(fileURLWithPath: override).standardizedFileURL
        }
        guard !sunshineExecutable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RemoteDeskError.validationError("Sunshine 路径不能为空。")
        }

        let dir = URL(fileURLWithPath: sunshineExecutable).standardizedFileURL.deletingLastPathComponent()
        let managedNested = dir.appendingPathComponent("config/sunshine.conf")
        if isManagedSunshinePath(sunshineExecutable) || FileManager.default.fileExists(atPath: managedNested.path) {
            return managedNested
        }

        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/sunshine/sunshine.conf")
    }

    public static func ensureSafeLocalConfig(at configURL: URL, isManagedInstall: Bool = false) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let existingText = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        var lines = existingText.isEmpty ? [] : existingText.components(separatedBy: .newlines)
        while lines.last == "" { lines.removeLast() }
        let original = lines

        upsertConfigKey(&lines, key: "origin_web_ui_allowed", value: "pc")
        upsertConfigKey(&lines, key: "upnp", value: "off")
        upsertConfigKey(&lines, key: "address_family", value: "both")

        if isManagedInstall {
            upsertConfigKey(&lines, key: "system_tray", value: "disabled")
            upsertConfigKey(&lines, key: "notify_pre_releases", value: "disabled")
            insertConfigKeyIfMissing(&lines, key: "hevc_mode", value: "0")
            insertConfigKeyIfMissing(&lines, key: "av1_mode", value: "0")
        }

        if fm.fileExists(atPath: configURL.path) && original == lines {
            return
        }

        let content = lines.joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: configURL, options: .atomic)
    }

    public static func generateRandomPassword(length: Int = 24) -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var result = ""
        result.reserveCapacity(length)
        let bytes = CryptoHexHelpers.randomBytes(length)
        for byte in bytes {
            result.append(alphabet[Int(byte) % alphabet.count])
        }
        return result
    }

    public static func pidFileURL(stateDirectory: URL? = nil) -> URL {
        (stateDirectory ?? ProcessSingletonGuard.defaultStateDirectoryURL())
            .appendingPathComponent("sunshine.pid")
    }

    public static func lockFileURL(stateDirectory: URL? = nil) -> URL {
        (stateDirectory ?? ProcessSingletonGuard.defaultStateDirectoryURL())
            .appendingPathComponent("sunshine.lock")
    }

    /// Returns all currently running Sunshine PIDs (case-insensitive `sunshine` / `Sunshine`)
    /// plus any live PID recorded in `sunshine.pid`.
    public static func runningSunshinePids(
        stateDirectory: URL? = nil,
        matchPidFileByProcessName: Bool = true
    ) -> [pid_t] {
        ProcessSingletonGuard.collectActivePids(
            processName: "sunshine",
            pidFileURL: pidFileURL(stateDirectory: stateDirectory),
            matchPidFileByProcessName: matchPidFileByProcessName
        )
    }

    public static func isSunshineRunning(
        stateDirectory: URL? = nil,
        checkControlPort: Bool = true
    ) -> Bool {
        if !runningSunshinePids(stateDirectory: stateDirectory).isEmpty {
            return true
        }
        if checkControlPort && ProcessSingletonGuard.isLocalTcpPortListening(port: defaultControlPort) {
            return true
        }
        return false
    }

    /// Strictly single-instance Sunshine launcher guarded by a POSIX `flock` lockfile (`sunshine.lock`),
    /// case-insensitive process check (`sunshine`/`Sunshine`), `sunshine.pid`, and port `47990` check.
    /// If Sunshine is already running, reuses it and prunes any extra duplicate instances.
    @discardableResult
    public static func startSunshineHost(
        sunshineExecutable: String,
        arguments: [String] = [],
        stateDirectory: URL? = nil,
        checkControlPort: Bool = true,
        matchSystemProcessName: Bool = true
    ) throws -> Bool {
        guard EngineManager.isExecutableFile(sunshineExecutable) else {
            throw RemoteDeskError.notFound("找不到 Sunshine 可执行文件。")
        }

        let lockURL = lockFileURL(stateDirectory: stateDirectory)
        let pidURL = pidFileURL(stateDirectory: stateDirectory)

        return try ProcessSingletonGuard.withExclusiveLock(lockURL: lockURL) {
            let existingPids: [pid_t]
            if matchSystemProcessName {
                existingPids = runningSunshinePids(stateDirectory: stateDirectory, matchPidFileByProcessName: true)
            } else if let recorded = ProcessSingletonGuard.readPidFile(at: pidURL),
                      ProcessSingletonGuard.isPidAlive(recorded) {
                existingPids = [recorded]
            } else {
                existingPids = []
            }

            if !existingPids.isEmpty {
                // Keep a single healthy instance (prefer recorded PID, else oldest/smallest PID) and prune extras.
                let recorded = ProcessSingletonGuard.readPidFile(at: pidURL)
                let keeper = (recorded != nil && existingPids.contains(recorded!)) ? recorded! : existingPids[0]
                let duplicates = existingPids.filter { $0 != keeper }
                if !duplicates.isEmpty {
                    ProcessSingletonGuard.terminatePids(duplicates, graceSeconds: 1.5)
                }
                ProcessSingletonGuard.writePidFile(keeper, to: pidURL)
                return true
            }

            if checkControlPort && ProcessSingletonGuard.isLocalTcpPortListening(port: defaultControlPort) {
                return true
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: sunshineExecutable)
            proc.currentDirectoryURL = URL(fileURLWithPath: sunshineExecutable).deletingLastPathComponent()
            if !arguments.isEmpty {
                proc.arguments = arguments
            }
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            ProcessSingletonGuard.writePidFile(proc.processIdentifier, to: pidURL)
            return true
        }
    }

    @discardableResult
    public static func stopSunshineHost(
        stateDirectory: URL? = nil,
        matchSystemProcessName: Bool = true
    ) -> Bool {
        let lockURL = lockFileURL(stateDirectory: stateDirectory)
        let pidURL = pidFileURL(stateDirectory: stateDirectory)

        let stopped = (try? ProcessSingletonGuard.withExclusiveLock(lockURL: lockURL) {
            var pids: [pid_t] = []
            if matchSystemProcessName {
                pids = runningSunshinePids(stateDirectory: stateDirectory, matchPidFileByProcessName: false)
            } else if let recorded = ProcessSingletonGuard.readPidFile(at: pidURL),
                      ProcessSingletonGuard.isPidAlive(recorded) {
                pids = [recorded]
            }
            if !pids.isEmpty {
                ProcessSingletonGuard.terminatePids(pids, graceSeconds: 2.0)
            }
            ProcessSingletonGuard.removePidFile(at: pidURL)
            if matchSystemProcessName {
                return runningSunshinePids(stateDirectory: stateDirectory).isEmpty
            }
            return true
        }) ?? false
        return stopped
    }

    public static func provisionCredentials(
        sunshineExecutable: String,
        username: String,
        password: String
    ) -> (ok: Bool, message: String) {
        guard EngineManager.isExecutableFile(sunshineExecutable) else {
            return (false, "找不到 Sunshine 可执行文件。")
        }
        guard !username.isEmpty, !username.contains(where: { $0.isWhitespace }), !DeviceProfile.containsControlCharacter(username),
              !password.isEmpty, !password.contains(where: { $0.isWhitespace }), !DeviceProfile.containsControlCharacter(password) else {
            return (false, "Sunshine 管理员用户名或密码格式无效。")
        }

        do {
            let configURL = try resolveConfigURL(sunshineExecutable: sunshineExecutable)
            try ensureSafeLocalConfig(at: configURL, isManagedInstall: isManagedSunshinePath(sunshineExecutable))
            _ = stopSunshineHost()

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: sunshineExecutable)
            proc.currentDirectoryURL = URL(fileURLWithPath: sunshineExecutable).deletingLastPathComponent()
            proc.arguments = ["--creds", username, password]
            let errPipe = Pipe()
            proc.standardOutput = Pipe()
            proc.standardError = errPipe
            try proc.run()

            let deadline = Date().addingTimeInterval(8.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if proc.isRunning {
                proc.terminate()
                return (false, "配置 Sunshine 管理员凭据超时。")
            }
            if proc.terminationStatus != 0 {
                let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return (false, errText.isEmpty ? "Sunshine 凭据配置失败（退出码 \(proc.terminationStatus)）。" : "Sunshine 凭据配置失败：\(errText)")
            }
            return (true, "已同步 Sunshine 托管凭据。")
        } catch {
            return (false, "配置 Sunshine 凭据失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Local HTTPS 47990 API

    public static func verifyLocalCredentials(
        username: String,
        password: String,
        baseURL: URL? = nil,
        urlSession: URLSession? = nil
    ) async -> (reachable: Bool, authorized: Bool) {
        let base = baseURL ?? URL(string: "https://127.0.0.1:\(defaultControlPort)")!
        let (session, owns) = makeLocalSession(urlSession: urlSession, timeout: 3.0)
        defer { if owns { session.invalidateAndCancel() } }

        let endpoint = base.appendingPathComponent("api/config")
        var req = URLRequest(url: endpoint, timeoutInterval: 3.0)
        req.httpMethod = "GET"
        req.setValue(basicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")

        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return (false, false) }
            if http.statusCode == 401 || http.statusCode == 403 {
                return (true, false)
            }
            return (true, (200...299).contains(http.statusCode))
        } catch {
            return (false, false)
        }
    }

    public static func getPendingPairings(
        username: String,
        password: String,
        baseURL: URL? = nil,
        urlSession: URLSession? = nil
    ) async -> SunshinePendingPairingsQueryResult {
        let base = baseURL ?? URL(string: "https://127.0.0.1:\(defaultControlPort)")!
        let (session, owns) = makeLocalSession(urlSession: urlSession, timeout: 6.0)
        defer { if owns { session.invalidateAndCancel() } }

        let endpoint = base.appendingPathComponent("api/pin")
        var req = URLRequest(url: endpoint, timeoutInterval: 6.0)
        req.httpMethod = "GET"
        req.setValue(basicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return SunshinePendingPairingsQueryResult(supported: false, isUnauthorized: false, isUnreachable: true, pairings: [])
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return SunshinePendingPairingsQueryResult(supported: true, isUnauthorized: true, isUnreachable: false, pairings: [])
            }
            if http.statusCode == 404 || http.statusCode == 405 || !(200...299).contains(http.statusCode) {
                return SunshinePendingPairingsQueryResult(supported: false, isUnauthorized: false, isUnreachable: false, pairings: [])
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = obj["pairings"] as? [[String: Any]] else {
                return SunshinePendingPairingsQueryResult(supported: false, isUnauthorized: false, isUnreachable: false, pairings: [])
            }

            var list: [SunshinePendingPairing] = []
            for item in arr {
                if let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                    list.append(SunshinePendingPairing(
                        id: id,
                        name: item["name"] as? String,
                        address: item["address"] as? String
                    ))
                }
            }
            return SunshinePendingPairingsQueryResult(supported: true, isUnauthorized: false, isUnreachable: false, pairings: list)
        } catch {
            return SunshinePendingPairingsQueryResult(supported: false, isUnauthorized: false, isUnreachable: true, pairings: [])
        }
    }

    public static func tryFetchCsrfToken(
        username: String,
        password: String,
        baseURL: URL? = nil,
        urlSession: URLSession? = nil
    ) async -> String? {
        let base = baseURL ?? URL(string: "https://127.0.0.1:\(defaultControlPort)")!
        let (session, owns) = makeLocalSession(urlSession: urlSession, timeout: 3.0)
        defer { if owns { session.invalidateAndCancel() } }

        let endpoint = base.appendingPathComponent("api/csrf-token")
        var req = URLRequest(url: endpoint, timeoutInterval: 3.0)
        req.httpMethod = "GET"
        req.setValue(basicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tok = obj["csrf_token"] as? String,
                  !tok.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return tok
        } catch {
            return nil
        }
    }

    public static func orderPendingPairings(
        _ pairings: [SunshinePendingPairing],
        remoteClientIp: String?
    ) -> [SunshinePendingPairing] {
        guard pairings.count > 1 else { return pairings }
        let targetIp = normalizeIpAddress(remoteClientIp)
        var matched: [SunshinePendingPairing] = []
        var others: [SunshinePendingPairing] = []

        for p in pairings.reversed() {
            let pIp = normalizeIpAddress(p.address)
            if let targetIp, let pIp, targetIp.caseInsensitiveCompare(pIp) == .orderedSame {
                matched.append(p)
            } else {
                others.append(p)
            }
        }
        return matched.isEmpty ? others : (matched + others)
    }

    public static func submitPairingPinDetailed(
        pin: String,
        clientName: String,
        username: String,
        password: String,
        baseURL: URL? = nil,
        urlSession: URLSession? = nil,
        remoteClientIp: String? = nil
    ) async -> SunshinePinSubmitResult {
        let normalizedPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedPin.count == 4 && normalizedPin.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
            return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: false, message: "PIN 码必须为 4 位数字。")
        }

        let normalizedClient = clientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "RemoteDesk-Client"
            : clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = baseURL ?? URL(string: "https://127.0.0.1:\(defaultControlPort)")!
        let (session, owns) = makeLocalSession(urlSession: urlSession, timeout: 20.0)
        defer { if owns { session.invalidateAndCancel() } }

        var pending = await getPendingPairings(username: username, password: password, baseURL: base, urlSession: session)
        if pending.isUnauthorized {
            return SunshinePinSubmitResult(success: false, isUnauthorized: true, isUnreachable: false, message: "Sunshine 管理员凭据鉴权失败（HTTP 401）。")
        }
        if pending.isUnreachable {
            return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: true, message: "无法连接本地 Sunshine API。")
        }

        if pending.supported {
            var pairings = pending.pairings
            if pairings.isEmpty {
                let deadline = Date().addingTimeInterval(3.0)
                while Date() < deadline && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    pending = await getPendingPairings(username: username, password: password, baseURL: base, urlSession: session)
                    if pending.isUnauthorized {
                        return SunshinePinSubmitResult(success: false, isUnauthorized: true, isUnreachable: false, message: "Sunshine 管理员凭据鉴权失败（HTTP 401）。")
                    }
                    if pending.isUnreachable {
                        return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: true, message: "无法连接本地 Sunshine API。")
                    }
                    if !pending.supported || !pending.pairings.isEmpty {
                        pairings = pending.pairings
                        break
                    }
                }
            }

            if pending.supported {
                if pairings.isEmpty {
                    return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: false, message: "Sunshine 暂未收到待配对会话（请确认目标主机 47989 端口可达且配对未超时）。")
                }

                let ordered = orderPendingPairings(pairings, remoteClientIp: remoteClientIp)
                let csrf = await tryFetchCsrfToken(username: username, password: password, baseURL: base, urlSession: session)
                var lastFailure: SunshinePinSubmitResult? = nil

                for candidate in ordered {
                    let payload: [String: Any] = [
                        "pairing_id": candidate.id,
                        "pin": normalizedPin,
                        "name": normalizedClient,
                    ]
                    let bodyData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
                    let res = await postPinWithCsrfRetry(
                        baseURL: base,
                        session: session,
                        username: username,
                        password: password,
                        bodyData: bodyData,
                        csrfToken: csrf
                    )
                    if res.success || res.isUnauthorized || res.isUnreachable {
                        return res
                    }
                    lastFailure = res
                }

                return lastFailure ?? SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: false, message: "Sunshine 未匹配到待配对会话（可能超时或已配对）。")
            }
        }

        // Legacy Sunshine API without pairing_id
        let legacyPayload: [String: Any] = ["pin": normalizedPin, "name": normalizedClient]
        let legacyData = (try? JSONSerialization.data(withJSONObject: legacyPayload)) ?? Data()
        return await postPinWithCsrfRetry(
            baseURL: base,
            session: session,
            username: username,
            password: password,
            bodyData: legacyData,
            csrfToken: nil
        )
    }

    @discardableResult
    public static func closeActiveApp(
        username: String,
        password: String,
        baseURL: URL? = nil,
        urlSession: URLSession? = nil
    ) async -> Bool {
        let base = baseURL ?? URL(string: "https://127.0.0.1:\(defaultControlPort)")!
        let (session, owns) = makeLocalSession(urlSession: urlSession, timeout: 3.0)
        defer { if owns { session.invalidateAndCancel() } }

        var csrf = await tryFetchCsrfToken(username: username, password: password, baseURL: base, urlSession: session)
        let bodyData = Data("{}".utf8)
        for attempt in 0..<2 {
            let endpoint = base.appendingPathComponent("api/apps/close")
            var req = URLRequest(url: endpoint, timeoutInterval: 3.0)
            req.httpMethod = "POST"
            req.setValue(basicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            if let tok = csrf, !tok.isEmpty {
                req.setValue(tok, forHTTPHeaderField: "X-CSRF-Token")
            }
            req.httpBody = bodyData

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { return false }
                if (200...299).contains(http.statusCode) {
                    return true
                }
                let apiErr = extractApiError(from: data)
                if http.statusCode == 400 && attempt == 0,
                   let apiErr, apiErr.localizedCaseInsensitiveContains("CSRF") {
                    csrf = await tryFetchCsrfToken(username: username, password: password, baseURL: base, urlSession: session)
                    if let tok = csrf, !tok.isEmpty {
                        continue
                    }
                }
                return false
            } catch {
                return false
            }
        }
        return false
    }

    // MARK: - Private

    private static func postPinWithCsrfRetry(
        baseURL: URL,
        session: URLSession,
        username: String,
        password: String,
        bodyData: Data,
        csrfToken: String?
    ) async -> SunshinePinSubmitResult {
        var tokenToUse = csrfToken
        for attempt in 0..<2 {
            let endpoint = baseURL.appendingPathComponent("api/pin")
            var req = URLRequest(url: endpoint, timeoutInterval: 20.0)
            req.httpMethod = "POST"
            req.setValue(basicAuthHeader(username: username, password: password), forHTTPHeaderField: "Authorization")
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            if let tok = tokenToUse, !tok.isEmpty {
                req.setValue(tok, forHTTPHeaderField: "X-CSRF-Token")
            }
            req.httpBody = bodyData

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: true, message: "无法连接本地 Sunshine API。")
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    return SunshinePinSubmitResult(success: false, isUnauthorized: true, isUnreachable: false, message: "Sunshine 管理员凭据鉴权失败（HTTP \(http.statusCode)）。")
                }

                let apiErr = extractApiError(from: data)
                if http.statusCode == 400 && attempt == 0,
                   let apiErr, apiErr.localizedCaseInsensitiveContains("CSRF") {
                    tokenToUse = await tryFetchCsrfToken(username: username, password: password, baseURL: baseURL, urlSession: session)
                    if let tok = tokenToUse, !tok.isEmpty {
                        continue
                    }
                }

                if !(200...299).contains(http.statusCode) {
                    let msg = (apiErr?.isEmpty == false)
                        ? "Sunshine 配对接口拒绝请求（HTTP \(http.statusCode)：\(apiErr!)）。"
                        : "Sunshine 配对接口拒绝请求（HTTP \(http.statusCode)）。"
                    return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: false, message: msg)
                }

                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let statusVal = obj["status"] {
                    let ok: Bool
                    if let b = statusVal as? Bool {
                        ok = b
                    } else if let s = statusVal as? String {
                        ok = s.caseInsensitiveCompare("true") == .orderedSame
                    } else {
                        ok = false
                    }
                    if ok {
                        return SunshinePinSubmitResult(success: true, isUnauthorized: false, isUnreachable: false, message: "Sunshine 已静默完成配对。")
                    }
                    let msg = (apiErr?.isEmpty == false)
                        ? "Sunshine 配对未通过：\(apiErr!)"
                        : "Sunshine 未匹配到待配对会话（可能超时或已配对）。"
                    return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: false, message: msg)
                }

                return SunshinePinSubmitResult(success: true, isUnauthorized: false, isUnreachable: false, message: "Sunshine 已静默完成配对。")
            } catch {
                return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: true, message: "无法连接本地 Sunshine API：\(error.localizedDescription)")
            }
        }
        return SunshinePinSubmitResult(success: false, isUnauthorized: false, isUnreachable: false, message: "Sunshine 配对请求未通过 CSRF 校验。")
    }

    private static func extractApiError(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["error", "message"] {
            if let s = obj[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func basicAuthHeader(username: String, password: String) -> String {
        "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }

    private static func makeLocalSession(urlSession: URLSession?, timeout: TimeInterval) -> (URLSession, Bool) {
        if let urlSession {
            return (urlSession, false)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        return (URLSession(configuration: cfg, delegate: LocalSelfSignedTlsDelegate(), delegateQueue: nil), true)
    }

    private static func upsertConfigKey(_ lines: inout [String], key: String, value: String) {
        let entry = "\(key) = \(value)"
        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") || trimmed.isEmpty { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                if k.caseInsensitiveCompare(key) == .orderedSame {
                    lines[i] = entry
                    return
                }
            }
        }
        lines.append(entry)
    }

    private static func insertConfigKeyIfMissing(_ lines: inout [String], key: String, value: String) {
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") || trimmed.isEmpty { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                if k.caseInsensitiveCompare(key) == .orderedSame {
                    return
                }
            }
        }
        lines.append("\(key) = \(value)")
    }

    private static func normalizeIpAddress(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        if let scope = trimmed.firstIndex(of: "%") {
            trimmed = String(trimmed[..<scope])
        }
        if trimmed.lowercased().hasPrefix("::ffff:") {
            trimmed = String(trimmed.dropFirst(7))
        }
        return trimmed.isEmpty ? nil : trimmed
    }
}

private final class LocalSelfSignedTlsDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
#endif
