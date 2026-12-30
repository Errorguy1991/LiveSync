import SwiftUI

struct ChannelFeedView: View {
    @EnvironmentObject var store: AppStore
    @State private var query = ""

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    private var filtered: [ChannelIPA] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.channelIPAs }
        return store.channelIPAs.filter {
            $0.filename.lowercased().contains(q) ||
            $0.appName.lowercased().contains(q) ||
            $0.caption.lowercased().contains(q)
        }
    }

    var body: some View {
        Group {
            if !store.isAuthorized {
                VStack(spacing: 12) {
                    Image(systemName: "paperplane.circle")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("Telegram Not Connected")
                        .font(.headline)
                    Text("Open Settings to sign in with your own Telegram account and scan @\(store.channelUsername).")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        if let status = store.statusMessage, !status.isEmpty {
                            HStack {
                                Text(status)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                if !filtered.isEmpty {
                                    Button("Download All (\(min(filtered.count, 20)))") {
                                        store.downloadMultiple(Array(filtered.prefix(20)))
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                            .padding(.horizontal, 4)
                        }

                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(filtered) { ipa in
                                ChannelIPACard(ipa: ipa)
                            }
                        }
                    }
                    .padding()
                    .padding(.bottom, 16)
                }
                .background(Color(.systemGroupedBackground))
                .searchable(text: $query, prompt: "Search IPAs in @\(store.channelUsername)")
                .refreshable {
                    await store.refreshChannel()
                }
            }
        }
        .navigationTitle("@\(store.channelUsername)")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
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
    }
}

private struct ChannelIPACard: View {
    @EnvironmentObject var store: AppStore
    let ipa: ChannelIPA

    var body: some View {
        let dl = store.downloadState(for: ipa.id)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                        .frame(width: 40, height: 40)
                    Image(systemName: "doc.zipper")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.primary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(ipa.appName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if !ipa.version.isEmpty {
                            Text("v\(ipa.version)")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.accentColor)
                        }
                        Text("• \(ipa.formattedDate)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            let localFile = store.localIPAURL(for: ipa)
            if let dl, dl.isRunning {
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
            } else if let localFile {
                HStack(spacing: 8) {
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
                HStack(spacing: 6) {
                    Text(ipa.formattedSize)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        store.trackIPA(ipa)
                    } label: {
                        Image(systemName: store.isTracking(appName: ipa.appName) ? "checkmark.circle.fill" : "plus.circle")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(store.isTracking(appName: ipa.appName) ? .green : .secondary)
                    Button {
                        store.download(ipa)
                    } label: {
                        Label("Get", systemImage: "arrow.down")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.primary)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
