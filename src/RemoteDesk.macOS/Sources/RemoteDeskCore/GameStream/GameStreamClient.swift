import Foundation
import CryptoKit
import CommonCrypto
import Security

public struct GameStreamServerInfo: Equatable, Sendable {
    public let hostName: String
    public let appVersion: String
    public let gfeVersion: String
    public let pairStatus: Int
    public let serverCodecModeSupport: Int
    public let currentGameId: Int
    public let majorVersion: Int

    public init(
        hostName: String,
        appVersion: String,
        gfeVersion: String,
        pairStatus: Int,
        serverCodecModeSupport: Int,
        currentGameId: Int,
        majorVersion: Int
    ) {
        self.hostName = hostName
        self.appVersion = appVersion
        self.gfeVersion = gfeVersion
        self.pairStatus = pairStatus
        self.serverCodecModeSupport = serverCodecModeSupport
        self.currentGameId = currentGameId
        self.majorVersion = majorVersion
    }
}

public struct GameStreamAppInfo: Equatable, Sendable, Identifiable {
    public let id: Int
    public let title: String

    public init(id: Int, title: String) {
        self.id = id
        self.title = title
    }
}

public struct GameStreamLaunchResult: Equatable, Sendable {
    public let sessionUrl: String
    public let remoteInputAesKey: Data
    public let remoteInputAesIv: Data

    public init(sessionUrl: String, remoteInputAesKey: Data, remoteInputAesIv: Data) {
        self.sessionUrl = sessionUrl
        self.remoteInputAesKey = remoteInputAesKey
        self.remoteInputAesIv = remoteInputAesIv
    }
}

public final class GameStreamClient: @unchecked Sendable {
    public static let httpPort = 47989
    public static let httpsPort = 47984
    private static let defaultHttpTimeout: TimeInterval = 8.0
    private static let pairTimeout: TimeInterval = 25.0

    public let identity: GameStreamIdentity
    private let customSession: URLSession?
    private let httpTimeout: TimeInterval

    public init(
        identity: GameStreamIdentity,
        urlSession: URLSession? = nil,
        httpTimeout: TimeInterval? = nil
    ) {
        self.identity = identity
        self.customSession = urlSession
        self.httpTimeout = (httpTimeout ?? 0) > 0 ? httpTimeout! : Self.defaultHttpTimeout
    }

    public func getServerInfo(host: String) async throws -> GameStreamServerInfo {
        let uriHost = try DeviceProfile.formatHostForUri(host)
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        do {
            let httpsXml = try await sendHttpsGet(
                urlString: "https://\(uriHost):\(Self.httpsPort)/serverinfo?uniqueid=\(identity.uniqueId)&uuid=\(uuid)",
                timeout: httpTimeout
            )
            return try Self.parseServerInfoXml(httpsXml)
        } catch {
            if Task.isCancelled { throw error }
            let httpUuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let httpXml = try await sendHttpGet(
                urlString: "http://\(uriHost):\(Self.httpPort)/serverinfo?uniqueid=\(identity.uniqueId)&uuid=\(httpUuid)",
                timeout: httpTimeout
            )
            return try Self.parseServerInfoXml(httpXml)
        }
    }

    public func pairWithPin(
        host: String,
        pin: String,
        onPinReady: (@Sendable () async throws -> Void)? = nil
    ) async throws -> (success: Bool, message: String) {
        let normalizedPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedPin.count == 4 && normalizedPin.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
            return (false, "PIN 码必须为 4 位数字。")
        }

        let uriHost = try DeviceProfile.formatHostForUri(host)
        let serverInfo = try await getServerInfo(host: host)
        if serverInfo.pairStatus == 1 {
            return (true, "目标主机已完成配对。")
        }

        let useSha256 = serverInfo.majorVersion >= 7
        let hashLen = useSha256 ? 32 : 20

        // Step 1: Salt + AES-128 key derived from Hash(salt || ASCII(pin))[0..<16]
        let salt = CryptoHexHelpers.randomBytes(16)
        var saltPlusPin = Data(capacity: 20)
        saltPlusPin.append(salt)
        saltPlusPin.append(Data(normalizedPin.utf8))
        let aesKey = Data(Self.computeHash(saltPlusPin, useSha256: useSha256).prefix(16))

        let certUrl = "http://\(uriHost):\(Self.httpPort)/pair?uniqueid=\(identity.uniqueId)&devicename=roth&updateState=1&phrase=getservercert&salt=\(CryptoHexHelpers.toLowerHex(salt))&clientcert=\(identity.clientCertPemHex)"

