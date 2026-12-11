import SwiftUI

struct ContentView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            Label("Soundcheck edits local working copies. Your original files stay untouched.", systemImage: "checkmark.shield")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary)
            actionBar
            Divider()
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
                            if !appState.lastOutputURLs.isEmpty {
                                Button("Show in Finder") { appState.revealLastOutputs() }
                            }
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

    private var actionBar: some View {
        let disabled = appState.isBusy || appState.files.isEmpty

        return HStack(spacing: 8) {
            Menu("Convert") {
                Button("Encode…") { appState.showEncodeSheet = true }
                Button("Decode…") { appState.showDecodeSheet = true }
                Button("Re-encode FLAC") { appState.reencodeFlac() }
            }
            .disabled(disabled)

            Menu("Check") {
                Button("Test Integrity") { appState.testIntegrity() }
                Button("Show Properties") { appState.showProperties() }
                Button("Detect MP3 Source") { appState.detectMp3Source() }
                Button("Check Sector Boundary") { appState.checkSectorBoundary() }
            }
            .disabled(disabled)

            Menu("More Actions") {
                Menu("Create Checksum") {
                    ForEach(ChecksumFormat.allCases) { format in
                        Button(format.label) {
                            appState.checksumFormat = format
                            appState.createChecksumFile()
                        }
                    }
                }
                .disabled(disabled)
                Button("Verify Checksum File…") { appState.verifyChecksumFile() }
                Divider()
                Button("Create Torrent…") { appState.showTorrentSheet = true }
                Button("Torrent Info…") { appState.showTorrentInfo() }
                Button("Verify Against Torrent…") { appState.verifyAgainstTorrent() }
                Button("Hash Against Dataset…") { appState.hashAgainstDataset() }
                    .disabled(disabled)
                Divider()
                Button("Fix Sector Boundary") { appState.fixSectorBoundary() }
                    .disabled(disabled)
                Button("Rewrite Canonical Header") { appState.rewriteCanonicalHeader() }
                    .disabled(disabled)
            }
            .disabled(appState.isBusy)

            Spacer(minLength: 4)

            Text(appState.fileActionScope)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(8)
    }

}
