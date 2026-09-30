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

    // MARK: - Decoding

    /// Decoding a WAV produces no new file, so the source *is* the output.
    /// Running the post-decode delete on it used to wipe the file outright.
    func testDecodingAWavIsSkippedRatherThanDeletingIt() async throws {
        let dir = try TempDir()
        let wav = dir.file("keepme.wav")
        try WavFixture.sine().write(to: wav)

        let state = stateWith([wav])
        state.decodeFiles(options: DecodeOptions(outputMode: .sameAsSource, deleteSourceAfterDecode: true))
        try await settle(state)

        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the source wav was deleted")
        XCTAssertEqual(state.lastResultSummary, "Decode: 0 succeeded, 1 skipped, 0 failed")
        if case .skipped = state.files[0].status {} else {
            XCTFail("expected a skipped status, got \(state.files[0].status)")
        }
    }

    func testDecodesAFlacAndCanDeleteTheSource() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )
        try FileManager.default.removeItem(at: wav)

        let state = stateWith([flac])
        state.decodeFiles(options: DecodeOptions(outputMode: .sameAsSource, deleteSourceAfterDecode: true))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Decode: 1 succeeded, 0 skipped, 0 failed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the decoded wav should be there")
        XCTAssertFalse(FileManager.default.fileExists(atPath: flac.path), "the source should have been deleted")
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
        for dir in [a, b] {
            let sum = dir.file("checksum.md5")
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
            checksumFormatAfter: .cfp,
            deleteSourceAfterEncode: true
        ))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 1 succeeded, 0 skipped, 0 failed")
        XCTAssertTrue(state.files[0].log.contains("Test: OK"), "the ape verify should have run and passed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("song.ape").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("checksum.cfp").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wav.path), "source should be gone after a verified encode")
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
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("checksum.md5").path))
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
            checksumFormatAfter: .md5,
            deleteSourceAfterEncode: true
        ))
        try await settle(state)

        XCTAssertEqual(state.lastResultSummary, "Encode: 0 succeeded, 0 skipped, 1 failed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the source was deleted despite a bad encode")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file("checksum.md5").path),
                       "a failed output must not be listed in a checksum file")
    }

    /// Checked on the error itself rather than by running an encode: once every
    /// tool is installed there is no missing one left to trigger it with.
    func testMissingToolErrorNamesTheRealHomebrewFormula() {
        let message = AudioServiceError.toolMissing(.mac).localizedDescription
        XCTAssertTrue(message.contains("brew install mac"), "got: \(message)")
    }

    // MARK: - Delete confirmation

    private final class ButtonProbe: NSObject {
        var pressed: [String] = []
        @objc func hit(_ sender: NSButton) { pressed.append(sender.title) }
    }

    private func press(_ characters: String, keyCode: UInt16, on alert: NSAlert, probe: ButtonProbe) -> [String] {
        probe.pressed = []
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        )!
        _ = alert.window.contentView?.performKeyEquivalent(with: event)
        return probe.pressed
    }

    /// The dialog guards a delete, so Return must never confirm it: the
    /// original version had Continue as the default button.
    func testDeleteConfirmationCannotBeConfirmedWithReturn() {
        _ = NSApplication.shared
        let alert = AppState.unselectedDeleteAlert(count: 3, action: "encoding")
        alert.layout()
        let probe = ButtonProbe()
        alert.buttons.forEach { $0.target = probe; $0.action = #selector(ButtonProbe.hit(_:)) }

        XCTAssertEqual(alert.buttons.map(\.title), ["Continue", "Cancel"],
                       "Continue must stay first: runModal maps it to alertFirstButtonReturn")
        XCTAssertTrue(alert.buttons[0].hasDestructiveAction)
        XCTAssertEqual(press("\r", keyCode: 36, on: alert, probe: probe), [], "Return must not confirm a delete")
        XCTAssertEqual(press("\u{1b}", keyCode: 53, on: alert, probe: probe), ["Cancel"], "Escape must still cancel")
    }

    func testDeleteConfirmationWording() {
        XCTAssertEqual(AppState.unselectedDeleteAlert(count: 1, action: "encoding").messageText, "Delete 1 source file?")
        XCTAssertEqual(AppState.unselectedDeleteAlert(count: 4, action: "decoding").messageText, "Delete 4 source files?")
        XCTAssertTrue(AppState.unselectedDeleteAlert(count: 4, action: "decoding").informativeText.contains("decoding"))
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
