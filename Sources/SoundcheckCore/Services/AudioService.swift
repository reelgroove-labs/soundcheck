import Foundation
import Darwin

enum AudioServiceError: LocalizedError {
    case unsupportedFormat(String)
    case toolMissing(ExternalTool)
    case processFailed(String)
    case alreadyExists(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let msg):
            return msg
        case .toolMissing(let tool):
            return "\(tool.rawValue) is required for this operation. Install it with: \(ToolLocator.shared.installHint(for: tool))"
        case .processFailed(let msg):
            return msg
        case .alreadyExists(let msg):
            return msg
        }
    }
}

/// Wraps flac / mac / lame to provide encode, decode, re-encode, integrity
/// test and property-inspection operations, mirroring TLH's core feature set.
///
/// SHN is intentionally unsupported: it depends on the `shorten` encoder,
/// which was pulled from Homebrew (and most distros) years ago over
/// licensing concerns, so there's no bottled binary to wrap on macOS.
enum AudioService {

    // MARK: - Encoding

    static func encode(
        input: URL,
        target: EncodeTarget,
        outputDirectory: URL?,
        overwriteExisting: Bool = false,
        keepForeignMetadata: Bool = false,
        validate: ((URL) async throws -> Void)? = nil,
        onLine: @escaping LogSink
    ) async throws -> URL {
        let outputURL = makeOutputURL(for: input, newExtension: target.outputExtension, outputDirectory: outputDirectory)
        guard resolvedFilesystemPath(input) != resolvedFilesystemPath(outputURL) else {
            throw AudioServiceError.alreadyExists("Choose a separate output for \(input.lastPathComponent).")
        }
        try await stageOutput(outputURL, overwriteExisting: overwriteExisting) { staged in
            switch target {
            case .flac(let level):
                guard let flac = ToolLocator.shared.path(for: .flac) else { throw AudioServiceError.toolMissing(.flac) }
                // WAV input is required for `flac`; transparently decode first if needed —
                // this used to feed non-WAV sources (e.g. APE, MP3) to the flac encoder
                // directly, which it can't read, silently breaking "direct conversion"
                // (APE → FLAC etc.) even though the .ape and .mp3 targets below already
                // did this correctly.
                if AudioFormat(fileExtension: input.pathExtension) == .flac {
                    try await runOrThrow(flac, ["-f", "-\(level)", "-o", staged.path, input.path], onLine: onLine)
                    try await validate?(staged)
                    return
                }
                try await withTemporaryWav(input, onLine: onLine) { wavInput in
                    var args = ["-f", "-\(level)"]
                    if keepForeignMetadata { args.append("--keep-foreign-metadata") }
                    args += ["-o", staged.path, wavInput.path]
                    try await runOrThrow(flac, args, onLine: onLine)
                }

            case .ape(let mode):
                guard let mac = ToolLocator.shared.path(for: .mac) else { throw AudioServiceError.toolMissing(.mac) }
                // WAV input is required for `mac`; transparently decode first if needed.
                try await withTemporaryWav(input, onLine: onLine) { wavInput in
                    try await runOrThrow(mac, [wavInput.path, staged.path, mode.flag], onLine: onLine)
                }

            case .mp3(let quality):
                guard let lame = ToolLocator.shared.path(for: .lame) else { throw AudioServiceError.toolMissing(.lame) }
                try await withTemporaryWav(input, onLine: onLine) { wavInput in
                    try await runOrThrow(lame, quality.arguments + [wavInput.path, staged.path], onLine: onLine)
                }
            }
            try await validate?(staged)
        }
        return outputURL
    }

    // MARK: - Decoding to WAV

    @discardableResult
    static func decodeToWav(
        input: URL,
        outputDirectory: URL?,
        overwriteExisting: Bool = false,
        decodeThroughErrors: Bool = false,
        keepForeignMetadata: Bool = false,
        validate: ((URL) async throws -> Void)? = nil,
        onLine: @escaping LogSink
    ) async throws -> URL {
        try await ensureWav(
            input,
            outputDirectory: outputDirectory,
            overwriteExisting: overwriteExisting,
            decodeThroughErrors: decodeThroughErrors,
            keepForeignMetadata: keepForeignMetadata,
            validate: validate,
            onLine: onLine
        )
    }

