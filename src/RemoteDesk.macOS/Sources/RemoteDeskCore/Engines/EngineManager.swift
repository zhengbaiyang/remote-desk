#if os(macOS)
import Foundation

public final class EngineManager: @unchecked Sendable {
    private static let metadataFileName = "engine-meta.json"
    private static let userAgent = "RemoteDesk"
    private static let maxExecutableSearchDepth = 5
    private static let maxArchiveEntries = 20_000

    public let rootDirectory: URL
    private let session: URLSession
    private let architecture: MacCpuArchitecture

    public init(
        rootDirectory: URL? = nil,
        urlSession: URLSession? = nil,
        architecture: MacCpuArchitecture = .current
    ) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory.standardizedFileURL
        } else {
            self.rootDirectory = AgentIpcConstants.getDataDirectory()
                .appendingPathComponent("engines", isDirectory: true)
                .standardizedFileURL
        }
        if let urlSession {
            self.session = urlSession
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: cfg)
        }
        self.architecture = architecture
    }

    public func getEngineDirectory(_ kind: EngineKind) -> URL {
        let desc = EngineCatalog.get(kind, architecture: architecture)
        return rootDirectory.appendingPathComponent(desc.id, isDirectory: true).standardizedFileURL
    }

    public func findManagedExecutable(_ kind: EngineKind) -> String? {
        let desc = EngineCatalog.get(kind, architecture: architecture)
        let dir = getEngineDirectory(kind)
        return Self.findExecutable(in: dir, executableName: desc.executableName, maxDepth: Self.maxExecutableSearchDepth)
    }

    public func inspect(_ kind: EngineKind, fallbackSystemPath: String? = nil) -> EngineStatus {
        let desc = EngineCatalog.get(kind, architecture: architecture)
        if desc.isPhase2Placeholder {
            return EngineStatus(descriptor: desc, state: .plannedPhase2, detailMessage: "阶段 2 计划集成（暂未启用）")
        }

        if let managedExe = findManagedExecutable(kind) {
            let meta = tryReadMetadata(in: getEngineDirectory(kind))
            let version = meta?.version?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validVersion = (version?.isEmpty == false) ? version : nil
            let detail = validVersion.map { "托管引擎已就绪 (\($0))" } ?? "托管引擎已就绪"
            return EngineStatus(
                descriptor: desc,
                state: .managedInstalled,
                executablePath: managedExe,
                installedVersion: validVersion,
                detailMessage: detail
            )
        }

        if let fallbackSystemPath, Self.isExecutableFile(fallbackSystemPath) {
            return EngineStatus(
                descriptor: desc,
                state: .systemInstalled,
                executablePath: fallbackSystemPath,
                installedVersion: nil,
                detailMessage: "检测到系统已安装版本"
            )
        }

        return EngineStatus(
            descriptor: desc,
            state: .notInstalled,
            executablePath: nil,
            installedVersion: nil,
            detailMessage: "尚未安装"
        )
    }

    public func installFromGitHub(
        _ kind: EngineKind,
        mirrorPrefix: String? = nil,
        progress: (@Sendable (EngineInstallProgress) -> Void)? = nil
    ) async throws -> EngineStatus {
        let desc = EngineCatalog.get(kind, architecture: architecture)
        guard !desc.isPhase2Placeholder else {
            throw RemoteDeskError.unsupported("\(desc.displayName) 为阶段 2 规划引擎，暂不支持安装。")
        }

        progress?(EngineInstallProgress(kind: kind, stage: "正在获取最新发行版信息...", percentage: nil))
        let release = try await fetchLatestRelease(descriptor: desc)
        guard let asset = EngineCatalog.selectBestAsset(descriptor: desc, assets: release.assets, architecture: architecture) else {
            throw RemoteDeskError.notFound("在 \(desc.displayName) 最新版本中未找到适配 macOS \(architecture.rawValue) 的安装包。")
        }

        let stagingRoot = try createStagingDirectory(engineId: desc.id)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let ext = Self.packageExtension(for: asset.name)
        let downloadedURL = stagingRoot.appendingPathComponent("download\(ext)")
        let effectiveUrl = try await downloadAssetWithFallback(
            kind: kind,
            directUrl: asset.downloadUrl,
            mirrorPrefix: mirrorPrefix,
            destinationURL: downloadedURL,
            progress: progress
        )

        return try await deployPackage(
            descriptor: desc,
            packageURL: downloadedURL,
            version: release.version,
            sourceUrl: effectiveUrl,
            stagingRoot: stagingRoot,
            progress: progress
        )
    }

    public func installFromLocalFile(
        _ kind: EngineKind,
        localURL: URL,
        progress: (@Sendable (EngineInstallProgress) -> Void)? = nil
    ) async throws -> EngineStatus {
        let desc = EngineCatalog.get(kind, architecture: architecture)
        let fullURL = localURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: fullURL.path) else {
            throw RemoteDeskError.notFound("找不到指定的本地引擎安装包：\(fullURL.path)")
        }

        let ext = Self.packageExtension(for: fullURL.lastPathComponent)
        guard Self.isSupportedLocalExtension(ext) || Self.isMachOBinary(fullURL) || Self.isExecutableFile(fullURL.path) else {
            throw RemoteDeskError.unsupported("仅支持导入 .zip/.tar.gz/.tgz 压缩包、.dmg 镜像或 macOS 可执行文件。")
        }

        let stagingRoot = try createStagingDirectory(engineId: desc.id)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        progress?(EngineInstallProgress(kind: kind, stage: "正在读取本地安装包...", percentage: 10))
        return try await deployPackage(
            descriptor: desc,
            packageURL: fullURL,
            version: "local",
            sourceUrl: fullURL.path,
            stagingRoot: stagingRoot,
            progress: progress
        )
    }

    public func uninstallManaged(_ kind: EngineKind) throws {
        let dir = getEngineDirectory(kind)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    public static func validateArchiveEntryPath(_ rawName: String) throws {
        if rawName.contains("\0") {
            throw RemoteDeskError.invalidData("压缩包条目包含非法空字符：\(rawName)")
        }
        var name = rawName
        while name.hasPrefix("./") || name.hasPrefix(".\\") {
            name.removeFirst(2)
        }
        if name.isEmpty || name == "." { return }
        if name.hasPrefix("/") || name.hasPrefix("\\") || name.contains(":") {
            throw RemoteDeskError.invalidData("压缩包包含绝对路径条目：\(rawName)")
        }
        let segments = name.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        for seg in segments {
            if seg == ".." {
                throw RemoteDeskError.invalidData("压缩包包含路径穿越条目：\(rawName)")
            }
        }
    }

    public static func extractZipSafely(zipURL: URL, destinationDir: URL) throws {
        let listOutput = try runTool("/usr/bin/unzip", arguments: ["-Z1", zipURL.path])
        let entries = listOutput.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if entries.count > maxArchiveEntries {
            throw RemoteDeskError.invalidData("压缩包条目数过多（超过 \(maxArchiveEntries) 个），已拒绝解压。")
        }
        for entry in entries {
            try validateArchiveEntryPath(entry)
        }
        // Check for symlinks via `unzip -Z`
        let detailOutput = try runTool("/usr/bin/unzip", arguments: ["-Z", zipURL.path])
        for line in detailOutput.split(separator: "\n") {
            if line.hasPrefix("l") {
                throw RemoteDeskError.invalidData("压缩包包含不安全的符号链接条目。")
            }
        }
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        _ = try runTool("/usr/bin/unzip", arguments: ["-qq", "-o", zipURL.path, "-d", destinationDir.path])
    }

    public static func extractTarGzSafely(tarGzURL: URL, destinationDir: URL) throws {
        let listOutput = try runTool("/usr/bin/tar", arguments: ["-tzvf", tarGzURL.path])
        let lines = listOutput.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.count > maxArchiveEntries {
            throw RemoteDeskError.invalidData("压缩包条目数过多（超过 \(maxArchiveEntries) 个），已拒绝解压。")
        }
        for line in lines {
            if line.hasPrefix("l") || line.hasPrefix("h") || line.hasPrefix("b") || line.hasPrefix("c") || line.hasPrefix("p") {
                throw RemoteDeskError.invalidData("压缩包包含不安全的符号链接或特殊条目。")
            }
        }
        let nameOutput = try runTool("/usr/bin/tar", arguments: ["-tzf", tarGzURL.path])
        for name in nameOutput.split(separator: "\n", omittingEmptySubsequences: true) {
            try validateArchiveEntryPath(String(name))
        }
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        _ = try runTool("/usr/bin/tar", arguments: ["-xzf", tarGzURL.path, "-C", destinationDir.path])
    }

    // MARK: - Private

    private struct EngineMetadata: Codable {
        let version: String?
        let sourceUrl: String
        let installedAtUtc: String
    }

    private struct ReleaseInfo {
        let version: String?
        let assets: [(name: String, downloadUrl: String)]
    }

    private func deployPackage(
        descriptor: EngineDescriptor,
        packageURL: URL,
        version: String?,
        sourceUrl: String,
        stagingRoot: URL,
        progress: (@Sendable (EngineInstallProgress) -> Void)?
    ) async throws -> EngineStatus {
        let contentDir = stagingRoot.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)

        let ext = Self.packageExtension(for: packageURL.lastPathComponent)
        if ext == ".zip" {
            progress?(EngineInstallProgress(kind: descriptor.kind, stage: "正在安全解压 ZIP 安装包...", percentage: 85))
            try Self.extractZipSafely(zipURL: packageURL, destinationDir: contentDir)
        } else if ext == ".tar.gz" || ext == ".tgz" {
            progress?(EngineInstallProgress(kind: descriptor.kind, stage: "正在安全解压 tar.gz 安装包...", percentage: 85))
            try Self.extractTarGzSafely(tarGzURL: packageURL, destinationDir: contentDir)
        } else if ext == ".dmg" {
            progress?(EngineInstallProgress(kind: descriptor.kind, stage: "正在挂载并提取 DMG 安装包...", percentage: 85))
            try extractDmg(dmgURL: packageURL, destinationDir: contentDir)
        } else {
            progress?(EngineInstallProgress(kind: descriptor.kind, stage: "正在复制引擎可执行文件...", percentage: 85))
            let dst = contentDir.appendingPathComponent(descriptor.executableName)
            try FileManager.default.copyItem(at: packageURL, to: dst)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
        }

        chmodExecutables(in: contentDir, primaryName: descriptor.executableName)

        progress?(EngineInstallProgress(kind: descriptor.kind, stage: "正在校验引擎文件...", percentage: 92))
        guard Self.findExecutable(in: contentDir, executableName: descriptor.executableName, maxDepth: Self.maxExecutableSearchDepth) != nil else {
            throw RemoteDeskError.invalidData("安装包中未找到预期的可执行文件 \(descriptor.executableName)。")
        }

        let meta = EngineMetadata(
            version: version?.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceUrl: sourceUrl,
            installedAtUtc: ISO8601DateFormatter().string(from: Date())
        )
        let metaData = try JSONEncoder().encode(meta)
        try metaData.write(to: contentDir.appendingPathComponent(Self.metadataFileName), options: .atomic)

        progress?(EngineInstallProgress(kind: descriptor.kind, stage: "正在完成部署...", percentage: 96))
        let targetDir = getEngineDirectory(descriptor.kind)
        try atomicReplaceDirectory(stagingContentDir: contentDir, targetDir: targetDir)

        progress?(EngineInstallProgress(kind: descriptor.kind, stage: "安装完成", percentage: 100))
        return inspect(descriptor.kind)
    }

    private func fetchLatestRelease(descriptor: EngineDescriptor) async throws -> ReleaseInfo {
        guard let url = URL(string: descriptor.releasesApiUrl) else {
            throw RemoteDeskError.validationError("无效的 GitHub Release API 地址。")
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RemoteDeskError.networkError("获取 GitHub 发行版失败（HTTP \(http.statusCode)）。")
        }

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RemoteDeskError.invalidData("无效的 GitHub Release JSON。")
        }
        let version = (obj["tag_name"] as? String) ?? (obj["name"] as? String)
        var assets: [(String, String)] = []
        if let rawAssets = obj["assets"] as? [[String: Any]] {
            for item in rawAssets {
                if let name = item["name"] as? String, !name.isEmpty,
                   let dl = item["browser_download_url"] as? String, !dl.isEmpty {
                    assets.append((name, dl))
                }
            }
        }
        return ReleaseInfo(version: version, assets: assets)
    }

    private func downloadAssetWithFallback(
        kind: EngineKind,
        directUrl: String,
        mirrorPrefix: String?,
        destinationURL: URL,
        progress: (@Sendable (EngineInstallProgress) -> Void)?
    ) async throws -> String {
        let mirroredUrl = EngineCatalog.applyMirror(directUrl, mirrorPrefix: mirrorPrefix)
        let hasMirror = mirroredUrl != directUrl

        if hasMirror {
            do {
                progress?(EngineInstallProgress(kind: kind, stage: "正在通过加速镜像下载...", percentage: 0))
                try await downloadFile(kind: kind, urlString: mirroredUrl, destinationURL: destinationURL, stageLabel: "正在通过加速镜像下载...", progress: progress)
                return mirroredUrl
            } catch {
                if Task.isCancelled { throw error }
                try? FileManager.default.removeItem(at: destinationURL)
                progress?(EngineInstallProgress(kind: kind, stage: "镜像下载失败，正在回退直连 GitHub...", percentage: 0))
            }
        }

        progress?(EngineInstallProgress(kind: kind, stage: "正在从 GitHub 下载...", percentage: 0))
        try await downloadFile(kind: kind, urlString: directUrl, destinationURL: destinationURL, stageLabel: "正在从 GitHub 下载...", progress: progress)
        return directUrl
    }

    private func downloadFile(
        kind: EngineKind,
        urlString: String,
        destinationURL: URL,
        stageLabel: String,
        progress: (@Sendable (EngineInstallProgress) -> Void)?
    ) async throws {
        guard let url = URL(string: urlString) else {
            throw RemoteDeskError.validationError("无效的下载地址：\(urlString)")
        }
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (bytes, resp) = try await session.bytes(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw RemoteDeskError.networkError("下载引擎安装包失败（HTTP \(http.statusCode)）。")
        }

        let totalBytes = resp.expectedContentLength > 0 ? resp.expectedContentLength : nil
        let fm = FileManager.default
        fm.createFile(atPath: destinationURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var totalRead: Int64 = 0
        var lastPct: Double = -1

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 64 * 1024 {
                try handle.write(contentsOf: buffer)
                totalRead += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                reportProgress(kind: kind, stageLabel: stageLabel, totalRead: totalRead, totalBytes: totalBytes, lastPct: &lastPct, progress: progress)
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            totalRead += Int64(buffer.count)
            reportProgress(kind: kind, stageLabel: stageLabel, totalRead: totalRead, totalBytes: totalBytes, lastPct: &lastPct, progress: progress)
        }
        try handle.synchronize()
        if totalRead == 0 {
            throw RemoteDeskError.invalidData("下载的文件为空。")
        }
    }

    private func reportProgress(
        kind: EngineKind,
        stageLabel: String,
        totalRead: Int64,
        totalBytes: Int64?,
        lastPct: inout Double,
        progress: (@Sendable (EngineInstallProgress) -> Void)?
    ) {
        guard let progress else { return }
        if let totalBytes, totalBytes > 0 {
            let pct = min(max(Double(totalRead) / Double(totalBytes) * 80.0, 0.0), 80.0)
            if pct - lastPct >= 1.0 || totalRead >= totalBytes {
                lastPct = pct
                progress(EngineInstallProgress(kind: kind, stage: stageLabel, percentage: (pct * 10).rounded() / 10))
            }
        } else if lastPct < 0 {
            lastPct = 0
            progress(EngineInstallProgress(kind: kind, stage: stageLabel, percentage: nil))
        }
    }

    private func extractDmg(dmgURL: URL, destinationDir: URL) throws {
        let mountPoint = FileManager.default.temporaryDirectory
            .appendingPathComponent("rd-dmg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        defer {
            _ = try? Self.runTool("/usr/bin/hdiutil", arguments: ["detach", "-quiet", "-force", mountPoint.path])
            try? FileManager.default.removeItem(at: mountPoint)
        }

        _ = try Self.runTool("/usr/bin/hdiutil", arguments: ["attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", mountPoint.path, dmgURL.path])
        let items = try FileManager.default.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") || name == "Applications" { continue }
            let dst = destinationDir.appendingPathComponent(name)
            try FileManager.default.copyItem(at: item, to: dst)
        }
    }

    private func createStagingDirectory(engineId: String) throws -> URL {
        let staging = rootDirectory
            .appendingPathComponent(".staging", isDirectory: true)
            .appendingPathComponent("\(engineId)-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }

    private func atomicReplaceDirectory(stagingContentDir: URL, targetDir: URL) throws {
        let fm = FileManager.default
        let parent = targetDir.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        if !fm.fileExists(atPath: targetDir.path) {
            try fm.moveItem(at: stagingContentDir, to: targetDir)
            return
        }

        let backupDir = parent.appendingPathComponent("\(targetDir.lastPathComponent).old-\(UUID().uuidString.lowercased())")
        try fm.moveItem(at: targetDir, to: backupDir)
        do {
            try fm.moveItem(at: stagingContentDir, to: targetDir)
        } catch {
            if !fm.fileExists(atPath: targetDir.path) && fm.fileExists(atPath: backupDir.path) {
                try? fm.moveItem(at: backupDir, to: targetDir)
            }
            throw error
        }
        try? fm.removeItem(at: backupDir)
    }

    private func tryReadMetadata(in engineDir: URL) -> EngineMetadata? {
        let url = engineDir.appendingPathComponent(Self.metadataFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(EngineMetadata.self, from: data)
    }

    private func chmodExecutables(in rootDir: URL, primaryName: String) {
        let targets = Set([primaryName.lowercased(), "easytier-cli", "easytier-core", "sunshine"])
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: rootDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let fileURL as URL in enumerator {
            if targets.contains(fileURL.lastPathComponent.lowercased()) {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fileURL.path)
            }
        }
    }

    public static func findExecutable(in rootDir: URL, executableName: String, maxDepth: Int) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDir.path) else { return nil }

        var queue: [(url: URL, depth: Int)] = [(rootDir.standardizedFileURL, 0)]
        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            guard let items = try? fm.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            let sorted = items.sorted { $0.lastPathComponent.caseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            for item in sorted {
                let rv = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if rv?.isSymbolicLink == true { continue }
                if rv?.isDirectory == true {
                    if depth < maxDepth {
                        queue.append((item, depth + 1))
                    }
                } else if item.lastPathComponent.caseInsensitiveCompare(executableName) == .orderedSame {
                    return item.standardizedFileURL.path
                }
            }
        }
        return nil
    }

    public static func isExecutableFile(_ path: String?) -> Bool {
        guard let path, !path.isEmpty, path.hasPrefix("/") else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: path) || isMachOBinary(URL(fileURLWithPath: path))
    }

    public static func isMachOBinary(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return false }
        let magic = header.withUnsafeBytes { $0.load(as: UInt32.self) }
        // MH_MAGIC_64, MH_CIGAM_64, FAT_MAGIC, FAT_CIGAM, MH_MAGIC, MH_CIGAM
        return magic == 0xFEEDFACF || magic == 0xCFFAEDFE ||
               magic == 0xCAFEBABE || magic == 0xBEBAFECA ||
               magic == 0xFEEDFACE || magic == 0xCEFAEDFE
    }

    private static func packageExtension(for fileName: String) -> String {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".tar.gz") { return ".tar.gz" }
        let ext = (fileName as NSString).pathExtension
        return ext.isEmpty ? "" : ".\(ext.lowercased())"
    }

    private static func isSupportedLocalExtension(_ ext: String) -> Bool {
        [".zip", ".tar.gz", ".tgz", ".dmg"].contains(ext.lowercased())
    }

    @discardableResult
    private static func runTool(_ executablePath: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw RemoteDeskError.ioError("执行 \(executablePath) 失败（退出码 \(process.terminationStatus)）：\(errText)")
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }
}
#endif
