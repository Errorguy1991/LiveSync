import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var otpCode = ""
    @State private var twoFactorPassword = ""
    @State private var showFolderPicker = false
    @State private var showDownloadFolderPicker = false

    var body: some View {
        Form {
            Section(header: Text("Telegram Account"), footer: Text("Get your free API ID and API Hash at my.telegram.org → API development tools. Everything stays strictly on your iPad.")) {
                if store.isAuthorized {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        VStack(alignment: .leading) {
                            Text(store.telegramUser?.displayName ?? "Connected")
                                .font(.headline)
                            if let username = store.telegramUser?.username, !username.isEmpty {
                                Text("@\(username)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    Button("Sign Out", role: .destructive) {
                        store.signOut()
                    }
                } else {
                    TextField("API ID (numeric)", text: $store.apiIDText)
                        .keyboardType(.numberPad)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    SecureField("API Hash", text: $store.apiHash)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    TextField("Phone (+44...)", text: $store.phoneNumber)
                        .keyboardType(.phonePad)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    if store.authStage == .idle {
                        Button("Send OTP Code") {
                            store.sendLoginCode()
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    if store.authStage == .awaitingCode {
                        TextField("Enter Telegram OTP code", text: $otpCode)
                            .keyboardType(.numberPad)
                        HStack(spacing: 12) {
                            Button("Verify Code") {
                                store.submitCode(otpCode)
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Resend Code") {
                                otpCode = ""
                                store.resendLoginCode()
                            }
                            .buttonStyle(.bordered)
                            Button("Reset") {
                                otpCode = ""
                                store.resetLoginFlow()
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                        }
                    }

                    if store.authStage == .awaiting2FA {
                        SecureField("2FA Cloud Password", text: $twoFactorPassword)
                        Button("Unlock Account") {
                            store.submit2FAPassword(twoFactorPassword)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if let msg = store.authMessage, !msg.isEmpty {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let err = store.lastError, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            Section(header: Text("Downloads & Auto-Install"), footer: Text("Downloaded IPAs save automatically to the Chrome folder. To save directly into the real Chrome app folder, tap Change Download Folder and select On My iPad → Chrome once.")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Download Folder")
                            .font(.subheadline.weight(.medium))
                        Text(store.downloadFolderLabel)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                if !store.downloadFolderPath.isEmpty {
                    Text(store.downloadFolderPath)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Button("Change Download Folder") {
                    showDownloadFolderPicker = true
                }
                if store.downloadFolderLabel != "Default (Chrome)" {
                    Button("Reset to Default Chrome Folder", role: .destructive) {
                        store.resetDownloadFolder()
                    }
                }
                Toggle("Auto-open Installer on Complete", isOn: $store.autoInstallOnComplete)
            }

            Section(header: Text("Update Channel")) {
                TextField("Channel username (e.g. blatants)", text: $store.channelUsername)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                Button("Scan Channel Now") {
                    Task { await store.refreshChannel() }
                }
                .disabled(!store.isAuthorized || store.isRefreshing)
            }

            Section(header: Text("LiveContainer Folder"), footer: Text("LiveSync auto-detects LiveContainer when running inside it. You can also manually pick On My iPad → LiveContainer → Applications.")) {
                Text(store.scannedFolderSource)
                    .font(.subheadline)
                if !store.scannedFolderPath.isEmpty {
                    Text(store.scannedFolderPath)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Button("Choose LiveContainer Folder") {
                    showFolderPicker = true
                }
                Button("Rescan Installed Apps") {
                    store.scanInstalledApps()
                }
            }

            Section(header: Text("How Auto-Install Works")) {
                Text("1. LiveSync saves each finished .ipa directly into your chosen folder.\n2. When Auto-open Installer is enabled, each completed download immediately triggers the iOS Share/Open-In sheet so you can tap LiveContainer in 1 tap.\n3. Multiple downloads queue sequentially so nothing is interrupted.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                store.setLiveContainerFolder(url)
            }
        }
        .sheet(isPresented: $showDownloadFolderPicker) {
            FolderPicker { url in
                store.setDownloadFolder(url)
            }
        }
    }
}
