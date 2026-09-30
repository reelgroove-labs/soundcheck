import XCTest
@testable import SoundcheckCore

/// A manual-QA-style walkthrough of a realistic release-prep session,
/// chaining the same service calls the UI buttons trigger, with real audio
/// files and real Homebrew binaries — as close as possible to a hands-on
/// click-through without literally driving the SwiftUI window (no
/// Accessibility permission available on this machine to do that).
@MainActor
final class EndToEndJourneyTests: XCTestCase {

    func testFullReleasePrepJourney() async throws {
        _ = try TestTools.require(.flac)
        _ = try TestTools.require(.mac)
        _ = try TestTools.require(.lame)
        _ = try TestTools.require(.shntool)
        _ = try TestTools.require(.mktorrent)

        let releaseDir = try TempDir()
        print("\n=== STEP 1: two tracks added to the file list (drag & drop equivalent) ===")
        let track1 = releaseDir.file("01 - Intro.wav")
        let track2 = releaseDir.file("02 - Song.wav")
        try WavFixture.harmonicallyRich(frames: 20000).write(to: track1)
        try WavFixture.harmonicallyRich(frames: 30000).write(to: track2)
        print("  wrote \(track1.lastPathComponent), \(track2.lastPathComponent)")

        print("\n=== STEP 2: Check Sector Boundary (before touching anything) ===")
        for track in [track1, track2] {
            let report = try await WavMaintenanceService.checkSectorBoundary(input: track)
            print("  \(track.lastPathComponent): \(report.summary)")
            XCTAssertFalse(report.cutOnSectorBoundary, "20000/30000-frame fixtures are deliberately misaligned")
        }

        print("\n=== STEP 3: Fix Sector Boundary on both ===")
        var fixed: [URL] = []
        for track in [track1, track2] {
            let out = try await WavMaintenanceService.fixSectorBoundary(input: track, outputDirectory: nil, onLine: discardLog)
            print("  \(track.lastPathComponent) → \(out.lastPathComponent)")
            fixed.append(out)
        }

        print("\n=== STEP 4: Encode both fixed WAVs to FLAC (level 8) ===")
        var flacs: [URL] = []
        for track in fixed {
            let out = try await AudioService.encode(input: track, target: .flac(compressionLevel: 8), outputDirectory: releaseDir.url, onLine: discardLog)
            print("  \(track.lastPathComponent) → \(out.lastPathComponent)")
            flacs.append(out)
        }

        print("\n=== STEP 5: Test Integrity on the FLACs ===")
        for flac in flacs {
            let ok = try await AudioService.testIntegrity(input: flac, onLine: discardLog)
            print("  \(flac.lastPathComponent): \(ok ? "OK" : "FAILED")")
            XCTAssertTrue(ok)
        }

        print("\n=== STEP 6: Show Properties on a FLAC ===")
        let props = try await AudioService.properties(of: flacs[0])
        print("  " + props.split(separator: "\n").prefix(3).joined(separator: "\n  "))
        XCTAssertTrue(props.contains("sample_rate: 44100"))

        print("\n=== STEP 7: Detect MP3 Source on the FLACs (should read as lossless) ===")
        for flac in flacs {
            let result = try await Mp3SourceDetector.detect(input: flac, onLine: discardLog)
            print("  \(flac.lastPathComponent): \(result.summary)")
        }

        print("\n=== STEP 8: Create MD5 checksum file for the FLACs ===")
        let md5URL = releaseDir.file("checksum.md5")
        try await ChecksumService.create(format: .md5, files: flacs, outputURL: md5URL, onLine: discardLog)
        print("  wrote \(md5URL.lastPathComponent):")
        print("  " + (try String(contentsOf: md5URL, encoding: .utf8)).split(separator: "\n").joined(separator: "\n  "))

        print("\n=== STEP 9: Verify that checksum file ===")
        let verifyResults = try await ChecksumService.verify(checksumFile: md5URL, onLine: discardLog)
        for r in verifyResults { print("  \(r.fileName): \(r.matches ? "OK" : "MISMATCH")") }
        XCTAssertTrue(verifyResults.allSatisfy(\.matches))

        print("\n=== STEP 10: Re-encode one FLAC to APE (VBR-style 'direct conversion') ===")
        let ape = try await AudioService.encode(input: flacs[0], target: .ape(mode: .extraHigh), outputDirectory: releaseDir.url, onLine: discardLog)
        print("  \(flacs[0].lastPathComponent) → \(ape.lastPathComponent) (via the FLAC-decode-first fix from item 1)")

        print("\n=== STEP 11: Encode a FLAC to MP3 (V0) ===")
        let mp3 = try await AudioService.encode(input: flacs[0], target: .mp3(quality: .vbrHigh), outputDirectory: releaseDir.url, onLine: discardLog)
        print("  \(flacs[0].lastPathComponent) → \(mp3.lastPathComponent)")

        print("\n=== STEP 12: Create a torrent for the whole release folder ===")
        // mktorrent needs a clean dir without the wav/checksum noise skewing the listing — torrent just the two flacs' folder view.
        let torrentDir = releaseDir.url.appendingPathComponent("ForTorrent")
        try FileManager.default.createDirectory(at: torrentDir, withIntermediateDirectories: true)
        for flac in flacs {
            try FileManager.default.copyItem(at: flac, to: torrentDir.appendingPathComponent(flac.lastPathComponent))
        }
        let torrentURL = releaseDir.file("release.torrent")
        try await TorrentService.createTorrent(
            target: torrentDir, announceURLs: ["http://tracker.example/announce"],
            comment: "Test release", isPrivate: true, name: nil, pieceLengthExponent: 18,
            outputURL: torrentURL, onLine: discardLog
        )
        print("  wrote \(torrentURL.lastPathComponent)")

        print("\n=== STEP 13: Torrent Info ===")
        let info = try TorrentService.readInfo(torrentAt: torrentURL)
        print("  name: \(info.name), files: \(info.files.count), pieces: \(info.pieceCount), private: \(info.isPrivate)")
        XCTAssertEqual(info.files.count, 2)

        print("\n=== STEP 14: Verify Against Torrent (should pass, nothing touched) ===")
        let verify1 = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: releaseDir.url, onLine: discardLog)
        print("  \(verify1.isFullyValid ? "ALL PIECES OK" : "\(verify1.badPieceIndexes.count) BAD PIECES") (\(info.pieceCount) total)")
        XCTAssertTrue(verify1.isFullyValid)

        print("\n=== STEP 15: Corrupt one file, verify again (should now catch it) ===")
        let victim = torrentDir.appendingPathComponent(flacs[0].lastPathComponent)
        var bytes = try Data(contentsOf: victim)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: victim)
        let verify2 = try await TorrentService.verifyLocalFiles(torrentAt: torrentURL, baseDirectory: releaseDir.url, onLine: discardLog)
        print("  \(verify2.isFullyValid ? "ALL PIECES OK (unexpected!)" : "\(verify2.badPieceIndexes.count) BAD PIECES (correctly caught)")")
        XCTAssertFalse(verify2.isFullyValid)

        print("\n=== JOURNEY COMPLETE — all 15 steps ran against real files with real tools ===\n")
    }
}
