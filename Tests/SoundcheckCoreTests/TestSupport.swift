import XCTest
import Foundation
@testable import SoundcheckCore

/// Most of these tests drive the real Homebrew binaries rather than stubs —
/// the argument strings are the thing most likely to be wrong, and a stub
/// would happily agree with whatever we assumed. Where a tool isn't installed
/// the test skips instead of failing.
enum TestTools {
    static func require(_ tool: ExternalTool) throws -> String {
        guard let path = ToolLocator.shared.path(for: tool) else {
            throw XCTSkip("\(tool.rawValue) is not installed (\(ToolLocator.shared.installHint(for: tool)))")
        }
        return path
    }
}

/// A scratch directory that cleans itself up.
final class TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("soundcheck-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    func contents() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: url.path))
    }
}

enum WavFixture {
    /// 16-bit stereo 44.1kHz PCM. `frames` deliberately defaults to a value
    /// that is *not* a multiple of 588 (one CD sector), so shntool has work.
    static func sine(frames: Int = 1000) -> Data {
        build(frames: frames, extraChunk: false) { i in
            Int16(20000 * sin(Double(i) / 20))
        }
    }

    static func pureTone(hz: Double, frames: Int) -> Data {
        build(frames: frames, extraChunk: false) { i in
            Int16((3000 * sin(2 * .pi * hz * Double(i) / 44100)).rounded())
        }
    }

    /// Full-spectrum noise, for the lossy-source detector: a real lossless
    /// master keeps energy right up to Nyquist.
    static func noise(frames: Int) -> Data {
        var seed: UInt64 = 0x2545F4914F6CDD1D
        return build(frames: frames, extraChunk: false) { _ in
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int16(truncatingIfNeeded: Int(seed & 0xFFFF))
        }
    }

    /// A square wave: harmonics all the way up, which is the kind of content a
    /// lossy encoder visibly low-passes. (White noise is a poor probe here —
    /// lame leaves it near-full-band, so it can't show the cliff.)
    static func harmonicallyRich(frames: Int) -> Data {
        build(frames: frames, extraChunk: false) { i in
            (i / 50) % 2 == 0 ? 15000 : -15000
        }
    }

    /// Carries a LIST chunk, which gives `shntool strip` something to remove
    /// and pushes the `data` chunk to an unaligned offset.
    static func withExtraChunk(frames: Int = 1000) -> Data {
        build(frames: frames, extraChunk: true) { i in
            Int16(20000 * sin(Double(i) / 20))
        }
    }

    private static func build(frames: Int, extraChunk: Bool, sample: (Int) -> Int16) -> Data {
        var body = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { body.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { body.append(contentsOf: $0) } }

        body.append(contentsOf: Array("WAVE".utf8))
        body.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1); u16(2); u32(44100); u32(176400); u16(4); u16(16)
        if extraChunk {
            body.append(contentsOf: Array("LIST".utf8)); u32(4)
            body.append(contentsOf: Array("INFO".utf8))
        }
        body.append(contentsOf: Array("data".utf8)); u32(UInt32(frames * 4))
        for i in 0..<frames {
            let s = sample(i)
            u16(UInt16(bitPattern: s)); u16(UInt16(bitPattern: s))
        }

        var out = Data()
        out.append(contentsOf: Array("RIFF".utf8))
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(body)
        return out
    }
}

/// Swallows the streamed log lines the services emit.
@MainActor let discardLog: LogSink = { _ in }
