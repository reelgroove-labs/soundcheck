import XCTest
@testable import SoundcheckCore

@MainActor
final class Mp3SourceDetectorTests: XCTestCase {

    func testWavReaderHandlesAnUnalignedDataChunk() throws {
        let dir = try TempDir()
        let wav = dir.file("odd-offset.wav")
        // The LIST chunk pushes `data` off a four-byte boundary.
        try WavFixture.withExtraChunk(frames: 2048).write(to: wav)

        let pcm = try WavPCMReader.read(wav)
        XCTAssertEqual(pcm.sampleRate, 44100)
        XCTAssertEqual(pcm.samples.count, 2048)
        XCTAssertTrue(pcm.samples.allSatisfy { $0 >= -1 && $0 <= 1 })
    }

    func testRejectsSomethingThatIsNotAWav() throws {
        let dir = try TempDir()
        let bogus = dir.file("nope.wav")
        try Data(repeating: 0, count: 200).write(to: bogus)

        XCTAssertThrowsError(try WavPCMReader.read(bogus))
    }

    func testPurePcmTonesAreInconclusive() async throws {
        let dir = try TempDir()
        for hz in [440.0, 16_000.0, 21_200.0] {
            let wav = dir.file("tone-\(Int(hz)).wav")
            try WavFixture.pureTone(hz: hz, frames: 44100).write(to: wav)

            let result = try await Mp3SourceDetector.detect(input: wav, onLine: discardLog)
            XCTAssertFalse(result.likelyLossyTranscode, "Pure \(hz) Hz tone flagged as lossy")
            XCTAssertTrue(result.summary.contains("Inconclusive"), result.summary)
        }
    }

    /// Full-spectrum noise keeps energy up to Nyquist, which is what the
    /// detector reads as "not a lossy source".
    func testNoiseIsNotFlaggedAsLossy() async throws {
        let dir = try TempDir()
        let wav = dir.file("noise.wav")
        try WavFixture.noise(frames: 200_000).write(to: wav)

        let result = try await Mp3SourceDetector.detect(input: wav, onLine: discardLog)
        XCTAssertEqual(result.nyquistHz, 22050)
        XCTAssertFalse(result.likelyLossyTranscode,
                       "white noise reads as band-limited; cutoff was \(result.cutoffHz) Hz")
        XCTAssertGreaterThan(result.cutoffHz, result.nyquistHz * 0.9)
    }

    /// A real MP3 transcode of harmonically rich material: lame low-passes it
    /// around 16kHz, which is the signature the detector exists to find.
    func testDetectsALossyTranscode() async throws {
        _ = try TestTools.require(.lame)
        let dir = try TempDir()
        let wav = dir.file("rich.wav")
        try WavFixture.harmonicallyRich(frames: 200_000).write(to: wav)

        let mp3 = try await AudioService.encode(
            input: wav, target: .mp3(quality: .cbr128), outputDirectory: dir.url, onLine: discardLog
        )

        let result = try await Mp3SourceDetector.detect(input: mp3, onLine: discardLog)
        XCTAssertTrue(result.likelyLossyTranscode,
                      "a 128kbps mp3 should read as lossy; cutoff was \(result.cutoffHz) Hz")
        XCTAssertLessThan(result.cutoffHz, result.nyquistHz * 0.9)
    }

    /// The same material, untouched, must not be flagged — otherwise the
    /// detector would just be reporting "this file has a high frequency".
    func testTheSameMaterialLosslessIsNotFlagged() async throws {
        let dir = try TempDir()
        let wav = dir.file("rich.wav")
        try WavFixture.harmonicallyRich(frames: 200_000).write(to: wav)

        let result = try await Mp3SourceDetector.detect(input: wav, onLine: discardLog)
        XCTAssertFalse(result.likelyLossyTranscode,
                       "lossless source flagged as lossy; cutoff was \(result.cutoffHz) Hz")
    }

    func testTooShortToAnalyseIsReported() async throws {
        let dir = try TempDir()
        let wav = dir.file("tiny.wav")
        try WavFixture.sine(frames: 100).write(to: wav)

        do {
            _ = try await Mp3SourceDetector.detect(input: wav, onLine: discardLog)
            XCTFail("expected a too-short error")
        } catch is Mp3SourceDetectorError {
            // expected
        }
    }
}
