import XCTest
@testable import SoundcheckCore

@MainActor
final class TorrentServiceTests: XCTestCase {

    func testCreatesATorrentCarryingItsAnnounceAndComment() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let payload = dir.file("song.wav")
        try WavFixture.sine().write(to: payload)
        let out = dir.file("song.torrent")

        try await TorrentService.createTorrent(
            target: payload,
            announceURLs: ["http://tracker.example/announce"],
            comment: "Soundcheck",
            isPrivate: true,
            outputURL: out,
            onLine: discardLog
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        let bencoded = try String(decoding: Data(contentsOf: out), as: UTF8.self)
        XCTAssertTrue(bencoded.contains("http://tracker.example/announce"))
        XCTAssertTrue(bencoded.contains("Soundcheck"), "the comment should be embedded")
        XCTAssertTrue(bencoded.contains("private"), "the private flag should be embedded")
    }

    func testRefusesToCreateATorrentWithoutATracker() async throws {
        let dir = try TempDir()
        let payload = dir.file("song.wav")
        try WavFixture.sine().write(to: payload)

        do {
            try await TorrentService.createTorrent(
                target: payload, announceURLs: [], comment: nil, isPrivate: false,
                outputURL: dir.file("x.torrent"), onLine: discardLog
            )
            XCTFail("expected a missing-tracker error")
        } catch AudioServiceError.processFailed {
            // expected
        }
    }

    func testFindsAMatchingFileInTheDataset() async throws {
        let dataset = try TempDir()
        let nested = dataset.url.appendingPathComponent("2009/Anouk")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let archived = nested.appendingPathComponent("track.wav")
        try WavFixture.sine().write(to: archived)

        let incoming = try TempDir()
        let candidate = incoming.file("track.wav")
        try WavFixture.sine().write(to: candidate) // byte-identical

        let results = try await TorrentService.hashAgainstDataset(
            files: [candidate], datasetDirectory: dataset.url, onLine: discardLog
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].foundInDataset)
        // macOS resolves /var to /private/var when enumerating, so compare
        // the canonical forms rather than the literal strings.
        XCTAssertEqual(
            results[0].datasetPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            archived.resolvingSymlinksInPath().path
        )
    }

    /// Same name, different bytes: that is not a match.
    func testSameNameWithDifferentContentIsNotAMatch() async throws {
        let dataset = try TempDir()
        try WavFixture.sine(frames: 1000).write(to: dataset.file("track.wav"))

        let incoming = try TempDir()
        let candidate = incoming.file("track.wav")
        try WavFixture.sine(frames: 2000).write(to: candidate)

        let results = try await TorrentService.hashAgainstDataset(
            files: [candidate], datasetDirectory: dataset.url, onLine: discardLog
        )

        XCTAssertFalse(results[0].foundInDataset)
        XCTAssertNil(results[0].datasetPath)
    }

    func testCrc32MatchesAKnownValue() throws {
        let dir = try TempDir()
        let file = dir.file("check.txt")
        try Data("123456789".utf8).write(to: file)
        // The standard CRC-32 check value for "123456789".
        XCTAssertEqual(try CRC32.hexString(of: file), "CBF43926")
    }

    func testMd5MatchesAKnownValue() throws {
        let dir = try TempDir()
        let file = dir.file("check.txt")
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try MD5.hexString(of: file), "900150983cd24fb0d6963f7d28e17f72")
    }
}

@MainActor
final class TorrentMetadataTests: XCTestCase {

    // MARK: - Bencode

    func testDecodesInteger() throws {
        let value = try BencodeDecoder.decode(Data("i42e".utf8))
        XCTAssertEqual(value.asInt, 42)
    }

    func testDecodesNegativeInteger() throws {
        let value = try BencodeDecoder.decode(Data("i-7e".utf8))
        XCTAssertEqual(value.asInt, -7)
    }

    func testDecodesString() throws {
        let value = try BencodeDecoder.decode(Data("4:spam".utf8))
        XCTAssertEqual(value.asString, "spam")
    }

    func testDecodesList() throws {
        let value = try BencodeDecoder.decode(Data("l4:spam4:eggse".utf8))
        XCTAssertEqual(value.asList?.compactMap(\.asString), ["spam", "eggs"])
    }

    func testDecodesDictionary() throws {
        let value = try BencodeDecoder.decode(Data("d3:cow3:moo4:spam4:eggse".utf8))
        XCTAssertEqual(value["cow"]?.asString, "moo")
        XCTAssertEqual(value["spam"]?.asString, "eggs")
    }

    func testDecodesNestedStructure() throws {
        // {"info": {"name": "x", "files": [{"length": 1}]}}
        let bytes = "d4:infod4:name1:x5:filesld6:lengthi1eeeee"
        let value = try BencodeDecoder.decode(Data(bytes.utf8))
        XCTAssertEqual(value["info"]?["name"]?.asString, "x")
        XCTAssertEqual(value["info"]?["files"]?.asList?.first?["length"]?.asInt, 1)
    }

    func testMalformedDataThrows() {
        XCTAssertThrowsError(try BencodeDecoder.decode(Data("not bencode".utf8)))
    }

