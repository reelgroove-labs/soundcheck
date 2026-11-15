import XCTest
@testable import SoundcheckCore

@MainActor
final class ChecksumServiceTests: XCTestCase {

    private func makeFlac(in dir: TempDir, named name: String = "song") async throws -> URL {
        let wav = dir.file("\(name).wav")
        try WavFixture.sine().write(to: wav)
        return try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )
    }

    func testCreateAndVerifyRoundTripsForEveryFormat() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let flac = try await makeFlac(in: dir)

        for format in ChecksumFormat.allCases {
            let out = dir.file("sum.\(format.fileExtension)")
            try await ChecksumService.create(format: format, files: [flac], outputURL: out, onLine: discardLog)

            let results = try await ChecksumService.verify(checksumFile: out, onLine: discardLog)
            XCTAssertEqual(results.count, 1, "\(format.rawValue): expected one entry")
            XCTAssertTrue(results[0].matches, "\(format.rawValue): freshly written checksum did not verify")
        }
    }

    func testVerifyCatchesATamperedFile() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let flac = try await makeFlac(in: dir)
        let out = dir.file("sum.md5")
        try await ChecksumService.create(format: .md5, files: [flac], outputURL: out, onLine: discardLog)

        var bytes = try Data(contentsOf: flac)
        bytes[bytes.count - 1] ^= 0xFF
        try bytes.write(to: flac)

        let results = try await ChecksumService.verify(checksumFile: out, onLine: discardLog)
        XCTAssertFalse(results[0].matches)
    }

    func testVerifyReportsMissingFiles() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let flac = try await makeFlac(in: dir)
        let out = dir.file("sum.md5")
        try await ChecksumService.create(format: .md5, files: [flac], outputURL: out, onLine: discardLog)
        try FileManager.default.removeItem(at: flac)

        let results = try await ChecksumService.verify(checksumFile: out, onLine: discardLog)
        XCTAssertEqual(results.count, 1)
        XCTAssertNil(results[0].actual)
        XCTAssertFalse(results[0].matches)
    }

    /// FFP/CFP/ST5 hash the decoded PCM, so the same audio in two different
    /// lossless containers has to fingerprint identically. That property is
    /// the entire reason those formats exist.
    func testAudioFingerprintIgnoresTheContainer() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)

        let low = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 0), outputDirectory: dir.url, onLine: discardLog
        )
        let ffpLow = dir.file("low.ffp")
        try await ChecksumService.create(format: .ffp, files: [low], outputURL: ffpLow, onLine: discardLog)

        // Same audio, different compression level: different bytes on disk.
        let other = try TempDir()
        let high = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 8), outputDirectory: other.url, onLine: discardLog
        )
        let ffpHigh = other.file("high.ffp")
        try await ChecksumService.create(format: .ffp, files: [high], outputURL: ffpHigh, onLine: discardLog)

        XCTAssertNotEqual(try Data(contentsOf: low), try Data(contentsOf: high),
                          "the two encodes should differ on disk for this test to mean anything")

        func hash(_ url: URL) throws -> String {
            let line = try String(contentsOf: url, encoding: .utf8)
                .split(separator: "\n").first ?? ""
            return line.contains(":") ? String(line.split(separator: ":").last ?? "") : String(line.split(separator: " ").first ?? "")
        }
        XCTAssertEqual(try hash(ffpLow), try hash(ffpHigh),
                       "identical audio must fingerprint identically regardless of encoding")
    }

    /// The strongest form of the fingerprint promise: the same audio stored
    /// as FLAC and as APE — entirely different codecs — hashes identically.
    func testFlacAndApeOfTheSameAudioFingerprintIdentically() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.mac)
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)

        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 8), outputDirectory: dir.url, onLine: discardLog
        )
        let ape = try await AudioService.encode(
            input: wav, target: .ape(mode: .high), outputDirectory: dir.url, onLine: discardLog
        )
        let ffp = dir.file("song.ffp")
        let cfp = dir.file("song.cfp")
        try await ChecksumService.create(format: .ffp, files: [flac], outputURL: ffp, onLine: discardLog)
        try await ChecksumService.create(format: .cfp, files: [ape], outputURL: cfp, onLine: discardLog)

        func hash(_ url: URL) throws -> String {
            let line = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").first ?? ""
            return line.contains(":") ? String(line.split(separator: ":").last ?? "") : String(line.split(separator: " ").first ?? "")
        }
        XCTAssertFalse(try hash(ffp).isEmpty)
        XCTAssertEqual(try hash(ffp), try hash(cfp), "flac and ape of identical audio must fingerprint the same")

        let results = try await ChecksumService.verify(checksumFile: cfp, onLine: discardLog)
        XCTAssertTrue(results.first?.matches == true)
    }

    func testSfvUsesItsOwnLineFormat() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let flac = try await makeFlac(in: dir)
        let out = dir.file("sum.sfv")
        try await ChecksumService.create(format: .sfv, files: [flac], outputURL: out, onLine: discardLog)

        let text = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(";"), "sfv files start with a comment header")
        let entry = text.split(separator: "\n").last ?? ""
        XCTAssertTrue(entry.hasPrefix("song.flac "), "sfv is 'filename CRC32', got: \(entry)")
    }

    func testFilenamesWithSpacesSurviveTheRoundTrip() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let flac = try await makeFlac(in: dir, named: "a track with spaces")

        for format in [ChecksumFormat.md5, .sfv] {
            let out = dir.file("sum.\(format.fileExtension)")
            try await ChecksumService.create(format: format, files: [flac], outputURL: out, onLine: discardLog)
            let results = try await ChecksumService.verify(checksumFile: out, onLine: discardLog)
            XCTAssertEqual(results.first?.fileName, "a track with spaces.flac", "\(format.rawValue) mangled the name")
            XCTAssertTrue(results.first?.matches == true, "\(format.rawValue) failed to verify")
        }
    }

    func testEmptyFileListIsRejected() async throws {
        let dir = try TempDir()
        do {
            try await ChecksumService.create(format: .md5, files: [], outputURL: dir.file("sum.md5"), onLine: discardLog)
            XCTFail("expected an error for an empty file list")
        } catch ChecksumServiceError.noFiles {
            // expected
        }
    }
}
