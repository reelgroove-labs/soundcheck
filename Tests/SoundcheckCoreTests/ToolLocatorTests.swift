import XCTest
@testable import SoundcheckCore

final class ToolLocatorTests: XCTestCase {

    override func tearDown() {
        // Never leave a stored override behind: it would outlive the test run.
        for tool in ExternalTool.allCases {
            ToolLocator.shared.setOverride(nil, for: tool)
        }
        ToolLocator.shared.invalidateCache()
        super.tearDown()
    }

    func testFindsToolsOnTheStandardSearchPaths() throws {
        let flac = try TestTools.require(.flac)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: flac))
    }

    /// A "not installed" answer must be cached as such, not re-resolved into
    /// a crash or silently dropped from the cache.
    func testAbsentToolStaysAbsent() {
        ToolLocator.shared.invalidateCache()
        let first = ToolLocator.shared.path(for: .mac)
        let second = ToolLocator.shared.path(for: .mac)
        XCTAssertEqual(first, second)
    }

    func testOverrideIsStoredReadBackAndCleared() throws {
        let real = try TestTools.require(.flac)
        XCTAssertNil(ToolLocator.shared.override(for: .flac), "test started with a stale override")

        ToolLocator.shared.setOverride(real, for: .flac)
        XCTAssertEqual(ToolLocator.shared.override(for: .flac), real)
        XCTAssertEqual(ToolLocator.shared.path(for: .flac), real)

        ToolLocator.shared.setOverride(nil, for: .flac)
        XCTAssertNil(ToolLocator.shared.override(for: .flac))
    }

    /// An override pointing at something that no longer exists must fall back
    /// to the search paths rather than breaking every operation.
    func testStaleOverrideFallsBackToDiscovery() throws {
        let real = try TestTools.require(.flac)
        ToolLocator.shared.setOverride("/tmp/definitely-not-here/flac", for: .flac)
        ToolLocator.shared.invalidateCache()

        XCTAssertEqual(ToolLocator.shared.path(for: .flac), real)
    }

    func testHomebrewFormulaNames() {
        XCTAssertEqual(ToolLocator.shared.installHint(for: .mac), "brew install mac")
        XCTAssertEqual(ToolLocator.shared.installHint(for: .metaflac), "brew install flac")
        XCTAssertEqual(ToolLocator.shared.installHint(for: .shntool), "brew install shntool")
    }

    /// The services resolve tool paths from the cooperative pool and from GCD
    /// queues, so the cache is reached off the main thread.
    func testConcurrentAccessIsSafe() {
        ToolLocator.shared.invalidateCache()
        DispatchQueue.concurrentPerform(iterations: 1000) { i in
            let tool = ExternalTool.allCases[i % ExternalTool.allCases.count]
            _ = ToolLocator.shared.path(for: tool)
            if i % 41 == 0 { ToolLocator.shared.invalidateCache() }
        }
        // Reaching here without a crash or a sanitizer report is the assertion.
        XCTAssertTrue(true)
    }
}
