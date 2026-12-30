import Foundation
import Combine
import UIKit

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
    @Published var autoInstallOnComplete: Bool {
        didSet { UserDefaults.standard.set(autoInstallOnComplete, forKey: "livesync.autoInstall") }
    }
    @Published var preferredSigner: SignerApp {
        didSet { UserDefaults.standard.set(preferredSigner.rawValue, forKey: "livesync.signer") }
    }

    @Published var isAuthorized = false
    @Published var telegramUser: TelegramUser?
    @Published var authStage: AuthStage = .idle
    @Published var pendingPhoneCodeHash = ""
    @Published var authMessage: String?
    @Published var qrLoginURL: String = ""
    @Published var isQRLoginActive = false

    @Published var trackedApps: [TrackedApp] = []
    @Published var installedApps: [InstalledApp] = []
    @Published var scannedFolderPath: String = ""
    @Published var scannedFolderSource: String = "Standalone mode"
    @Published var downloadFolderPath: String = ""
    @Published var downloadFolderLabel: String = "Default (Chrome)"

    @Published var channelIPAs: [ChannelIPA] = []
    @Published var isRefreshing = false
    @Published var statusMessage: String?
    @Published var lastError: String?

    @Published var downloads: [Int: DownloadStatus] = [:]
    @Published var shareFileURL: URL?

    private var installQueue: [URL] = []
    private var handledDoneIDs: Set<Int> = []
    private var pollTimer: Timer?
    private var qrPollTimer: Timer?

    private let trackedAppsKey = "livesync.trackedApps"

    enum AuthStage: Equatable {
        case idle
        case awaitingQR
        case awaitingCode
        case awaiting2FA
        case signedIn
    }

    init() {
        self.apiIDText = UserDefaults.standard.string(forKey: "livesync.apiID") ?? ""
        self.apiHash = UserDefaults.standard.string(forKey: "livesync.apiHash") ?? ""
        self.phoneNumber = UserDefaults.standard.string(forKey: "livesync.phone") ?? ""
        self.channelUsername = UserDefaults.standard.string(forKey: "livesync.channel") ?? "blatants"
        let signerRaw = UserDefaults.standard.string(forKey: "livesync.signer") ?? SignerApp.shareSheet.rawValue
        self.preferredSigner = SignerApp(rawValue: signerRaw) ?? .shareSheet
        if UserDefaults.standard.object(forKey: "livesync.autoInstall") == nil {
            self.autoInstallOnComplete = true
        } else {
            self.autoInstallOnComplete = UserDefaults.standard.bool(forKey: "livesync.autoInstall")
        }

        loadTrackedApps()
        refreshDownloadFolderInfo()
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

    func downloadState(for msgID: Int) -> DownloadStatus? {
        downloads[msgID]
    }

    // MARK: - Tracked Apps Persistence

    private func loadTrackedApps() {
        guard let data = UserDefaults.standard.data(forKey: trackedAppsKey),
              let items = try? JSONDecoder().decode([TrackedApp].self, from: data) else {
            trackedApps = []
            return
        }
        trackedApps = items
    }

    private func saveTrackedApps() {
        if let data = try? JSONEncoder().encode(trackedApps) {
            UserDefaults.standard.set(data, forKey: trackedAppsKey)
        }
    }

    func isTracking(appName: String) -> Bool {
        let key = appName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return trackedApps.contains { $0.id == key }
    }

    func trackIPA(_ ipa: ChannelIPA) {
        let name = ipa.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let key = name.lowercased()
        if let idx = trackedApps.firstIndex(where: { $0.id == key }) {
            trackedApps[idx].version = ipa.version
        } else {
            trackedApps.append(TrackedApp(name: name, bundleID: "", version: ipa.version, urlScheme: ""))
        }
        saveTrackedApps()
        scanInstalledApps()
        statusMessage = "Tracking \(name)"
    }

    func markInstalled(app: InstalledApp, version: String) {
        let key = app.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = trackedApps.firstIndex(where: { $0.id == key }) {
            trackedApps[idx].version = version
        } else {
            trackedApps.append(TrackedApp(name: app.name, bundleID: app.bundleID, version: version, urlScheme: ""))
        }
        saveTrackedApps()
        scanInstalledApps()
        statusMessage = "Marked \(app.name) as v\(version)"
    }

    func untrackApp(app: InstalledApp) {
        let key = app.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        trackedApps.removeAll { $0.id == key }
        saveTrackedApps()
        scanInstalledApps()
    }

    // MARK: - Download Folder

    func refreshDownloadFolderInfo() {
        if let custom = TelegramService.shared.loadDownloadFolderBookmark() {
            downloadFolderPath = custom.path
            downloadFolderLabel = custom.lastPathComponent.isEmpty ? "Custom folder" : custom.lastPathComponent
        } else {
            let def = TelegramService.shared.defaultDownloadsDirectoryURL
            downloadFolderPath = def.path
            downloadFolderLabel = "Default (Chrome)"
        }
    }

    func setDownloadFolder(_ url: URL) {
        do {
            try TelegramService.shared.saveDownloadFolderBookmark(url)
            refreshDownloadFolderInfo()
            statusMessage = "Download folder set to \(downloadFolderLabel)"
        } catch {
            lastError = "Could not save download folder: \(error.localizedDescription)"
        }
    }

    func resetDownloadFolder() {
        TelegramService.shared.resetDownloadFolder()
        refreshDownloadFolderInfo()
        statusMessage = "Download folder reset to default Chrome folder"
    }

    // MARK: - App Detection (Standalone + Optional Folder)

    func scanInstalledApps() {
        var merged: [InstalledApp] = []
        var seenBundleIDs = Set<String>()
        var seenNames = Set<String>()
        var folderCount = 0

        func addUnique(_ app: InstalledApp) {
            let normName = VersionMatcher.normalizeName(app.name)
            let bID = app.bundleID.lowercased()
            if !bID.isEmpty && seenBundleIDs.contains(bID) { return }
            if !normName.isEmpty && seenNames.contains(normName) { return }
            if !bID.isEmpty { seenBundleIDs.insert(bID) }
            if !normName.isEmpty { seenNames.insert(normName) }
            merged.append(app)
        }

        // 1. User-selected GBox / IPA folder (recursive scan with real Info.plist reading inside .ipa zips).
        if let bookmarked = LiveContainerScanner.loadBookmarkedURL() {
            let folderApps = LiveContainerScanner.scanFolder(bookmarked)
            folderCount = folderApps.count
            self.scannedFolderPath = bookmarked.path
            for app in folderApps {
                addUnique(app)
            }
        } else {
            self.scannedFolderPath = ""
        }

        // 2. User-tracked apps (+ button from @blatants) & URL-scheme detected apps on this iPad.
        let standalone = InstalledAppDetector.detectInstalledApps(tracked: trackedApps)
        for app in standalone {
            addUnique(app)
        }

        self.installedApps = merged.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let trackedCount = merged.filter { $0.source == .manual }.count
        let schemeCount = merged.filter { $0.source == .detected }.count
        if folderCount > 0 {
            self.scannedFolderSource = "\(merged.count) apps (\(folderCount) folder • \(schemeCount) detected • \(trackedCount) tracked)"
        } else {
            self.scannedFolderSource = "\(merged.count) apps (\(schemeCount) detected • \(trackedCount) tracked)"
        }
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

    func clearCustomAppFolder() {
        LiveContainerScanner.clearBookmark()
        scanInstalledApps()
    }

    // MARK: - Telegram Auth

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
                let info = try TelegramService.shared.sendCode(phone: phone)
                let nextHint = info.nextType.isEmpty ? "" : " (tap Resend for \(info.nextType))"
                await MainActor.run {
                    self.pendingPhoneCodeHash = info.phoneCodeHash
                    self.authStage = .awaitingCode
                    self.authMessage = "Sent via \(info.delivery)\(nextHint)."
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func resendLoginCode() {
        lastError = nil
        authMessage = nil
        let phone = phoneNumber.trimmingCharacters(in: .whitespaces)
        let hash = pendingPhoneCodeHash
        guard !phone.isEmpty, !hash.isEmpty else {
            sendLoginCode()
            return
        }
        Task.detached {
            do {
                let info = try TelegramService.shared.resendCode(phone: phone, phoneCodeHash: hash)
                let nextHint = info.nextType.isEmpty ? "" : " (next: \(info.nextType))"
                await MainActor.run {
                    self.pendingPhoneCodeHash = info.phoneCodeHash
                    self.authStage = .awaitingCode
                    self.authMessage = "Resent via \(info.delivery)\(nextHint)."
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func resetLoginFlow() {
        cancelQRLogin()
        authStage = .idle
        pendingPhoneCodeHash = ""
        authMessage = nil
        lastError = nil
    }

    func startQRLogin() {
        lastError = nil
        authMessage = nil
        guard let apiID = Int(apiIDText.trimmingCharacters(in: .whitespaces)), apiID > 0 else {
            lastError = "Enter your numeric Telegram API ID from my.telegram.org."
            return
        }
        let hash = apiHash.trimmingCharacters(in: .whitespaces)
        guard !hash.isEmpty else {
            lastError = "Enter your Telegram API Hash from my.telegram.org."
            return
        }
        isQRLoginActive = true
        qrLoginURL = ""
        authStage = .awaitingQR
        authMessage = "Generating Telegram QR code..."

        Task.detached {
            do {
                try TelegramService.shared.configure(apiID: apiID, apiHash: hash)
                try TelegramService.shared.startQRLogin()
                await MainActor.run {
                    self.startPollingQR()
                }
            } catch {
                await MainActor.run {
                    self.isQRLoginActive = false
                    self.authStage = .idle
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func cancelQRLogin() {
        qrPollTimer?.invalidate()
        qrPollTimer = nil
        TelegramService.shared.cancelQRLogin()
        isQRLoginActive = false
        qrLoginURL = ""
        if authStage == .awaitingQR {
            authStage = .idle
        }
    }

    private func startPollingQR() {
        qrPollTimer?.invalidate()
        qrPollTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            Task { @MainActor in
                guard let st = TelegramService.shared.qrLoginStatus() else { return }
                if !st.url.isEmpty {
                    self.qrLoginURL = st.url
                    self.authMessage = "Scan with Telegram on your phone: Settings → Devices → Link Desktop Device"
                }
                switch st.status {
                case "OK":
                    timer.invalidate()
                    self.qrPollTimer = nil
                    self.isQRLoginActive = false
                    self.qrLoginURL = ""
                    let me = try? await Task.detached { try TelegramService.shared.getMe() }.value
                    self.isAuthorized = true
                    self.telegramUser = me
                    self.authStage = .signedIn
                    self.authMessage = "Signed in via QR Code!"
                    await self.refreshChannel()
                case "NEED_2FA":
                    timer.invalidate()
                    self.qrPollTimer = nil
                    self.isQRLoginActive = false
                    self.qrLoginURL = ""
                    self.authStage = .awaiting2FA
                    self.authMessage = "QR scanned! Enter your Telegram 2FA cloud password."
                case "ERROR":
                    timer.invalidate()
                    self.qrPollTimer = nil
                    self.isQRLoginActive = false
                    self.qrLoginURL = ""
                    self.authStage = .idle
                    self.lastError = st.error.isEmpty ? "QR login failed." : st.error
                default:
                    break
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

    // MARK: - Channel & Downloads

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
        do {
            _ = try TelegramService.shared.enqueueDownload(channel: channelUsername, ipa: ipa)
            startPollingProgress()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func downloadAllUpdates() {
        let toDownload = matches.compactMap { $0.hasUpdate ? $0.latestIPA : nil }
        guard !toDownload.isEmpty else { return }
        downloadMultiple(toDownload)
    }

    func downloadMultiple(_ ipas: [ChannelIPA]) {
        lastError = nil
        var count = 0
        for ipa in ipas {
            if let existing = downloads[ipa.id], existing.isRunning { continue }
            do {
                _ = try TelegramService.shared.enqueueDownload(channel: channelUsername, ipa: ipa)
                count += 1
            } catch {
                lastError = error.localizedDescription
            }
        }
        if count > 0 {
            statusMessage = "Queued \(count) download\(count == 1 ? "" : "s") → \(downloadFolderLabel)"
            startPollingProgress()
        }
    }

    func cancelDownload(msgID: Int) {
        TelegramService.shared.cancelDownload(msgID: msgID)
    }

    func cancelAllDownloads() {
        TelegramService.shared.cancelAllDownloads()
    }

    func localIPAURL(for ipa: ChannelIPA) -> URL? {
        TelegramService.shared.localIPAURL(for: ipa)
    }

    func deleteDownloadedIPA(for ipa: ChannelIPA) {
        lastError = nil
        if let url = localIPAURL(for: ipa) {
            do {
                try TelegramService.shared.deleteLocalIPA(at: url)
                downloads.removeValue(forKey: ipa.id)
                handledDoneIDs.remove(ipa.id)
                statusMessage = "Deleted \(ipa.filename)"
                objectWillChange.send()
            } catch {
                lastError = "Could not delete \(ipa.filename): \(error.localizedDescription)"
            }
        } else {
            downloads.removeValue(forKey: ipa.id)
            handledDoneIDs.remove(ipa.id)
        }
    }

    func triggerInstall(for url: URL) {
        // Prefer configured signer URL scheme if supported, otherwise open native Share Sheet.
        if let prefix = preferredSigner.installSchemePrefix,
           let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let signerURL = URL(string: prefix + encoded),
           UIApplication.shared.canOpenURL(signerURL) {
            UIApplication.shared.open(signerURL, options: [:]) { [weak self] success in
                if !success {
                    Task { @MainActor in
                        self?.presentShareSheet(for: url)
                    }
                }
            }
            return
        }
        presentShareSheet(for: url)
    }

    private func presentShareSheet(for url: URL) {
        if shareFileURL == nil {
            shareFileURL = url
        } else if !installQueue.contains(url) && shareFileURL != url {
            installQueue.append(url)
        }
    }

    func onShareSheetDismissed() {
        shareFileURL = nil
        if !installQueue.isEmpty {
            let next = installQueue.removeFirst()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.shareFileURL = next
            }
        }
    }

    private func startPollingProgress() {
        if pollTimer?.isValid == true { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            Task { @MainActor in
                let list = TelegramService.shared.allDownloads()
                var map: [Int: DownloadStatus] = [:]
                var anyRunning = false

                for item in list {
                    map[item.msgId] = item
                    if item.isRunning { anyRunning = true }

                    if item.done && !item.destPath.isEmpty && !self.handledDoneIDs.contains(item.msgId) {
                        self.handledDoneIDs.insert(item.msgId)
                        let fileURL = URL(fileURLWithPath: item.destPath)
                        self.statusMessage = "Saved \(item.filename) → \(self.downloadFolderLabel)"
                        if self.autoInstallOnComplete {
                            self.triggerInstall(for: fileURL)
                        }
                    } else if !item.error.isEmpty && !item.isRunning && item.error != "cancelled" {
                        self.lastError = "\(item.filename): \(item.error)"
                    }
                }

                self.downloads = map
                if !anyRunning {
                    timer.invalidate()
                    self.pollTimer = nil
                }
            }
        }
    }
}
