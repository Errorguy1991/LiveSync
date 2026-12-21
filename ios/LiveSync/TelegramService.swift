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
    private init() {}

    var sessionFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("livesync-telegram-session.json")
    }

    var downloadsDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

    func sendCode(phone: String) throws -> String {
        var error: NSError?
        let hash = EngineSendCode(phone, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        return hash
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

    func listChannelIPAs(channel: String, limit: Int = 200) throws -> [ChannelIPA] {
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

    func startDownload(channel: String, ipa: ChannelIPA) throws -> URL {
        let safeName = ipa.filename.replacingOccurrences(of: "/", with: "_")
        let destURL = downloadsDirectoryURL.appendingPathComponent(safeName)
        var error: NSError?
        EngineStartDownloadIPA(channel, ipa.id, destURL.path, &error)
        if let error {
            throw TelegramBridgeError.message(error.localizedDescription)
        }
        return destURL
    }

    func downloadProgress() -> DownloadStatus? {
        let json = EngineGetDownloadProgress()
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DownloadStatus.self, from: data)
    }

    func cancelDownload() {
        EngineCancelDownload()
    }
}
