import SwiftUI
import UniformTypeIdentifiers

struct FileListView: View {
    @ObservedObject var appState: AppState
    @State private var isTargeted = false

    private var hasSelection: Bool { appState.files.contains(where: \.isSelected) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("Add…") { appState.addFilesViaPanel() }
                    .disabled(appState.isBusy)
                Button("Remove") { appState.removeSelected() }
                    .disabled(appState.isBusy || !hasSelection)
                Button("Clear", role: .destructive) { appState.clearAll() }
                    .disabled(appState.files.isEmpty || appState.isBusy)

                Spacer()

                Button {
                    appState.moveSelected(up: true)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(appState.isBusy || !hasSelection)

                Button {
                    appState.moveSelected(up: false)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(appState.isBusy || !hasSelection)
            }
            .padding(8)

            Divider()

            if appState.files.isEmpty {
                dropPlaceholder
            } else {
                List {
                    ForEach(appState.files) { file in
                        FileRow(file: file, isBusy: appState.isBusy) { appState.setFileSelected(file, to: $0) }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 380)
        .background(isTargeted ? Color.accentColor.opacity(0.1) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: handleDrop)
    }

    private var dropPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Drag audio files here")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !appState.isBusy else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await provider.loadDroppedFileURL() {
                    urls.append(url)
                }
            }
            if !appState.isBusy { appState.addFiles(urls) }
        }
        return true
    }
}

extension NSItemProvider {
    /// Awaited one provider at a time. The callback form delivers on arbitrary
    /// queues, so collecting results from several providers at once raced on
    /// the shared array — and left the dropped files in a random order.
    func loadDroppedFileURL() async -> URL? {
        await withCheckedContinuation { continuation in
            loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private struct FileRow: View {
    @ObservedObject var file: AudioFile
    let isBusy: Bool
    let select: (Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { file.isSelected }, set: select)) {
                Text("Select \(file.fileName)")
            }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(isBusy)

            statusIcon

            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName)
                    .lineLimit(1)
                if case .failed(let message) = file.status {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                } else if case .skipped(let message) = file.status {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }

            Spacer()

            Text(file.format.displayName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15), in: Capsule())
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch file.status {
        case .pending:
            Image(systemName: "circle").foregroundStyle(.secondary)
        case .interrupted:
            Image(systemName: file.status.symbolName).foregroundStyle(.orange)
                .accessibilityLabel("Interrupted")
        case .running:
            ProgressView().controlSize(.small)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped:
            Image(systemName: "arrow.uturn.forward.circle.fill").foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }
}
