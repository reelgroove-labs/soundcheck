import Foundation
import Accelerate

struct Mp3SourceDetectionResult {
    let fileName: String
    let cutoffHz: Double
    let nyquistHz: Double
    let likelyLossyTranscode: Bool
    let summary: String
}

enum Mp3SourceDetectorError: LocalizedError {
    case unreadableWav(String)

    var errorDescription: String? {
        switch self {
        case .unreadableWav(let msg): return msg
        }
    }
}

/// A lightweight, native reimplementation of the "MP3 source detection"
/// idea behind tools like auCDtect: lossy codecs apply a low-pass filter
/// (typically well below 22.05kHz on 44.1kHz audio) to save bits, so a
/// sharp spectral cutoff well under Nyquist is a strong tell that a WAV
/// or lossless file was actually transcoded from a lossy source.
///
/// This is a heuristic, not a proof — it can be fooled by genuinely
/// band-limited masters — so results are reported as a cutoff estimate
/// plus a verdict, not a hard true/false claim.
enum Mp3SourceDetector {

    static func detect(input: URL, onLine: @escaping LogSink) async throws -> Mp3SourceDetectionResult {
        var tempDir: URL?
        defer { if let tempDir { try? FileManager.default.removeItem(at: tempDir) } }
        let wavURL: URL
        if AudioFormat(fileExtension: input.pathExtension) == .wav {
            wavURL = input
        } else {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            tempDir = dir
            wavURL = try await AudioService.decodeToWav(input: input, outputDirectory: dir, onLine: onLine)
        }

        let pcm = try WavPCMReader.read(wavURL)
        await onLine("Analyzing spectrum of \(pcm.samples.count) samples at \(Int(pcm.sampleRate)) Hz...")

        let spectrum = try analyzeSpectrum(samples: pcm.samples, sampleRate: pcm.sampleRate)
        let cutoff = spectrum.cutoffHz
        let nyquist = pcm.sampleRate / 2
        let likelyLossy = spectrum.hasDistributedEnergy && cutoff < nyquist * 0.9

        let summary: String
        if !spectrum.hasDistributedEnergy {
            summary = "Inconclusive — the signal is too narrow-band to assess its source."
        } else if likelyLossy {
            summary = "Spectral energy drops sharply at ~\(Int(cutoff)) Hz (Nyquist is \(Int(nyquist)) Hz) — consistent with a lossy-encoded source."
        } else {
            summary = "Spectral content extends to ~\(Int(cutoff)) Hz, close to Nyquist (\(Int(nyquist)) Hz) — no clear lossy cutoff detected."
        }

        return Mp3SourceDetectionResult(
            fileName: input.lastPathComponent,
            cutoffHz: cutoff,
            nyquistHz: nyquist,
            likelyLossyTranscode: likelyLossy,
            summary: summary
        )
    }

