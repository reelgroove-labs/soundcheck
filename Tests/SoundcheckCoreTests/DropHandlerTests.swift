import XCTest
import UniformTypeIdentifiers
@testable import SoundcheckCore

/// The drop handler used to append to a shared array from several concurrent
/// `loadItem` callbacks, which both raced and scrambled the order.
@MainActor
final class DropHandlerTests: XCTestCase {

    private func provider(for url: URL) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(url.dataRepresentation, nil)
            return nil
        }
        return provider
    }

    func testLoadsAFileURL() async throws {
        let dir = try TempDir()
        let file = dir.file("track.flac")
        try Data("x".utf8).write(to: file)

        let loaded = await provider(for: file).loadDroppedFileURL()
        XCTAssertEqual(loaded?.standardizedFileURL, file.standardizedFileURL)
    }

    func testPreservesDropOrderAcrossManyProviders() async throws {
        let dir = try TempDir()
        let files = try (0..<25).map { i -> URL in
            let url = dir.file("track\(i).flac")
            try Data("x".utf8).write(to: url)
            return url
        }

        var loaded: [URL] = []
        for provider in files.map(provider(for:)) {
            if let url = await provider.loadDroppedFileURL() { loaded.append(url) }
        }

        XCTAssertEqual(loaded.map(\.lastPathComponent), files.map(\.lastPathComponent))
    }

    func testReturnsNilForAProviderWithNoFileURL() async {
        let provider = NSItemProvider(object: "just text" as NSString)
        let loaded = await provider.loadDroppedFileURL()
        XCTAssertNil(loaded)
    }

    /// Dropping the same file twice should not produce a duplicate row.
    func testAddFilesIgnoresDuplicates() throws {
        let dir = try TempDir()
        let a = dir.file("a.flac")
        let b = dir.file("b.flac")

        let state = AppState()
        state.addFiles([a, b, a])
        XCTAssertEqual(state.files.map(\.fileName), ["a.flac", "b.flac"])

        state.addFiles([b])
        XCTAssertEqual(state.files.count, 2)
    }
}
