import SwiftUI
import SoundcheckCore
import Sparkle

@main
struct SoundcheckApp: App {
    // Owned here, not inside RootView, so the menu-bar commands below can
    // reach the same live instance the window is showing.
    @StateObject private var appState = AppState()

    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    private var disabled: Bool { appState.isBusy || appState.files.isEmpty }

    var body: some Scene {
        WindowGroup("Soundcheck") {
            RootView(appState: appState)
        }
        // contentMinSize, not contentSize: the latter pins the window to the
        // content's ideal height, which left most of the actions list
        // unreachable and the window impossible to enlarge.
        .windowResizability(.contentMinSize)

        Settings {
            RootSettingsView()
        }
        .commands {
            // Default About panel shows blank credits (Info.plist has no
            // copyright string) — this swaps in one that actually says what
            // the app does and which external tools it wraps.
            CommandGroup(replacing: .appInfo) {
                Button("About Soundcheck") { AboutPanel.show() }
                CheckForUpdatesButton(updater: updaterController.updater)
                    .disabled(appState.isBusy)
            }

            // Mirrors the real Trader's Little Helper's own menu bar
            // (Format / Checksum / Torrent / Analysis / Tools) — actions
            // live here instead of a permanent sidebar list, so the window
            // never needs to reserve space for buttons that aren't in use
            // right now (28-09-2026 feedback, after finding an actual
            // screenshot of the original app).
            CommandMenu("Format") {
                Button("Encode…") { appState.showEncodeSheet = true }.disabled(disabled)
                Button("Decode…") { appState.showDecodeSheet = true }.disabled(disabled)
                Divider()
                Button("Re-encode FLAC") { appState.reencodeFlac() }.disabled(disabled)
            }

            CommandMenu("Checksum") {
                Menu("Create Checksum File") {
                    ForEach(ChecksumFormat.allCases) { format in
                        Button(format.label) {
                            appState.checksumFormat = format
                            appState.createChecksumFile()
                        }
                    }
                }
                .disabled(disabled)
                Button("Verify Checksum File…") { appState.verifyChecksumFile() }.disabled(appState.isBusy)
            }

            CommandMenu("Torrent") {
                // Gated on isBusy only, not `disabled` — the sheet's own source
                // picker means torrent creation doesn't depend on anything
                // being in the main file list.
                Button("Create Torrent…") { appState.showTorrentSheet = true }.disabled(appState.isBusy)
                Button("Torrent Info…") { appState.showTorrentInfo() }.disabled(appState.isBusy)
                Button("Verify Against Torrent…") { appState.verifyAgainstTorrent() }.disabled(appState.isBusy)
                Divider()
                Button("Hash Against Dataset…") { appState.hashAgainstDataset() }.disabled(disabled)
            }

            CommandMenu("Analysis") {
                Button("Test Integrity") { appState.testIntegrity() }.disabled(disabled)
                Button("Show Properties") { appState.showProperties() }.disabled(disabled)
                Button("Detect MP3 Source") { appState.detectMp3Source() }.disabled(disabled)
                Divider()
                Button("Check Sector Boundary") { appState.checkSectorBoundary() }.disabled(disabled)
            }

            CommandMenu("Tools") {
                Button("Fix Sector Boundary") { appState.fixSectorBoundary() }.disabled(disabled)
                Button("Rewrite Canonical Header") { appState.rewriteCanonicalHeader() }.disabled(disabled)
            }
        }
    }
}


private struct CheckForUpdatesButton: View {
    let updater: SPUUpdater
    @State private var canCheckForUpdates = false

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!canCheckForUpdates)
            .onReceive(updater.publisher(for: \.canCheckForUpdates)) {
                canCheckForUpdates = $0
            }
    }
}