    private static func analyzeSpectrum(
        samples: [Float], sampleRate: Double
    ) throws -> (cutoffHz: Double, hasDistributedEnergy: Bool) {
        let fftSize = 8192
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            throw Mp3SourceDetectorError.unreadableWav("Couldn't initialize FFT.")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        var averagedMagnitudes = [Float](repeating: 0, count: fftSize / 2)
        var blockCount = 0
        let maxBlocks = 60
        let stride = max(fftSize, samples.count / max(maxBlocks, 1))

        var offset = 0
        while offset + fftSize <= samples.count && blockCount < maxBlocks {
            try Task.checkCancellation()
            var windowed = [Float](repeating: 0, count: fftSize)
            samples.withUnsafeBufferPointer { buf in
                vDSP_vmul(buf.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
            }

            var realp = [Float](repeating: 0, count: fftSize / 2)
            var imagp = [Float](repeating: 0, count: fftSize / 2)
            var magnitudes = [Float](repeating: 0, count: fftSize / 2)

            realp.withUnsafeMutableBufferPointer { rp in
                imagp.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    windowed.withUnsafeBufferPointer { wp in
                        wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { complexPtr in
                            vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(fftSize / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
                }
            }

            vDSP_vadd(averagedMagnitudes, 1, magnitudes, 1, &averagedMagnitudes, 1, vDSP_Length(fftSize / 2))
            blockCount += 1
            offset += stride
        }

        guard blockCount > 0 else {
            throw Mp3SourceDetectorError.unreadableWav("File is too short to analyze.")
        }
        var divisor = Float(blockCount)
        vDSP_vsdiv(averagedMagnitudes, 1, &divisor, &averagedMagnitudes, 1, vDSP_Length(fftSize / 2))

        // Convert to dB relative to peak, then walk down from Nyquist to
        // find where energy first rises above the noise floor.
        var peak: Float = 0
        vDSP_maxv(averagedMagnitudes, 1, &peak, vDSP_Length(fftSize / 2))
        guard peak > 0 else { throw Mp3SourceDetectorError.unreadableWav("Not enough signal to assess the source.") }

        let floorRatio: Float = 0.0005 // ~ -33 dB relative to peak
        let threshold = peak * floorRatio

        let cutoffBin = averagedMagnitudes.indices.dropFirst().last {
            averagedMagnitudes[$0] > threshold
        } ?? 0

        // A single tone also falls sharply, but has no sustained spectral
        // content leading up to that edge. Look for activity across the
        // upper octave. Use a lower threshold here to count quieter harmonics.
        let octaveStart = cutoffBin / 2
        let octaveWidth = cutoffBin - octaveStart
        let bandCount = 4
        let supportThreshold = peak * 0.00002
        let activeBands = (0..<bandCount).filter { band in
            let start = octaveStart + octaveWidth * band / bandCount
            let end = octaveStart + octaveWidth * (band + 1) / bandCount
            return averagedMagnitudes[start..<end].contains { $0 > supportThreshold }
        }.count

        let cutoffHz = Double(cutoffBin) * sampleRate / Double(fftSize)
        return (cutoffHz, activeBands >= 3)
    }
}

/// Minimal PCM WAV reader: enough to pull mono/stereo 16-bit samples for
/// spectral analysis (averages channels down to mono).
enum WavPCMReader {
    struct Result {
        let samples: [Float]
        let sampleRate: Double
    }

    static func read(_ url: URL) throws -> Result {
        let data = try Data(contentsOf: url)
        guard data.count > 44, data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else {
            throw Mp3SourceDetectorError.unreadableWav("\(url.lastPathComponent) isn't a valid WAV file.")
        }

        var offset = 12
        var pcmFormat: UInt16?
        var sampleRate: UInt32 = 0
        var bitsPerSample: UInt16 = 16
        var channels: UInt16 = 2
        var dataRange: Range<Int>?

        while offset + 8 <= data.count {
            let chunkID = data[offset..<offset+4]
            // loadUnaligned: chunk headers sit at arbitrary byte offsets, and
            // plain `load(as:)` on an unaligned address is undefined behaviour.
            let chunkSize = Int(data[offset+4..<offset+8].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            let chunkStart = offset + 8

            if chunkID == Data("fmt ".utf8), chunkSize >= 16, chunkStart + 16 <= data.count {
                pcmFormat = data[chunkStart..<chunkStart+2].withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian
                if pcmFormat == 0xfffe, chunkSize >= 40, chunkSize <= data.count - chunkStart,
                   data[chunkStart+24..<chunkStart+40].elementsEqual([1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]) {
                    pcmFormat = 1
                }
                channels = data[chunkStart+2..<chunkStart+4].withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian
                sampleRate = data[chunkStart+4..<chunkStart+8].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
                bitsPerSample = data[chunkStart+14..<chunkStart+16].withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }.littleEndian
            } else if chunkID == Data("data".utf8) {
                guard chunkSize <= data.count - chunkStart else {
                    throw Mp3SourceDetectorError.unreadableWav("The WAV data chunk is truncated.")
                }
                dataRange = chunkStart..<(chunkStart + chunkSize)
            }

            offset = chunkStart + chunkSize + (chunkSize % 2)
        }

        guard let dataRange, pcmFormat == 1, bitsPerSample == 16, channels >= 1, sampleRate > 0,
              dataRange.count % (2 * Int(channels)) == 0 else {
            throw Mp3SourceDetectorError.unreadableWav("Only 16-bit PCM WAV is supported for spectral analysis.")
        }

        let pcmData = data[dataRange]
        let sampleCount = pcmData.count / 2 / Int(channels)
        var mono = [Float](repeating: 0, count: sampleCount)

        pcmData.withUnsafeBytes { raw in
            let int16Buf = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                if i % 4096 == 0, Task.isCancelled { break }
                var sum: Int32 = 0
                for c in 0..<Int(channels) {
                    sum += Int32(Int16(littleEndian: int16Buf[i * Int(channels) + c]))
                }
                mono[i] = Float(sum) / Float(channels) / 32768.0
            }
        }

        try Task.checkCancellation()
        return Result(samples: mono, sampleRate: Double(sampleRate))
    }
}
