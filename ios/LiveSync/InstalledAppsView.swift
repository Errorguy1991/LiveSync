import SwiftUI

struct InstalledAppsView: View {
    @EnvironmentObject var store: AppStore
    var openSettings: () -> Void
    @State private var showFolderPicker = false

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Status header card
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: store.installedApps.isEmpty ? "apps.iphone" : "checkmark.seal.fill")
                            .font(.title2)
                            .foregroundColor(store.installedApps.isEmpty ? .orange : .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.scannedFolderSource)
                                .font(.subheadline.weight(.semibold))
                            Text("Signer: \(store.preferredSigner.displayName) • Saves → \(store.downloadFolderLabel)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Folder") {
                            showFolderPicker = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if !store.isAuthorized {
                        Button {
                            openSettings()
                        } label: {
                            HStack {
                                Image(systemName: "qrcode")
                                Text("Sign in to Telegram in Settings (QR Code) to check @\(store.channelUsername)")
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                            }
                            .padding(.top, 4)
                        }
                    }

                    if store.updateCount > 0 {
                        Button {
                            store.downloadAllUpdates()
                        } label: {
                            HStack {
                                Image(systemName: "arrow.down.circle.fill")
                                Text("Download All Updates (\(store.updateCount))")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.primary)
                        .controlSize(.regular)
                    }

                    if let err = store.lastError, !err.isEmpty {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                if store.installedApps.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 42))
                            .foregroundColor(.secondary)
                        Text("No Apps Detected Yet")
                            .font(.headline)
                        Text("Open the @\(store.channelUsername) tab and tap Track on any app you've installed, or tap Rescan to detect installed apps.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Rescan Installed Apps") {
                            store.scanInstalledApps()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(32)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    let updates = store.matches.filter(\.hasUpdate)
                    let others = store.matches.filter { !$0.hasUpdate }

                    if !updates.isEmpty {
                        sectionHeader("Updates Available (\(updates.count))")
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(updates) { match in
                                AppMatchCard(match: match)
                            }
                        }
                    }

                    sectionHeader(updates.isEmpty ? "Installed & Tracked (\(others.count))" : "Up to Date / Unmatched (\(others.count))")
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(others) { match in
                            AppMatchCard(match: match)
                        }
                    }
                }
            }
            .padding()
            .padding(.bottom, 16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("LiveSync")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    store.scanInstalledApps()
                } label: {
                    Image(systemName: "apps.iphone.badge.plus")
                }
                Button {
                    Task { await store.refreshChannel() }
                } label: {
                    if store.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(store.isRefreshing || !store.isAuthorized)
            }
        }
        .refreshable {
            store.scanInstalledApps()
            if store.isAuthorized {
                await store.refreshChannel()
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                store.setLiveContainerFolder(url)
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
    }
}

private struct AppMatchCard: View {
    @EnvironmentObject var store: AppStore
    let match: UpdateMatch

    var body: some View {
        let dl = match.latestIPA.flatMap { store.downloadState(for: $0.id) }

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                AppIconView(app: match.app, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(match.app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if match.app.version.isEmpty {
                        Text(match.app.source.rawValue)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("v\(match.app.displayVersion)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let ipa = match.latestIPA {
                        Text(match.hasUpdate ? "New v\(ipa.version)" : "Latest v\(ipa.version.isEmpty ? "—" : ipa.version)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(match.hasUpdate ? .green : .secondary)
                    } else if !store.channelIPAs.isEmpty {
                        Text("No match")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            if let ipa = match.latestIPA {
                let localFile = store.localIPAURL(for: ipa)
                if let dl, dl.isRunning {
                    VStack(spacing: 4) {
                        ProgressView(value: dl.total > 0 ? dl.progress : 0)
                            .progressViewStyle(.linear)
                        HStack {
                            Text(dl.isQueued ? "Queued" : dl.formattedProgress)
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("Cancel") {
                                store.cancelDownload(msgID: ipa.id)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.red)
                        }
                    }
                } else if !match.hasUpdate, let localFile {
                    HStack(spacing: 8) {
                        Button(role: .destructive) {
                            store.deleteDownloadedIPA(for: ipa)
                        } label: {
                            Label("Delete IPA", systemImage: "trash")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        Button {
                            store.triggerInstall(for: localFile)
                        } label: {
                            Image(systemName: "arrow.up.forward.app")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else if let localFile {
                    HStack(spacing: 6) {
                        Button {
                            store.triggerInstall(for: localFile)
                        } label: {
                            Label("Install", systemImage: "arrow.up.forward.app.fill")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                        if !ipa.version.isEmpty && match.app.source != .liveContainer {
                            Button {
                                store.markInstalled(app: match.app, version: ipa.version)
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        Button(role: .destructive) {
                            store.deleteDownloadedIPA(for: ipa)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    HStack {
                        Text(ipa.formattedSize)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            store.download(ipa)
                        } label: {
                            Text(match.hasUpdate ? "Update" : "Get")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(match.hasUpdate ? .green : .primary)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu {
            if let ipa = match.latestIPA, !ipa.version.isEmpty && match.app.source != .liveContainer {
                Button {
                    store.markInstalled(app: match.app, version: ipa.version)
                } label: {
                    Label("Mark v\(ipa.version) Installed", systemImage: "checkmark.circle")
                }
            }
            if match.app.source == .manual {
                Button(role: .destructive) {
                    store.untrackApp(app: match.app)
                } label: {
                    Label("Stop Tracking", systemImage: "minus.circle")
                }
            }
        }
    }
}
