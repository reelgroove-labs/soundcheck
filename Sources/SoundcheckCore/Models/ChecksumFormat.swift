import Foundation

/// The checksum/fingerprint formats TLH supports.
///
/// MD5 and SFV hash the file bytes as-is. FFP/CFP/ST5 are "audio
/// fingerprints": they decode the file to raw PCM first and hash *that*,
/// so two files that encode the same audio (e.g. a FLAC and its APE
/// re-encode) produce the same fingerprint even though their compressed
/// bytes differ. FFP/CFP/ST5 only differ in which source format they're
/// conventionally used with (flac/ape/shn) — the underlying mechanism
/// (decode, then shntool's PCM hash) is identical.
public enum ChecksumFormat: String, CaseIterable, Identifiable, Codable {
    case md5, sfv, ffp, cfp, st5

    public var id: String { rawValue }
    var fileExtension: String { rawValue }

    public var label: String {
        switch self {
        case .md5: return "MD5 (whole file)"
        case .sfv: return "SFV / CRC32 (whole file)"
        case .ffp: return "FFP (FLAC audio fingerprint)"
        case .cfp: return "CFP (APE audio fingerprint)"
        case .st5: return "ST5 (SHN audio fingerprint)"
        }
    }

    var isAudioFingerprint: Bool {
        self == .ffp || self == .cfp || self == .st5
    }
}

struct ChecksumEntry {
    let fileName: String
    let hash: String
}

struct ChecksumVerifyResult {
    let fileName: String
    let expected: String
    let actual: String?
    var matches: Bool { actual?.caseInsensitiveCompare(expected) == .orderedSame }
}