    // MARK: - Torrent info

    func testReadsInfoForASingleFileTorrent() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let payload = dir.file("song.wav")
        try WavFixture.sine(frames: 5000).write(to: payload)
        let torrentURL = dir.file("song.torrent")

        try await TorrentService.createTorrent(
            target: payload, announceURLs: ["http://tracker.example/announce"],
            comment: "a comment", isPrivate: true, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )

        let metadata = try TorrentService.readInfo(torrentAt: torrentURL)
        XCTAssertEqual(metadata.name, "song.wav")
        XCTAssertTrue(metadata.isSingleFile)
        XCTAssertEqual(metadata.files.count, 1)
        XCTAssertEqual(metadata.totalSize, Int(try FileManager.default.attributesOfItem(atPath: payload.path)[.size] as! Int))
        XCTAssertEqual(metadata.pieceLength, 1 << 18)
        XCTAssertTrue(metadata.isPrivate)
        XCTAssertEqual(metadata.comment, "a comment")
        XCTAssertEqual(metadata.allTrackers, ["http://tracker.example/announce"])
        XCTAssertGreaterThan(metadata.pieceCount, 0)
    }

    func testReadsInfoForAMultiFileTorrent() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let releaseDir = dir.url.appendingPathComponent("MyRelease")
        try FileManager.default.createDirectory(at: releaseDir, withIntermediateDirectories: true)
        try WavFixture.sine(frames: 3000).write(to: releaseDir.appendingPathComponent("01.wav"))
        try WavFixture.sine(frames: 4000).write(to: releaseDir.appendingPathComponent("02.wav"))
        let torrentURL = dir.file("release.torrent")

        try await TorrentService.createTorrent(
            target: releaseDir, announceURLs: ["http://tracker.example/announce"],
            comment: nil, isPrivate: false, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )

        let metadata = try TorrentService.readInfo(torrentAt: torrentURL)
        XCTAssertEqual(metadata.name, "MyRelease")
        XCTAssertFalse(metadata.isSingleFile)
        XCTAssertEqual(Set(metadata.files.map(\.relativePath)), ["01.wav", "02.wav"])
    }

    // MARK: - Verification

    func testVerifyPassesWhenLocalFilesAreIntact() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let payload = dir.file("song.wav")
        try WavFixture.sine(frames: 5000).write(to: payload)
        let torrentURL = dir.file("song.torrent")
        try await TorrentService.createTorrent(
            target: payload, announceURLs: ["http://tracker.example/announce"],
            comment: nil, isPrivate: false, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )

        let result = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: dir.url, onLine: discardLog)

        XCTAssertTrue(result.isFullyValid)
        XCTAssertTrue(result.badPieceIndexes.isEmpty)
    }

    func testVerifyDetectsCorruption() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let payload = dir.file("song.wav")
        try WavFixture.sine(frames: 5000).write(to: payload)
        let torrentURL = dir.file("song.torrent")
        try await TorrentService.createTorrent(
            target: payload, announceURLs: ["http://tracker.example/announce"],
            comment: nil, isPrivate: false, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )

        var bytes = try Data(contentsOf: payload)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: payload)

        let result = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: dir.url, onLine: discardLog)

        XCTAssertFalse(result.isFullyValid)
        XCTAssertFalse(result.badPieceIndexes.isEmpty)
    }

    func testVerifyReportsMissingFile() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let payload = dir.file("song.wav")
        try WavFixture.sine(frames: 5000).write(to: payload)
        let torrentURL = dir.file("song.torrent")
        try await TorrentService.createTorrent(
            target: payload, announceURLs: ["http://tracker.example/announce"],
            comment: nil, isPrivate: false, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )

        let emptyDir = try TempDir()

        do {
            _ = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: emptyDir.url, onLine: discardLog)
            XCTFail("expected a missing-file error")
        } catch TorrentVerifyError.missingFile {
            // expected
        }
    }

    func testVerifyAcrossMultipleFilesDetectsCorruptionInEither() async throws {
        _ = try TestTools.require(.mktorrent)
        let dir = try TempDir()
        let releaseDir = dir.url.appendingPathComponent("MyRelease")
        try FileManager.default.createDirectory(at: releaseDir, withIntermediateDirectories: true)
        let file2 = releaseDir.appendingPathComponent("02.wav")
        try WavFixture.sine(frames: 3000).write(to: releaseDir.appendingPathComponent("01.wav"))
        try WavFixture.sine(frames: 4000).write(to: file2)
        let torrentURL = dir.file("release.torrent")
        try await TorrentService.createTorrent(
            target: releaseDir, announceURLs: ["http://tracker.example/announce"],
            comment: nil, isPrivate: false, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )

        let intact = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: dir.url, onLine: discardLog)
        XCTAssertTrue(intact.isFullyValid)

        var bytes = try Data(contentsOf: file2)
        bytes[bytes.count - 10] ^= 0xFF
        try bytes.write(to: file2)

        let corrupted = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: dir.url, onLine: discardLog)
        XCTAssertFalse(corrupted.isFullyValid)
    }
}
