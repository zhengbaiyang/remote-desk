import Foundation

public enum EngineCatalog {
    public static func all(for architecture: MacCpuArchitecture = .current) -> [EngineDescriptor] {
        [
            get(.sunshine, architecture: architecture),
            get(.easyTier, architecture: architecture),
        ]
    }

    public static func get(_ kind: EngineKind, architecture: MacCpuArchitecture = .current) -> EngineDescriptor {
        switch kind {
        case .sunshine:
            return createMacSunshineDescriptor(architecture: architecture)
        case .easyTier:
            return createMacEasyTierDescriptor(architecture: architecture)
        }
    }

    private static func createMacSunshineDescriptor(architecture: MacCpuArchitecture) -> EngineDescriptor {
        let preferred: [String]
        let excluded: [String]
        switch architecture {
        case .arm64:
            preferred = ["macos", "arm64", ".tar.gz"]
            excluded = ["x86_64", "amd64", "windows", "linux", "ubuntu", "debian", "fedora", "rpm", "flatpak", "deb", "exe", "msi", "sha256", "debug"]
        case .x86_64:
            preferred = ["macos", "x86_64", ".tar.gz"]
            excluded = ["arm64", "aarch64", "windows", "linux", "ubuntu", "debian", "fedora", "rpm", "flatpak", "deb", "exe", "msi", "sha256", "debug"]
        }

        return EngineDescriptor(
            kind: .sunshine,
            id: "sunshine",
            displayName: "Sunshine",
            roleTag: "高刷被控端",
            description: "开源自托管串流服务端，支持 Apple VideoToolbox 硬件编码，与内置高刷控屏引擎配合使用。",
            license: "GPL-3.0",
            homepageUrl: "https://github.com/LizardByte/Sunshine",
            releasesApiUrl: "https://api.github.com/repos/LizardByte/Sunshine/releases/latest",
            releasesPageUrl: "https://github.com/LizardByte/Sunshine/releases/latest",
            executableName: "sunshine",
            preferredAssetKeywords: preferred,
            excludedAssetKeywords: excluded
        )
    }

    private static func createMacEasyTierDescriptor(architecture: MacCpuArchitecture) -> EngineDescriptor {
        let preferred: [String]
        let excluded: [String]
        switch architecture {
        case .arm64:
            preferred = ["easytier-macos-aarch64", ".zip"]
            excluded = ["x86_64", "amd64", "windows", "linux", "android", "armv7", "sha256", "gui", "musl"]
        case .x86_64:
            preferred = ["easytier-macos-x86_64", ".zip"]
            excluded = ["arm64", "aarch64", "windows", "linux", "android", "armv7", "sha256", "gui", "musl"]
        }

        return EngineDescriptor(
            kind: .easyTier,
            id: "easytier",
            displayName: "EasyTier",
            roleTag: "跨网 P2P 组网",
            description: "轻量开源 P2P 虚拟组网引擎，同校园网自动直连，跨外网打洞与阿里云中继兜底。",
            license: "Apache-2.0",
            homepageUrl: "https://github.com/EasyTier/EasyTier",
            releasesApiUrl: "https://api.github.com/repos/EasyTier/EasyTier/releases/latest",
            releasesPageUrl: "https://github.com/EasyTier/EasyTier/releases/latest",
            executableName: "easytier-core",
            preferredAssetKeywords: preferred,
            excludedAssetKeywords: excluded
        )
    }

    public static func applyMirror(_ url: String, mirrorPrefix: String?) -> String {
        guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let rawPrefix = mirrorPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPrefix.isEmpty else {
            return url
        }

        guard let sourceComps = URLComponents(string: url),
              sourceComps.scheme?.lowercased() == "https",
              sourceComps.host?.lowercased() == "github.com",
              sourceComps.port == nil,
              sourceComps.user == nil,
              sourceComps.password == nil else {
            return url
        }

        if rawPrefix.contains(where: { $0.isWhitespace }) || DeviceProfile.containsControlCharacter(rawPrefix) {
            return url
        }

        guard let mirrorComps = URLComponents(string: rawPrefix),
              mirrorComps.scheme?.lowercased() == "https",
              let mirrorHost = mirrorComps.host, !mirrorHost.isEmpty,
              mirrorComps.user == nil,
              mirrorComps.password == nil,
              mirrorComps.query == nil,
              mirrorComps.fragment == nil,
              mirrorHost.lowercased() != "github.com" else {
            return url
        }

        let normalizedPrefix = rawPrefix.hasSuffix("/") ? rawPrefix : rawPrefix + "/"
        let rewritten = normalizedPrefix + url
        guard let rewrittenComps = URLComponents(string: rewritten),
              rewrittenComps.scheme?.lowercased() == "https",
              rewrittenComps.host?.lowercased() == mirrorHost.lowercased() else {
            return url
        }

        return rewritten
    }

