import Foundation
import AppKit

@MainActor
extension AppState {

    /// `selectedFiles` falls back to the whole list when nothing is ticked,
    /// which is convenient right up until it is paired with deleting the
    /// sources. Confirm that combination instead of dropping the convenience.
    private func confirmUnselectedDelete(count: Int, action: String) -> Bool {
        guard !files.contains(where: \.isSelected) else { return true }
        return Self.unselectedDeleteAlert(count: count, action: action).runModal() == .alertFirstButtonReturn
    }

    /// Continue deletes files, so Return must not trigger it. A button holds
    /// a single key equivalent: giving Cancel Return would cost it Escape, so
    /// Continue loses Return and Cancel keeps Escape.
    static func unselectedDeleteAlert(count: Int, action: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(count) source file\(count == 1 ? "" : "s")?"
        alert.informativeText = "Nothing is selected, so \(action) will run on every file in the list and delete each source afterwards."
        let proceed = alert.addButton(withTitle: "Continue")
        proceed.hasDestructiveAction = true
        proceed.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    // MARK: - Encode / Decode

    /// Runs a full TLH-style encode pass: encode each file, then optionally
    /// test/checksum the outputs and delete the sources — mirroring the
    /// "Post encoding tasks" section of TLH's Encode window.
    /// Returns whether the pass started, so the sheet can stay open when the
    /// user backs out of the delete confirmation.
    @discardableResult
    func encodeFiles(options: EncodeOptions) -> Bool {
        let targetFiles = selectedFiles
        guard !targetFiles.isEmpty else { return false }
        if options.deleteSourceAfterEncode,
           !confirmUnselectedDelete(count: targetFiles.count, action: "encoding") { return false }

        isBusy = true
        appendLog("--- Encode (\(options.target.outputExtension.uppercased())) ---")

        Task {
            var successCount = 0, skippedCount = 0, failureCount = 0
            var encodedOutputs: [URL] = []

            for file in targetFiles {
                file.status = .running
                let outputDir = options.outputMode.resolve(relativeTo: file.url)
                do {
                    let outputURL = try await AudioService.encode(
                        input: file.url,
                        target: options.target,
                        outputDirectory: outputDir,
                        overwriteExisting: options.overwriteExisting,
                        keepForeignMetadata: options.keepForeignMetadata
                    ) { file.appendLog($0) }

                    if options.testAfterEncode {
                        do {
                            let ok = try await AudioService.testIntegrity(input: outputURL) { file.appendLog($0) }
                            // Thrown, not just logged: a failed test means the output is
                            // bad, so it must not count as encoded, must stay out of the
                            // checksum file, and must not trigger the source deletion.
                            guard ok else {
                                throw AudioServiceError.processFailed("\(outputURL.lastPathComponent) failed its integrity test")
                            }
                            file.appendLog("Test: OK")
                        } catch let AudioServiceError.unsupportedFormat(message) {
                            // No integrity checker for this output format (mp3).
                            // The encode itself still succeeded, so don't fail it.
                            file.appendLog("Test: skipped — \(message)")
                        }
                    }
                    if options.deleteSourceAfterEncode {
                        do {
                            try FileManager.default.removeItem(at: file.url)
                            file.appendLog("Deleted source file")
                        } catch {
                            file.appendLog("Could not delete source file: \(error.localizedDescription)")
                        }
                    }

                    file.status = .succeeded
                    file.appendLog("Encoded → \(outputURL.lastPathComponent)")
                    appendLog("\(file.fileName): Encoded → \(outputURL.lastPathComponent)")
                    encodedOutputs.append(outputURL)
                    successCount += 1
                } catch let AudioServiceError.alreadyExists(message) {
                    file.status = .skipped(message)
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

            if options.createChecksumAfter, !encodedOutputs.isEmpty {
                let format = options.checksumFormatAfter
                // Outputs can land in different directories, and a checksum file
                // only makes sense alongside the files it lists.
                let byDirectory = Dictionary(grouping: encodedOutputs, by: { $0.deletingLastPathComponent() })
                for (dir, outputs) in byDirectory {
                    let checksumURL = dir.appendingPathComponent("checksum").appendingPathExtension(format.fileExtension)
                    do {
                        try await ChecksumService.create(format: format, files: outputs, outputURL: checksumURL) { self.appendLog($0) }
                        appendLog("Created \(checksumURL.lastPathComponent) in \(dir.lastPathComponent)")
                    } catch {
                        appendLog("Checksum creation failed: \(error.localizedDescription)")
                    }
                }
            }

            lastResultSummary = "Encode: \(successCount) succeeded, \(skippedCount) skipped, \(failureCount) failed"
            appendLog(lastResultSummary!)
            isBusy = false
        }
        return true
    }

    /// Runs a full TLH-style decode pass, mirroring the Decode window's
    /// "Post decoding tasks" (MPEG/lossy-source test, delete sources).
    /// Returns whether the pass started, so the sheet can stay open when the
    /// user backs out of the delete confirmation.
    @discardableResult
    func decodeFiles(options: DecodeOptions) -> Bool {
        let targetFiles = selectedFiles
        guard !targetFiles.isEmpty else { return false }
        if options.deleteSourceAfterDecode,
           !confirmUnselectedDelete(count: targetFiles.count, action: "decoding") { return false }

        isBusy = true
        appendLog("--- Decode to WAV ---")

        Task {
            var successCount = 0, skippedCount = 0, failureCount = 0

            for file in targetFiles {
                file.status = .running
                // Decoding a WAV produces no new file, so the source *is* the
                // output — running the post-decode delete here would wipe it.
                guard file.format != .wav else {
                    let message = "already a WAV"
                    file.status = .skipped(message)
                    file.appendLog("SKIPPED: \(message)")
                    appendLog("\(file.fileName): SKIPPED — \(message)")
                    skippedCount += 1
                    continue
                }
                let outputDir = options.outputMode.resolve(relativeTo: file.url)
                do {
                    let outputURL = try await AudioService.decodeToWav(
                        input: file.url,
                        outputDirectory: outputDir,
                        overwriteExisting: options.overwriteExisting,
                        decodeThroughErrors: options.decodeThroughErrors,
                        keepForeignMetadata: options.keepForeignMetadata
                    ) { file.appendLog($0) }

                    if options.testDecodedForMpegSource {
                        let result = try await Mp3SourceDetector.detect(input: outputURL) { file.appendLog($0) }
                        file.appendLog(result.summary)
                    }
                    if options.deleteSourceAfterDecode {
                        do {
                            try FileManager.default.removeItem(at: file.url)
                            file.appendLog("Deleted source file")
                        } catch {
                            file.appendLog("Could not delete source file: \(error.localizedDescription)")
                        }
                    }

                    file.status = .succeeded
                    file.appendLog("Decoded → \(outputURL.lastPathComponent)")
                    appendLog("\(file.fileName): Decoded → \(outputURL.lastPathComponent)")
                    successCount += 1
                } catch let AudioServiceError.alreadyExists(message) {
                    file.status = .skipped(message)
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

            lastResultSummary = "Decode: \(successCount) succeeded, \(skippedCount) skipped, \(failureCount) failed"
            appendLog(lastResultSummary!)
            isBusy = false
        }
        return true
    }

    public func reencodeFlac() {
        let level = flacLevel
        run("Re-encode FLAC", over: selectedFiles) { file in
            let url = try await AudioService.reencodeFlac(input: file.url, compressionLevel: level) { file.appendLog($0) }
            return "Re-encoded → \(url.lastPathComponent)"
        }
    }

    public func testIntegrity() {
        run("Test Integrity", over: selectedFiles) { file in
            let ok = try await AudioService.testIntegrity(input: file.url) { file.appendLog($0) }
            guard ok else { throw AudioServiceError.processFailed("integrity check failed") }
            return "OK"
        }
    }

    public func showProperties() {
        run("Show Properties", over: selectedFiles) { file in
            try await AudioService.properties(of: file.url)
        }
    }

    // MARK: - Checksums

    public func createChecksumFile() {
        let targetFiles = selectedFiles
        guard !targetFiles.isEmpty else { return }
        let format = checksumFormat

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "checksum.\(format.fileExtension)"
        panel.directoryURL = targetFiles.first?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }

        isBusy = true
        appendLog("--- Create \(format.label) ---")
        Task {
            do {
                try await ChecksumService.create(format: format, files: targetFiles.map(\.url), outputURL: outputURL) { self.appendLog($0) }
                lastResultSummary = "Created \(outputURL.lastPathComponent)"
                appendLog(lastResultSummary!)
            } catch {
                appendLog("ERROR: \(error.localizedDescription)")
            }
            isBusy = false
        }
    }

    public func verifyChecksumFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ChecksumFormat.allCases.compactMap { .init(filenameExtension: $0.fileExtension) }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let checksumURL = panel.url else { return }

        isBusy = true
        appendLog("--- Verify \(checksumURL.lastPathComponent) ---")
        Task {
            do {
                let results = try await ChecksumService.verify(checksumFile: checksumURL) { self.appendLog($0) }
                let okCount = results.filter(\.matches).count
                lastResultSummary = "Verify: \(okCount)/\(results.count) matched"
                appendLog(lastResultSummary!)
            } catch {
                appendLog("ERROR: \(error.localizedDescription)")
            }
            isBusy = false
        }
    }

    // MARK: - WAV maintenance

    /// Read-only report, distinct from `fixSectorBoundary()` below — TLH
    /// offers "check" and "fix" as separate actions, and a check that
    /// silently doubled as a fix would be a bad surprise for anyone running
    /// it just to see where things stand.
    public func checkSectorBoundary() {
        run("Check Sector Boundary", over: selectedFiles) { file in
            let report = try await WavMaintenanceService.checkSectorBoundary(input: file.url)
            return report.summary
        }
    }

    public func fixSectorBoundary() {
        run("Fix Sector Boundary", over: selectedFiles) { file in
            let url = try await WavMaintenanceService.fixSectorBoundary(input: file.url, outputDirectory: nil) { file.appendLog($0) }
            return "Fixed → \(url.lastPathComponent)"
        }
    }

    public func rewriteCanonicalHeader() {
        run("Rewrite Canonical Header", over: selectedFiles) { file in
            let url = try await WavMaintenanceService.rewriteCanonicalHeader(input: file.url, removeExtraChunks: true) { file.appendLog($0) }
            return "Rewritten → \(url.lastPathComponent)"
        }
    }

    // MARK: - MP3 source detection

    public func detectMp3Source() {
        run("MP3 Source Detection", over: selectedFiles) { file in
            let result = try await Mp3SourceDetector.detect(input: file.url) { file.appendLog($0) }
            return result.summary
        }
    }

    // MARK: - Torrent

    /// `source` is an explicit file or folder chosen in the Torrent sheet,
    /// not necessarily anything in the main file list — TLH torrents a whole
    /// release folder more often than a single tracked file, so this no
    /// longer piggybacks on `selectedFiles`.
    func createTorrent(source: URL, announceURL: String, comment: String, isPrivate: Bool, name: String, pieceLengthExponent: Int?) {
        let panel = NSSavePanel()
        let torrentName = name.isEmpty ? source.deletingPathExtension().lastPathComponent : name
        panel.nameFieldStringValue = torrentName + ".torrent"
        panel.directoryURL = source.deletingLastPathComponent()
        guard panel.runModal() == .OK, let outputURL = panel.url else { return }

        isBusy = true
        appendLog("--- Create Torrent ---")
        Task {
            do {
                try await TorrentService.createTorrent(
                    target: source,
                    announceURLs: [announceURL],
                    comment: comment.isEmpty ? nil : comment,
                    isPrivate: isPrivate,
                    name: name.isEmpty ? nil : name,
                    pieceLengthExponent: pieceLengthExponent,
                    outputURL: outputURL
                ) { self.appendLog($0) }
                lastResultSummary = "Created \(outputURL.lastPathComponent)"
                appendLog(lastResultSummary!)
            } catch {
                appendLog("ERROR: \(error.localizedDescription)")
            }
            isBusy = false
        }
    }

    /// Opens a .torrent file and logs its metadata — name, size, piece
    /// layout, trackers, files. Doesn't touch the main file list at all;
    /// this just reads and reports.
    public func showTorrentInfo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "torrent")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let torrentURL = panel.url else { return }

        do {
            let metadata = try TorrentService.readInfo(torrentAt: torrentURL)
            appendLog("--- Torrent Info: \(torrentURL.lastPathComponent) ---")
            appendLog("Name: \(metadata.name)")
            appendLog("Total size: \(ByteCountFormatter.string(fromByteCount: Int64(metadata.totalSize), countStyle: .file))")
            appendLog("Piece length: \(ByteCountFormatter.string(fromByteCount: Int64(metadata.pieceLength), countStyle: .file)) × \(metadata.pieceCount) pieces")
            appendLog("Private: \(metadata.isPrivate ? "yes" : "no")")
            if let comment = metadata.comment, !comment.isEmpty { appendLog("Comment: \(comment)") }
            if let createdBy = metadata.createdBy { appendLog("Created by: \(createdBy)") }
            if let date = metadata.creationDate { appendLog("Created: \(date.formatted())") }
            let trackers = metadata.allTrackers
            appendLog(trackers.isEmpty ? "Trackers: none" : "Trackers:\n" + trackers.map { "  \($0)" }.joined(separator: "\n"))
            if metadata.isSingleFile {
                appendLog("Files: 1 (single-file torrent)")
            } else {
                appendLog("Files: \(metadata.files.count)")
                for file in metadata.files {
                    appendLog("  \(file.relativePath) — \(ByteCountFormatter.string(fromByteCount: Int64(file.length), countStyle: .file))")
                }
            }
            lastResultSummary = "\(metadata.name): \(metadata.files.count) file\(metadata.files.count == 1 ? "" : "s"), \(metadata.pieceCount) pieces"
        } catch {
            appendLog("ERROR: \(error.localizedDescription)")
        }
    }

    /// Verifies a local folder against a .torrent's own piece hashes — the
    /// real torrent-aware check, as opposed to `hashAgainstDataset` below.
    public func verifyAgainstTorrent() {
        let torrentPanel = NSOpenPanel()
        torrentPanel.allowedContentTypes = [.init(filenameExtension: "torrent")].compactMap { $0 }
        torrentPanel.allowsMultipleSelection = false
        torrentPanel.message = "Choose the .torrent file to verify against"
        guard torrentPanel.runModal() == .OK, let torrentURL = torrentPanel.url else { return }

        let folderPanel = NSOpenPanel()
        folderPanel.canChooseDirectories = true
        folderPanel.canChooseFiles = false
        folderPanel.allowsMultipleSelection = false
        folderPanel.message = "Choose the folder containing the torrent's file(s)"
        guard folderPanel.runModal() == .OK, let baseDirectory = folderPanel.url else { return }

        isBusy = true
        appendLog("--- Verify Against Torrent: \(torrentURL.lastPathComponent) ---")
        Task {
            do {
                let result = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: baseDirectory) { self.appendLog($0) }
                let goodCount = result.metadata.pieceCount - result.badPieceIndexes.count
                lastResultSummary = result.isFullyValid
                    ? "Verify OK: all \(result.metadata.pieceCount) pieces matched"
                    : "Verify: \(goodCount)/\(result.metadata.pieceCount) pieces matched, \(result.badPieceIndexes.count) mismatched"
                appendLog(lastResultSummary!)
            } catch {
                appendLog("ERROR: \(error.localizedDescription)")
            }
            isBusy = false
        }
    }

    public func hashAgainstDataset() {
        let targetFiles = selectedFiles
        guard !targetFiles.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let datasetURL = panel.url else { return }

        isBusy = true
        appendLog("--- Hash Against Dataset (\(datasetURL.lastPathComponent)) ---")
        Task {
            do {
                let results = try await TorrentService.hashAgainstDataset(files: targetFiles.map(\.url), datasetDirectory: datasetURL) { self.appendLog($0) }
                let found = results.filter(\.foundInDataset).count
                lastResultSummary = "Dataset check: \(found)/\(results.count) already present"
                appendLog(lastResultSummary!)
            } catch {
                appendLog("ERROR: \(error.localizedDescription)")
            }
            isBusy = false
        }
    }
}
