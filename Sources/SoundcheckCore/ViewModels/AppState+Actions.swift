import Foundation
import AppKit

@MainActor
extension AppState {

    // MARK: - Encode / Decode

    /// Runs a full TLH-style encode pass: encode each file, then optionally
    /// test/checksum the outputs and delete the sources — mirroring the
    /// "Post encoding tasks" section of TLH's Encode window.
    /// Returns whether the pass started, so the sheet can stay open when the
    /// user backs out of the delete confirmation.
    @discardableResult
    func encodeFiles(options: EncodeOptions) -> Bool {
        let targetFiles = selectedFiles
        guard !isBusy, !targetFiles.isEmpty else { return false }
        guard validateDestinations(targetFiles, mode: options.outputMode, extension: options.target.outputExtension,
                                   skipsWav: false) else { return false }
        var outputs: [URL] = []
        var writtenChecksums: [URL: [URL]] = [:]
        let finish: (() async throws -> String)? = options.createChecksumAfter ? { [weak self] in
            let byDirectory = Dictionary(grouping: outputs, by: { $0.deletingLastPathComponent() })
            let format = options.checksumFormatAfter
            var reports: [String] = []
            for directory in byDirectory.keys.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                let inputs = byDirectory[directory] ?? []
                guard writtenChecksums[directory] != inputs else { continue }
                var checksum = directory.appendingPathComponent("checksum").appendingPathExtension(format.fileExtension)
                var suffix = 2
                while FileManager.default.fileExists(atPath: checksum.path),
                      (options.outputMode == .archiveFolder || writtenChecksums[directory] != nil) {
                    checksum = directory.appendingPathComponent("checksum-\(suffix)").appendingPathExtension(format.fileExtension)
                    suffix += 1
                }
                try await ChecksumService.create(format: format, files: inputs, outputURL: checksum) {
                    self?.appendLog($0)
                }
                writtenChecksums[directory] = inputs
                self?.recordOutput(checksum)
                reports.append("Created \(checksum.lastPathComponent) in \(directory.lastPathComponent)")
            }
            return reports.joined(separator: "\n")
        } : nil

