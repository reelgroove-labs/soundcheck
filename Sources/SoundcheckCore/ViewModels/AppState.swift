import Foundation
import SwiftUI
import AppKit

@MainActor
public final class AppState: ObservableObject {
    public init() {
        encodePresets = UserDefaults.standard.data(forKey: Self.encodePresetsKey)
            .flatMap { try? JSONDecoder().decode([EncodePreset].self, from: $0) } ?? []
    }

    private static let encodePresetsKey = "soundcheck.encodePresets"
    @Published private(set) var encodePresets: [EncodePreset] = []

    func saveEncodePreset(name: String, options: EncodeOptions) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let index = encodePresets.firstIndex(where: { $0.name == name }) {
            encodePresets[index].options = options
        } else {
            encodePresets.append(EncodePreset(name: name, options: options))
        }
        if let encoded = try? JSONEncoder().encode(encodePresets) {
            UserDefaults.standard.set(encoded, forKey: Self.encodePresetsKey)
        }
    }

    @Published public var files: [AudioFile] = []
    @Published var log: String = ""
    @Published public var isBusy: Bool = false
    @Published var lastResultSummary: String?
    @Published var lastBatchReport: String?
    @Published private(set) var lastOutputURLs: [URL] = []
    @Published var activeBatchProgress: String?
    @Published var isStoppingBatch = false
    @Published private(set) var canRetryBatch = false

    private typealias FileOperation = (AudioFile) async throws -> String
    private struct Batch {
        let label: String
        let files: [AudioFile]
        let operation: FileOperation
        let finish: (() async throws -> String)?
        var outcomes: [UUID: JobStatus] = [:]
        var details: [UUID: String] = [:]
        var finishNeedsRetry = false
    }
    private var lastBatch: Batch?
    private var batchTask: Task<Void, Never>?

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

    var fileActionScope: String {
        guard !files.isEmpty else { return "No files" }
        let count = files.filter(\.isSelected).count
        if count > 0 { return "\(count) selected" }
        return files.count == 1 ? "1 file" : "All \(files.count) files"
    }

    func setFileSelected(_ file: AudioFile, to selected: Bool) {
        guard !isBusy, file.isSelected != selected else { return }
        objectWillChange.send()
        file.isSelected = selected
    }

    func resetOutputLocations() { lastOutputURLs = [] }

    func recordOutput(_ url: URL) {
        if !lastOutputURLs.contains(url) { lastOutputURLs.append(url) }
    }

    func revealLastOutputs() {
        let existing = lastOutputURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            lastOutputURLs = []
            lastResultSummary = "The output files are no longer at their saved locations."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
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
        if let batch = lastBatch { canRetryBatch = batch.finishNeedsRetry || !retryTargets(for: batch).isEmpty }
    }

    func removeSelected() {
        removeFiles(Set(files.filter(\.isSelected)))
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
        lastBatchReport = nil
        lastBatch = nil
        lastOutputURLs = []
        canRetryBatch = false
    }

    func appendLog(_ line: String) {
        if !log.isEmpty { log += "\n" }
        log += line
    }

    func runStandalone(_ label: String, operation: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        lastResultSummary = nil
        lastBatchReport = nil
        lastBatch = nil
        lastOutputURLs = []
        canRetryBatch = false
        activeBatchProgress = label
        appendLog("--- \(label) ---")
        let start = log.count
        batchTask = Task {
            defer {
                activeBatchProgress = nil
                isStoppingBatch = false
                batchTask = nil
                isBusy = false
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch is CancellationError {
                lastResultSummary = "\(label): Stopped"
                appendLog(lastResultSummary!)
            } catch {
                lastResultSummary = "\(label): Failed"
                appendLog("ERROR: \(error.localizedDescription)")
            }
            lastBatchReport = label + String(log.dropFirst(start))
        }
    }

    // MARK: - Running jobs

    func run(
        _ label: String,
        over targetFiles: [AudioFile],
        finish: (() async throws -> String)? = nil,
        operation: @escaping (AudioFile) async throws -> String
    ) {
        guard !isBusy, !targetFiles.isEmpty else { return }
        lastOutputURLs = []
        for file in targetFiles { file.status = .pending }
        startBatch(Batch(label: label, files: targetFiles, operation: operation, finish: finish), targets: targetFiles)
    }

    private func retryTargets(for batch: Batch) -> [AudioFile] {
        batch.files.filter { file in
            guard files.contains(file) else { return false }
            switch batch.outcomes[file.id] {
            case .succeeded?, .skipped?: return false
            default: return true
            }
        }
    }

    func retryLastBatch() {
        guard !isBusy, let batch = lastBatch else { return }
        let targets = retryTargets(for: batch)
        guard !targets.isEmpty || batch.finishNeedsRetry else { return }
        for file in targets { file.status = .pending }
        startBatch(batch, targets: targets)
    }

    func stopBatch() {
        guard let batchTask else { return }
        isStoppingBatch = true
        batchTask.cancel()
    }

    func copyBatchReport() {
        guard let lastBatchReport else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastBatchReport, forType: .string)
    }

    private func startBatch(_ original: Batch, targets: [AudioFile]) {
        isBusy = true
        canRetryBatch = false
        lastBatchReport = nil
        lastResultSummary = nil
        activeBatchProgress = "Starting \(original.label)…"
        appendLog("Audio edits use local working copies. Original files are kept.")
        appendLog("--- \(original.label) ---")

        batchTask = Task {
            var batch = original
            var finalNote: String?
            for (index, file) in targets.enumerated() {
                guard !Task.isCancelled else { break }
                file.status = .running
                activeBatchProgress = "\(index + 1) of \(targets.count) · \(file.fileName)"
                let status: JobStatus
                let detail: String
                do {
                    detail = try await batch.operation(file)
                    status = .succeeded
                } catch is CancellationError {
                    status = .interrupted
                    detail = "Stopped"
                } catch let AudioServiceError.alreadyExists(message) {
                    status = .skipped(message)
                    detail = "SKIPPED — \(message)"
                } catch {
                    let message = error.localizedDescription
                    status = .failed(message)
                    detail = "ERROR — \(message)"
                }
                file.status = status
                batch.outcomes[file.id] = status
                batch.details[file.id] = detail
                file.appendLog(detail)
                appendLog("\(file.fileName): \(detail)")
            }

            if let finish = batch.finish {
                batch.finishNeedsRetry = true
                if !Task.isCancelled {
                    activeBatchProgress = "Finishing \(batch.label)…"
                    do {
                        finalNote = try await finish()
                        batch.finishNeedsRetry = false
                    } catch is CancellationError {
                        finalNote = "Finishing step stopped. Retry to complete it."
                    } catch {
                        finalNote = "Finishing step failed: \(error.localizedDescription)"
                    }
                } else {
                    finalNote = "Finishing step pending. Retry to complete it."
                }
                if let finalNote, !finalNote.isEmpty { appendLog(finalNote) }
            }

            let succeeded = batch.outcomes.values.filter { $0 == .succeeded }.count
            let skipped = batch.outcomes.values.filter { if case .skipped = $0 { return true }; return false }.count
            let failed = batch.outcomes.values.filter { if case .failed = $0 { return true }; return false }.count
            let remaining = batch.files.count - succeeded - skipped - failed
            var summary = "\(batch.label): \(succeeded) succeeded, \(skipped) skipped, \(failed) failed"
            if remaining > 0 { summary += ", \(remaining) remaining" }
            if batch.finishNeedsRetry { summary += " · Finishing step pending" }
            let lines = batch.files.map { file -> String in
                let outcome = batch.outcomes[file.id]
                let status = outcome == .succeeded ? "Succeeded — " : ""
                return "\(file.fileName): \(status)\(batch.details[file.id] ?? "Not processed")"
            }
            lastResultSummary = summary
            lastBatchReport = ([summary] + lines + [finalNote].compactMap { $0 }).joined(separator: "\n")
            appendLog(summary)
            lastBatch = batch
            canRetryBatch = batch.finishNeedsRetry || !retryTargets(for: batch).isEmpty
            activeBatchProgress = nil
            isStoppingBatch = false
            batchTask = nil
            isBusy = false
        }
    }
}
