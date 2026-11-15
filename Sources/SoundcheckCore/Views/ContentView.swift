import SwiftUI

/// Matches the real Trader's Little Helper's actual navigation: actions live
/// in the menu bar (Format/Checksum/Torrent/Analysis/Tools — see
/// SoundcheckApp's `.commands`), not a persistent button sidebar. The sidebar
/// version was tried and repeatedly hit the same wall — on a 13" MacBook the
/// button list either needed scrolling or ate most of the window — because
/// unlike a menu, it always costs window space whether or not it's in use.
/// This view is now just the file list (full width) and the log.
struct ContentView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Label("Soundcheck edits local working copies. Your original files stay untouched.", systemImage: "checkmark.shield")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary)
            FileListView(appState: appState)
                .frame(maxHeight: .infinity)
            Divider()
            LogView(appState: appState)
            if appState.activeBatchProgress != nil || appState.lastResultSummary != nil {
                Divider()
                HStack(spacing: 8) {
                    if let progress = appState.activeBatchProgress {
                        ProgressView().controlSize(.small)
                        Text(appState.isStoppingBatch ? "Stopping…" : progress).lineLimit(1)
                        Spacer()
                        Button("Stop") { appState.stopBatch() }
                            .disabled(appState.isStoppingBatch)
                    } else {
                        Text(appState.lastResultSummary ?? "")
                            .lineLimit(2)
                            .help(appState.lastResultSummary ?? "")
                        Spacer()
                        if !appState.isBusy {
                            if appState.canRetryBatch {
                                Button("Retry remaining") { appState.retryLastBatch() }
                            }
                            if appState.lastBatchReport != nil {
                                Button("Copy report") { appState.copyBatchReport() }
                            }
                        }
                    }
                }
                .font(.caption)
                .padding(8)
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .sheet(isPresented: $appState.showEncodeSheet) {
            EncodeOptionsSheet(appState: appState, isPresented: $appState.showEncodeSheet)
        }
        .sheet(isPresented: $appState.showDecodeSheet) {
            DecodeOptionsSheet(appState: appState, isPresented: $appState.showDecodeSheet)
        }
        .sheet(isPresented: $appState.showTorrentSheet) {
            TorrentSheet(appState: appState, isPresented: $appState.showTorrentSheet)
        }
    }
}