    /// Decodes `input` to WAV if it isn't already, using whichever decoder
    /// matches its extension. Returns the (possibly newly created) WAV URL.
    @discardableResult
    private static func ensureWav(
        _ input: URL,
        outputDirectory: URL? = nil,
        overwriteExisting: Bool = false,
        decodeThroughErrors: Bool = false,
        keepForeignMetadata: Bool = false,
        validate: ((URL) async throws -> Void)? = nil,
        onLine: @escaping LogSink
    ) async throws -> URL {
        let format = AudioFormat(fileExtension: input.pathExtension)
        if format == .wav { return input }

        let outputURL = makeOutputURL(for: input, newExtension: "wav", outputDirectory: outputDirectory)
        try await stageOutput(outputURL, overwriteExisting: overwriteExisting) { staged in
            switch format {
            case .wav:
                break

            case .flac:
                guard let flac = ToolLocator.shared.path(for: .flac) else { throw AudioServiceError.toolMissing(.flac) }
                var args = ["-f", "-d"]
                if decodeThroughErrors { args.append("-F") }
                if keepForeignMetadata { args.append("--keep-foreign-metadata") }
                args += ["-o", staged.path, input.path]
                try await runOrThrow(flac, args, onLine: onLine)

            case .ape:
                guard let mac = ToolLocator.shared.path(for: .mac) else { throw AudioServiceError.toolMissing(.mac) }
                try await runOrThrow(mac, [input.path, staged.path, "-d"], onLine: onLine)

            case .mp3, .mp2:
                guard let lame = ToolLocator.shared.path(for: .lame) else { throw AudioServiceError.toolMissing(.lame) }
                try await runOrThrow(lame, ["--decode", input.path, staged.path], onLine: onLine)

            case .shn:
                throw AudioServiceError.unsupportedFormat(
                    "SHN decoding needs the 'shorten' binary, which isn't available via Homebrew. Supply your own copy and set its path in Settings if you have one."
                )

            case .mkw, .unknown:
                throw AudioServiceError.unsupportedFormat("\(input.lastPathComponent): unrecognized or unsupported source format.")
            }
            try await validate?(staged)
        }
        return outputURL
    }

    // MARK: - Re-encode FLAC

    static func reencodeFlac(
        input: URL,
        compressionLevel: Int,
        onLine: @escaping LogSink
    ) async throws -> URL {
        guard AudioFormat(fileExtension: input.pathExtension) == .flac else {
            throw AudioServiceError.unsupportedFormat("Re-encode FLAC only applies to .flac files.")
        }
        return try await withLocalCopy(of: input) { copy in
            try await encode(input: copy, target: .flac(compressionLevel: compressionLevel),
                             outputDirectory: OutputMode.sameAsSource.resolve(relativeTo: input),
                             overwriteExisting: false, onLine: onLine)
        }
    }

    // MARK: - Integrity test

    static func testIntegrity(input: URL, onLine: @escaping LogSink) async throws -> Bool {
        let format = AudioFormat(fileExtension: input.pathExtension)
        switch format {
        case .flac:
            guard let flac = ToolLocator.shared.path(for: .flac) else { throw AudioServiceError.toolMissing(.flac) }
            let result = try await ProcessRunner.run(executable: flac, arguments: ["-t", input.path], onOutputLine: onLine)
            return result.exitCode == 0

        case .ape:
            guard let mac = ToolLocator.shared.path(for: .mac) else { throw AudioServiceError.toolMissing(.mac) }
            let result = try await ProcessRunner.run(executable: mac, arguments: [input.path, "-v"], onOutputLine: onLine)
            return result.exitCode == 0

        case .wav:
            guard let shntool = ToolLocator.shared.path(for: .shntool) else { throw AudioServiceError.toolMissing(.shntool) }
            let result = try await ProcessRunner.run(executable: shntool, arguments: ["info", input.path], onOutputLine: onLine)
            let report = result.output.lowercased()
            return result.exitCode == 0
                && ["file probably truncated:", "inconsistent header:"].allSatisfy { field in
                    report.split(whereSeparator: \.isNewline).contains { line in
                        let text = line.trimmingCharacters(in: .whitespaces)
                        return text.hasPrefix(field) && text.dropFirst(field.count).trimmingCharacters(in: .whitespaces) == "no"
                    }
                }

        default:
            throw AudioServiceError.unsupportedFormat("Integrity testing isn't supported for .\(input.pathExtension) files.")
        }
    }

    // MARK: - Properties

