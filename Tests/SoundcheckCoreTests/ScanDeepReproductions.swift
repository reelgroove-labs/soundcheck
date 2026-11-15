import XCTest
@testable import SoundcheckCore

@MainActor
final class ScanDeepReproductions: XCTestCase {
    func testRejectsDepthAndOverflow() throws {
        XCTAssertThrowsError(try BencodeDecoder.decode(Data((String(repeating: "l", count: 400) + "i1e"
            + String(repeating: "e", count: 400)).utf8)))
        let dir = try TempDir()
        let torrent = dir.file("overflow.torrent")
        try Data("d4:infod5:filesld6:lengthi9223372036854775807e4:pathl1:aeed6:lengthi1e4:pathl1:beee4:name4:test12:piece lengthi1e6:pieces0:ee".utf8).write(to: torrent)
        XCTAssertThrowsError(try TorrentMetadataParser.parse(fileAt: torrent))
    }

    private func flac(in dir: TempDir) async throws -> URL {
        _ = try TestTools.require(.flac)
        let wav = dir.file("recording.wav")
        try WavFixture.sine(frames: 10_000).write(to: wav)
        return try await AudioService.encode(input: wav, target: .flac(compressionLevel: 2), outputDirectory: dir.url, onLine: discardLog)
    }

    func testReencodeAndArchivePreserveFlacTags() async throws {
        let metaflac = try TestTools.require(.metaflac)
        let dir = try TempDir()
        let source = try await flac(in: dir)
        let tagged = try await ProcessRunner.run(executable: metaflac, arguments: [
            "--set-tag=ARTIST=Archive Artist", "--set-tag=TITLE=Preserve Me", source.path
        ])
        XCTAssertEqual(tagged.exitCode, 0)
        let before = try await ProcessRunner.run(executable: metaflac, arguments: ["--show-tag=TITLE", source.path])
        XCTAssertTrue(before.output.contains("TITLE=Preserve Me"))

        let app = AppState()
        app.addFiles([source])
        _ = try TestTools.require(.shntool)
        XCTAssertTrue(app.encodeFiles(options: EncodePreset.archive.options))
        while app.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        let copy = dir.url.appendingPathComponent("FLAC Archive/recording.flac")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        let archive = try await ProcessRunner.run(executable: metaflac, arguments: ["--show-tag=TITLE", copy.path])
        XCTAssertEqual(archive.exitCode, 0)
        XCTAssertTrue(archive.output.contains("TITLE=Preserve Me"))

        let bytes = try Data(contentsOf: source)
        let newFile = try await AudioService.reencodeFlac(input: source, compressionLevel: 8, onLine: discardLog)
        let reencoded = try await ProcessRunner.run(executable: metaflac, arguments: ["--show-tag=TITLE", newFile.path])
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(reencoded.exitCode, 0)
        XCTAssertTrue(reencoded.output.contains("TITLE=Preserve Me"))
        XCTAssertTrue(app.lastResultSummary?.contains("1 succeeded") == true)
    }

    func testAliasDirectoryCannotTargetTheExistingSource() async throws {
        let dir = try TempDir(), holder = try TempDir()
        let source = try await flac(in: dir)
        let alias = holder.file("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: dir.url)
        let app = AppState()
        app.addFiles([source])
        app.files[0].isSelected = true
        XCTAssertFalse(app.encodeFiles(options: EncodeOptions(
            target: .flac(compressionLevel: 8), outputMode: .customDirectory(alias), 
            testAfterEncode: true)))
        while app.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(app.lastResultSummary?.contains("Output conflict") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: alias.appendingPathComponent("recording.flac").path))
    }

    func testWindowsSfvWorksAndMalformedMd5IsRejected() async throws {
        let dir = try TempDir()
        let a = dir.file("first.flac"), b = dir.file("second.flac")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let sfv = dir.file("checksum.sfv")
        try "; Header\r\nfirst.flac \(CRC32.hexString(of: a))\r\nsecond.flac \(CRC32.hexString(of: b))\r\n".write(to: sfv, atomically: true, encoding: .utf8)
        let checked = try await ChecksumService.verify(checksumFile: sfv, onLine: discardLog)
        XCTAssertEqual(checked.map(\.matches), [true, true])
        let md5 = dir.file("checksum.md5")
        try "\(MD5.hexString(of: a)) *first.flac\ninvalid-entry\n".write(to: md5, atomically: true, encoding: .utf8)
        do {
            _ = try await ChecksumService.verify(checksumFile: md5, onLine: discardLog)
            XCTFail("Expected invalid entry rejection")
        } catch is ChecksumServiceError {}
    }

    func testMetaflacFingerprintsVerify() async throws {
        let metaflac = try TestTools.require(.metaflac)
        let dir = try TempDir()
        let source = try await flac(in: dir)
        let output = try await ProcessRunner.run(executable: metaflac,
            arguments: ["--with-filename", "--show-md5sum", source.lastPathComponent], currentDirectory: dir.url)
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertTrue(output.output.hasPrefix("recording.flac:"))
        let ffp = dir.file("etree.ffp")
        try output.output.write(to: ffp, atomically: true, encoding: .utf8)
        let result = try await ChecksumService.verify(checksumFile: ffp, onLine: discardLog)
        XCTAssertEqual(result.map(\.matches), [true])
    }

    func testTruncatedWavFailsIntegrity() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let file = dir.file("truncated.wav")
        let full = WavFixture.sine(frames: 44100)
        try Data(full.prefix(63000)).write(to: file)
        let okay = try await AudioService.testIntegrity(input: file, onLine: discardLog)
        XCTAssertFalse(okay)
        XCTAssertThrowsError(try WavPCMReader.read(file))
        let details = try await AudioService.properties(of: file)
        XCTAssertTrue(details.localizedCaseInsensitiveContains("file probably truncated"))
        XCTAssertTrue(details.localizedCaseInsensitiveContains("missing "))
    }

    func testExitDoesNotWaitForDescendantWithInheritedOutputPipe() async throws {
        let launchTime = Date()
        let parent = expectation(description: "Parent reported startup")
        let process = Task {
            try await ProcessRunner.run(executable: "/bin/sh", arguments: [
                "-c", "/bin/sleep 3 & echo started; exit 0"
            ]) { line in
                if line == "started" { parent.fulfill() }
            }
        }
        await fulfillment(of: [parent], timeout: 2)
        try await Task.sleep(for: .milliseconds(250))
        let result = try await process.value
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertLessThan(Date().timeIntervalSince(launchTime), 1.5)
    }

    func testFingerprintRejectsToolFailure() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let file = dir.file("corrupt.wav")
        try Data("not audio".utf8).write(to: file)
        let fingerprint = dir.file("generated.ffp")
        do {
            try await ChecksumService.create(format: .ffp, files: [file], outputURL: fingerprint, onLine: discardLog)
            XCTFail("Expected fingerprint failure")
        } catch is ChecksumServiceError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: fingerprint.path))
    }

    func testSilenceHasInsufficientSignal() async throws {
        let dir = try TempDir()
        let file = dir.file("silence.wav")
        var wav = WavFixture.sine(frames: 20_000)
        wav.resetBytes(in: 44..<wav.count)
        try wav.write(to: file)
        do {
            _ = try await Mp3SourceDetector.detect(input: file, onLine: discardLog)
            XCTFail("Expected insufficient signal")
        } catch is Mp3SourceDetectorError {}
    }
}
