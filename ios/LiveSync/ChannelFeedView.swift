import SwiftUI

struct ChannelFeedView: View {
    @EnvironmentObject var store: AppStore
    @State private var query = ""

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
                List {
                    if let status = store.statusMessage, !status.isEmpty {
                        Section {
                            Text(status)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    ForEach(filtered) { ipa in
                        HStack(spacing: 12) {
                            Image(systemName: "doc.zipper")
                                .font(.title2)
                                .foregroundColor(.accentColor)
                                .frame(width: 36)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(ipa.appName)
                                    .font(.headline)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    if !ipa.version.isEmpty {
                                        Text("v\(ipa.version)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.accentColor)
                                    }
                                    Text(ipa.formattedSize)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Text("• \(ipa.formattedDate)")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text(ipa.filename)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button {
                                store.download(ipa)
                            } label: {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.title2)
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.accentColor)
                            .disabled(store.downloadStatus?.active == true)
                        }
                        .padding(.vertical, 4)
                    }
                }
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
