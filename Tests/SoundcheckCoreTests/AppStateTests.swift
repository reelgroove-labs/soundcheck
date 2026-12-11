import XCTest
@testable import SoundcheckCore

@MainActor
final class AppStateTests: XCTestCase {

    private func settle(_ state: AppState) async throws {
        while state.isBusy {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func stateWith(_ files: [URL]) -> AppState {
        let state = AppState()
        state.addFiles(files)
        // Select explicitly: an empty selection means "all files", which the
        // destructive paths guard with a confirmation dialog.
        state.files.forEach { $0.isSelected = true }
        return state
    }

    func testActionScopeUsesTheSameSelectionAsBatchTargets() throws {
        let dir = try TempDir()
        let state = AppState()
        XCTAssertEqual(state.fileActionScope, "No files")

        state.addFiles([dir.file("first.wav")])
        XCTAssertEqual(state.fileActionScope, "1 file")
        state.addFiles([dir.file("second.wav")])
        XCTAssertEqual(state.fileActionScope, "All 2 files")
        XCTAssertEqual(state.selectedFiles, state.files)

        state.setFileSelected(state.files[1], to: true)
        XCTAssertEqual(state.fileActionScope, "1 selected")
        XCTAssertEqual(state.selectedFiles, [state.files[1]])

        state.isBusy = true
        state.setFileSelected(state.files[0], to: true)
        XCTAssertEqual(state.selectedFiles, [state.files[1]])
        state.isBusy = false
        state.setFileSelected(state.files[1], to: false)
        XCTAssertEqual(state.fileActionScope, "All 2 files")
    }

    func testOutputLocationsSurviveRetryAndClearForTheNextOperation() async throws {
        let dir = try TempDir()
        let state = stateWith([dir.file("first.wav"), dir.file("second.wav")])
        let first = dir.file("first.flac")
        let second = dir.file("second.flac")
        var attemptedSecond = false
        state.run("Encode", over: state.files) { [weak state] file in
            if file.fileName == "second.wav", !attemptedSecond {
                attemptedSecond = true
                try await Task.sleep(for: .seconds(30))
            }
            state?.recordOutput(file.fileName == "first.wav" ? first : second)
            return "OK"
        }
        for _ in 0..<100 where !attemptedSecond {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(attemptedSecond)
        state.stopBatch()
        try await settle(state)
        XCTAssertEqual(state.lastOutputURLs, [first])

        state.retryLastBatch()
        try await settle(state)
        XCTAssertEqual(state.lastOutputURLs, [first, second])
        state.run("Check", over: state.files) { _ in "OK" }
        try await settle(state)
        XCTAssertTrue(state.lastOutputURLs.isEmpty)

        state.recordOutput(first)
        state.clearAll()
        XCTAssertTrue(state.lastOutputURLs.isEmpty)
    }

    func testBatchOfSelectedFilesWritesOnlyThoseFilesAcrossTwoFolders() async throws {
        _ = try TestTools.require(.flac)
        let a = try TempDir()
        let b = try TempDir()
        let original = WavFixture.sine()
        let files = (0..<32).map { index in
            (index % 2 == 0 ? a : b).file("track-\(index).wav")
        }
        for file in files { try original.write(to: file) }

        let state = AppState()
        state.addFiles(files)
        for (index, file) in state.files.enumerated() where index % 4 < 2 {
            state.setFileSelected(file, to: true)
        }
        XCTAssertEqual(state.fileActionScope, "16 selected")
        XCTAssertTrue(state.encodeFiles(options: EncodeOptions(
            target: .flac(compressionLevel: 5), outputMode: .sameAsSource
        )))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 16 succeeded, 0 skipped, 0 failed")
        let outputs = files.enumerated().filter { $0.offset % 4 < 2 }.map { pair in
            let input = pair.element
            return input.deletingLastPathComponent().appendingPathComponent("Soundcheck Output")
                .appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".flac")
        }
        XCTAssertEqual(Set(state.lastOutputURLs), Set(outputs))
        for output in outputs { XCTAssertTrue(FileManager.default.fileExists(atPath: output.path)) }
        for file in files { XCTAssertEqual(try Data(contentsOf: file), original) }
    }

    func testStopKeepsCompletedFilesAndRetryOnlyRunsRemainingFiles() async throws {
        let dir = try TempDir()
        let state = stateWith([dir.file("first.flac"), dir.file("second.flac"), dir.file("third.flac")])
        var attempted: [String] = []
        state.run("Test batch", over: state.files) { file in
            attempted.append(file.fileName)
            if file.fileName == "second.flac", attempted.count == 2 {
                try await Task.sleep(for: .seconds(30))
            }
            return "OK"
        }
        for _ in 0..<100 where attempted.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(attempted, ["first.flac", "second.flac"])
        state.stopBatch()
        try await settle(state)
        XCTAssertEqual(state.files.map(\.status), [.succeeded, .interrupted, .pending])
        XCTAssertTrue(state.lastBatchReport?.contains("third.flac: Not processed") == true)
        XCTAssertTrue(state.canRetryBatch)

        state.retryLastBatch()
        try await settle(state)
        XCTAssertEqual(attempted, ["first.flac", "second.flac", "second.flac", "third.flac"])
        XCTAssertEqual(state.files.map(\.status), [.succeeded, .succeeded, .succeeded])
        XCTAssertTrue(state.lastBatchReport?.contains("first.flac: Succeeded — OK") == true)
        XCTAssertFalse(state.canRetryBatch)
    }

    func testArchivePresetVerifiesFlacAndWritesFingerprintWithoutReplacingOlderArchive() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let input = dir.file("new.wav")
        let source = WavFixture.sine()
        try source.write(to: input)
        let existing = dir.url.appendingPathComponent("FLAC Archive/checksum.ffp")
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "older archive".write(to: existing, atomically: true, encoding: .utf8)
        let state = stateWith([input])

        XCTAssertTrue(state.encodeFiles(options: EncodePreset.archive.options))
        try await settle(state)

        XCTAssertEqual(try Data(contentsOf: input), source)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "older archive")
        let fingerprint = existing.deletingLastPathComponent().appendingPathComponent("checksum-2.ffp")
        XCTAssertTrue(try String(contentsOf: fingerprint, encoding: .utf8).contains("new.flac"))
        XCTAssertTrue(state.lastBatchReport?.contains("Created checksum-2.ffp") == true)
    }

