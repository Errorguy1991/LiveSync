import Foundation

enum VersionMatcher {
    private static let noiseWords: Set<String> = [
        "ipa", "tweaked", "mod", "modded", "plus", "pro", "premium", "unlocked",
        "decrypted", "crack", "cracked", "sideload", "ios", "ipad", "iphone",
        "arm64", "universal", "no", "ads", "fixed", "signed", "unsigned", "v",
        "latest", "update", "updated", "blatant", "blatants"
    ]

    static func normalizeName(_ raw: String) -> String {
        let lowered = raw.lowercased()
            .replacingOccurrences(of: ".app", with: "")
            .replacingOccurrences(of: ".ipa", with: "")
        let cleaned = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        let tokens = String(cleaned)
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty && !noiseWords.contains($0) && Int($0) == nil }
        return tokens.joined(separator: " ")
    }

    static func tokens(for raw: String) -> Set<String> {
        Set(normalizeName(raw).split(separator: " ").map(String.init))
    }

    static func matchScore(appName: String, bundleID: String, ipa: ChannelIPA) -> Double {
        let normApp = normalizeName(appName)
        let normIPA = normalizeName(ipa.appName)
        let normFile = normalizeName(ipa.filename)

        if !normApp.isEmpty && (normApp == normIPA || normApp == normFile) {
            return 1.0
        }
        if !normApp.isEmpty && normApp.count >= 3 {
            if normIPA.hasPrefix(normApp) || normApp.hasPrefix(normIPA) {
                return 0.88
            }
            if normFile.contains(normApp) {
                return 0.82
            }
        }

        let appTokens = tokens(for: appName)
        let ipaTokens = tokens(for: ipa.appName)
        if !appTokens.isEmpty && !ipaTokens.isEmpty {
            let overlap = appTokens.intersection(ipaTokens)
            if !overlap.isEmpty {
                let unionCount = appTokens.union(ipaTokens).count
                let jaccard = Double(overlap.count) / Double(max(1, unionCount))
                if jaccard >= 0.5 || overlap.contains(where: { $0.count >= 5 }) {
                    return 0.55 + (0.35 * jaccard)
                }
            }
        }

        // Fallback: check last component of bundle ID (e.g. com.google.ios.youtube -> youtube)
        if let lastBundleToken = bundleID.split(separator: ".").last.map({ $0.lowercased() }),
           lastBundleToken.count >= 4,
           normFile.contains(lastBundleToken) {
            return 0.72
        }

        return 0.0
    }

    static func bestMatch(for app: InstalledApp, in ipas: [ChannelIPA]) -> ChannelIPA? {
        var best: (ipa: ChannelIPA, score: Double)?
        for ipa in ipas {
            let score = matchScore(appName: app.name, bundleID: app.bundleID, ipa: ipa)
            guard score >= 0.55 else { continue }
            if let current = best {
                if score > current.score {
                    best = (ipa, score)
                } else if abs(score - current.score) < 0.01 {
                    if compareVersions(ipa.version, current.ipa.version) > 0 {
                        best = (ipa, score)
                    } else if compareVersions(ipa.version, current.ipa.version) == 0 && ipa.date > current.ipa.date {
                        best = (ipa, score)
                    }
                }
            } else {
                best = (ipa, score)
            }
        }
        return best?.ipa
    }

    /// Returns 1 if lhs > rhs, -1 if lhs < rhs, 0 if equal.
    static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let a = extractParts(lhs)
        let b = extractParts(rhs)
        if a.isEmpty && b.isEmpty { return 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av > bv { return 1 }
            if av < bv { return -1 }
        }
        return 0
    }

    private static func extractParts(_ raw: String) -> [Int] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "v", with: "")
        guard let range = trimmed.range(of: #"\d+(?:\.\d+)*"#, options: .regularExpression) else {
            return []
        }
        return trimmed[range]
            .split(separator: ".")
            .compactMap { Int($0) }
    }
}
