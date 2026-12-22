import Foundation
import Engine

enum TelegramBridgeError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

final class TelegramService {
    static let shared = TelegramService()
    static let downloadFolderBookmarkKey = "livesync.downloadFolderBookmark"
    private var activeScopedURL: URL?
    private init() {
        refreshScopedAccess()
    }

    private func refreshScopedAccess() {
        activeScopedURL?.stopAccessingSecurityScopedResource()
        activeScopedURL = nil
        if let bookmarked = loadDownloadFolderBookmark() {
            if bookmarked.startAccessingSecurityScopedResource() {
                activeScopedURL = bookmarked
            }
        }
    }

    var sessionFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("livesync-telegram-session.json")
    }

    /// Default download folder inside app Documents (`On My iPad -> LiveSync -> Chrome`).
    var defaultDownloadsDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Chrome", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Active download folder (custom bookmarked folder if chosen, otherwise default `Chrome`).
    var downloadsDirectoryURL: URL {
        if let bookmarked = loadDownloadFolderBookmark() {
            return bookmarked
        }
        return defaultDownloadsDirectoryURL
    }

    func saveDownloadFolderBookmark(_ url: URL) throws {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        let data = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(data, forKey: Self.downloadFolderBookmarkKey)
        refreshScopedAccess()
    }

    func loadDownloadFolderBookmark() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.downloadFolderBookmarkKey) else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    func resetDownloadFolder() {
        UserDefaults.standard.removeObject(forKey: Self.downloadFolderBookmarkKey)
        refreshScopedAccess()
    }

    func configure(apiID: Int, apiHash: String) throws {
        var error: NSError?
        EngineConfigure(apiID, apiHash, sessionFileURL.path, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
    }

    func isAuthorized() -> Bool {
        EngineIsAuthorized()
    }

    func sendCode(phone: String) throws -> SendCodeInfo {
        var error: NSError?
        let json = EngineSendCodeDetailed(phone, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        guard let data = json.data(using: .utf8) else {
            throw TelegramBridgeError.message("Invalid SendCode response")
        }
        return try JSONDecoder().decode(SendCodeInfo.self, from: data)
    }

    func resendCode(phone: String, phoneCodeHash: String) throws -> SendCodeInfo {
        var error: NSError?
        let json = EngineResendCode(phone, phoneCodeHash, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        guard let data = json.data(using: .utf8) else {
            throw TelegramBridgeError.message("Invalid ResendCode response")
        }
        return try JSONDecoder().decode(SendCodeInfo.self, from: data)
    }

    func signIn(phone: String, code: String, phoneCodeHash: String) throws -> String {
        var error: NSError?
        let result = EngineSignIn(phone, code, phoneCodeHash, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        return result
    }

    func checkPassword(_ password: String) throws -> String {
        var error: NSError?
        let result = EngineCheckPassword(password, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        return result
    }

    func startQRLogin() throws {
        var error: NSError?
        EngineStartQRLogin(&error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
    }

    func qrLoginStatus() -> QRLoginState? {
        let json = EngineGetQRLoginStatus()
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(QRLoginState.self, from: data)
    }

    func cancelQRLogin() {
        EngineCancelQRLogin()
    }

    func getMe() throws -> TelegramUser {
        var error: NSError?
        let json = EngineGetMe(&error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        guard let data = json.data(using: .utf8) else {
            throw TelegramBridgeError.message("Invalid user response")
        }
        return try JSONDecoder().decode(TelegramUser.self, from: data)
    }

    func logout() throws {
        var error: NSError?
        EngineLogout(&error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
    }

    func listChannelIPAs(channel: String, limit: Int = 250) throws -> [ChannelIPA] {
        var error: NSError?
        let json = EngineListChannelIPAs(channel, limit, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        guard let data = json.data(using: .utf8) else {
            return []
        }
        return try JSONDecoder().decode([ChannelIPA].self, from: data)
    }

    func enqueueDownload(channel: String, ipa: ChannelIPA) throws -> URL {
        let dir = downloadsDirectoryURL
        if activeScopedURL == nil, let bookmarked = loadDownloadFolderBookmark() {
            if bookmarked.startAccessingSecurityScopedResource() {
                activeScopedURL = bookmarked
            }
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = ipa.filename.replacingOccurrences(of: "/", with: "_")
        let destURL = dir.appendingPathComponent(safeName)
        var error: NSError?
        EngineEnqueueDownload(channel, ipa.id, destURL.path, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        return destURL
    }

    func allDownloads() -> [DownloadStatus] {
        let json = EngineGetAllDownloads()
        guard let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([DownloadStatus].self, from: data)) ?? []
    }

    func cancelDownload(msgID: Int) {
        EngineCancelDownloadByID(msgID)
    }

    func cancelAllDownloads() {
        EngineCancelDownload()
    }

    func clearFinishedDownloads() {
        EngineClearFinishedDownloads()
    }

    func localIPAURL(for ipa: ChannelIPA) -> URL? {
        let dir = downloadsDirectoryURL
        if activeScopedURL == nil, let bookmarked = loadDownloadFolderBookmark() {
            if bookmarked.startAccessingSecurityScopedResource() {
                activeScopedURL = bookmarked
            }
        }
        let safeName = ipa.filename.replacingOccurrences(of: "/", with: "_")
        let url = dir.appendingPathComponent(safeName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func deleteLocalIPA(at url: URL) throws {
        if activeScopedURL == nil, let bookmarked = loadDownloadFolderBookmark() {
            if bookmarked.startAccessingSecurityScopedResource() {
                activeScopedURL = bookmarked
            }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