    // MARK: - Decoding

    /// Decoding a WAV produces no new file, so the source *is* the output.
    /// Running the post-decode delete on it used to wipe the file outright.
    func testDecodingAWavIsSkippedRatherThanDeletingIt() async throws {
        let dir = try TempDir()
        let wav = dir.file("keepme.wav")
        try WavFixture.sine().write(to: wav)

        let state = stateWith([wav])
        state.decodeFiles(options: DecodeOptions(outputMode: .sameAsSource))
        try await settle(state)

        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the source wav was deleted")
        XCTAssertEqual(state.lastResultSummary, "Decode: 0 succeeded, 1 skipped, 0 failed")
        if case .skipped = state.files[0].status {} else {
            XCTFail("expected a skipped status, got \(state.files[0].status)")
        }
    }

    func testDecodesAFlacAndKeepsTheSource() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )
        try FileManager.default.removeItem(at: wav)

        let state = stateWith([flac])
        state.decodeFiles(options: DecodeOptions(outputMode: .sameAsSource))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Decode: 1 succeeded, 0 skipped, 0 failed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/song.wav").path), "the decoded wav should be there")
        XCTAssertTrue(FileManager.default.fileExists(atPath: flac.path), "the source must survive")
    }

    // MARK: - Encoding

    func testEncodeWritesAChecksumBesideEachOutputDirectory() async throws {
        _ = try TestTools.require(.flac)
        let a = try TempDir()
        let b = try TempDir()
        for dir in [a, b] {
            try WavFixture.sine().write(to: dir.file("track.wav"))
        }

        let state = stateWith([a.file("track.wav"), b.file("track.wav")])
        state.encodeFiles(options: EncodeOptions(
            target: .flac(compressionLevel: 5),
            outputMode: .sameAsSource,
            createChecksumAfter: true,
            checksumFormatAfter: .md5
        ))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 2 succeeded, 0 skipped, 0 failed")
        let expectedOutputs = [a, b].flatMap { dir in
            [dir.file("Soundcheck Output/track.flac"), dir.file("Soundcheck Output/checksum.md5")]
        }
        XCTAssertEqual(Set(state.lastOutputURLs), Set(expectedOutputs))
        for dir in [a, b] {
            let sum = dir.file("Soundcheck Output/checksum.md5")
            XCTAssertTrue(FileManager.default.fileExists(atPath: sum.path),
                          "no checksum in \(dir.url.lastPathComponent)")
            let lines = try String(contentsOf: sum, encoding: .utf8).split(separator: "\n")
            XCTAssertEqual(lines.count, 1, "a checksum file should only list its own directory")
        }
    }

    /// The full APE pass as the Encode sheet runs it: encode, verify, checksum,
    /// delete the source.
    func testApeEncodeWithAllPostTasks() async throws {
        _ = try TestTools.require(.mac)
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)

        let state = stateWith([wav])
        state.encodeFiles(options: EncodeOptions(
            target: .ape(mode: .high),
            outputMode: .sameAsSource,
            testAfterEncode: true,
            createChecksumAfter: true,
            checksumFormatAfter: .cfp
        ))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 1 succeeded, 0 skipped, 0 failed")
        XCTAssertTrue(state.files[0].log.contains("Test: OK"), "the ape verify should have run and passed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/song.ape").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/checksum.cfp").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the source must survive a verified encode")
    }

    /// No integrity checker exists for MP3. That is not an encode failure.
    func testMp3EncodeSucceedsEvenWithTestingEnabled() async throws {
        _ = try TestTools.require(.lame)
        let dir = try TempDir()
        try WavFixture.sine().write(to: dir.file("song.wav"))

        let state = stateWith([dir.file("song.wav")])
        state.encodeFiles(options: EncodeOptions(
            target: .mp3(quality: .vbrStandard),
            outputMode: .sameAsSource,
            testAfterEncode: true,
            createChecksumAfter: true,
            checksumFormatAfter: .md5
        ))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 1 succeeded, 0 skipped, 0 failed")
        XCTAssertEqual(state.files[0].status, .succeeded)
        XCTAssertTrue(state.files[0].log.contains("Test: skipped"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/checksum.md5").path))
    }

    /// A failed integrity test means the output is bad: it must not count as
    /// encoded, must stay out of the checksum, and must not delete the source.
    func testFailedIntegrityTestFailsTheFileAndSparesTheSource() async throws {
        let flac = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)

        // Stand in a wrapper that encodes normally but always fails `-t`.
        let stub = dir.file("flac-stub")
        try """
        #!/bin/sh
        for a in "$@"; do [ "$a" = "-t" ] && exit 1; done
        exec \(flac) "$@"
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        ToolLocator.shared.setOverride(stub.path, for: .flac)
        defer {
            ToolLocator.shared.setOverride(nil, for: .flac)
            ToolLocator.shared.invalidateCache()
        }

        let state = stateWith([wav])
        state.encodeFiles(options: EncodeOptions(
            target: .flac(compressionLevel: 5),
            outputMode: .sameAsSource,
            testAfterEncode: true,
            createChecksumAfter: true,
            checksumFormatAfter: .md5
        ))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 0 succeeded, 0 skipped, 1 failed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the source was deleted despite a bad encode")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/checksum.md5").path),
                       "a failed output must not be listed in a checksum file")
    }

    /// Checked on the error itself rather than by running an encode: once every
    /// tool is installed there is no missing one left to trigger it with.
    func testMissingToolErrorNamesTheRealHomebrewFormula() {
        let message = AudioServiceError.toolMissing(.mac).localizedDescription
        XCTAssertTrue(message.contains("brew install mac"), "got: \(message)")
    }

    /// The sheets only close when a pass actually started; with nothing to do
    /// they must be told so instead of dismissing silently.
    func testEncodeAndDecodeReportWhetherTheyStarted() async throws {
        let empty = AppState()
        XCTAssertFalse(empty.encodeFiles(options: EncodeOptions(target: .flac(compressionLevel: 5))))
        XCTAssertFalse(empty.decodeFiles(options: DecodeOptions()))

        let dir = try TempDir()
        try WavFixture.sine().write(to: dir.file("keep.wav"))
        let state = stateWith([dir.file("keep.wav")])
        XCTAssertTrue(state.decodeFiles(options: DecodeOptions(outputMode: .sameAsSource)))
        try await settle(state)
    }

    // MARK: - List management

    func testSelectedFilesFallsBackToEverything() throws {
        let dir = try TempDir()
        let state = AppState()
        state.addFiles([dir.file("a.flac"), dir.file("b.flac")])

        XCTAssertEqual(state.selectedFiles.count, 2, "nothing selected means everything")
        state.files[0].isSelected = true
        XCTAssertEqual(state.selectedFiles.map(\.fileName), ["a.flac"])
    }

    func testMoveSelectedKeepsRelativeOrder() throws {
        let dir = try TempDir()
        let state = AppState()
        state.addFiles([dir.file("a"), dir.file("b"), dir.file("c"), dir.file("d")])
        state.files[2].isSelected = true
        state.files[3].isSelected = true

        state.moveSelected(up: true)
        XCTAssertEqual(state.files.map(\.fileName), ["a", "c", "d", "b"])

        state.moveSelected(up: false)
        XCTAssertEqual(state.files.map(\.fileName), ["a", "b", "c", "d"])
    }

    func testMoveSelectedStopsAtTheEdges() throws {
        let dir = try TempDir()
        let state = AppState()
        state.addFiles([dir.file("a"), dir.file("b")])
        state.files[0].isSelected = true

        state.moveSelected(up: true)
        XCTAssertEqual(state.files.map(\.fileName), ["a", "b"])
    }

    func testRemoveAndClear() throws {
        let dir = try TempDir()
        let state = AppState()
        state.addFiles([dir.file("a"), dir.file("b")])
        state.files[0].isSelected = true

        state.removeSelected()
        XCTAssertEqual(state.files.map(\.fileName), ["b"])

        state.appendLog("something")
        state.clearAll()
        XCTAssertTrue(state.files.isEmpty)
        XCTAssertTrue(state.log.isEmpty)
        XCTAssertNil(state.lastResultSummary)
    }
}
