import XCTest
@testable import SoundcheckCore

@MainActor
final class WavMaintenanceServiceTests: XCTestCase {

    /// shntool writes the repaired file into its *own* working directory
    /// unless told otherwise, and names it by appending a postfix. Both are
    /// pinned with flags, so the returned URL has to be the real one.
    func testFixSectorBoundaryReturnsTheFileItActuallyWrote() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("odd.wav")
        try WavFixture.sine(frames: 1000).write(to: wav) // not sector aligned

        let produced = try await WavMaintenanceService.fixSectorBoundary(
            input: wav, outputDirectory: nil, onLine: discardLog
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: produced.path),
                      "returned \(produced.lastPathComponent), which does not exist")
        XCTAssertEqual(produced.lastPathComponent, "odd-fixed.wav")
        XCTAssertEqual(produced.deletingLastPathComponent().path, dir.url.path,
                       "output landed outside the source directory")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the input should be left alone")
    }

    func testFixSectorBoundaryHonoursAnExplicitOutputDirectory() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let out = try TempDir()
        let wav = dir.file("odd.wav")
        try WavFixture.sine(frames: 1000).write(to: wav)

        let produced = try await WavMaintenanceService.fixSectorBoundary(
            input: wav, outputDirectory: out.url, onLine: discardLog
        )

        XCTAssertEqual(produced.deletingLastPathComponent().path, out.url.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: produced.path))
    }

    func testStripWritesANewFileAndLeavesTheOriginal() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("messy.wav")
        try WavFixture.withExtraChunk().write(to: wav)
        let original = try Data(contentsOf: wav)

        let produced = try await WavMaintenanceService.rewriteCanonicalHeader(
            input: wav, removeExtraChunks: true, onLine: discardLog
        )

        XCTAssertEqual(produced.lastPathComponent, "messy-stripped.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: produced.path))
        XCTAssertEqual(try Data(contentsOf: wav), original, "shntool strip never edits in place")
        XCTAssertLessThan(try Data(contentsOf: produced).count, original.count,
                          "the extra RIFF chunk should be gone")
    }

    /// shntool exits non-zero when a file simply needs no work. That is a skip,
    /// not a failure the user has to chase down.
    func testNothingToDoIsReportedAsASkip() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("clean.wav")
        try WavFixture.sine().write(to: wav) // already canonical, no extra chunks

        do {
            _ = try await WavMaintenanceService.rewriteCanonicalHeader(
                input: wav, removeExtraChunks: true, onLine: discardLog
            )
            XCTFail("expected a skip for a file that needs no stripping")
        } catch AudioServiceError.alreadyExists {
            // expected — AppState maps this to a 'skipped' status
        }
    }

    /// .flac is allowed for fix (shntool decodes it via its format module) —
    /// use a format shntool genuinely can't read to test the rejection.
    func testUnsupportedFormatIsRejected() async throws {
        let dir = try TempDir()
        let mp3 = dir.file("song.mp3")
        try Data("x".utf8).write(to: mp3)

        do {
            _ = try await WavMaintenanceService.fixSectorBoundary(
                input: mp3, outputDirectory: nil, onLine: discardLog
            )
            XCTFail("expected an unreadable-format error")
        } catch WavMaintenanceError.unreadableFormat {
            // expected
        }
    }

    /// The broadened case this guards: fixing sector boundary issues in an
    /// .ape source, which shntool decodes via `mac` and writes out as a
    /// plain -fixed.wav (it never re-encodes back to the source format).
    func testFixSectorBoundaryAcceptsApeInputAndProducesWav() async throws {
        _ = try TestTools.require(.shntool)
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("odd.wav")
        try WavFixture.sine(frames: 1000).write(to: wav)
        let ape = try await AudioService.encode(input: wav, target: .ape(mode: .fast), outputDirectory: dir.url, onLine: discardLog)

        let produced = try await WavMaintenanceService.fixSectorBoundary(input: ape, outputDirectory: nil, onLine: discardLog)

        XCTAssertEqual(produced.lastPathComponent, "odd-fixed.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: produced.path))
    }
}

@MainActor
final class SectorBoundaryCheckTests: XCTestCase {

    func testReportsMisalignedFile() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("odd.wav")
        try WavFixture.sine(frames: 1000).write(to: wav) // not a multiple of 588

        let report = try await WavMaintenanceService.checkSectorBoundary(input: wav)

        XCTAssertTrue(report.cdQuality)
        XCTAssertFalse(report.cutOnSectorBoundary)
        XCTAssertNotNil(report.misalignmentBytes)
    }

    func testReportsAlignedFile() async throws {
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("aligned.wav")
        try WavFixture.sine(frames: 588 * 2).write(to: wav) // exactly 2 CD sectors

        let report = try await WavMaintenanceService.checkSectorBoundary(input: wav)

        XCTAssertTrue(report.cdQuality)
        XCTAssertTrue(report.cutOnSectorBoundary)
    }

    /// shntool's `info` reads .ape through its own "ape format module" (which
    /// shells out to `mac`), so the check works without us writing an
    /// APE-specific reader.
    func testWorksOnApeFilesToo() async throws {
        _ = try TestTools.require(.shntool)
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("odd.wav")
        try WavFixture.sine(frames: 1000).write(to: wav)
        let ape = try await AudioService.encode(input: wav, target: .ape(mode: .fast), outputDirectory: dir.url, onLine: discardLog)

        let report = try await WavMaintenanceService.checkSectorBoundary(input: ape)

        XCTAssertTrue(report.cdQuality)
        XCTAssertFalse(report.cutOnSectorBoundary)
    }

    func testRejectsUnsupportedFormat() async throws {
        let dir = try TempDir()
        let mp3 = dir.file("song.mp3")
        try Data("x".utf8).write(to: mp3)

        do {
            _ = try await WavMaintenanceService.checkSectorBoundary(input: mp3)
            XCTFail("expected an unreadable-format error")
        } catch WavMaintenanceError.unreadableFormat {
            // expected
        }
    }
}
