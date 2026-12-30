import SwiftUI
import CoreImage.CIFilterBuiltins

struct QRCodeView: View {
    let string: String
    private let context = CIContext()
    private let filter = CIFilter.qrCodeGenerator()

    var body: some View {
        if let image = generateQRCode(from: string) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(12)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            ProgressView()
                .frame(width: 220, height: 220)
        }
    }

    private func generateQRCode(from text: String) -> UIImage? {
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        if let cgimg = context.createCGImage(scaled, from: scaled.extent) {
            return UIImage(cgImage: cgimg)
        }
        return nil
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var otpCode = ""
    @State private var twoFactorPassword = ""
    @State private var showFolderPicker = false
    @State private var showDownloadFolderPicker = false

    var body: some View {
        Form {
            Section(header: Text("Telegram Account"), footer: Text("Get your free API ID and API Hash at my.telegram.org → API development tools. QR login skips SMS/OTP completely.")) {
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

                    if store.authStage == .idle {
                        Button {
                            store.startQRLogin()
                        } label: {
                            Label("Login with QR Code (No OTP Needed)", systemImage: "qrcode")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        TextField("Phone (+44...) — optional", text: $store.phoneNumber)
                            .keyboardType(.phonePad)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                        Button("Send OTP Code Instead") {
                            store.sendLoginCode()
                        }
                        .buttonStyle(.bordered)
                    }

                    if store.authStage == .awaitingQR {
                        VStack(spacing: 12) {
                            if !store.qrLoginURL.isEmpty {
                                QRCodeView(string: store.qrLoginURL)
                                    .frame(width: 220, height: 220)
                            } else {
                                ProgressView("Generating QR Code...")
                                    .frame(height: 180)
                            }
                            Text("Open Telegram on your phone → Settings → Devices → Link Desktop Device → scan this code.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            Button("Cancel QR Login", role: .cancel) {
                                store.cancelQRLogin()
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }

                    if store.authStage == .awaitingCode {
                        TextField("Phone (+44...)", text: $store.phoneNumber)
                            .keyboardType(.phonePad)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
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
                        Button {
                            otpCode = ""
                            store.startQRLogin()
                        } label: {
                            Label("Switch to QR Code Login", systemImage: "qrcode")
                        }
                        .buttonStyle(.bordered)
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

            Section(header: Text("GBox / Signer & App Detection"), footer: Text("LiveSync merges all 3 sources automatically: (1) recursive .ipa/.app scan of your GBox folder reading real Info.plist versions, (2) URL-scheme detection across 46 popular apps, and (3) any app you tap + on in @\(store.channelUsername).")) {
                Picker("Preferred Signer", selection: $store.preferredSigner) {
                    ForEach(SignerApp.allCases) { signer in
                        Text(signer.displayName).tag(signer)
                    }
                }
                Text(store.scannedFolderSource)
                    .font(.subheadline)
                if !store.scannedFolderPath.isEmpty {
                    Text(store.scannedFolderPath)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Button("Clear Selected GBox / IPA Folder", role: .destructive) {
                        store.clearCustomAppFolder()
                    }
                }
                Button("Pick GBox / IPA Folder (Recursive Scan)") {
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
