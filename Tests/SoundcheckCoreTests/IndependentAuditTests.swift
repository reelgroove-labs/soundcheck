import XCTest
@testable import SoundcheckCore

@MainActor
final class IndependentAuditTests: XCTestCase {
    private func tool(_ script: String, as tool: ExternalTool, in dir: TempDir) throws {
        let stub = dir.file("tool-stub")
        try ("#!/bin/sh\n" + script).write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        ToolLocator.shared.setOverride(stub.path, for: tool)
    }

    func testWritingFingerprintToolOnlyTouchesWorkingCopy() async throws {
        let dir = try TempDir()
        let file = dir.file("source.wav")
        let bytes = WavFixture.sine()
        try bytes.write(to: file)
        try tool("printf changed > \"$3\"; echo INJECTED; exit 7", as: .shntool, in: dir)
        defer { ToolLocator.shared.setOverride(nil, for: .shntool) }
        do {
            try await ChecksumService.create(format: .ffp, files: [file], outputURL: dir.file("out.ffp"), onLine: discardLog)
            XCTFail("Expected failing tool")
        } catch is ChecksumServiceError {}
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file("out.ffp").path))
    }

    func testFingerprintAndMd5PreserveSpacesAndCommentPrefixedNames() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let names = ["#intro.wav", ";outro.wav", " spaced.wav "]
        let files = names.map(dir.file)
        for file in files { try WavFixture.sine().write(to: file) }
        for format in [ChecksumFormat.md5, .ffp] {
            // The WAV format is identified by extension, so the name with trailing whitespace
            // is exercised with MD5. FFP also checks a leading-space basename.
            let lead = dir.file(" leading.wav")
            try WavFixture.sine().write(to: lead)
            let inputs = format == .ffp ? [files[0], files[1], lead] : files
            let out = dir.file("test.\(format.rawValue)")
            try await ChecksumService.create(format: format, files: inputs, outputURL: out, onLine: discardLog)
            let verify = try await ChecksumService.verify(checksumFile: out, onLine: discardLog)
            XCTAssertEqual(verify.map(\.fileName), inputs.map(\.lastPathComponent))
            XCTAssertTrue(verify.allSatisfy(\.matches))
        }
    }

    func testDamagedInputSaysSkippingButIsAFailureAndIsRetryable() async throws {
        let dir = try TempDir()
        let wav = dir.file("file.wav")
        try WavFixture.sine().write(to: wav)
        try tool("echo 'error: skipping damaged input' >&2; exit 7", as: .shntool, in: dir)
        defer { ToolLocator.shared.setOverride(nil, for: .shntool) }
        let state = AppState()
        state.addFiles([wav])
        state.fixSectorBoundary()
        while state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = state.files[0].status else { return XCTFail("Expected failed status") }
        XCTAssertTrue(state.canRetryBatch)
        XCTAssertTrue(state.lastBatchReport?.contains("skipping damaged input") == true)
    }

    func testIncompleteSectorReportFailsWithoutCrashing() async throws {
        let dir = try TempDir()
        let wav = dir.file("file.wav")
        try WavFixture.sine().write(to: wav)
        try tool("printf 'CD quality:\\n'", as: .shntool, in: dir)
        defer { ToolLocator.shared.setOverride(nil, for: .shntool) }
        do {
            _ = try await WavMaintenanceService.checkSectorBoundary(input: wav)
            XCTFail("Expected incomplete report error")
        } catch is WavMaintenanceError {}
    }

    func testEncoderErrorAppearsInVisibleReport() async throws {
        let dir = try TempDir()
        let wav = dir.file("file.wav")
        try WavFixture.sine().write(to: wav)
        try tool("echo UNIQUE_ERROR >&2; exit 7", as: .flac, in: dir)
        defer { ToolLocator.shared.setOverride(nil, for: .flac) }
        let state = AppState()
        state.addFiles([wav])
        XCTAssertTrue(state.encodeFiles(options: EncodeOptions(target: .flac(compressionLevel: 8))))
        while state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(state.log.contains("UNIQUE_ERROR"))
        XCTAssertTrue(state.lastBatchReport?.contains("UNIQUE_ERROR") == true)
    }

    func testDirectEncoderCannotReplaceItsInput() async throws {
        let dir = try TempDir()
        let flac = dir.file("file.flac")
        let original = Data("must remain intact".utf8)
        try original.write(to: flac)
        do {
            _ = try await AudioService.encode(input: flac, target: .flac(compressionLevel: 8),
                outputDirectory: nil, overwriteExisting: true, onLine: discardLog)
            XCTFail("Expected same-file rejection")
        } catch AudioServiceError.alreadyExists {}
        XCTAssertEqual(try Data(contentsOf: flac), original)
    }

    func testChangingDestinationAliasCannotRemoveOrWriteIntoDecoyFolder() async throws {
        let original = try TempDir(), decoy = try TempDir(), links = try TempDir()
        let alias = links.file("destination")
        let manager = FileManager.default
        try manager.createSymbolicLink(at: alias, withDestinationURL: original.url)
        var decoyFile: URL?
        try await AudioService.stageOutput(alias.appendingPathComponent("output.flac"), overwriteExisting: false) { staged in
            let scratchName = staged.deletingLastPathComponent().lastPathComponent
            let decoyScratch = decoy.file(scratchName)
            try manager.createDirectory(at: decoyScratch, withIntermediateDirectories: false)
            let sentinel = decoyScratch.appendingPathComponent("keep.txt")
            try Data("keep".utf8).write(to: sentinel)
            decoyFile = sentinel
            try manager.removeItem(at: alias)
            try manager.createSymbolicLink(at: alias, withDestinationURL: decoy.url)
            try Data("result".utf8).write(to: staged)
        }
        XCTAssertEqual(try Data(contentsOf: original.file("output.flac")), Data("result".utf8))
        XCTAssertFalse(manager.fileExists(atPath: decoy.file("output.flac").path))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(decoyFile)), Data("keep".utf8))
    }

    func testCancelledParentDoesNotLeaveTermIgnoringChildWriting() async throws {
        let dir = try TempDir()
        let marker = dir.file("writes.txt")
        try Data().write(to: marker)
        let started = expectation(description: "Child started")
        let task = Task {
            try await ProcessRunner.run(executable: "/bin/sh", arguments: [
                "-c", #"(/bin/sh -c 'trap "" TERM; echo started; while :; do echo write >> "$1"; /bin/sleep 0.05; done' writer "$1") & wait"#,
                "parent", marker.path
            ]) { if $0 == "started" { started.fulfill() } }
        }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let before = try Data(contentsOf: marker)
        try await Task.sleep(for: .milliseconds(175))
        XCTAssertEqual(try Data(contentsOf: marker), before)
    }
}
