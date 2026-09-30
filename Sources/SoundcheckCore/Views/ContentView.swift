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
            FileListView(appState: appState)
                .frame(maxHeight: .infinity)
            Divider()
            LogView(appState: appState)
        }
        .frame(minWidth: 520, minHeight: 420)
        .overlay(alignment: .bottom) {
            if let summary = appState.lastResultSummary, appState.isBusy == false {
                Text(summary)
                    .font(.caption)
                    .padding(6)
                    .background(.thinMaterial, in: Capsule())
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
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
