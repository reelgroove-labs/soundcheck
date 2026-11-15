import Foundation

struct DatasetMatchResult {
    let fileName: String
    let hash: String
    let foundInDataset: Bool
    let datasetPath: String?
}

struct TorrentVerifyResult {
    let metadata: TorrentMetadata
    let badPieceIndexes: [Int]
    var isFullyValid: Bool { badPieceIndexes.isEmpty }
}

enum TorrentVerifyError: LocalizedError {
    case missingFile(String)

    var errorDescription: String? {
        switch self {
        case .missingFile(let path): return "Missing local file: \(path)"
        }
    }
}

/// Wraps mktorrent for torrent creation, and provides a simple checksum-based
/// comparison against a local dataset directory (TLH's "hash files against
/// local dataset" feature — useful for spotting whether a set of files
/// already exists somewhere in an archive before seeding).
enum TorrentService {

    static func createTorrent(
        target: URL,
        announceURLs: [String],
        comment: String?,
        isPrivate: Bool,
        name: String? = nil,
        /// mktorrent's -l takes a power-of-two *exponent* (18 => 2^18 = 256KiB),
        /// not a byte count. nil lets mktorrent use its own default (also 18).
        pieceLengthExponent: Int? = nil,
        outputURL: URL,
        onLine: @escaping LogSink
    ) async throws {
        guard !isInside(outputURL, directory: target), outputURL.resolvingSymlinksInPath() != target.resolvingSymlinksInPath() else {
            throw AudioServiceError.processFailed("Save the torrent outside its source.")
        }
        guard let mktorrent = ToolLocator.shared.path(for: .mktorrent) else {
            throw AudioServiceError.toolMissing(.mktorrent)
        }
        guard !announceURLs.isEmpty else {
            throw AudioServiceError.processFailed("At least one tracker announce URL is required.")
        }

        var args = ["-a", announceURLs.joined(separator: ","), "-o", outputURL.path]
        if let comment, !comment.isEmpty {
            args += ["-c", comment]
        }
        if let name, !name.isEmpty {
            args += ["-n", name]
        }
        if let pieceLengthExponent {
            args += ["-l", String(pieceLengthExponent)]
        }
        if isPrivate {
            args.append("-p")
        }
        args.append(target.path)

        try await AudioService.stageOutput(outputURL, overwriteExisting: false) { staged in
            args[3] = staged.path
            let result = try await ProcessRunner.run(executable: mktorrent, arguments: args, onOutputLine: onLine)
            guard result.exitCode == 0 else {
                throw AudioServiceError.processFailed("mktorrent exited with status \(result.exitCode)")
            }
        }
    }

    /// Computes an SFV-style CRC32 for each file and checks whether a
    /// same-named file with the same checksum already exists anywhere
    /// under `datasetDirectory`.
    static func hashAgainstDataset(
        files: [URL],
        datasetDirectory: URL,
        onLine: @escaping LogSink
    ) async throws -> [DatasetMatchResult] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: datasetDirectory, includingPropertiesForKeys: nil) else {
            throw AudioServiceError.processFailed("Couldn't read dataset directory \(datasetDirectory.path).")
        }

        var datasetByName: [String: [URL]] = [:]
        while let fileURL = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            datasetByName[fileURL.lastPathComponent, default: []].append(fileURL)
        }

        var results: [DatasetMatchResult] = []
        for file in files {
            try Task.checkCancellation()
            let hash = try CRC32.hexString(of: file)
            var matchPath: String?

            if let candidates = datasetByName[file.lastPathComponent] {
                for candidate in candidates {
                    try Task.checkCancellation()
                    if let candidateHash = try? CRC32.hexString(of: candidate), candidateHash == hash {
                        matchPath = candidate.path
                        break
                    }
                }
            }

            try Task.checkCancellation()
            await onLine("\(file.lastPathComponent): \(matchPath != nil ? "found in dataset (\(matchPath!))" : "not found")")
            results.append(DatasetMatchResult(fileName: file.lastPathComponent, hash: hash, foundInDataset: matchPath != nil, datasetPath: matchPath))
        }
        return results
    }

    // MARK: - Torrent info / verification

    static func readInfo(torrentAt url: URL) throws -> TorrentMetadata {
        try TorrentMetadataParser.parse(fileAt: url)
    }

    /// Hashes `baseDirectory`'s contents against a .torrent's own piece
    /// hashes — the real "verify local files against torrent" TLH feature,
    /// distinct from `hashAgainstDataset` above (which does a simpler,
    /// torrent-unaware CRC32 name match against an arbitrary folder).
    ///
    /// Follows BitTorrent's layout convention: for a single-file torrent,
    /// `baseDirectory` must contain a file named `metadata.name`; for a
    /// multi-file torrent, it must contain a folder named `metadata.name`
    /// holding the listed files at their recorded relative paths. Pieces are
    /// hashed across the concatenated virtual byte stream of all files in
    /// their torrent order, exactly as a BitTorrent client would, since a
    /// piece boundary often falls in the middle of a file.
    static func verifyLocalFiles(
        torrentAt torrentURL: URL,
        baseDirectory: URL,
        onLine: @escaping LogSink
    ) async throws -> TorrentVerifyResult {
        let metadata = try TorrentMetadataParser.parse(fileAt: torrentURL)

        var fileHandles: [(handle: FileHandle, length: Int)] = []
        defer { for entry in fileHandles { try? entry.handle.close() } }

        for entry in metadata.files {
            try Task.checkCancellation()
            let fileURL = metadata.isSingleFile
                ? baseDirectory.appendingPathComponent(metadata.name)
                : baseDirectory.appendingPathComponent(metadata.name).appendingPathComponent(entry.relativePath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                await onLine("MISSING: \(entry.relativePath)")
                throw TorrentVerifyError.missingFile(entry.relativePath)
            }
            guard isInside(fileURL, directory: baseDirectory),
                  try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]).isRegularFile == true,
                  try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == entry.length else {
                throw TorrentMetadataError.invalidTorrent("Unsafe path or incorrect file size: \(entry.relativePath)")
            }
            fileHandles.append((try FileHandle(forReadingFrom: fileURL), entry.length))
        }

        var fileIndex = 0
        var remainingInCurrentFile = fileHandles.first?.length ?? 0

        func readPiece(upTo maxLength: Int) throws -> Data {
            var result = Data()
            while result.count < maxLength, fileIndex < fileHandles.count {
                let toRead = min(maxLength - result.count, remainingInCurrentFile)
                if toRead > 0 {
                    let chunk = try fileHandles[fileIndex].handle.read(upToCount: toRead) ?? Data()
                    result.append(chunk)
                    remainingInCurrentFile -= chunk.count
                    // Short read before the file's recorded length is exhausted means
                    // the local file is smaller than the torrent expects — stop rather
                    // than loop forever.
                    if chunk.count < toRead { return result }
                }
                if remainingInCurrentFile == 0 {
                    fileIndex += 1
                    remainingInCurrentFile = fileIndex < fileHandles.count ? fileHandles[fileIndex].length : 0
                }
            }
            return result
        }

        var badPieces: [Int] = []
        for (index, expectedHash) in metadata.pieceHashes.enumerated() {
            try Task.checkCancellation()
            let chunk = try readPiece(upTo: metadata.pieceLength)
            let matches = SHA1.digest(of: chunk) == expectedHash
            if !matches {
                badPieces.append(index)
                await onLine("Piece \(index + 1)/\(metadata.pieceCount): MISMATCH")
            }
        }

        return TorrentVerifyResult(metadata: metadata, badPieceIndexes: badPieces)
    }
}
