import Foundation
import UIKit

struct InstalledApp: Identifiable, Hashable {
    var id: String { bundleID.isEmpty ? path : bundleID }
    let name: String
    let bundleID: String
    let version: String
    let buildVersion: String
    let path: String
    let source: AppSource
    let iconData: Data?
    var isLiveContainerGuest: Bool

    enum AppSource: String, Hashable {
        case liveContainer = "LiveContainer"
        case localIPA = "Local IPA"
        case detected = "Detected"
        case manual = "Tracked"
    }

    var uiImage: UIImage? {
        guard let iconData else { return nil }
        return UIImage(data: iconData)
    }

    var displayVersion: String {
        version.isEmpty ? (buildVersion.isEmpty ? "Unknown" : buildVersion) : version
    }
}

struct ChannelIPA: Identifiable, Codable, Hashable {
    let id: Int
    let filename: String
    let size: Int64
    let date: Int
    let caption: String
    let appName: String
    let version: String

    var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    var formattedDate: String {
        let d = Date(timeIntervalSince1970: TimeInterval(date))
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: Date())
    }
}

struct UpdateMatch: Identifiable, Hashable {
    var id: String { app.id }
    let app: InstalledApp
    let latestIPA: ChannelIPA?
    let hasUpdate: Bool
    let isMatched: Bool
}

struct TelegramUser: Codable {
    let id: Int64
    let firstName: String
    let lastName: String
    let username: String
    let phone: String

    var displayName: String {
        let full = [firstName, lastName].filter { !$0.isEmpty }.joined(separator: " ")
        if !full.isEmpty { return full }
        if !username.isEmpty { return "@\(username)" }
        return phone.isEmpty ? "Telegram User" : "+\(phone)"
    }
}

struct SendCodeInfo: Codable {
    let phoneCodeHash: String
    let delivery: String
    let nextType: String
    let timeout: Int
}

struct TrackedApp: Codable, Identifiable, Hashable {
    var id: String { name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
    var name: String
    var bundleID: String
    var version: String
    var urlScheme: String
}

enum SignerApp: String, CaseIterable, Identifiable {
    case shareSheet = "shareSheet"
    case gbox = "gbox"
    case feather = "feather"
    case esign = "esign"
    case ksign = "ksign"
    case sidestore = "sidestore"
    case altstore = "altstore"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .shareSheet: return "Share Sheet (Recommended)"
        case .gbox: return "GBox"
        case .feather: return "Feather"
        case .esign: return "ESign"
        case .ksign: return "KSign"
        case .sidestore: return "SideStore"
        case .altstore: return "AltStore"
        }
    }

    var installSchemePrefix: String? {
        switch self {
        case .shareSheet: return nil
        case .gbox: return "gbox://install?url="
        case .feather: return "feather://install?url="
        case .esign: return "esign://install?url="
        case .ksign: return "ksign://install?url="
        case .sidestore: return "sidestore://install?url="
        case .altstore: return "altstore://install?url="
        }
    }
}

struct QRLoginState: Codable {
    let active: Bool
    let status: String
    let url: String
    let error: String
}

struct DownloadStatus: Codable, Identifiable {
    var id: Int { msgId }
    let active: Bool
    let queued: Bool?
    let msgId: Int
    let filename: String
    let downloaded: Int64
    let total: Int64
    let done: Bool
    let error: String
    let destPath: String

    var isQueued: Bool { queued ?? false }
    var isRunning: Bool { active || isQueued }

    var progress: Double {
        guard total > 0 else { return 0 }
        return min(1.0, Double(downloaded) / Double(total))
    }

    var formattedProgress: String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useMB, .useGB]
        fmt.countStyle = .file
        if total > 0 {
            return "\(fmt.string(fromByteCount: downloaded)) / \(fmt.string(fromByteCount: total))"
        }
        return fmt.string(fromByteCount: downloaded)
    }
}
