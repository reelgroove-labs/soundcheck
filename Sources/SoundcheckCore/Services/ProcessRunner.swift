import Foundation
import Darwin

struct ProcessResult {
    let exitCode: Int32
    let output: String

    func failureMessage(tool: String) -> String {
        let detail = output.split(whereSeparator: \.isNewline).suffix(4).joined(separator: "\n")
        let summary = "\(tool) exited with status \(exitCode)"
        return detail.isEmpty ? summary : summary + ": " + String(detail.suffix(1200))
    }
}

/// A destination for streamed log lines. Main-actor-isolated because every
/// sink ends up writing to `@Published` state, while the services that emit
/// the lines run on GCD queues and the cooperative pool.
typealias LogSink = @MainActor @Sendable (String) -> Void

/// Buffers raw process output and splits it into lines, guarded by a lock
/// since the readability-handler and termination-handler closures both
/// touch it and the compiler can't prove GCD serializes them.
private final class ProcessOutputState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var text = ""

    /// Appends raw bytes and returns any complete lines found so far.
    func consume(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        var lines: [String] = []
        while let newlineRange = buffer.range(of: Data([0x0A])) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newlineRange.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<newlineRange.upperBound)
            if let line = String(data: lineData, encoding: .utf8) {
                text += line + "\n"
                lines.append(line)
            }
        }
        return lines
    }

    /// Flushes any trailing bytes that didn't end in a newline.
    func flush() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) else { return nil }
        text += line
        buffer.removeAll()
        return line.isEmpty ? nil : line
    }

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return text
    }
}

enum ProcessRunnerError: LocalizedError {
    case toolNotFound(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .toolNotFound(let name):
            return "\(name) is not installed. Install it via Homebrew and try again."
        case .launchFailed(let reason):
            return "Failed to launch process: \(reason)"
        }
    }
}

private final class ProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var cancelled = false
    private var processGroup: Int32?

    init(_ process: Process) { self.process = process }

    func launch() throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
            let pid = process.processIdentifier
            if getpgid(pid) == pid { processGroup = pid }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            signal(SIGTERM)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in
            lock.withLock {
                signal(SIGKILL)
            }
        }
    }

    func didCancel() -> Bool { lock.withLock { cancelled } }

    func finish() -> Bool {
        lock.withLock {
            if cancelled { signal(SIGKILL) }
            processGroup = nil
            return cancelled
        }
    }

    private func signal(_ signal: Int32) {
        if let processGroup {
            kill(-processGroup, signal)
        } else if process.isRunning {
            kill(process.processIdentifier, signal)
        }
    }
}

/// Runs an external CLI tool and streams its combined stdout/stderr line by
/// line to a callback, so the UI log can update live instead of waiting for
/// the whole process to finish.
final class ProcessRunner {
    @discardableResult
    static func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil,
        onOutputLine: @escaping LogSink = { _ in }
    ) async throws -> ProcessResult {
        let process = Process()
        let cancellation = ProcessCancellation(process)
        return try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { continuation in
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let currentDirectory {
                process.currentDirectoryURL = currentDirectory
            }

            // A GUI app launched from Finder/Dock/Spotlight inherits launchd's bare
            // PATH (/usr/bin:/bin:/usr/sbin:/sbin) — it never sources the shell
            // profile that normally puts Homebrew on PATH. ToolLocator still finds
            // *this* executable fine since it searches known directories directly,
            // but shntool internally shells out to flac/mac/etc. for its format
            // modules using ITS OWN inherited PATH — which is this same bare one —
            // so every shntool operation on a .flac or .ape file failed ("verify
            // that the decoder is installed and in your PATH") the moment the app
            // wasn't launched from a Terminal that already had Homebrew on PATH.
            var env = ProcessInfo.processInfo.environment
            let extraDirs = ["/opt/homebrew/bin", "/usr/local/bin"]
            let existing = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = (extraDirs + existing.split(separator: ":").map(String.init))
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: ":")
            process.environment = env

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let state = ProcessOutputState()
            let reader = pipe.fileHandleForReading
            let descriptor = reader.fileDescriptor
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
            let drainLock = NSLock()
            @Sendable func drain() -> [String] {
                var lines: [String] = []
                var buffer = [UInt8](repeating: 0, count: 8192)
                while true {
                    let count = Darwin.read(descriptor, &buffer, buffer.count)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { return lines }
                    lines += state.consume(Data(buffer.prefix(count)))
                }
            }

            reader.readabilityHandler = { _ in
                drainLock.withLock {
                    let lines = drain()
                    guard !lines.isEmpty else { return }
                    DispatchQueue.main.async {
                        for line in lines { onOutputLine(line) }
                    }
                }
            }

            process.terminationHandler = { proc in
                reader.readabilityHandler = nil
                drainLock.lock()
                defer { drainLock.unlock() }
                let trailing = cancellation.didCancel() ? [] : drain()
                let remaining = state.flush()
                let result = ProcessResult(exitCode: proc.terminationStatus, output: state.value)
                proc.terminationHandler = nil
                // Resuming from the same main-queue block keeps the caller from
                // logging its own result line ahead of the process's last lines.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        for line in trailing { onOutputLine(line) }
                        if let remaining { onOutputLine(remaining) }
                    }
                    if cancellation.finish() {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: result)
                    }
                }
            }

            do {
                try cancellation.launch()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                process.terminationHandler = nil
                continuation.resume(throwing: error is CancellationError
                    ? error : ProcessRunnerError.launchFailed(error.localizedDescription))
            }
          }
        } onCancel: {
            cancellation.cancel()
        }
    }
}
