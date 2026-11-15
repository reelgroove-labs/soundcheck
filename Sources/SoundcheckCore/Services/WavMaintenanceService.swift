import Foundation

enum WavMaintenanceError: LocalizedError {
    case unreadableFormat(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFormat(let msg): return msg
        }
    }
}

struct SectorBoundaryReport {
    let cdQuality: Bool
    let cutOnSectorBoundary: Bool
    let misalignmentBytes: Int?

    var summary: String {
        guard cdQuality else { return "Not CD-quality audio (needs 44.1kHz/16-bit/stereo) — sector alignment doesn't apply." }
        if cutOnSectorBoundary { return "Already cut on a sector boundary." }
        if let misalignmentBytes { return "Not cut on a sector boundary — misaligned by \(misalignmentBytes) bytes." }
        return "Not cut on a sector boundary."
    }
}

/// Wraps shntool's `fix` and `strip` modes for the WAV maintenance
/// features TLH offers: sector-boundary fixing and RIFF chunk cleanup.
///
/// Neither mode edits in place — shntool always writes a new file whose name
/// is the input's base name plus a postfix. `fix` additionally defaults to
/// writing into shntool's *working directory* rather than next to the input,
/// so both `-d` and `-z` are always passed and the returned URL is the file
/// shntool actually produced.
enum WavMaintenanceService {

    /// shntool decodes non-WAV input through its own format modules (`mac`
    /// for .ape, `flac` for .flac — same as checkSectorBoundary below), so
    /// this isn't WAV-only despite the type's name. The output is *always* a
    /// .wav regardless of the input's compression — shntool's fix mode never
    /// re-encodes back to the source format, confirmed empirically (an .ape
    /// or .flac input still produces a plain -fixed.wav) — so callers
    /// shouldn't assume the output extension matches the input's.
    static func fixSectorBoundary(input: URL, outputDirectory: URL?, onLine: @escaping LogSink) async throws -> URL {
        try await runShntool(
            mode: "fix",
            postfix: "-fixed",
            extraArguments: [],
            input: input,
            allowedFormats: [.wav, .ape, .flac],
            outputExtension: "wav",
            outputDirectory: outputDirectory,
            onLine: onLine
        )
    }

    /// Strips extraneous RIFF chunks and rewrites the WAVE header in canonical
    /// form, into a new `<name>-stripped.wav` beside the input.
    static func rewriteCanonicalHeader(
        input: URL,
        removeExtraChunks: Bool,
        outputDirectory: URL? = nil,
        onLine: @escaping LogSink
    ) async throws -> URL {
        try await runShntool(
            mode: "strip",
            postfix: "-stripped",
            extraArguments: removeExtraChunks ? [] : ["-c"],
            input: input,
            allowedFormats: [.wav],
            outputExtension: "wav",
            outputDirectory: outputDirectory,
            onLine: onLine
        )
    }

    /// Read-only report on CD-sector alignment — the "check" TLH offers as a
    /// separate action from "fix". shntool's `info` mode delegates to the
    /// `mac`/`flac` binaries for non-WAV input via its own format modules,
    /// so this works for APE and FLAC too, not just WAV (fix/strip stay
    /// WAV-only above since they actually rewrite WAV data).
    static func checkSectorBoundary(input: URL) async throws -> SectorBoundaryReport {
        guard [.wav, .ape, .flac].contains(AudioFormat(fileExtension: input.pathExtension)) else {
            throw WavMaintenanceError.unreadableFormat("Sector boundary checking needs a .wav, .ape or .flac file.")
        }
        guard let shntool = ToolLocator.shared.path(for: .shntool) else { throw AudioServiceError.toolMissing(.shntool) }

        let result = try await ProcessRunner.run(executable: shntool, arguments: ["info", input.path])
        guard result.exitCode == 0 else {
            throw AudioServiceError.processFailed("shntool info exited with status \(result.exitCode)")
        }

        func line(after prefix: String) -> String? {
            result.output.split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix(prefix) }
                .map { $0.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces) }
        }

        guard let cdQualityText = line(after: "CD quality:"), cdQualityText.hasPrefix("yes") || cdQualityText.hasPrefix("no") else {
            throw WavMaintenanceError.unreadableFormat("Couldn't read shntool's CD-quality report for \(input.lastPathComponent).")
        }
        let cdQuality = cdQualityText.hasPrefix("yes")
        let cutOnBoundary = line(after: "Cut on sector boundary:")?.hasPrefix("yes") ?? false
        let misalignmentText = line(after: "Sector misalignment:")
        let misalignmentBytes = misalignmentText.flatMap { Int($0.split(separator: " ").first ?? "") }

        return SectorBoundaryReport(cdQuality: cdQuality, cutOnSectorBoundary: cutOnBoundary, misalignmentBytes: misalignmentBytes)
    }

    private static func runShntool(
        mode: String,
        postfix: String,
        extraArguments: [String],
        input: URL,
        allowedFormats: Set<AudioFormat>,
        outputExtension: String,
        outputDirectory: URL?,
        onLine: @escaping LogSink
    ) async throws -> URL {
        guard allowedFormats.contains(AudioFormat(fileExtension: input.pathExtension)) else {
            let names = allowedFormats.map { ".\($0.rawValue)" }.sorted().joined(separator: ", ")
            throw WavMaintenanceError.unreadableFormat("This operation needs one of: \(names).")
        }
        guard let shntool = ToolLocator.shared.path(for: .shntool) else { throw AudioServiceError.toolMissing(.shntool) }

        let dir = outputDirectory ?? input.deletingLastPathComponent()
        let output = dir
            .appendingPathComponent(input.deletingPathExtension().lastPathComponent + postfix)
            .appendingPathExtension(outputExtension)
        try await AudioService.stageOutput(output, overwriteExisting: false) { staged in
            let args = [mode, "-O", "always", "-z", postfix, "-d", staged.deletingLastPathComponent().path]
                + extraArguments + [input.path]
            let result = try await ProcessRunner.run(executable: shntool, arguments: args, onOutputLine: onLine)
            guard result.exitCode == 0 else {
                let harmless = mode == "fix"
                    ? "shntool [fix]: error: everything seems fine, no need for fixing"
                    : "shntool [strip]: warning: file already has a canonical header and no extra RIFF chunks -- skipping."
                if result.output.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: .whitespaces) == harmless {
                    throw AudioServiceError.alreadyExists("\(input.lastPathComponent) already fine — nothing to do")
                }
                throw AudioServiceError.processFailed(result.failureMessage(tool: "shntool \(mode)"))
            }
        }
        return output
    }
}
