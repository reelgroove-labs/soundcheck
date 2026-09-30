import SwiftUI
import AppKit

private enum PieceSize: CaseIterable, Identifiable {
    case auto, kb256, kb512, mb1, mb2, mb4, mb8, mb16

    var id: Self { self }

    /// mktorrent's -l is a power-of-two *exponent*, not a byte count.
    var exponent: Int? {
        switch self {
        case .auto: return nil
        case .kb256: return 18
        case .kb512: return 19
        case .mb1: return 20
        case .mb2: return 21
        case .mb4: return 22
        case .mb8: return 23
        case .mb16: return 24
        }
    }

    var label: String {
        switch self {
        case .auto: return "Auto (256 KB, mktorrent default)"
        case .kb256: return "256 KB"
        case .kb512: return "512 KB"
        case .mb1: return "1 MB"
        case .mb2: return "2 MB"
        case .mb4: return "4 MB"
        case .mb8: return "8 MB"
        case .mb16: return "16 MB"
        }
    }
}

struct TorrentSheet: View {
    @ObservedObject var appState: AppState
    @Binding var isPresented: Bool

    @State private var sourceURL: URL?
    @State private var name: String = ""
    @State private var announceURL: String = ""
    @State private var comment: String = ""
    @State private var isPrivate: Bool = true
    @State private var pieceSize: PieceSize = .auto

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Torrent")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Source file or folder").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(sourceURL?.path ?? "None chosen")
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .foregroundStyle(sourceURL == nil ? .secondary : .primary)
                    Spacer()
                    Button("Choose…", action: chooseSource)
                }
            }

            TextField("Torrent name (optional, defaults to source name)", text: $name)
                .textFieldStyle(.roundedBorder)

            TextField("Announce URL (tracker)", text: $announceURL)
                .textFieldStyle(.roundedBorder)

            TextField("Comment (optional)", text: $comment)
                .textFieldStyle(.roundedBorder)

            Picker("Piece size", selection: $pieceSize) {
                ForEach(PieceSize.allCases) { Text($0.label).tag($0) }
            }

            Toggle("Private torrent", isOn: $isPrivate)

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Create…") {
                    guard let sourceURL else { return }
                    appState.createTorrent(
                        source: sourceURL, announceURL: announceURL, comment: comment,
                        isPrivate: isPrivate, name: name, pieceLengthExponent: pieceSize.exponent
                    )
                    isPresented = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(announceURL.isEmpty || sourceURL == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            // Convenience default: if exactly one file is selected in the main
            // list already, start from that rather than forcing a redundant pick.
            if sourceURL == nil, let single = appState.selectedFiles.first?.url, appState.selectedFiles.count == 1 {
                sourceURL = single
            }
        }
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sourceURL = url
    }
}
