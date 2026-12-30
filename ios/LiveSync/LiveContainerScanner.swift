import Foundation
import Engine

enum LiveContainerScanner {
    static let bookmarkKey = "livesync.lcFolderBookmark"

    /// Attempts to locate LiveContainer's guest `Applications` folder automatically when running inside LiveContainer.
    static func autoDetectApplicationsURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let lcHome = ProcessInfo.processInfo.environment["LC_HOME_PATH"], !lcHome.isEmpty {
            let base = URL(fileURLWithPath: lcHome)
            candidates.append(base.appendingPathComponent("Documents/Applications"))
            candidates.append(base.appendingPathComponent("Applications"))
        }

        var current = URL(fileURLWithPath: NSHomeDirectory())
        for _ in 0..<6 {
            current = current.deletingLastPathComponent()
            candidates.append(current.appendingPathComponent("Applications"))
            candidates.append(current.appendingPathComponent("Documents/Applications"))
        }

        for url in candidates {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil),
                   items.contains(where: { $0.pathExtension.lowercased() == "app" }) {
                    return url
                }
            }
        }
        return nil
    }

    static func saveBookmark(for url: URL) throws {
        let data = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(data, forKey: bookmarkKey)
    }

    static func loadBookmarkedURL() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    static func clearBookmark() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }

    /// Recursively scans a folder (such as `On My iPad → GBox` or `LiveContainer/Applications`)
    /// for `.app` bundles and `.ipa` archives, reading real `Info.plist` metadata inside each `.ipa`.
    static func scanFolder(_ folderURL: URL) -> [InstalledApp] {
        let needsScope = folderURL.startAccessingSecurityScopedResource()
        defer {
            if needsScope { folderURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        var results: [InstalledApp] = []
        var seenIDs = Set<String>()
        let ownBundleID = Bundle.main.bundleIdentifier ?? ""

        let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        while let item = enumerator?.nextObject() as? URL {
            // Keep recursion depth reasonable inside large folders.
            let relDepth = item.pathComponents.count - folderURL.pathComponents.count
            if relDepth > 4 {
                enumerator?.skipDescendants()
                continue
            }

            let ext = item.pathExtension.lowercased()
            if ext == "app" {
                enumerator?.skipDescendants()
                if let app = parseAppBundle(at: item),
                   app.bundleID != ownBundleID,
                   !seenIDs.contains(app.id) {
                    seenIDs.insert(app.id)
                    results.append(app)
                }
            } else if ext == "ipa" {
                let app = parseIPABundle(at: item)
                if app.bundleID != ownBundleID, !seenIDs.contains(app.id) {
                    seenIDs.insert(app.id)
                    results.append(app)
                }
            }
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func parseAppBundle(at appURL: URL) -> InstalledApp? {
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else {
            return nil
        }

        let name = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
        let version = (plist["CFBundleShortVersionString"] as? String) ?? ""
        let build = (plist["CFBundleVersion"] as? String) ?? ""
        let isLC = (plist["LCDataUUID"] != nil) || (plist["LCPatchRevision"] != nil) || appURL.path.contains("Applications")

        let iconData = loadBestIcon(in: appURL, plist: plist)

        return InstalledApp(
            name: name,
            bundleID: bundleID,
            version: version,
            buildVersion: build,
            path: appURL.path,
            source: .liveContainer,
            iconData: iconData,
            isLiveContainerGuest: isLC
        )
    }

    /// Reads the real `Payload/*.app/Info.plist` inside an `.ipa` zip using Go's `archive/zip`,
    /// falling back to filename parsing only if reading fails.
    private static func parseIPABundle(at url: URL) -> InstalledApp {
        var error: NSError?
        if let plistData = EngineExtractIPAInfoPlist(url.path, &error),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] {
            let name = (plist["CFBundleDisplayName"] as? String)
                ?? (plist["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let bundleID = (plist["CFBundleIdentifier"] as? String) ?? ""
            let version = (plist["CFBundleShortVersionString"] as? String) ?? ""
            let build = (plist["CFBundleVersion"] as? String) ?? ""
            return InstalledApp(
                name: name,
                bundleID: bundleID,
                version: version,
                buildVersion: build,
                path: url.path,
                source: .localIPA,
                iconData: nil,
                isLiveContainerGuest: false
            )
        }
        return parseIPAMetadataFromFilename(url)
    }

    private static func loadBestIcon(in appURL: URL, plist: [String: Any]) -> Data? {
        let fm = FileManager.default
        var candidateNames: [String] = []

        if let icons = plist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidateNames.append(contentsOf: files.reversed())
        }
        if let ipadIcons = plist["CFBundleIcons~ipad"] as? [String: Any],
           let primary = ipadIcons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidateNames.append(contentsOf: files.reversed())
        }
        candidateNames.append(contentsOf: ["AppIcon60x60", "AppIcon76x76", "Icon", "icon"])

        for base in candidateNames {
            for suffix in ["@3x.png", "@2x.png", ".png"] {
                let url = appURL.appendingPathComponent(base + suffix)
                if fm.fileExists(atPath: url.path), let data = try? Data(contentsOf: url) {
                    return data
                }
            }
        }
        return nil
    }

    private static func parseIPAMetadataFromFilename(_ url: URL) -> InstalledApp {
        let raw = url.deletingPathExtension().lastPathComponent
        let versionMatch = raw.range(of: #"\d+(?:\.\d+){1,3}"#, options: .regularExpression)
        let version = versionMatch.map { String(raw[$0]) } ?? ""
        var name = raw
        if let r = versionMatch {
            name = String(raw[..<r.lowerBound])
        }
        name = name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "vV")))
        if name.isEmpty { name = raw }
        return InstalledApp(
            name: name,
            bundleID: "",
            version: version,
            buildVersion: "",
            path: url.path,
            source: .localIPA,
            iconData: nil,
            isLiveContainerGuest: false
        )
    }
}