        // Run getservercert and onPinReady concurrently so Sunshine 2026 doesn't deadlock.
        let getCertTask = Task<String, Error> {
            try await self.sendHttpGet(urlString: certUrl, timeout: Self.pairTimeout)
        }
        var pinTask: Task<Void, Error>? = nil
        defer {
            getCertTask.cancel()
            pinTask?.cancel()
        }

        if let onPinReady {
            try? await Task.sleep(nanoseconds: 300_000_000)
            pinTask = Task {
                try await onPinReady()
            }
        }

        let certXml: String
        do {
            certXml = try await getCertTask.value
        } catch {
            if let pinTask {
                do {
                    try await pinTask.value
                } catch {
                    throw error
                }
            }
            throw error
        }

        let certElements = try SimpleXmlParser.parse(certXml)
        if certElements.intValue("paired", default: 0) != 1 {
            if let pinTask {
                _ = try await pinTask.value
            }
            return (false, "Sunshine 拒绝了证书交换请求（可能配对已被取消）。")
        }

        guard let plainCertHex = certElements.textValue("plaincert")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !plainCertHex.isEmpty,
              let plainCertAscii = CryptoHexHelpers.fromHex(plainCertHex),
              let serverCertPem = String(data: plainCertAscii, encoding: .utf8) ?? String(data: plainCertAscii, encoding: .ascii) else {
            return (false, "目标主机未返回服务端证书。")
        }

        let (serverCertDer, serverCertSig) = try GameStreamIdentity.extractCertificateSignatureBytes(from: serverCertPem)

        // Step 2: Client challenge
        let clientChallenge = CryptoHexHelpers.randomBytes(16)
        let encClientChallenge = try Self.aes128EcbEncrypt(key16: aesKey, input: clientChallenge)
        let challengeUrl = "http://\(uriHost):\(Self.httpPort)/pair?uniqueid=\(identity.uniqueId)&devicename=roth&updateState=1&clientchallenge=\(CryptoHexHelpers.toLowerHex(encClientChallenge))"
        let challengeDoc = try SimpleXmlParser.parse(try await sendHttpGet(urlString: challengeUrl, timeout: Self.pairTimeout))
        guard challengeDoc.intValue("paired", default: 0) == 1 else {
            return (false, "配对质询失败（PIN 码可能不匹配）。")
        }

        guard let challengeRespHex = challengeDoc.textValue("challengeresponse")?.trimmingCharacters(in: .whitespacesAndNewlines),
              let challengeRespEnc = CryptoHexHelpers.fromHex(challengeRespHex) else {
            return (false, "目标主机未返回 challengeresponse。")
        }

        let decChallengeResp = try Self.aes128EcbDecrypt(key16: aesKey, input: challengeRespEnc)
        guard decChallengeResp.count >= hashLen + 16 else {
            return (false, "challengeresponse 长度无效。")
        }
        let serverResponseHash = decChallengeResp.prefix(hashLen)
        let serverChallenge = decChallengeResp.subdata(in: hashLen..<(hashLen + 16))

        // Step 3: Client secret + response hash
        let clientSecret = CryptoHexHelpers.randomBytes(16)
        var respInput = Data()
        respInput.append(serverChallenge)
        respInput.append(identity.clientCertSignature)
        respInput.append(clientSecret)
        let challengeRespHash = Self.computeHash(respInput, useSha256: useSha256)
        let encRespHash = try Self.aes128EcbEncrypt(key16: aesKey, input: Self.padToBlock16(challengeRespHash))
        let serverRespUrl = "http://\(uriHost):\(Self.httpPort)/pair?uniqueid=\(identity.uniqueId)&devicename=roth&updateState=1&serverchallengeresp=\(CryptoHexHelpers.toLowerHex(encRespHash))"
        let pairingSecretDoc = try SimpleXmlParser.parse(try await sendHttpGet(urlString: serverRespUrl, timeout: Self.pairTimeout))
        guard pairingSecretDoc.intValue("paired", default: 0) == 1 else {
            return (false, "服务端响应校验未通过。")
        }

        guard let pairingSecretHex = pairingSecretDoc.textValue("pairingsecret")?.trimmingCharacters(in: .whitespacesAndNewlines),
              let pairingSecretBytes = CryptoHexHelpers.fromHex(pairingSecretHex),
              pairingSecretBytes.count > 16 else {
            return (false, "目标主机未返回有效的 pairingsecret。")
        }

