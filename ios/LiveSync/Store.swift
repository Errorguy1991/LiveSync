import Foundation
import Combine

@MainActor
final class AppStore: ObservableObject {
    @Published var apiIDText: String {
        didSet { UserDefaults.standard.set(apiIDText, forKey: "livesync.apiID") }
    }
    @Published var apiHash: String {
        didSet { UserDefaults.standard.set(apiHash, forKey: "livesync.apiHash") }
    }
    @Published var phoneNumber: String {
        didSet { UserDefaults.standard.set(phoneNumber, forKey: "livesync.phone") }
    }
    @Published var channelUsername: String {
        didSet { UserDefaults.standard.set(channelUsername, forKey: "livesync.channel") }
    }

    @Published var isAuthorized = false
    @Published var telegramUser: TelegramUser?
    @Published var authStage: AuthStage = .idle
    @Published var pendingPhoneCodeHash = ""
    @Published var authMessage: String?

    @Published var installedApps: [InstalledApp] = []
    @Published var scannedFolderPath: String = ""
    @Published var scannedFolderSource: String = "Not detected yet"
    @Published var channelIPAs: [ChannelIPA] = []
    @Published var isRefreshing = false
    @Published var statusMessage: String?
    @Published var lastError: String?

    @Published var downloadStatus: DownloadStatus?
    @Published var shareFileURL: URL?

    private var pollTimer: Timer?

    enum AuthStage: Equatable {
        case idle
        case awaitingCode
        case awaiting2FA
        case signedIn
    }

    init() {
        self.apiIDText = UserDefaults.standard.string(forKey: "livesync.apiID") ?? ""
        self.apiHash = UserDefaults.standard.string(forKey: "livesync.apiHash") ?? ""
        self.phoneNumber = UserDefaults.standard.string(forKey: "livesync.phone") ?? ""
        self.channelUsername = UserDefaults.standard.string(forKey: "livesync.channel") ?? "blatants"

        scanInstalledApps()
        restoreTelegramSession()
    }

