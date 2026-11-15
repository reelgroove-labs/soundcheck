import XCTest
@testable import SoundcheckCore

@MainActor
final class AudioServiceTests: XCTestCase {

    func testEncodesWavToFlacAndVerifiesIt() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)

        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 8), outputDirectory: dir.url, onLine: discardLog
        )

        XCTAssertEqual(flac.lastPathComponent, "song.flac")
        XCTAssertTrue(FileManager.default.fileExists(atPath: flac.path))
        let ok = try await AudioService.testIntegrity(input: flac, onLine: discardLog)
        XCTAssertTrue(ok, "a freshly encoded flac should pass its own integrity check")
    }

    func testIntegrityCheckFailsOnACorruptedFlac() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 8), outputDirectory: dir.url, onLine: discardLog
        )

        var bytes = try Data(contentsOf: flac)
        for i in (bytes.count / 3)..<(bytes.count - 8) { bytes[i] ^= 0xFF }
        try bytes.write(to: flac)

        let ok = (try? await AudioService.testIntegrity(input: flac, onLine: discardLog)) ?? true
        XCTAssertFalse(ok, "a mangled flac must not pass the integrity check")
    }

    /// Encoding to a format that needs an intermediate WAV must not touch a
    /// WAV the user already keeps next to the source, nor leave one behind.
    func testEncodingToMp3LeavesNeighbouringWavAlone() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.lame)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )
        let untouched = try Data(contentsOf: wav)

        _ = try await AudioService.encode(
            input: flac, target: .mp3(quality: .vbrStandard), outputDirectory: dir.url, onLine: discardLog
        )

        XCTAssertEqual(try Data(contentsOf: wav), untouched, "the user's own wav was overwritten")
        XCTAssertEqual(try dir.contents(), ["song.wav", "song.flac", "song.mp3"],
                       "an intermediate wav was left behind")
    }

    /// The same guarantee for re-encoding, which also used to delete the file.
    func testReencodeFlacLeavesNeighbouringWavAlone() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 0), outputDirectory: dir.url, onLine: discardLog
        )
        let untouched = try Data(contentsOf: wav)
        let before = try Data(contentsOf: flac)

        let result = try await AudioService.reencodeFlac(input: flac, compressionLevel: 8, onLine: discardLog)

        XCTAssertEqual(result.lastPathComponent, "song.flac")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the user's wav was deleted")
        XCTAssertEqual(try Data(contentsOf: wav), untouched, "the user's wav was overwritten")
        XCTAssertEqual(try Data(contentsOf: flac), before, "the original flac must stay intact")
        XCTAssertNotEqual(try Data(contentsOf: result), before, "the copy should have been re-encoded")
        XCTAssertEqual(try dir.contents(), ["song.wav", "song.flac", "Soundcheck Output"])
    }

    func testDecodeRoundTripsBackToWav() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )

        let out = try TempDir()
        let decoded = try await AudioService.decodeToWav(input: flac, outputDirectory: out.url, onLine: discardLog)

        XCTAssertEqual(decoded.lastPathComponent, "song.wav")
        // FLAC is lossless, so the PCM has to come back bit-for-bit.
        let original = try WavPCMReader.read(wav)
        let roundTripped = try WavPCMReader.read(decoded)
        XCTAssertEqual(original.samples, roundTripped.samples)
        XCTAssertEqual(original.sampleRate, roundTripped.sampleRate)
    }

    func testOverwriteDisabledReportsAlreadyExists() async throws {
        _ = try TestTools.require(.flac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        _ = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 0), outputDirectory: dir.url, onLine: discardLog
        )

        do {
            _ = try await AudioService.encode(
                input: wav, target: .flac(compressionLevel: 0), outputDirectory: dir.url,
                overwriteExisting: false, onLine: discardLog
            )
            XCTFail("expected the existing output to be reported, not overwritten")
        } catch AudioServiceError.alreadyExists {
            // expected
        }
    }

    func testPropertiesReadsStreamInfo() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.metaflac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )

        let properties = try await AudioService.properties(of: flac)
        XCTAssertTrue(properties.contains("STREAMINFO"))
        XCTAssertTrue(properties.contains("sample_rate: 44100"))
    }

    /// Used to fall through to the generic "no detailed reader available"
    /// case and just report file size — shntool's `info` reads .ape through
    /// its own format module (shelling out to `mac`), same as it does WAV.
    func testPropertiesReadsRealApeInfoNotJustFileSize() async throws {
        _ = try TestTools.require(.mac)
        _ = try TestTools.require(.shntool)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let ape = try await AudioService.encode(
            input: wav, target: .ape(mode: .fast), outputDirectory: dir.url, onLine: discardLog
        )

        let properties = try await AudioService.properties(of: ape)
        XCTAssertTrue(properties.contains("Samples/sec:"))
        XCTAssertTrue(properties.contains("44100"))
        XCTAssertFalse(properties.contains("no detailed reader available"))
    }

    // MARK: - APE (Monkey's Audio)

    func testEveryApeModeEncodesAndVerifies() async throws {
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)

        for mode in ApeMode.allCases {
            let out = try TempDir()
            let ape = try await AudioService.encode(
                input: wav, target: .ape(mode: mode), outputDirectory: out.url, onLine: discardLog
            )
            XCTAssertEqual(ape.lastPathComponent, "song.ape", "\(mode.label)")
            let ok = try await AudioService.testIntegrity(input: ape, onLine: discardLog)
            XCTAssertTrue(ok, "\(mode.label): a fresh ape failed its own verify")
        }
    }

    func testApeRoundTripsBitExact() async throws {
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let ape = try await AudioService.encode(
            input: wav, target: .ape(mode: .extraHigh), outputDirectory: dir.url, onLine: discardLog
        )

        let out = try TempDir()
        let decoded = try await AudioService.decodeToWav(input: ape, outputDirectory: out.url, onLine: discardLog)

        XCTAssertEqual(try WavPCMReader.read(decoded).samples, try WavPCMReader.read(wav).samples)
    }

    func testIntegrityCheckFailsOnACorruptedApe() async throws {
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let ape = try await AudioService.encode(
            input: wav, target: .ape(mode: .normal), outputDirectory: dir.url, onLine: discardLog
        )

        var bytes = try Data(contentsOf: ape)
        for i in (bytes.count / 3)..<(bytes.count - 8) { bytes[i] ^= 0xFF }
        try bytes.write(to: ape)

        let ok = (try? await AudioService.testIntegrity(input: ape, onLine: discardLog)) ?? true
        XCTAssertFalse(ok, "a mangled ape must not pass verification")
    }

    /// FLAC → APE goes through an intermediate WAV, the path that used to
    /// overwrite a WAV the user kept beside the source.
    func testFlacToApeLeavesNeighbouringWavAlone() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let flac = try await AudioService.encode(
            input: wav, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )
        let untouched = try Data(contentsOf: wav)

        _ = try await AudioService.encode(
            input: flac, target: .ape(mode: .high), outputDirectory: dir.url, onLine: discardLog
        )

        XCTAssertEqual(try Data(contentsOf: wav), untouched, "the user's own wav was overwritten")
        XCTAssertEqual(try dir.contents(), ["song.wav", "song.flac", "song.ape"])
    }

    /// APE → FLAC used to hand the .ape file straight to the flac encoder,
    /// which can't read it (only .ape and .mp3 targets pre-decoded non-WAV
    /// input). Same neighbouring-wav guarantee as the other conversions.
    func testApeToFlacDecodesFirstAndLeavesNeighbouringWavAlone() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.mac)
        let dir = try TempDir()
        let wav = dir.file("song.wav")
        try WavFixture.sine().write(to: wav)
        let ape = try await AudioService.encode(
            input: wav, target: .ape(mode: .high), outputDirectory: dir.url, onLine: discardLog
        )
        let untouched = try Data(contentsOf: wav)

        let flac = try await AudioService.encode(
            input: ape, target: .flac(compressionLevel: 5), outputDirectory: dir.url, onLine: discardLog
        )

        XCTAssertEqual(flac.lastPathComponent, "song.flac")
        let ok = try await AudioService.testIntegrity(input: flac, onLine: discardLog)
        XCTAssertTrue(ok, "a freshly converted flac should pass its own integrity check")
        XCTAssertEqual(try Data(contentsOf: wav), untouched, "the user's own wav was overwritten")
        XCTAssertEqual(try dir.contents(), ["song.wav", "song.ape", "song.flac"],
                       "an intermediate wav was left behind")
    }

    func testUnsupportedSourceFormatIsReported() async throws {
        let dir = try TempDir()
        let bogus = dir.file("track.xyz")
        try Data("not audio".utf8).write(to: bogus)

        do {
            _ = try await AudioService.decodeToWav(input: bogus, outputDirectory: dir.url, onLine: discardLog)
            XCTFail("expected an unsupported-format error")
        } catch AudioServiceError.unsupportedFormat {
            // expected
        }
    }
}