    static func properties(of input: URL) async throws -> String {
        let format = AudioFormat(fileExtension: input.pathExtension)
        switch format {
        case .wav, .ape:
            // shntool's `info` delegates to `mac` for .ape via its own format
            // module, so this reads real decoded-audio properties for APE too —
            // not just the WAV case TLH itself is limited to.
            guard let shntool = ToolLocator.shared.path(for: .shntool) else { throw AudioServiceError.toolMissing(.shntool) }
            let result = try await ProcessRunner.run(executable: shntool, arguments: ["info", input.path])
            guard result.exitCode == 0 else {
                throw AudioServiceError.processFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return result.output

        case .flac:
            guard let metaflac = ToolLocator.shared.path(for: .metaflac) else { throw AudioServiceError.toolMissing(.metaflac) }
            let result = try await ProcessRunner.run(executable: metaflac, arguments: ["--list", "--block-type=STREAMINFO", input.path])
            guard result.exitCode == 0 else {
                throw AudioServiceError.processFailed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return result.output

        default:
            let attrs = try FileManager.default.attributesOfItem(atPath: input.path)
            let size = (attrs[.size] as? Int) ?? 0
            return "\(input.lastPathComponent): \(size) bytes (no detailed reader available for .\(input.pathExtension))"
        }
    }

    // MARK: - Helpers

    /// Runs `body` against a WAV version of `input`, decoding into a throwaway
    /// directory when the input isn't already a WAV. Decoding next to the
    /// source would overwrite a WAV the user already keeps there, and would
    /// leave the intermediate behind once the encode finished.
    private static func withTemporaryWav<T>(
        _ input: URL,
        onLine: @escaping LogSink,
        _ body: (URL) async throws -> T
    ) async throws -> T {
        guard AudioFormat(fileExtension: input.pathExtension) != .wav else {
            return try await body(input)
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let wav = try await ensureWav(input, outputDirectory: scratch, onLine: onLine)
        return try await body(wav)
    }

    private static func runOrThrow(_ executable: String, _ arguments: [String], onLine: @escaping LogSink) async throws {
        let result = try await ProcessRunner.run(executable: executable, arguments: arguments, onOutputLine: onLine)
        if result.exitCode != 0 {
            throw AudioServiceError.processFailed(result.failureMessage(tool: (executable as NSString).lastPathComponent))
        }
    }

    static func makeOutputURL(for input: URL, newExtension: String, outputDirectory: URL?) -> URL {
        let dir = outputDirectory ?? input.deletingLastPathComponent()
        return dir.appendingPathComponent(input.deletingPathExtension().lastPathComponent).appendingPathExtension(newExtension)
    }

    static func withLocalCopy<T>(of input: URL, process: (URL) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let manager = FileManager.default
        guard try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw AudioServiceError.unsupportedFormat("Select a regular audio file.")
        }
        let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent(input.lastPathComponent)
        let reader = try FileHandle(forReadingFrom: input)
        defer { try? reader.close() }
        guard manager.createFile(atPath: copy.path, contents: nil) else {
            throw AudioServiceError.processFailed("Could not create a local working copy.")
        }
        let writer = try FileHandle(forWritingTo: copy)
        do {
            defer { try? writer.close() }
            while true {
                try Task.checkCancellation()
                guard let data = try reader.read(upToCount: 1 << 20), !data.isEmpty else { break }
                try writer.write(contentsOf: data)
            }
        }
        try Task.checkCancellation()
        return try await process(copy)
    }

    /// Stage on the same volume, then atomically install a complete output.
    static func stageOutput(
        _ output: URL,
        overwriteExisting: Bool,
        write: (URL) async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        try checkOverwrite(output, overwriteExisting: overwriteExisting)
        let manager = FileManager.default
        let directory = resolvedFilesystemPath(output.deletingLastPathComponent())
        let destination = directory.appendingPathComponent(output.lastPathComponent)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = directory.appendingPathComponent(".soundcheck-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let identity = try FileManager.default.attributesOfItem(atPath: scratch.path)
        guard let inode = identity[.systemFileNumber] as? NSNumber,
              let device = identity[.systemNumber] as? NSNumber else {
            throw AudioServiceError.processFailed("Could not identify the output staging folder.")
        }
        func ownsScratch() -> Bool {
            guard let attrs = try? manager.attributesOfItem(atPath: scratch.path) else { return false }
            return attrs[.type] as? FileAttributeType == .typeDirectory
                && attrs[.systemFileNumber] as? NSNumber == inode
                && attrs[.systemNumber] as? NSNumber == device
        }
        defer { if ownsScratch() { try? manager.removeItem(at: scratch) } }
        let staged = scratch.appendingPathComponent(output.lastPathComponent)
        try await write(staged)
        try Task.checkCancellation()

        guard ownsScratch() else { throw AudioServiceError.processFailed("The output staging folder changed during processing.") }
        if overwriteExisting {
            guard rename(staged.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let failure = errno
            if failure == EEXIST { try checkOverwrite(output, overwriteExisting: false) }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
    }

    static func checkOverwrite(_ outputURL: URL, overwriteExisting: Bool) throws {
        guard !overwriteExisting, FileManager.default.fileExists(atPath: outputURL.path) else { return }
        throw AudioServiceError.alreadyExists("\(outputURL.lastPathComponent) already exists (overwrite disabled)")
    }
}
