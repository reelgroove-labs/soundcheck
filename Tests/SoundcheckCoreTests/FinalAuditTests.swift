import XCTest
@testable import SoundcheckCore

@MainActor final class FinalAuditTests: XCTestCase {
    func testWorkingCopyCanBeChangedWithoutChangingSource() async throws {
        let dir = try TempDir()
        let source = dir.file("track.wav")
        let bytes = Data("original audio".utf8)
        try bytes.write(to: source)
        let copy = try await AudioService.withLocalCopy(of: source) { local in
            XCTAssertNotEqual(source.path, local.path)
            XCTAssertEqual(try Data(contentsOf: local), bytes)
            try Data("changed by a tool".utf8).write(to: local)
            return local
        }
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testEncodeKeepsAnExistingOutputAndOriginalBytes() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let source = dir.file("song.wav")
        let bytes = WavFixture.sine()
        try bytes.write(to: source)
        let output = dir.file("Soundcheck Output/song.flac")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let previous = Data("existing file".utf8)
        try previous.write(to: output)
        let state = AppState()
        state.addFiles([source])
        XCTAssertTrue(state.encodeFiles(options: EncodeOptions(target: .flac(compressionLevel: 8))))
        while state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .skipped = state.files[0].status else { return XCTFail("Expected existing file to be skipped") }
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertEqual(try Data(contentsOf: output), previous)
    }

    func testSymlinkOutsideChecksumDirectoryIsRejected() async throws {
        let root = try TempDir(), outside = try TempDir()
        let secret = outside.file("source.flac")
        try Data("audio".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: root.file("alias.flac"), withDestinationURL: secret)
        let manifest = root.file("check.md5")
        try "\(MD5.hexString(of: secret)) *alias.flac\n".write(to: manifest, atomically: true, encoding: .utf8)
        do {
            _ = try await ChecksumService.verify(checksumFile: manifest, onLine: discardLog)
            XCTFail("External symlink was accepted")
        } catch is ChecksumServiceError {}
    }

    func testSfvRejectsCommentPrefixedFileNameBeforeWriting() async throws {
        let root = try TempDir()
        let normal = root.file("track.flac"), special = root.file(";intro.flac")
        try Data("normal".utf8).write(to: normal)
        try Data("intro".utf8).write(to: special)
        let manifest = root.file("check.sfv")
        do {
            try await ChecksumService.create(format: .sfv, files: [normal, special], outputURL: manifest, onLine: discardLog)
            XCTFail("Expected filename rejection")
        } catch is ChecksumServiceError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifest.path))
        let md5 = root.file("check.md5")
        try await ChecksumService.create(format: .md5, files: [normal, special], outputURL: md5, onLine: discardLog)
        let verified = try await ChecksumService.verify(checksumFile: md5, onLine: discardLog)
        XCTAssertEqual(verified.map(\.matches), [true, true])
    }

    func testChecksumFailureKeepsSourceAndRetryOnlyWritesChecksum() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("track.wav")
        try WavFixture.sine().write(to: wav)
        try FileManager.default.createDirectory(at: dir.file("Soundcheck Output/checksum.md5"), withIntermediateDirectories: true)
        let state = AppState()
        state.addFiles([wav])
        state.files[0].isSelected = true
        XCTAssertTrue(state.encodeFiles(options: EncodeOptions(target: .flac(compressionLevel: 8),
            testAfterEncode: true, createChecksumAfter: true, checksumFormatAfter: .md5)))
        while state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path))
        let output = dir.file("Soundcheck Output/track.flac")
        let encoded = try Data(contentsOf: output)
        XCTAssertTrue(state.lastBatchReport?.contains("Finishing step failed") == true)
        XCTAssertTrue(state.canRetryBatch)
        try FileManager.default.removeItem(at: dir.file("Soundcheck Output/checksum.md5"))
        state.retryLastBatch()
        while state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path))
        XCTAssertEqual(try Data(contentsOf: output), encoded)
        XCTAssertEqual(state.log.components(separatedBy: "Encoded → ").count - 1, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/checksum.md5").path))
    }

    func testArchiveFolderAliasRejectsCollisionBeforeWriting() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir(), aliasDir = try TempDir()
        let alias = aliasDir.file("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: dir.url)
        let seed = dir.file("seed.wav")
        try WavFixture.sine(frames: 1200).write(to: seed)
        let other = try await AudioService.encode(input: seed, target: .flac(compressionLevel: 4),
                                                 outputDirectory: dir.url, onLine: discardLog)
        try FileManager.default.moveItem(at: other, to: dir.file("track.flac"))
        let wav = dir.file("track.wav")
        try WavFixture.sine(frames: 1000).write(to: wav)
        let aliasedFlac = alias.appendingPathComponent("track.flac")
        let state = AppState()
        state.addFiles([wav, aliasedFlac])
        state.files.forEach { $0.isSelected = true }
        XCTAssertFalse(state.encodeFiles(options: EncodeOptions(target: .flac(compressionLevel: 8),
            outputMode: .archiveFolder, testAfterEncode: true)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: aliasedFlac.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file("FLAC Archive").path))
    }

    func testStoppingBatchKeepsSourcesEvenAfterOneOutputFinishes() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let files = (0..<25).map { dir.file("track-\($0).wav") }
        for file in files { try WavFixture.sine().write(to: file) }
        let state = AppState()
        state.addFiles(files)
        state.files.forEach { $0.isSelected = true }
        XCTAssertTrue(state.encodeFiles(options: EncodeOptions(target: .flac(compressionLevel: 8),
            testAfterEncode: true, createChecksumAfter: true)))
        for _ in 0..<1000 where state.files[0].status != .succeeded && state.isBusy {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(state.isBusy)
        XCTAssertEqual(state.files[0].status, .succeeded)
        state.stopBatch()
        while state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.file("Soundcheck Output/track-0.flac").path))
        XCTAssertTrue(state.canRetryBatch)
    }
}
