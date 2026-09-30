import Foundation

/// External command-line tools that Soundcheck wraps.
enum ExternalTool: String, CaseIterable, Identifiable {
    case flac
    case metaflac
    case lame
    case mac
    case shntool
    case mktorrent

    var id: String { rawValue }

    /// Homebrew formula name, where it differs from the binary name.
    var formula: String {
        switch self {
        case .flac, .metaflac: return "flac"
        default: return rawValue
        }
    }
}

/// Finds and caches paths to the external tools, honoring user overrides
/// stored in UserDefaults (see SettingsView).
final class ToolLocator: @unchecked Sendable {
    static let shared = ToolLocator()

    /// Guards `cache`: the services resolve tool paths from the cooperative
    /// pool and from GCD queues, so this is reached off the main thread.
    private let lock = NSLock()
    private var cache: [ExternalTool: String?] = [:]

    private let searchPaths = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    private init() {}

    func path(for tool: ExternalTool) -> String? {
        lock.lock()
        if let cached = cache[tool] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved = resolve(tool)

        lock.lock()
        // updateValue, not `cache[tool] =`: assigning a nil String? through the
        // subscript removes the key instead of caching the "not installed" answer.
        cache.updateValue(resolved, forKey: tool)
        lock.unlock()
        return resolved
    }

    func isAvailable(_ tool: ExternalTool) -> Bool {
        path(for: tool) != nil
    }

    func invalidateCache() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }

    private func resolve(_ tool: ExternalTool) -> String? {
        let key = "toolPath.\(tool.rawValue)"
        if let overridden = UserDefaults.standard.string(forKey: key),
           FileManager.default.isExecutableFile(atPath: overridden) {
            return overridden
        }
        for dir in searchPaths {
            let candidate = (dir as NSString).appendingPathComponent(tool.rawValue)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// The user's stored path override, if any. Distinct from `path(for:)`,
    /// which falls back to whatever is found on disk.
    func override(for tool: ExternalTool) -> String? {
        UserDefaults.standard.string(forKey: "toolPath.\(tool.rawValue)")
    }

    func setOverride(_ path: String?, for tool: ExternalTool) {
        let key = "toolPath.\(tool.rawValue)"
        if let path, !path.isEmpty {
            UserDefaults.standard.set(path, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        lock.lock()
        cache.removeValue(forKey: tool)
        lock.unlock()
    }

    /// Homebrew install hint shown in the UI when a tool is missing.
    func installHint(for tool: ExternalTool) -> String {
        "brew install \(tool.formula)"
    }
}