        let serverSecret = pairingSecretBytes.prefix(16)
        let serverSig = pairingSecretBytes.dropFirst(16)

        // Step 4: Verify server RSA signature over serverSecret & verify serverResponseHash
        let sigValid = try GameStreamIdentity.verifySignature(
            certificateDer: serverCertDer,
            data: Data(serverSecret),
            signature: Data(serverSig),
            useSha256: useSha256
        )
        guard sigValid else {
            return (false, "目标主机 RSA 签名校验失败，请检查网络安全。")
        }

        var expectedServerHashInput = Data()
        expectedServerHashInput.append(clientChallenge)
        expectedServerHashInput.append(serverCertSig)
        expectedServerHashInput.append(serverSecret)
        let expectedServerHash = Self.computeHash(expectedServerHashInput, useSha256: useSha256)
        guard CryptoHexHelpers.constantTimeEqual(expectedServerHash, Data(serverResponseHash)) else {
            return (false, "PIN 码校验失败（主机密钥不一致）。")
        }

        // Step 5: Sign clientSecret and send clientpairingsecret
        let clientSig = try identity.signData(clientSecret, useSha256: useSha256)
        var clientPairingSecret = Data(capacity: clientSecret.count + clientSig.count)
        clientPairingSecret.append(clientSecret)
        clientPairingSecret.append(clientSig)
        let clientSecretUrl = "http://\(uriHost):\(Self.httpPort)/pair?uniqueid=\(identity.uniqueId)&devicename=roth&updateState=1&clientpairingsecret=\(CryptoHexHelpers.toLowerHex(clientPairingSecret))"
        let clientSecretDoc = try SimpleXmlParser.parse(try await sendHttpGet(urlString: clientSecretUrl, timeout: Self.pairTimeout))
        guard clientSecretDoc.intValue("paired", default: 0) == 1 else {
            return (false, "客户端配对凭据提交失败。")
        }

        // Step 6: Final mTLS HTTPS pairchallenge
        let challengeVerifyUrl = "https://\(uriHost):\(Self.httpsPort)/pair?uniqueid=\(identity.uniqueId)&devicename=roth&updateState=1&phrase=pairchallenge"
        let finalDoc = try SimpleXmlParser.parse(try await sendHttpsGet(urlString: challengeVerifyUrl, timeout: Self.pairTimeout))
        guard finalDoc.intValue("paired", default: 0) == 1 else {
            return (false, "HTTPS mTLS 最终配对校验未通过。")
        }

        if let pinTask {
            _ = try? await pinTask.value
        }

