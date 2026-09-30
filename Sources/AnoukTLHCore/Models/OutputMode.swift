import Foundation

enum OutputMode: Equatable {
    case sameAsSource
    case customDirectory(URL)

    func resolve(relativeTo input: URL) -> URL {
        switch self {
        case .sameAsSource: return input.deletingLastPathComponent()
        case .customDirectory(let url): return url
        }
    }
}

struct EncodeOptions {
    var target: EncodeTarget
    var outputMode: OutputMode = .sameAsSource
    var overwriteExisting: Bool = false
    var keepForeignMetadata: Bool = false
    var testAfterEncode: Bool = false
    var createChecksumAfter: Bool = false
    var checksumFormatAfter: ChecksumFormat = .md5
    var deleteSourceAfterEncode: Bool = false
}

struct DecodeOptions {
    var outputMode: OutputMode = .sameAsSource
    var overwriteExisting: Bool = false
    var decodeThroughErrors: Bool = false
    var keepForeignMetadata: Bool = false
    var testDecodedForMpegSource: Bool = false
    var deleteSourceAfterDecode: Bool = false
}
