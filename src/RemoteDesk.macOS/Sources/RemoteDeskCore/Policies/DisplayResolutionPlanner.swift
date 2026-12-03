import Foundation

public enum DisplayResolutionPlanner {
    private static let aspectTolerance = 0.02

    public static func selectBestMode(
        targetWidth: Int,
        targetHeight: Int,
        targetRefreshRate: Int,
        currentMode: DisplayModeInfo,
        supportedModes: [DisplayModeInfo]
    ) throws -> DisplayModeInfo {
        if targetWidth <= 0 {
            throw RemoteDeskError.outOfRange("目标宽度必须大于 0。")
        }
        if targetHeight <= 0 {
            throw RemoteDeskError.outOfRange("目标高度必须大于 0。")
        }
        if targetRefreshRate <= 0 {
            throw RemoteDeskError.outOfRange("目标刷新率必须大于 0。")
        }

        if supportedModes.isEmpty {
            return currentMode
        }

        let exact = supportedModes.filter {
            $0.width == targetWidth && $0.height == targetHeight && $0.refreshRate > 0
        }
        if !exact.isEmpty {
            return pickBestRefreshRate(exact, targetRefreshRate: targetRefreshRate)
        }

        let targetAspect = Double(targetWidth) / Double(targetHeight)
        let aspectMatched = supportedModes.filter { mode in
            guard mode.width > 0 && mode.height > 0 && mode.refreshRate > 0 else { return false }
            let aspect = Double(mode.width) / Double(mode.height)
            return abs(aspect - targetAspect) / targetAspect <= aspectTolerance
        }

        if aspectMatched.isEmpty {
            return currentMode
        }

        let notLargerPool = aspectMatched.filter { $0.width <= targetWidth }
        let pool = notLargerPool.isEmpty ? aspectMatched : notLargerPool

        let targetArea = Int64(targetWidth) * Int64(targetHeight)
        let bestArea = pool.min { a, b in
            let diffA = abs(Int64(a.width) * Int64(a.height) - targetArea)
            let diffB = abs(Int64(b.width) * Int64(b.height) - targetArea)
            if diffA != diffB { return diffA < diffB }
            return a.width > b.width
        }!

        let sameRes = pool.filter { $0.width == bestArea.width && $0.height == bestArea.height }
        return pickBestRefreshRate(sameRes, targetRefreshRate: targetRefreshRate)
    }

    private static func pickBestRefreshRate(_ candidates: [DisplayModeInfo], targetRefreshRate: Int) -> DisplayModeInfo {
        let atOrAbove = candidates
            .filter { $0.refreshRate >= targetRefreshRate }
            .min(by: { $0.refreshRate < $1.refreshRate })
        if let atOrAbove {
            return atOrAbove
        }
        return candidates.max(by: { $0.refreshRate < $1.refreshRate })!
    }
}

public enum FileTransferPathHelper {
    private static let maxFileNameLength = 180
    private static let invalidChars: Set<Character> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]
    private static let reservedDeviceNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    public static func sanitizeFileName(_ rawName: String?) throws -> String {
        guard let rawName, !rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RemoteDeskError.validationError("文件名不能为空。")
        }
        if DeviceProfile.containsControlCharacter(rawName) {
            throw RemoteDeskError.validationError("文件名包含非法控制字符。")
        }

        let rawSegments = rawName.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !rawSegments.isEmpty else {
            throw RemoteDeskError.validationError("文件名无效。")
        }
        for seg in rawSegments {
            if seg == "." || seg == ".." {
                throw RemoteDeskError.validationError("文件名不能包含路径跳转片段。")
            }
        }

        let leaf = String(rawSegments.last!).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = String(leaf.map { invalidChars.contains($0) ? "_" : $0 })
        var sanitized = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while sanitized.hasSuffix(".") || sanitized.hasSuffix(" ") {
            sanitized.removeLast()
        }
        if sanitized.isEmpty || sanitized == "." || sanitized == ".." {
            throw RemoteDeskError.validationError("文件名无效。")
        }

        let nsSanitized = sanitized as NSString
        let extRaw = nsSanitized.pathExtension
        let ext = extRaw.isEmpty ? "" : ".\(extRaw)"
        let stem = ext.isEmpty ? sanitized : String(sanitized.dropLast(ext.count))
        if reservedDeviceNames.contains(stem.uppercased()) {
            throw RemoteDeskError.validationError("文件名不能使用系统保留名称「\(stem)」。")
        }

        if sanitized.count > maxFileNameLength {
            if ext.count >= maxFileNameLength {
                sanitized = String(sanitized.prefix(maxFileNameLength))
            } else {
                let allowedStemLen = max(1, maxFileNameLength - ext.count)
                var trimmedStem = stem.count > allowedStemLen ? String(stem.prefix(allowedStemLen)) : stem
                while trimmedStem.hasSuffix(".") || trimmedStem.hasSuffix(" ") {
                    trimmedStem.removeLast()
                }
                sanitized = (trimmedStem.isEmpty ? "file" : trimmedStem) + ext
            }
        }

        return sanitized
    }

    public static func resolveUniqueTargetURL(in targetDirectory: URL, sanitizedFileName: String) throws -> URL {
        let safeLeaf = try sanitizeFileName(sanitizedFileName)
        let fm = FileManager.default
        let candidate = targetDirectory.appendingPathComponent(safeLeaf)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsLeaf = safeLeaf as NSString
        let extRaw = nsLeaf.pathExtension
        let ext = extRaw.isEmpty ? "" : ".\(extRaw)"
        let stem = ext.isEmpty ? safeLeaf : String(safeLeaf.dropLast(ext.count))

        for i in 1..<10_000 {
            let next = targetDirectory.appendingPathComponent("\(stem) (\(i))\(ext)")
            if !fm.fileExists(atPath: next.path) {
                return next
            }
        }

        return targetDirectory.appendingPathComponent("\(stem)-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())\(ext)")
    }
}