        return (true, "原生加密配对已完成。")
    }

    public func getAppList(host: String) async throws -> [GameStreamAppInfo] {
        let uriHost = try DeviceProfile.formatHostForUri(host)
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let xml = try await sendHttpsGet(
            urlString: "https://\(uriHost):\(Self.httpsPort)/applist?uniqueid=\(identity.uniqueId)&uuid=\(uuid)",
            timeout: httpTimeout
        )
        return try Self.parseAppListXml(xml)
    }

    public func launchOrResume(
        host: String,
        appId: Int,
        width: Int,
        height: Int,
        fps: Int,
        resumeIfRunning: Bool
    ) async throws -> GameStreamLaunchResult {
        let uriHost = try DeviceProfile.formatHostForUri(host)
        let rikey = CryptoHexHelpers.randomBytes(16)
        let rikeyIdBytesRaw = CryptoHexHelpers.randomBytes(4)
        let rikeyIdInt = rikeyIdBytesRaw.withUnsafeBytes { $0.load(as: Int32.self) }
        var beKeyId = rikeyIdInt.bigEndian
        var riIv = Data(count: 16)
        withUnsafeBytes(of: &beKeyId) { src in
            riIv.replaceSubrange(0..<4, with: src)
        }

        let verb = resumeIfRunning ? "resume" : "launch"
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let url = "https://\(uriHost):\(Self.httpsPort)/\(verb)" +
            "?uniqueid=\(identity.uniqueId)" +
            "&uuid=\(uuid)" +
            "&appid=\(appId)" +
            "&mode=\(width)x\(height)x\(fps)" +
            "&additionalStates=1" +
            "&sops=0" +
            "&rikey=\(CryptoHexHelpers.toLowerHex(rikey))" +
            "&rikeyid=\(rikeyIdInt)" +
            "&localAudioPlayMode=0" +
            "&surroundAudioInfo=196610" +
            "&remoteControllersBitmap=0" +
            "&gcmap=0" +
            "&gcpersist=0" +
            "&corever=1"

        let xml = try await sendHttpsGet(urlString: url, timeout: 15.0)
        let sessionUrl = try Self.parseLaunchXml(xml, verb: verb)
        return GameStreamLaunchResult(sessionUrl: sessionUrl, remoteInputAesKey: rikey, remoteInputAesIv: riIv)
    }

    public func cancelSession(host: String) async {
        guard let uriHost = try? DeviceProfile.formatHostForUri(host) else { return }
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        _ = try? await sendHttpsGet(
            urlString: "https://\(uriHost):\(Self.httpsPort)/cancel?uniqueid=\(identity.uniqueId)&uuid=\(uuid)",
            timeout: 4.0
        )
    }

    // MARK: - XML Parsing

    public static func parseServerInfoXml(_ xml: String) throws -> GameStreamServerInfo {
        let doc = try SimpleXmlParser.parse(xml)
        if let codeStr = doc.rootAttributes["status_code"],
           let code = Int(codeStr.trimmingCharacters(in: .whitespacesAndNewlines)),
           code != 200 {
            let statusMsg = doc.rootAttributes["status_message"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw RemoteDeskError.invalidData(
                statusMsg.isEmpty
                    ? "Sunshine /serverinfo 返回状态码 \(code)。"
                    : "Sunshine /serverinfo 返回状态码 \(code)：\(statusMsg)"
            )
        }

        let appVersion = doc.textValue("appversion") ?? "7.1.431.-1"
        let major = parseMajorVersion(appVersion)
        return GameStreamServerInfo(
            hostName: doc.textValue("hostname") ?? "Sunshine-Host",
            appVersion: appVersion,
            gfeVersion: doc.textValue("GfeVersion") ?? "3.23.0.74",
            pairStatus: doc.intValue("PairStatus", default: 0),
            serverCodecModeSupport: doc.intValue("ServerCodecModeSupport", default: 1),
            currentGameId: doc.intValue("currentgame", default: 0),
            majorVersion: major
        )
    }

    public static func parseAppListXml(_ xml: String) throws -> [GameStreamAppInfo] {
        let doc = try SimpleXmlParser.parse(xml)
        var apps: [GameStreamAppInfo] = []
        for app in doc.apps {
            if let idStr = app["ID"] ?? app["id"],
               let id = Int(idStr.trimmingCharacters(in: .whitespacesAndNewlines)),
               let title = (app["AppTitle"] ?? app["apptitle"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty {
                apps.append(GameStreamAppInfo(id: id, title: title))
            }
        }
        return apps
    }

    public static func parseLaunchXml(_ xml: String, verb: String) throws -> String {
        let doc = try SimpleXmlParser.parse(xml)
        let tagName = verb.caseInsensitiveCompare("resume") == .orderedSame ? "resume" : "gamesession"
        let status = doc.intValue(tagName, default: 0)
        if status == 0 {
            let msg = doc.rootAttributes["status_message"] ?? "主机未能启动串流会话。"
            throw RemoteDeskError.networkError(msg)
        }
        return doc.textValue("sessionUrl0") ?? ""
    }

    // MARK: - Crypto Helpers

    public static func computeHash(_ data: Data, useSha256: Bool) -> Data {
        if useSha256 {
            return Data(SHA256.hash(data: data))
        } else {
            return Data(Insecure.SHA1.hash(data: data))
        }
    }

    public static func aes128EcbEncrypt(key16: Data, input: Data) throws -> Data {
        try aes128EcbTransform(operation: CCOperation(kCCEncrypt), key16: key16, input: input)
    }

    public static func aes128EcbDecrypt(key16: Data, input: Data) throws -> Data {
        try aes128EcbTransform(operation: CCOperation(kCCDecrypt), key16: key16, input: input)
    }

    private static func aes128EcbTransform(operation: CCOperation, key16: Data, input: Data) throws -> Data {
        guard key16.count == 16 else {
            throw RemoteDeskError.cryptoError("AES-128 密钥长度必须为 16 字节。")
        }
        guard input.count % 16 == 0 else {
            throw RemoteDeskError.cryptoError("AES-128-ECB 输入长度必须为 16 的倍数。")
        }
        let outCapacity = input.count + kCCBlockSizeAES128
        var out = Data(count: outCapacity)
        var outMoved = 0
        let status: CCCryptorStatus = out.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key16.withUnsafeBytes { keyPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress,
                        key16.count,
                        nil,
                        inPtr.baseAddress,
                        input.count,
                        outPtr.baseAddress,
                        outCapacity,
                        &outMoved
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw RemoteDeskError.cryptoError("AES-128-ECB 加解密失败（状态码 \(status)）。")
        }
        out.count = outMoved
        return out
    }

    private static func padToBlock16(_ data: Data) -> Data {
        let rem = data.count % 16
        if rem == 0 { return data }
        var padded = data
        padded.append(Data(count: 16 - rem))
        return padded
    }

    private static func parseMajorVersion(_ appVersion: String) -> Int {
        let head = appVersion.split(separator: ".").first.map(String.init) ?? appVersion
        return Int(head) ?? 7
    }

    // MARK: - HTTP/HTTPS Transport

    private func sendHttpGet(urlString: String, timeout: TimeInterval) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw RemoteDeskError.validationError("无效的 GameStream URL：\(urlString)")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"

        let session: URLSession
        let owns: Bool
        if let customSession {
            session = customSession
            owns = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.timeoutIntervalForRequest = timeout
            cfg.timeoutIntervalForResource = timeout
            session = URLSession(configuration: cfg)
            owns = true
        }
        defer { if owns { session.invalidateAndCancel() } }

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RemoteDeskError.networkError("GameStream HTTP 错误（\(http.statusCode)）。")
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) ?? ""
    }

    private func sendHttpsGet(urlString: String, timeout: TimeInterval) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw RemoteDeskError.validationError("无效的 GameStream HTTPS URL：\(urlString)")
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"

        let session: URLSession
        let owns: Bool
        if let customSession {
            session = customSession
            owns = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.connectionProxyDictionary = [:]
            cfg.timeoutIntervalForRequest = timeout
            cfg.timeoutIntervalForResource = timeout
            let delegate = GameStreamTlsDelegate(identity: identity)
            session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            owns = true
        }
        defer { if owns { session.invalidateAndCancel() } }

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RemoteDeskError.networkError("GameStream HTTPS 错误（\(http.statusCode)）。")
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) ?? ""
    }
}

