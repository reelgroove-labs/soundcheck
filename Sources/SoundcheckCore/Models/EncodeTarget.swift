import Foundation

enum ApeMode: Int, CaseIterable, Identifiable, Codable {
    case fast = 1000
    case normal = 2000
    case high = 3000
    case extraHigh = 4000
    case insane = 5000

    var id: Int { rawValue }
    var flag: String { "-c\(rawValue)" }
    var label: String {
        switch self {
        case .fast: return "Fast"
        case .normal: return "Normal"
        case .high: return "High"
        case .extraHigh: return "Extra High"
        case .insane: return "Insane"
        }
    }
}

enum Mp3Quality: Identifiable, CaseIterable, Codable {
    case vbrHigh    // -V0
    case vbrStandard // -V2
    case vbrSmall   // -V6
    case cbr320
    case cbr128

    static var allCases: [Mp3Quality] { [.vbrHigh, .vbrStandard, .vbrSmall, .cbr320, .cbr128] }

    var id: String { label }

    var label: String {
        switch self {
        case .vbrHigh: return "VBR High (V0)"
        case .vbrStandard: return "VBR Standard (V2)"
        case .vbrSmall: return "VBR Small (V6)"
        case .cbr320: return "CBR 320 kbps"
        case .cbr128: return "CBR 128 kbps"
        }
    }

    var arguments: [String] {
        switch self {
        case .vbrHigh: return ["-V0"]
        case .vbrStandard: return ["-V2"]
        case .vbrSmall: return ["-V6"]
        case .cbr320: return ["-b", "320"]
        case .cbr128: return ["-b", "128"]
        }
    }
}

enum EncodeTarget: Codable {
    case flac(compressionLevel: Int) // 0...8
    case ape(mode: ApeMode)
    case mp3(quality: Mp3Quality)

    var outputExtension: String {
        switch self {
        case .flac: return "flac"
        case .ape: return "ape"
        case .mp3: return "mp3"
        }
    }
}
