import Foundation

public struct ReleaseAssetInfo: Codable, Equatable, Sendable {
    public let name: String
    public let downloadUrl: String
    public let sizeBytes: Int64

    public init(name: String, downloadUrl: String, sizeBytes: Int64) {
        self.name = name
        self.downloadUrl = downloadUrl
        self.sizeBytes = sizeBytes
    }
}

public struct ReleaseCheckResult: Equatable, Sendable {
    public let isUpdateAvailable: Bool
    public let currentVersion: String
    public let latestVersion: String
    public let tagName: String
    public let releaseName: String
    public let releaseNotes: String
    public let releasePageUrl: String
    public let setupAsset: ReleaseAssetInfo?

    public init(
        isUpdateAvailable: Bool,
        currentVersion: String,
        latestVersion: String,
        tagName: String,
        releaseName: String,
        releaseNotes: String,
        releasePageUrl: String,
        setupAsset: ReleaseAssetInfo?
    ) {
        self.isUpdateAvailable = isUpdateAvailable
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.tagName = tagName
        self.releaseName = releaseName
        self.releaseNotes = releaseNotes
        self.releasePageUrl = releasePageUrl
        self.setupAsset = setupAsset
    }
}

public struct UpdateDownloadProgress: Equatable, Sendable {
    public let stage: String
    public let percentage: Double?
    public let bytesReceived: Int64
    public let totalBytes: Int64?

    public init(stage: String, percentage: Double?, bytesReceived: Int64, totalBytes: Int64?) {
        self.stage = stage
        self.percentage = percentage
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
    }
}

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let build: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int = 0, _ build: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.build = build
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        return lhs.build < rhs.build
    }
}

public final class AppUpdateService: @unchecked Sendable {
    public static let defaultRepository = "zhengbaiyang/remote-desk"
    private static let userAgent = "RemoteDesk"
    private static let maxRepositorySegmentLength = 100
    private static let maxReleaseNotesLength = 4000
    private static let maxFileNameLength = 120

    private let session: URLSession
    public let downloadDirectory: URL

    public init(urlSession: URLSession? = nil, downloadDirectory: URL? = nil) {
        if let urlSession {
            self.session = urlSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: cfg)
        }
        self.downloadDirectory = (downloadDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteDesk-Updates", isDirectory: true)).standardizedFileURL
    }