    var matches: [UpdateMatch] {
        installedApps.map { app in
            if let best = VersionMatcher.bestMatch(for: app, in: channelIPAs) {
                let cmp = VersionMatcher.compareVersions(best.version, app.version)
                let hasUpdate = cmp > 0 || (cmp == 0 && !best.version.isEmpty && app.version.isEmpty)
                return UpdateMatch(app: app, latestIPA: best, hasUpdate: hasUpdate, isMatched: true)
            }
            return UpdateMatch(app: app, latestIPA: nil, hasUpdate: false, isMatched: false)
        }
        .sorted { lhs, rhs in
            if lhs.hasUpdate != rhs.hasUpdate { return lhs.hasUpdate }
            if lhs.isMatched != rhs.isMatched { return lhs.isMatched }
            return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name) == .orderedAscending
        }
    }

    var updateCount: Int {
        matches.filter(\.hasUpdate).count
    }

    func scanInstalledApps() {
        if let bookmarked = LiveContainerScanner.loadBookmarkedURL() {
            let apps = LiveContainerScanner.scanFolder(bookmarked)
            self.installedApps = apps
            self.scannedFolderPath = bookmarked.path
            self.scannedFolderSource = "Selected folder (\(apps.count) apps)"
            return
        }

        if let detected = LiveContainerScanner.autoDetectApplicationsURL() {
            let apps = LiveContainerScanner.scanFolder(detected)
            self.installedApps = apps
            self.scannedFolderPath = detected.path
            self.scannedFolderSource = "Auto-detected LiveContainer (\(apps.count) apps)"
            return
        }

        // Fallback: check LiveSync's own Downloads folder for any .ipa files
        let downloads = TelegramService.shared.downloadsDirectoryURL
        let local = LiveContainerScanner.scanFolder(downloads)
        self.installedApps = local
        self.scannedFolderPath = ""
        self.scannedFolderSource = local.isEmpty
            ? "Pick your LiveContainer folder"
            : "Local Downloads (\(local.count) IPAs)"
    }

    func setLiveContainerFolder(_ url: URL) {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer {
            if needsScope { url.stopAccessingSecurityScopedResource() }
        }
        do {
            try LiveContainerScanner.saveBookmark(for: url)
            scanInstalledApps()
        } catch {
            self.lastError = "Could not save folder access: \(error.localizedDescription)"
        }
    }

    func restoreTelegramSession() {
        guard let apiID = Int(apiIDText.trimmingCharacters(in: .whitespaces)),
              !apiHash.trimmingCharacters(in: .whitespaces).isEmpty else {
            return
        }
        Task.detached { [apiID, apiHash] in
            do {
                try TelegramService.shared.configure(apiID: apiID, apiHash: apiHash)
                let auth = TelegramService.shared.isAuthorized()
                if auth {
                    let me = try? TelegramService.shared.getMe()
                    await MainActor.run {
                        self.isAuthorized = true
                        self.telegramUser = me
                        self.authStage = .signedIn
                    }
                    await self.refreshChannel()
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func sendLoginCode() {
        lastError = nil
        authMessage = nil
        guard let apiID = Int(apiIDText.trimmingCharacters(in: .whitespaces)), apiID > 0 else {
            lastError = "Enter your numeric Telegram API ID from my.telegram.org."
            return
        }
        let hash = apiHash.trimmingCharacters(in: .whitespaces)
        let phone = phoneNumber.trimmingCharacters(in: .whitespaces)
        guard !hash.isEmpty else {
            lastError = "Enter your Telegram API Hash from my.telegram.org."
            return
        }
        guard !phone.isEmpty else {
            lastError = "Enter your phone number in international format (e.g. +44...)."
            return
        }

        Task.detached {
            do {
                try TelegramService.shared.configure(apiID: apiID, apiHash: hash)
                let codeHash = try TelegramService.shared.sendCode(phone: phone)
                await MainActor.run {
                    self.pendingPhoneCodeHash = codeHash
                    self.authStage = .awaitingCode
                    self.authMessage = "OTP code sent to \(phone). Enter it below."
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func submitCode(_ code: String) {
        lastError = nil
        let phone = phoneNumber.trimmingCharacters(in: .whitespaces)
        let codeHash = pendingPhoneCodeHash
        Task.detached {
            do {
                let res = try TelegramService.shared.signIn(phone: phone, code: code, phoneCodeHash: codeHash)
                if res == "NEED_2FA" {
                    await MainActor.run {
                        self.authStage = .awaiting2FA
                        self.authMessage = "Two-step verification enabled. Enter your Telegram cloud password."
                    }
                } else {
                    let me = try? TelegramService.shared.getMe()
                    await MainActor.run {
                        self.isAuthorized = true
                        self.telegramUser = me
                        self.authStage = .signedIn
                        self.authMessage = "Signed in!"
                    }
                    await self.refreshChannel()
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func submit2FAPassword(_ password: String) {
        lastError = nil
        Task.detached {
            do {
                _ = try TelegramService.shared.checkPassword(password)
                let me = try? TelegramService.shared.getMe()
                await MainActor.run {
                    self.isAuthorized = true
                    self.telegramUser = me
                    self.authStage = .signedIn
                    self.authMessage = "Signed in!"
                }
                await self.refreshChannel()
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func signOut() {
        Task.detached {
            try? TelegramService.shared.logout()
            await MainActor.run {
                self.isAuthorized = false
                self.telegramUser = nil
                self.authStage = .idle
                self.channelIPAs = []
                self.authMessage = "Signed out."
            }
        }
    }

    func refreshChannel() async {
        guard isAuthorized else {
            lastError = "Sign in to Telegram in Settings first."
            return
        }
        isRefreshing = true
        lastError = nil
        statusMessage = "Scanning @\(channelUsername)..."
        let channel = channelUsername
        do {
            let items = try await Task.detached {
                try TelegramService.shared.listChannelIPAs(channel: channel, limit: 250)
            }.value
            self.channelIPAs = items
            self.statusMessage = "Found \(items.count) IPAs in @\(channel)"
        } catch {
            self.lastError = error.localizedDescription
            self.statusMessage = nil
        }
        isRefreshing = false
    }

    func download(_ ipa: ChannelIPA) {
        lastError = nil
        let channel = channelUsername
        do {
            _ = try TelegramService.shared.startDownload(channel: channel, ipa: ipa)
            startPollingProgress()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func cancelDownload() {
        TelegramService.shared.cancelDownload()
    }

    private func startPollingProgress() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            Task { @MainActor in
                guard let status = TelegramService.shared.downloadProgress() else { return }
                self.downloadStatus = status
                if !status.active {
                    timer.invalidate()
                    if status.done && !status.destPath.isEmpty {
                        self.shareFileURL = URL(fileURLWithPath: status.destPath)
                        self.statusMessage = "Downloaded \(status.filename)"
                    } else if !status.error.isEmpty {
                        self.lastError = status.error
                    }
                }
            }
        }
    }
}