        appendLog("Target: \(options.target.outputExtension.uppercased())")
        run("Encode", over: targetFiles, finish: finish) { [weak self] file in
            let output = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await AudioService.encode(
                    input: copy,
                    target: options.target,
                    outputDirectory: options.outputMode.resolve(relativeTo: file.url),
                    overwriteExisting: false,
                    keepForeignMetadata: options.keepForeignMetadata,
                    validate: options.testAfterEncode ? { staged in
                        do {
                            let ok = try await AudioService.testIntegrity(input: staged) { file.appendLog($0) }
                            guard ok else {
                                throw AudioServiceError.processFailed("Encoded output failed its integrity test")
                            }
                            file.appendLog("Test: OK")
                        } catch let AudioServiceError.unsupportedFormat(message) {
                            file.appendLog("Test: skipped — \(message)")
                        }
                    } : nil
                ) { file.appendLog($0) }
            }
            outputs.append(output)
            self?.recordOutput(output)
            return "Encoded → \(output.path)"
        }
        return true
    }

    @discardableResult
    func decodeFiles(options: DecodeOptions) -> Bool {
        let targetFiles = selectedFiles
        guard !isBusy, !targetFiles.isEmpty else { return false }
        guard validateDestinations(targetFiles, mode: options.outputMode, extension: "wav",
                                   skipsWav: true) else { return false }
        run("Decode", over: targetFiles) { [weak self] file in
            guard file.format != .wav else { throw AudioServiceError.alreadyExists("already a WAV") }
            let output = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await AudioService.decodeToWav(
                    input: copy,
                    outputDirectory: options.outputMode.resolve(relativeTo: file.url),
                    overwriteExisting: false,
                    decodeThroughErrors: options.decodeThroughErrors,
                    keepForeignMetadata: options.keepForeignMetadata,
                    validate: options.testDecodedForMpegSource ? { staged in
                        let result = try await Mp3SourceDetector.detect(input: staged) { file.appendLog($0) }
                        file.appendLog(result.summary)
                    } : nil
                ) { file.appendLog($0) }
            }
            self?.recordOutput(output)
            return "Decoded → \(output.path)"
        }
        return true
    }

    private func validateDestinations(_ targets: [AudioFile], mode: OutputMode, extension ext: String, skipsWav: Bool) -> Bool {
        var outputs: Set<String> = []
        let inputs = Set(files.map { destinationKey($0.url) })
        for file in targets where !skipsWav || file.format != .wav {
            let output = AudioService.makeOutputURL(for: file.url, newExtension: ext,
                                                    outputDirectory: mode.resolve(relativeTo: file.url))
            let key = destinationKey(output)
            guard outputs.insert(key).inserted, !inputs.contains(key) else {
                let message = "Output conflict: \(output.path). Choose a different output folder or rename the source files."
                resetOutputLocations()
                lastResultSummary = message
                appendLog(message)
                return false
            }
        }
        return true
    }

    private func destinationKey(_ url: URL) -> String {
        resolvedFilesystemPath(url).path.precomposedStringWithCanonicalMapping.lowercased()
    }

    public func reencodeFlac() {
        let level = flacLevel
        run("Re-encode FLAC", over: selectedFiles) { [weak self] file in
            let url = try await AudioService.reencodeFlac(input: file.url, compressionLevel: level) { file.appendLog($0) }
            self?.recordOutput(url)
            return "Re-encoded → \(url.path)"
        }
    }

    public func testIntegrity() {
        run("Test Integrity", over: selectedFiles) { file in
            let ok = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await AudioService.testIntegrity(input: copy) { file.appendLog($0) }
            }
            guard ok else { throw AudioServiceError.processFailed("integrity check failed") }
            return "OK"
        }
    }

    public func showProperties() {
        run("Show Properties", over: selectedFiles) { file in
            try await AudioService.withLocalCopy(of: file.url) { copy in
                try await AudioService.properties(of: copy)
            }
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

        runStandalone("Create \(format.label)") { [self] in
            try await ChecksumService.create(format: format, files: targetFiles.map(\.url), outputURL: outputURL) { self.appendLog($0) }
            recordOutput(outputURL)
            lastResultSummary = "Created \(outputURL.lastPathComponent)"
            appendLog(lastResultSummary!)
        }
    }

    public func verifyChecksumFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ChecksumFormat.allCases.compactMap { .init(filenameExtension: $0.fileExtension) }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let checksumURL = panel.url else { return }

        runStandalone("Verify \(checksumURL.lastPathComponent)") { [self] in
            let results = try await ChecksumService.verify(checksumFile: checksumURL) { self.appendLog($0) }
            let okCount = results.filter(\.matches).count
            lastResultSummary = "Verify: \(okCount)/\(results.count) matched"
            appendLog(lastResultSummary!)
        }
    }

    // MARK: - WAV maintenance

    /// Read-only report, distinct from `fixSectorBoundary()` below — TLH
    /// offers "check" and "fix" as separate actions, and a check that
    /// silently doubled as a fix would be a bad surprise for anyone running
    /// it just to see where things stand.
    public func checkSectorBoundary() {
        run("Check Sector Boundary", over: selectedFiles) { file in
            let report = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await WavMaintenanceService.checkSectorBoundary(input: copy)
            }
            return report.summary
        }
    }

    public func fixSectorBoundary() {
        run("Fix Sector Boundary", over: selectedFiles) { [weak self] file in
            let url = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await WavMaintenanceService.fixSectorBoundary(input: copy, outputDirectory: OutputMode.sameAsSource.resolve(relativeTo: file.url)) { file.appendLog($0) }
            }
            self?.recordOutput(url)
            return "Fixed → \(url.lastPathComponent)"
        }
    }

    public func rewriteCanonicalHeader() {
        run("Rewrite Canonical Header", over: selectedFiles) { [weak self] file in
            let url = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await WavMaintenanceService.rewriteCanonicalHeader(input: copy, removeExtraChunks: true, outputDirectory: OutputMode.sameAsSource.resolve(relativeTo: file.url)) { file.appendLog($0) }
            }
            self?.recordOutput(url)
            return "Rewritten → \(url.lastPathComponent)"
        }
    }

    // MARK: - MP3 source detection

    public func detectMp3Source() {
        run("MP3 Source Detection", over: selectedFiles) { file in
            let result = try await AudioService.withLocalCopy(of: file.url) { copy in
                try await Mp3SourceDetector.detect(input: copy) { file.appendLog($0) }
            }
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

        runStandalone("Create Torrent") { [self] in
            try await TorrentService.createTorrent(
                target: source,
                announceURLs: [announceURL],
                comment: comment.isEmpty ? nil : comment,
                isPrivate: isPrivate,
                name: name.isEmpty ? nil : name,
                pieceLengthExponent: pieceLengthExponent,
                outputURL: outputURL
            ) { self.appendLog($0) }
            recordOutput(outputURL)
            lastResultSummary = "Created \(outputURL.lastPathComponent)"
            appendLog(lastResultSummary!)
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

        runStandalone("Verify Against Torrent: \(torrentURL.lastPathComponent)") { [self] in
            let result = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: baseDirectory) { self.appendLog($0) }
            let goodCount = result.metadata.pieceCount - result.badPieceIndexes.count
            lastResultSummary = result.isFullyValid
                ? "Verify OK: all \(result.metadata.pieceCount) pieces matched"
                : "Verify: \(goodCount)/\(result.metadata.pieceCount) pieces matched, \(result.badPieceIndexes.count) mismatched"
            appendLog(lastResultSummary!)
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

        runStandalone("Hash Against Dataset (\(datasetURL.lastPathComponent))") { [self] in
            let results = try await TorrentService.hashAgainstDataset(files: targetFiles.map(\.url), datasetDirectory: datasetURL) { self.appendLog($0) }
            let found = results.filter(\.foundInDataset).count
            lastResultSummary = "Dataset check: \(found)/\(results.count) already present"
            appendLog(lastResultSummary!)
        }
    }
}
