import Foundation

enum OutputMode: Equatable, Codable {
    case sameAsSource
    case customDirectory(URL)
    case archiveFolder

    func resolve(relativeTo input: URL) -> URL {
        switch self {
        case .sameAsSource: return input.deletingLastPathComponent().appendingPathComponent("Soundcheck Output", isDirectory: true)
        case .customDirectory(let url): return url
        case .archiveFolder: return input.deletingLastPathComponent().appendingPathComponent("FLAC Archive", isDirectory: true)
        }
    }
}

struct EncodeOptions: Codable {
    var target: EncodeTarget
    var outputMode: OutputMode = .sameAsSource
    var keepForeignMetadata: Bool = false
    var testAfterEncode: Bool = false
    var createChecksumAfter: Bool = false
    var checksumFormatAfter: ChecksumFormat = .md5
}

struct DecodeOptions {
    var outputMode: OutputMode = .sameAsSource
    var decodeThroughErrors: Bool = false
    var keepForeignMetadata: Bool = false
    var testDecodedForMpegSource: Bool = false
}

struct EncodePreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var options: EncodeOptions

    static let archive = EncodePreset(name: "Make archive copy", options: EncodeOptions(
        target: .flac(compressionLevel: 8),
        outputMode: .archiveFolder,
        testAfterEncode: true,
        createChecksumAfter: true,
        checksumFormatAfter: .ffp
    ))
}