    public static func normalizeRepository(_ input: String?) throws -> String {
        guard let input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return defaultRepository
        }
        if DeviceProfile.containsControlCharacter(input) {
            throw RemoteDeskError.validationError("仓库地址包含非法控制字符。")
        }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: { $0.isWhitespace }) {
            throw RemoteDeskError.validationError("仓库地址不能包含空白字符。")
        }

        var rawPath: String
        if trimmed.contains("://") {
            let prefix = "https://github.com/"
            guard trimmed.lowercased().hasPrefix(prefix),
                  let comps = URLComponents(string: trimmed),
                  comps.scheme?.lowercased() == "https",
                  comps.host?.lowercased() == "github.com",
                  comps.port == nil,
                  comps.user == nil,
                  comps.password == nil,
                  comps.query == nil,
                  comps.fragment == nil else {
                throw RemoteDeskError.validationError("仅支持 GitHub HTTPS 仓库地址（https://github.com/owner/repo）。")
            }
            rawPath = String(trimmed.dropFirst(prefix.count))
        } else {
            rawPath = trimmed
        }

        while rawPath.hasSuffix("/") { rawPath.removeLast() }
        if rawPath.lowercased().hasSuffix(".git") {
            rawPath = String(rawPath.dropLast(4))
        }

        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count == 2,
              isValidRepoSegment(segments[0]),
              isValidRepoSegment(segments[1]) else {
            throw RemoteDeskError.validationError("仓库格式必须为 owner/repo 或 https://github.com/owner/repo。")
        }

        return "\(segments[0])/\(segments[1])"
    }

    public static func buildLatestReleaseApiUrl(_ repository: String?) throws -> String {
        let normalized = try normalizeRepository(repository)
        return "https://api.github.com/repos/\(normalized)/releases/latest"
    }

    public static func buildReleasesPageUrl(_ repository: String?) throws -> String {
        let normalized = try normalizeRepository(repository)
        return "https://github.com/\(normalized)/releases/latest"
    }

    public static func parseSemVersion(_ raw: String?) -> SemanticVersion? {
        guard let raw, !DeviceProfile.containsControlCharacter(raw) else { return nil }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }

        if text.count > 1 && (text.first == "v" || text.first == "V") {
            text.removeFirst()
        }

        if let suffixIdx = text.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            if suffixIdx == text.startIndex || text.index(after: suffixIdx) == text.endIndex {
                return nil
            }
            text = String(text[..<suffixIdx])
        }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 && parts.count <= 4 else { return nil }

        var nums: [Int] = []
        for part in parts {
            guard !part.isEmpty,
                  part.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let val = Int(part), val >= 0 else {
                return nil
            }
            nums.append(val)
        }

        switch nums.count {
        case 2: return SemanticVersion(nums[0], nums[1], 0, 0)
        case 3: return SemanticVersion(nums[0], nums[1], nums[2], 0)
        default: return SemanticVersion(nums[0], nums[1], nums[2], nums[3])
        }
    }

    public static func isNewerVersion(current: String?, latestTagOrVersion: String?) -> Bool {
        guard let cur = parseSemVersion(current),
              let lat = parseSemVersion(latestTagOrVersion) else {
            return false
        }
        return lat > cur
    }

    public static func parseLatestReleaseJson(
        _ json: String,
        currentVersion: String,
        repository: String? = nil,
        architecture: MacCpuArchitecture = .current
    ) throws -> ReleaseCheckResult {
        let normalizedRepo = try normalizeRepository(repository)
        let normalizedCurrent = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "0.0.0"
            : currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let data = json.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RemoteDeskError.invalidData("GitHub Release JSON 根节点必须为对象。")
        }

        let tagName = (root["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var releaseName = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if releaseName.isEmpty { releaseName = tagName }

        let releaseNotes = truncateReleaseNotes((root["body"] as? String) ?? "")
        let htmlUrl = (root["html_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let releasePageUrl = isValidHttpsUrl(htmlUrl) ? htmlUrl : (try buildReleasesPageUrl(normalizedRepo))

        let versionSource = !tagName.isEmpty ? tagName : releaseName
        let latestVersion = stripLeadingV(versionSource)
        let isUpdateAvailable = isNewerVersion(current: normalizedCurrent, latestTagOrVersion: versionSource)

        var assets: [ReleaseAssetInfo] = []
        if let rawAssets = root["assets"] as? [[String: Any]] {
            for item in rawAssets {
                guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                      let dl = (item["browser_download_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      isValidHttpsUrl(dl) else {
                    continue
                }
                let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                assets.append(ReleaseAssetInfo(name: name, downloadUrl: dl, sizeBytes: max(0, size)))
            }
        }

        let setupAsset = selectMacSetupAsset(assets, architecture: architecture)

        return ReleaseCheckResult(
            isUpdateAvailable: isUpdateAvailable,
            currentVersion: normalizedCurrent,
            latestVersion: latestVersion,
            tagName: tagName,
            releaseName: releaseName,
            releaseNotes: releaseNotes,
            releasePageUrl: releasePageUrl,
            setupAsset: setupAsset
        )
    }

    public static func selectMacSetupAsset(
        _ assets: [ReleaseAssetInfo],
        architecture: MacCpuArchitecture = .current
    ) -> ReleaseAssetInfo? {
        var best: ReleaseAssetInfo? = nil
        var bestTier = Int.max
        var bestScore = Int.min

        for asset in assets {
            let lower = asset.name.lowercased()
            if lower.contains(".sha256") || lower.contains(".sig") ||
               lower.contains("windows") || lower.contains("linux") ||
               lower.contains("ubuntu") || lower.hasSuffix(".exe") ||
               lower.hasSuffix(".deb") || lower.hasSuffix(".msi") {
                continue
            }

            let isDmg = lower.hasSuffix(".dmg")
            let isZip = lower.hasSuffix(".zip")
            guard isDmg || isZip else { continue }

            let isUniversal = lower.contains("universal")
            let isArm = lower.contains("arm64") || lower.contains("aarch64")
            let isIntel = lower.contains("x86_64") || lower.contains("x64") || lower.contains("amd64")

            switch architecture {
            case .arm64:
                if isIntel && !isUniversal { continue }
            case .x86_64:
                if isArm && !isUniversal { continue }
            }

            let isMac = lower.contains("macos") || lower.contains("darwin") || lower.contains("osx")
            let hasRemoteDesk = lower.contains("remotedesk")
            let archMatches = isUniversal || (architecture == .arm64 ? isArm : isIntel)

            let tier: Int
            if isDmg && hasRemoteDesk && isUniversal { tier = 0 }
            else if isDmg && hasRemoteDesk && archMatches { tier = 1 }
            else if isDmg && (isMac || hasRemoteDesk) { tier = 2 }
            else if isZip && hasRemoteDesk && isUniversal { tier = 3 }
            else if isZip && hasRemoteDesk && (isMac || archMatches) { tier = 4 }
            else if isZip && isMac { tier = 5 }
            else { continue }

            var score = 0
            if hasRemoteDesk { score += 20 }
            if isUniversal { score += 15 }
            if isMac { score += 10 }
            if archMatches { score += 10 }

            if best == nil ||
               tier < bestTier ||
               (tier == bestTier && score > bestScore) ||
               (tier == bestTier && score == bestScore && asset.name.count < best!.name.count) ||
               (tier == bestTier && score == bestScore && asset.name.count == best!.name.count &&
                asset.name.caseInsensitiveCompare(best!.name) == .orderedAscending) {
                best = asset
                bestTier = tier
                bestScore = score
            }
        }

        return best
    }

    public func checkLatestRelease(
        currentVersion: String,
        repository: String? = nil,
        architecture: MacCpuArchitecture = .current
    ) async throws -> ReleaseCheckResult {
        let normalizedRepo = try Self.normalizeRepository(repository)
        let apiUrl = try Self.buildLatestReleaseApiUrl(normalizedRepo)
        guard let url = URL(string: apiUrl) else {
            throw RemoteDeskError.validationError("无效的 Release API 地址。")
        }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RemoteDeskError.networkError("检查更新失败（HTTP \(http.statusCode)）。")
        }
        guard let json = String(data: data, encoding: .utf8) else {
            throw RemoteDeskError.invalidData("GitHub Release 响应不是有效 UTF-8。")
        }
        return try Self.parseLatestReleaseJson(json, currentVersion: currentVersion, repository: normalizedRepo, architecture: architecture)
    }

    public func downloadInstaller(
        asset: ReleaseAssetInfo,
        mirrorPrefix: String? = nil,
        progress: (@Sendable (UpdateDownloadProgress) -> Void)? = nil
    ) async throws -> URL {
        let directUrl = asset.downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidHttpsUrl(directUrl) else {
            throw RemoteDeskError.validationError("更新安装包下载地址必须是有效的 HTTPS URL。")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)

        let safeName = Self.sanitizeInstallerFileName(asset.name)
        let finalURL = downloadDirectory.appendingPathComponent(safeName)
        let partURL = downloadDirectory.appendingPathComponent("\(safeName).\(UUID().uuidString.lowercased()).part")
        defer { try? fm.removeItem(at: partURL) }

        let expectedSize = asset.sizeBytes > 0 ? asset.sizeBytes : nil
        let mirroredUrl = EngineCatalog.applyMirror(directUrl, mirrorPrefix: mirrorPrefix)
        let hasMirror = mirroredUrl != directUrl

        let bytesDownloaded: Int64
        if hasMirror {
            do {
                bytesDownloaded = try await downloadToPart(urlString: mirroredUrl, partURL: partURL, stage: "正在通过加速镜像下载更新安装包...", fallbackTotal: expectedSize, progress: progress)
            } catch {
                if Task.isCancelled { throw error }
                try? fm.removeItem(at: partURL)
                progress?(UpdateDownloadProgress(stage: "镜像下载失败，正在回退直连 GitHub...", percentage: 0, bytesReceived: 0, totalBytes: expectedSize))
                bytesDownloaded = try await downloadToPart(urlString: directUrl, partURL: partURL, stage: "正在从 GitHub 下载更新安装包...", fallbackTotal: expectedSize, progress: progress)
            }
        } else {
            bytesDownloaded = try await downloadToPart(urlString: directUrl, partURL: partURL, stage: "正在从 GitHub 下载更新安装包...", fallbackTotal: expectedSize, progress: progress)
        }

        guard bytesDownloaded > 0 else {
            throw RemoteDeskError.invalidData("下载的更新安装包为空。")
        }

        if fm.fileExists(atPath: finalURL.path) {
            _ = try fm.replaceItemAt(finalURL, withItemAt: partURL)
        } else {
            try fm.moveItem(at: partURL, to: finalURL)
        }

        progress?(UpdateDownloadProgress(stage: "更新安装包下载完成", percentage: 100.0, bytesReceived: bytesDownloaded, totalBytes: bytesDownloaded))
        return finalURL
    }

    private func downloadToPart(
        urlString: String,
        partURL: URL,
        stage: String,
        fallbackTotal: Int64?,
        progress: (@Sendable (UpdateDownloadProgress) -> Void)?
    ) async throws -> Int64 {
        guard let url = URL(string: urlString) else {
            throw RemoteDeskError.validationError("无效的下载地址。")
        }
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (bytes, resp) = try await session.bytes(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RemoteDeskError.networkError("下载更新失败（HTTP \(http.statusCode)）。")
        }

        let totalBytes = resp.expectedContentLength > 0 ? resp.expectedContentLength : fallbackTotal
        progress?(UpdateDownloadProgress(stage: stage, percentage: totalBytes != nil ? 0.0 : nil, bytesReceived: 0, totalBytes: totalBytes))

        FileManager.default.createFile(atPath: partURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var totalRead: Int64 = 0
        var lastPct: Double = -1

        for try await b in bytes {
            buffer.append(b)
            if buffer.count >= 64 * 1024 {
                try handle.write(contentsOf: buffer)
                totalRead += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                report(stage: stage, totalRead: totalRead, totalBytes: totalBytes, lastPct: &lastPct, progress: progress)
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            totalRead += Int64(buffer.count)
            report(stage: stage, totalRead: totalRead, totalBytes: totalBytes, lastPct: &lastPct, progress: progress)
        }
        try handle.synchronize()
        return totalRead
    }

    private func report(
        stage: String,
        totalRead: Int64,
        totalBytes: Int64?,
        lastPct: inout Double,
        progress: (@Sendable (UpdateDownloadProgress) -> Void)?
    ) {
        guard let progress else { return }
        if let totalBytes, totalBytes > 0 {
            let pct = min(max(Double(totalRead) / Double(totalBytes) * 100.0, 0.0), 99.9)
            if pct - lastPct >= 1.0 || totalRead >= totalBytes {
                lastPct = pct
                progress(UpdateDownloadProgress(stage: stage, percentage: (pct * 10).rounded() / 10, bytesReceived: totalRead, totalBytes: totalBytes))
            }
        } else if lastPct < 0 {
            lastPct = 0
            progress(UpdateDownloadProgress(stage: stage, percentage: nil, bytesReceived: totalRead, totalBytes: nil))
        }
    }

    private static func sanitizeInstallerFileName(_ rawName: String) -> String {
        let leaf = (rawName.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        let safe = String(leaf.prefix(maxFileNameLength).map { isSafeChar($0) ? $0 : "_" })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .replacingOccurrences(of: "..", with: "_")
        if safe.isEmpty {
            return "RemoteDesk-macOS-universal.dmg"
        }
        if safe.lowercased().hasSuffix(".dmg") || safe.lowercased().hasSuffix(".zip") {
            return safe
        }
        return safe + ".dmg"
    }

    private static func truncateReleaseNotes(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.count <= maxReleaseNotesLength { return normalized }
        let slice = String(normalized.prefix(maxReleaseNotesLength))
        return slice.trimmingCharacters(in: .whitespacesAndNewlines) + "\n…"
    }

    private static func stripLeadingV(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > 1 && (t.first == "v" || t.first == "V"),
           let second = t.dropFirst().first?.asciiValue, second >= 0x30 && second <= 0x39 {
            return String(t.dropFirst())
        }
        return t
    }

    private static func isValidRepoSegment(_ seg: String) -> Bool {
        guard !seg.isEmpty && seg.count <= maxRepositorySegmentLength else { return false }
        if seg == "." || seg == ".." || seg.contains("..") { return false }
        return seg.allSatisfy(isSafeChar)
    }

    private static func isSafeChar(_ c: Character) -> Bool {
        guard let a = c.asciiValue else { return false }
        return (a >= 0x41 && a <= 0x5A) || (a >= 0x61 && a <= 0x7A) || (a >= 0x30 && a <= 0x39) || c == "." || c == "_" || c == "-"
    }

    private static func isValidHttpsUrl(_ url: String) -> Bool {
        guard !url.isEmpty,
              let comps = URLComponents(string: url),
              comps.scheme?.lowercased() == "https",
              !(comps.host?.isEmpty ?? true),
              comps.user == nil,
              comps.password == nil else {
            return false
        }
        return true
    }
}
