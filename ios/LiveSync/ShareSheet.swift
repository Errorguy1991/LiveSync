import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct FolderPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            }
        }
    }
}

struct AppIconView: View {
    let app: InstalledApp
    var size: CGFloat = 52

    var body: some View {
        if let image = app.uiImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.16), Color(white: 0.05)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Text(String(app.name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
            .frame(width: size, height: size)
        }
    }
}

struct DownloadBannerView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let running = store.downloads.values.filter(\.isRunning)
        if !running.isEmpty {
            let active = running.filter(\.active)
            let queuedCount = running.filter(\.isQueued).count
            let totalBytes = running.reduce(Int64(0)) { $0 + max(0, $1.total) }
            let doneBytes = running.reduce(Int64(0)) { $0 + max(0, $1.downloaded) }
            let pct = totalBytes > 0 ? min(1.0, Double(doneBytes) / Double(totalBytes)) : 0

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(active.count == 1 ? active[0].filename : "Downloading \(running.count) files")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(queuedCount > 0 ? "\(active.count) active • \(queuedCount) queued → \(store.downloadFolderLabel)" : "Saving to \(store.downloadFolderLabel)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if totalBytes > 0 {
                        Text("\(Int(pct * 100))%")
                            .font(.caption.monospacedDigit().weight(.bold))
                    }
                    Button {
                        store.cancelAllDownloads()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                            .font(.title3)
                    }
                }
                ProgressView(value: pct)
                    .progressViewStyle(.linear)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }
}
