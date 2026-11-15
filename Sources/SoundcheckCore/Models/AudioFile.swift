import Foundation

enum AudioFormat: String, CaseIterable {
    case wav, flac, ape, shn, mp3, mp2, mkw, unknown

    init(fileExtension: String) {
        self = AudioFormat(rawValue: fileExtension.lowercased()) ?? .unknown
    }

    var displayName: String { rawValue.uppercased() }
}

enum JobStatus: Equatable {
    case pending
    case running
    case interrupted
    case succeeded
    case skipped(String)
    case failed(String)

    var symbolName: String {
        switch self {
        case .pending: return "circle"
        case .running: return "arrow.triangle.2.circlepath"
        case .interrupted: return "stop.circle"
        case .succeeded: return "checkmark.circle.fill"
        case .skipped: return "arrow.uturn.forward.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }
}

/// A single file dropped into the app, tracked through whatever operation
/// the user runs against it (encode, decode, checksum, etc).
@MainActor
public final class AudioFile: Identifiable, ObservableObject, Hashable {
    nonisolated public let id = UUID()
    nonisolated let url: URL

    @Published var status: JobStatus = .pending
    @Published var log: String = ""
    @Published var isSelected: Bool = false

    nonisolated var format: AudioFormat {
        AudioFormat(fileExtension: url.pathExtension)
    }

    nonisolated var fileName: String { url.lastPathComponent }

    nonisolated init(url: URL) {
        self.url = url
    }

    func appendLog(_ line: String) {
        if !log.isEmpty { log += "\n" }
        log += line
    }

    nonisolated public static func == (lhs: AudioFile, rhs: AudioFile) -> Bool { lhs.id == rhs.id }
    nonisolated public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
