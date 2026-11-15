import Foundation

struct TorrentFileEntry {
    /// For a single-file torrent this is just the torrent's name; for a
    /// multi-file torrent it's the entry's path components joined with "/".
    let relativePath: String
    let length: Int
}

struct TorrentMetadata {
    let name: String
    let announce: String?
    let announceList: [[String]]
    let comment: String?
    let createdBy: String?
    let creationDate: Date?
    let isPrivate: Bool
    let pieceLength: Int
    /// One 20-byte SHA-1 hash per piece, in piece order.
    let pieceHashes: [Data]
    let files: [TorrentFileEntry]
    let isSingleFile: Bool

    var totalSize: Int { files.reduce(0) { $0 + $1.length } }
    var pieceCount: Int { pieceHashes.count }

    /// All tracker URLs, primary announce first, de-duplicated — announce-list
    /// (when present) is the modern multi-tracker field and supersedes the
    /// single `announce` key, but older torrents (or ones a private tracker
    /// stripped down) may only have `announce`.
    var allTrackers: [String] {
        var seen = Set<String>()
        var result: [String] = []
        if let announce, seen.insert(announce).inserted { result.append(announce) }
        for tier in announceList {
            for url in tier where seen.insert(url).inserted {
                result.append(url)
            }
        }
        return result
    }
}

enum TorrentMetadataError: LocalizedError {
    case invalidTorrent(String)

    var errorDescription: String? {
        switch self {
        case .invalidTorrent(let reason): return reason
        }
    }
}

enum TorrentMetadataParser {
    static func parse(fileAt url: URL) throws -> TorrentMetadata {
        let data = try Data(contentsOf: url)
        let root: BencodeValue
        do {
            root = try BencodeDecoder.decode(data)
        } catch {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent) isn't a valid torrent file: \(error.localizedDescription)")
        }

        guard let dict = root.asDictionary else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): top level isn't a bencode dictionary.")
        }
        guard let info = dict["info"]?.asDictionary else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): missing 'info' dictionary.")
        }
        guard let name = info["name"]?.asString, safePathComponent(name) else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): missing torrent name.")
        }
        guard let pieceLength = info["piece length"]?.asInt, pieceLength > 0 else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): missing or invalid piece length.")
        }
        guard let piecesData = info["pieces"]?.asData else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): missing piece hashes.")
        }
        guard piecesData.count % 20 == 0 else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): piece hash data isn't a multiple of 20 bytes.")
        }

        var pieceHashes: [Data] = []
        var idx = piecesData.startIndex
        while idx < piecesData.endIndex {
            let end = piecesData.index(idx, offsetBy: 20)
            pieceHashes.append(piecesData[idx..<end])
            idx = end
        }

        let announceList: [[String]] = (dict["announce-list"]?.asList ?? []).map { tier in
            (tier.asList ?? []).compactMap(\.asString)
        }
        let creationDate = dict["creation date"]?.asInt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let isPrivate = (info["private"]?.asInt ?? 0) == 1

        let files: [TorrentFileEntry]
        let isSingleFile: Bool
        if let length = info["length"]?.asInt {
            isSingleFile = true
            files = [TorrentFileEntry(relativePath: name, length: length)]
        } else if let fileList = info["files"]?.asList {
            isSingleFile = false
            files = try fileList.map { entry in
                guard let entryDict = entry.asDictionary,
                      let length = entryDict["length"]?.asInt,
                      let pathList = entryDict["path"]?.asList else {
                    throw TorrentMetadataError.invalidTorrent("Invalid file entry.")
                }
                let components = pathList.compactMap(\.asString)
                guard !components.isEmpty, components.count == pathList.count, components.allSatisfy(safePathComponent) else {
                    throw TorrentMetadataError.invalidTorrent("Invalid file path.")
                }
                return TorrentFileEntry(relativePath: components.joined(separator: "/"), length: length)
            }
            guard !files.isEmpty else {
                throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): 'files' list has no valid entries.")
            }
        } else {
            throw TorrentMetadataError.invalidTorrent("\(url.lastPathComponent): has neither 'length' nor 'files' — not a valid torrent info dict.")
        }

        var total = 0
        for file in files {
            let (sum, overflow) = total.addingReportingOverflow(file.length)
            guard file.length >= 0, !overflow else { throw TorrentMetadataError.invalidTorrent("Invalid file size.") }
            total = sum
        }
        let expected = total / pieceLength + (total % pieceLength == 0 ? 0 : 1)
        guard pieceHashes.count == expected else { throw TorrentMetadataError.invalidTorrent("Incorrect piece count.") }

        return TorrentMetadata(
            name: name,
            announce: dict["announce"]?.asString,
            announceList: announceList,
            comment: dict["comment"]?.asString,
            createdBy: dict["created by"]?.asString,
            creationDate: creationDate,
            isPrivate: isPrivate,
            pieceLength: pieceLength,
            pieceHashes: pieceHashes,
            files: files,
            isSingleFile: isSingleFile
        )
    }
}
