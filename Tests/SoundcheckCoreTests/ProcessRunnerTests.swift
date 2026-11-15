import XCTest
@testable import SoundcheckCore

@MainActor
final class ProcessRunnerTests: XCTestCase {

    /// The pipe's readability handler and the termination handler both fire on
    /// background queues, but every sink writes to @Published state.
    func testOutputIsDeliveredOnTheMainThread() async throws {
        var offMainThread = 0
        _ = try await ProcessRunner.run(executable: "/bin/sh", arguments: ["-c", "echo a; echo b; echo c"]) { _ in
            if !Thread.isMainThread { offMainThread += 1 }
        }
        XCTAssertEqual(offMainThread, 0, "log lines arrived off the main thread")
    }

    func testLinesArriveInOrderAndNoneAreDropped() async throws {
        var received: [String] = []
        let result = try await ProcessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "for i in $(seq 1 200); do echo line$i; done"]
        ) { received.append($0) }

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(received, (1...200).map { "line\($0)" })
    }

    /// Output with no trailing newline used to be dropped on the floor.
    func testTrailingPartialLineIsFlushed() async throws {
        var received: [String] = []
        _ = try await ProcessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "echo first; printf 'no-newline-at-end'"]
        ) { received.append($0) }

        XCTAssertEqual(received, ["first", "no-newline-at-end"])
    }

    /// The caller must not see the process finish before its last lines land,
    /// or result lines interleave ahead of the output they summarise.
    func testContinuationResumesAfterTheFinalLines() async throws {
        var received: [String] = []
        _ = try await ProcessRunner.run(
            executable: "/bin/sh",
            arguments: ["-c", "echo one; echo two; printf 'three'"]
        ) { received.append($0) }

        received.append("RESULT")
        XCTAssertEqual(received, ["one", "two", "three", "RESULT"])
    }

    func testNonZeroExitIsReported() async throws {
        let result = try await ProcessRunner.run(executable: "/bin/sh", arguments: ["-c", "exit 3"])
        XCTAssertEqual(result.exitCode, 3)
    }

    func testStderrIsCapturedAlongsideStdout() async throws {
        var received: [String] = []
        _ = try await ProcessRunner.run(
            executable: "/bin/sh", arguments: ["-c", "echo out; echo err 1>&2"]
        ) { received.append($0) }

        XCTAssertEqual(Set(received), ["out", "err"])
    }

    func testCancellationStopsAChildProcessAndPreservesAnExistingOutput() async throws {
        let dir = try TempDir()
        let output = dir.file("existing.flac")
        try Data("original".utf8).write(to: output)
        let started = expectation(description: "Partial data was written")
        let job = Task {
            try await AudioService.stageOutput(output, overwriteExisting: true) { staged in
                _ = try await ProcessRunner.run(executable: "/bin/sh", arguments: [
                    "-c", #"printf partial > "$1"; echo started; exec /bin/sleep 30"#, "writer", staged.path
                ]) { line in
                    if line == "started" { started.fulfill() }
                }
            }
        }
        await fulfillment(of: [started], timeout: 3)
        let cancelTime = Date()
        job.cancel()
        do {
            try await job.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(cancelTime), 3)
        XCTAssertEqual(try Data(contentsOf: output), Data("original".utf8))
        XCTAssertEqual(try dir.contents(), ["existing.flac"])
    }

    func testLaunchFailureThrows() async {
        do {
            _ = try await ProcessRunner.run(executable: "/nonexistent/binary", arguments: [])
            XCTFail("expected a launch failure")
        } catch is ProcessRunnerError {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