private final class GameStreamTlsDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let identity: GameStreamIdentity

    init(identity: GameStreamIdentity) {
        self.identity = identity
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        if method == NSURLAuthenticationMethodClientCertificate {
            if let secId = identity.resolveSecIdentity() {
                let cred = URLCredential(identity: secId, certificates: [identity.certificate], persistence: .forSession)
                completionHandler(.useCredential, cred)
                return
            }
        }
        completionHandler(.performDefaultHandling, nil)
    }
}

/// Minimal Foundation `XMLParser` wrapper for GameStream `/serverinfo`, `/pair`, `/applist`, `/launch`.
private final class SimpleXmlParser: NSObject, XMLParserDelegate {
    struct ParsedDoc {
        var rootAttributes: [String: String] = [:]
        var topLevelElements: [String: String] = [:] // lowercased name -> value
        var apps: [[String: String]] = []

        func textValue(_ name: String) -> String? {
            topLevelElements[name.lowercased()]
        }

        func intValue(_ name: String, default fallback: Int) -> Int {
            guard let raw = textValue(name)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let val = Int(raw) else {
                return fallback
            }
            return val
        }
    }

    private var doc = ParsedDoc()
    private var depth = 0
    private var currentElement = ""
    private var currentText = ""
    private var insideApp = false
    private var currentApp: [String: String] = [:]
    private var parseError: Error?

    static func parse(_ xml: String) throws -> ParsedDoc {
        let trimmed = xml.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw RemoteDeskError.invalidData("Sunshine 返回了空响应。")
        }
        let handler = SimpleXmlParser()
        let parser = XMLParser(data: data)
        parser.delegate = handler
        guard parser.parse(), handler.parseError == nil else {
            throw RemoteDeskError.invalidData("无法解析 Sunshine XML 响应。")
        }
        return handler.doc
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if depth == 0 {
            doc.rootAttributes = attributeDict
        }
        depth += 1
        currentElement = elementName
        currentText = ""
        if elementName.caseInsensitiveCompare("App") == .orderedSame {
            insideApp = true
            currentApp = [:]
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName.caseInsensitiveCompare("App") == .orderedSame {
            insideApp = false
            doc.apps.append(currentApp)
            currentApp = [:]
        } else if insideApp {
            currentApp[elementName] = currentText
        } else if depth == 2 {
            doc.topLevelElements[elementName.lowercased()] = currentText
        }
        depth = max(0, depth - 1)
        currentElement = ""
        currentText = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError
    }
}
