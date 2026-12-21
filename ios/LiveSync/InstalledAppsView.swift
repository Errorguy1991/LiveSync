import SwiftUI

struct InstalledAppsView: View {
    @EnvironmentObject var store: AppStore
    var openSettings: () -> Void
    @State private var showFolderPicker = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: store.installedApps.isEmpty ? "folder.badge.questionmark" : "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundColor(store.installedApps.isEmpty ? .orange : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.scannedFolderSource)
                            .font(.subheadline.weight(.semibold))
                        if !store.scannedFolderPath.isEmpty {
                            Text(store.scannedFolderPath)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("Select On My iPad → LiveContainer → Applications")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    Button("Folder") {
                        showFolderPicker = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, 4)

                if !store.isAuthorized {
                    Button {
                        openSettings()
                    } label: {
                        HStack {
                            Image(systemName: "paperplane.circle.fill")
                                .foregroundColor(.blue)
                            Text("Sign in to Telegram in Settings to check @\(store.channelUsername) updates")
                                .font(.subheadline)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }

            if let err = store.lastError, !err.isEmpty {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }

            if store.installedApps.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "cube.box.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary)
                        Text("No LiveContainer Apps Detected")
                            .font(.headline)
                        Text("Tap \"Folder\" above and choose your LiveContainer Applications folder so LiveSync can read every installed app's Info.plist and version.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Pick LiveContainer Folder") {
                            showFolderPicker = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                let updates = store.matches.filter(\.hasUpdate)
                let others = store.matches.filter { !$0.hasUpdate }

                if !updates.isEmpty {
                    Section("Updates Available (\(updates.count))") {
                        ForEach(updates) { match in
                            AppMatchRow(match: match)
                        }
                    }
                }

                Section(updates.isEmpty ? "Installed Apps (\(others.count))" : "Up to Date / Unmatched (\(others.count))") {
                    ForEach(others) { match in
                        AppMatchRow(match: match)
                    }
                }
            }
        }
        .navigationTitle("LiveSync")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    store.scanInstalledApps()
                } label: {
                    Image(systemName: "folder.badge.gearshape")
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
}

private struct AppMatchRow: View {
    @EnvironmentObject var store: AppStore
    let match: UpdateMatch

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(app: match.app, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(match.app.name)
                    .font(.headline)
                    .lineLimit(1)
                Text("Installed v\(match.app.displayVersion)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let ipa = match.latestIPA {
                    HStack(spacing: 6) {
                        Text(match.hasUpdate ? "New: v\(ipa.version)" : "Latest: v\(ipa.version.isEmpty ? "—" : ipa.version)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(match.hasUpdate ? .green : .secondary)
                        Text("• \(ipa.formattedSize)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                } else if !store.channelIPAs.isEmpty {
                    Text("No match in @\(store.channelUsername)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            if let ipa = match.latestIPA {
                Button {
                    store.download(ipa)
                } label: {
                    Text(match.hasUpdate ? "Update" : "Get")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(match.hasUpdate ? .green : .accentColor)
                .controlSize(.small)
                .disabled(store.downloadStatus?.active == true)
            }
        }
        .padding(.vertical, 4)
    }
}