    public static func selectBestAsset(
        descriptor: EngineDescriptor,
        assets: [(name: String, downloadUrl: String)],
        architecture: MacCpuArchitecture = .current
    ) -> (name: String, downloadUrl: String)? {
        let keywordSets = getKeywordSets(descriptor: descriptor, architecture: architecture)
        var best: (name: String, downloadUrl: String)? = nil
        var bestTier = Int.max
        var bestScore = Int.min

        for asset in assets {
            let name = asset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let downloadUrl = asset.downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty && !downloadUrl.isEmpty else { continue }
            guard isSupportedPackageExtension(name) else { continue }
            guard let comps = URLComponents(string: downloadUrl),
                  comps.scheme?.lowercased() == "https",
                  !(comps.host?.isEmpty ?? true) else {
                continue
            }
            if isExcluded(name, excludedKeywords: descriptor.excludedAssetKeywords) {
                continue
            }

            let tier = matchTier(name, keywordSets: keywordSets)
            guard tier >= 0 else { continue }

            let score = computeTieBreakScore(name, architecture: architecture)
            let shouldReplace: Bool
            if let currentBest = best {
                if tier < bestTier {
                    shouldReplace = true
                } else if tier == bestTier && score > bestScore {
                    shouldReplace = true
                } else if tier == bestTier && score == bestScore && name.count < currentBest.name.count {
                    shouldReplace = true
                } else if tier == bestTier && score == bestScore && name.count == currentBest.name.count &&
                          name.caseInsensitiveCompare(currentBest.name) == .orderedAscending {
                    shouldReplace = true
                } else {
                    shouldReplace = false
                }
            } else {
                shouldReplace = true
            }

            if shouldReplace {
                best = (name, downloadUrl)
                bestTier = tier
                bestScore = score
            }
        }

        return best
    }

    public static func isSupportedPackageExtension(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        return lower.hasSuffix(".zip") ||
               lower.hasSuffix(".tar.gz") ||
               lower.hasSuffix(".tgz") ||
               lower.hasSuffix(".dmg") ||
               lower.hasSuffix(".pkg")
    }

    private static func getKeywordSets(descriptor: EngineDescriptor, architecture: MacCpuArchitecture) -> [[String]] {
        var sets: [[String]] = []
        if !descriptor.preferredAssetKeywords.isEmpty {
            sets.append(descriptor.preferredAssetKeywords)
        }

        switch (descriptor.kind, architecture) {
        case (.sunshine, .arm64):
            sets.append(["macos", "arm64", ".zip"])
            sets.append(["macos", "aarch64", ".tar.gz"])
            sets.append(["macos", "aarch64", ".zip"])
            sets.append(["darwin", "arm64", ".tar.gz"])
            sets.append(["darwin", "arm64", ".zip"])
            sets.append(["macos", "universal", ".dmg"])
            sets.append(["macos", "arm64", ".dmg"])
            sets.append(["macos", ".dmg"])
            sets.append(["macos", ".tar.gz"])
            sets.append(["macos", ".zip"])
            sets.append(["darwin", ".tar.gz"])
            sets.append(["darwin", ".zip"])
        case (.sunshine, .x86_64):
            sets.append(["macos", "x86_64", ".zip"])
            sets.append(["macos", "amd64", ".tar.gz"])
            sets.append(["macos", "amd64", ".zip"])
            sets.append(["darwin", "x86_64", ".tar.gz"])
            sets.append(["darwin", "x86_64", ".zip"])
            sets.append(["macos", "universal", ".dmg"])
            sets.append(["macos", "x86_64", ".dmg"])
            sets.append(["macos", ".dmg"])
            sets.append(["macos", ".tar.gz"])
            sets.append(["macos", ".zip"])
            sets.append(["darwin", ".tar.gz"])
            sets.append(["darwin", ".zip"])
        case (.easyTier, .arm64):
            sets.append(["macos", "aarch64", ".zip"])
            sets.append(["macos", "arm64", ".zip"])
            sets.append(["macos", "aarch64", ".tar.gz"])
            sets.append(["macos", "arm64", ".tar.gz"])
            sets.append(["darwin", "arm64", ".zip"])
            sets.append(["darwin", "aarch64", ".zip"])
        case (.easyTier, .x86_64):
            sets.append(["macos", "x86_64", ".zip"])
            sets.append(["macos", "amd64", ".zip"])
            sets.append(["macos", "x86_64", ".tar.gz"])
            sets.append(["darwin", "x86_64", ".zip"])
        }

        return sets
    }

    private static func isExcluded(_ fileName: String, excludedKeywords: [String]) -> Bool {
        for kw in excludedKeywords where !kw.isEmpty {
            if fileName.localizedCaseInsensitiveContains(kw) {
                return true
            }
        }
        return false
    }

    private static func matchTier(_ fileName: String, keywordSets: [[String]]) -> Int {
        for (idx, set) in keywordSets.enumerated() where !set.isEmpty {
            let allMatch = set.allSatisfy { kw in
                if kw.hasPrefix(".") {
                    return fileName.lowercased().hasSuffix(kw.lowercased())
                }
                return fileName.localizedCaseInsensitiveContains(kw)
            }
            if allMatch { return idx }
        }
        return -1
    }

    private static func computeTieBreakScore(_ fileName: String, architecture: MacCpuArchitecture) -> Int {
        let lower = fileName.lowercased()
        var score = 0
        if lower.hasSuffix(".zip") { score += 100 }
        else if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { score += 80 }
        else if lower.hasSuffix(".dmg") { score += 60 }
        else if lower.hasSuffix(".pkg") { score += 30 }

        if lower.contains("universal") { score += 15 }
        switch architecture {
        case .arm64:
            if lower.contains("arm64") || lower.contains("aarch64") { score += 20 }
        case .x86_64:
            if lower.contains("x86_64") || lower.contains("amd64") { score += 20 }
        }
        return score
    }
}
