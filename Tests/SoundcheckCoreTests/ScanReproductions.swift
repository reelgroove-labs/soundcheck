import XCTest
import CryptoKit
@testable import SoundcheckCore

@MainActor
final class ScanReproductions: XCTestCase {
    private func torrent(_ file: URL, name: String, size: Int, piece: Int, hashes: [Data]) throws {
        var data = Data("d4:infod6:lengthi\(size)e4:name\(name.utf8.count):\(name)12:piece lengthi\(piece)e6:pieces\(hashes.count * 20):".utf8)
        for hash in hashes { data.append(hash) }
        data.append(Data("ee".utf8))
        try data.write(to: file)
    }

    func testEncodeRejectsCollidingOutputsBeforeDeletingInputs() async throws {
        _ = try TestTools.require(.flac)
        let first = try TempDir(), second = try TempDir(), target = try TempDir()
        let left = first.file("track.wav"), right = second.file("track.wav")
        try WavFixture.sine(frames: 1000).write(to: left)
        try WavFixture.sine(frames: 1200).write(to: right)
        let app = AppState()
        app.addFiles([left, right])
        app.files.forEach { $0.isSelected = true }
        XCTAssertFalse(app.encodeFiles(options: EncodeOptions(
            target: .flac(compressionLevel: 8), outputMode: .customDirectory(target.url),
            testAfterEncode: true)))
        while app.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(app.lastResultSummary?.contains("Output conflict") == true)
        XCTAssertTrue(try target.contents().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: left.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: right.path))
    }

    func testTorrentRejectsWrongFileLength() async throws {
        let dir = try TempDir()
        let payload = Data("abc".utf8)
        let manifest = dir.file("fixture.torrent")
        try Data("abcEXTRA".utf8).write(to: dir.file("track.flac"))
        try torrent(manifest, name: "track.flac", size: payload.count, piece: 3, hashes: [SHA1.digest(of: payload)])
        do {
            _ = try await TorrentService.verifyLocalFiles(torrentAt: manifest, baseDirectory: dir.url, onLine: discardLog)
            XCTFail("Expected size mismatch")
        } catch is TorrentMetadataError {}
    }

    func testTorrentRejectsMissingPieceHashes() async throws {
        let dir = try TempDir()
        let manifest = dir.file("fixture.torrent")
        try Data("abc".utf8).write(to: dir.file("track.flac"))
        try torrent(manifest, name: "track.flac", size: 3, piece: 3, hashes: [])
        XCTAssertThrowsError(try TorrentMetadataParser.parse(fileAt: manifest))
    }

    func testManifestsRejectPathsOutsideSelectedFolder() async throws {
        let dir = try TempDir()
        let chosen = dir.url.appendingPathComponent("chosen")
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let outside = dir.file("outside.flac")
        let payload = Data("fixture".utf8)
        try payload.write(to: outside)
        let relativePath = "../outside.flac"

        let manifest = chosen.appendingPathComponent("fixture.torrent")
        try torrent(manifest, name: relativePath, size: payload.count, piece: 64, hashes: [SHA1.digest(of: payload)])
        XCTAssertThrowsError(try TorrentMetadataParser.parse(fileAt: manifest))

        let checksums = chosen.appendingPathComponent("fixture.md5")
        try "\(MD5.hexString(of: outside)) *\(relativePath)\n".write(to: checksums, atomically: true, encoding: .utf8)
        do {
            _ = try await ChecksumService.verify(checksumFile: checksums, onLine: discardLog)
            XCTFail("Expected unsafe path rejection")
        } catch is ChecksumServiceError {}
    }

    func testChecksumDistinguishesSameNamesInSubfolders() async throws {
        let root = try TempDir()
        let first = root.file("disc1"), second = root.file("disc2")
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(folder.lastPathComponent.utf8).write(to: folder.appendingPathComponent("track.flac"))
        }
        let manifest = root.file("checksum.md5")
        try await ChecksumService.create(format: .md5, files: [first, second].map {
            $0.appendingPathComponent("track.flac")
        }, outputURL: manifest, onLine: discardLog)
        let verification = try await ChecksumService.verify(checksumFile: manifest, onLine: discardLog)
        XCTAssertEqual(verification.map(\.fileName), ["disc1/track.flac", "disc2/track.flac"])
        XCTAssertEqual(verification.map(\.matches), [true, true])
    }

    func testPropertiesReportsToolFailure() async throws {
        _ = try TestTools.require(.metaflac)
        let dir = try TempDir()
        let invalid = dir.file("damaged.flac")
        try Data("invalid FLAC payload".utf8).write(to: invalid)
        let app = AppState()
        app.addFiles([invalid])
        app.showProperties()
        while app.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = app.files.first?.status else { return XCTFail("Expected failure") }
        XCTAssertTrue(app.log.localizedCaseInsensitiveContains("error"))
    }
}
