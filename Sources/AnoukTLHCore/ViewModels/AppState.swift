import Foundation
import SwiftUI
import AppKit

@MainActor
public final class AppState: ObservableObject {
    public init() {}

    @Published public var files: [AudioFile] = []
    @Published var log: String = ""
    @Published public var isBusy: Bool = false
    @Published var lastResultSummary: String?

    // Sheet presentation — moved here (was local @State on the now-removed
    // ActionsPanel sidebar) so the app-level menu bar commands can trigger
    // them too, not just in-window buttons.
    @Published public var showEncodeSheet = false
    @Published public var showDecodeSheet = false
    @Published public var showTorrentSheet = false

    // Action options
    @Published var flacLevel: Int = 8
    @Published var apeMode: ApeMode = .high
    @Published var mp3Quality: Mp3Quality = .vbrStandard
    @Published public var checksumFormat: ChecksumFormat = .md5

    var selectedFiles: [AudioFile] {
        let selected = files.filter(\.isSelected)
        return selected.isEmpty ? files : selected
    }

    func addFiles(_ urls: [URL]) {
        var seen = Set(files.map(\.url))
        for url in urls {
            guard !seen.contains(url) else { continue }
            files.append(AudioFile(url: url))
            seen.insert(url)
        }
    }

    func removeFiles(_ toRemove: Set<AudioFile>) {
        files.removeAll { toRemove.contains($0) }
    }

    func removeSelected() {
        files.removeAll(where: \.isSelected)
    }

    func addFilesViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        addFiles(panel.urls)
    }

    /// Moves every selected file up (or down) by one position, preserving
    /// their relative order — mirrors TLH's reorder arrows.
    func moveSelected(up: Bool) {
        let indices = files.indices.filter { files[$0].isSelected }
        guard !indices.isEmpty else { return }
        if up {
            for i in indices where i > 0 && !files[i - 1].isSelected {
                files.swapAt(i, i - 1)
            }
        } else {
            for i in indices.reversed() where i < files.count - 1 && !files[i + 1].isSelected {
                files.swapAt(i, i + 1)
            }
        }
    }

    func clearAll() {
        files.removeAll()
        log = ""
        lastResultSummary = nil
    }

    func appendLog(_ line: String) {
        if !log.isEmpty { log += "\n" }
        log += line
    }

    // MARK: - Running jobs

    /// Runs `operation` over each of the given files sequentially, updating
    /// per-file status/log and the shared console log as it goes.
    func run(
        _ label: String,
        over targetFiles: [AudioFile],
        operation: @escaping (AudioFile) async throws -> String
    ) {
        guard !targetFiles.isEmpty else { return }
        isBusy = true
        appendLog("--- \(label) ---")

        Task {
            var successCount = 0
            var skippedCount = 0
            var failureCount = 0

            for file in targetFiles {
                file.status = .running
                do {
                    let resultLine = try await operation(file)
                    file.status = .succeeded
                    file.appendLog(resultLine)
                    appendLog("\(file.fileName): \(resultLine)")
                    successCount += 1
                } catch let AudioServiceError.alreadyExists(message) {
                    file.status = .skipped(message)
                    file.appendLog("SKIPPED: \(message)")
                    appendLog("\(file.fileName): SKIPPED — \(message)")
                    skippedCount += 1
                } catch {
                    let message = error.localizedDescription
                    file.status = .failed(message)
                    file.appendLog("ERROR: \(message)")
                    appendLog("\(file.fileName): ERROR — \(message)")
                    failureCount += 1
                }
            }

            lastResultSummary = "\(label): \(successCount) succeeded, \(skippedCount) skipped, \(failureCount) failed"
            appendLog(lastResultSummary!)
            isBusy = false
        }
    }
}
