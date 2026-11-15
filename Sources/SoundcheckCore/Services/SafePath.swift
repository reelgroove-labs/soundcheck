import Foundation

func safePathComponent(_ value: String) -> Bool {
    !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
}

func isInside(_ file: URL, directory: URL) -> Bool {
    let root = resolvedFilesystemPath(directory).pathComponents
    let path = resolvedFilesystemPath(file).pathComponents
    return path.count > root.count && path.starts(with: root)
}


// Foundation may leave an ancestor symlink unresolved when the leaf is missing.
func resolvedFilesystemPath(_ url: URL) -> URL {
    var existing = url.standardizedFileURL
    var suffix: [String] = []
    let manager = FileManager.default
    while !manager.fileExists(atPath: existing.path), existing.path != "/" {
        suffix.append(existing.lastPathComponent)
        existing.deleteLastPathComponent()
    }
    return suffix.reversed().reduce(existing.resolvingSymlinksInPath().standardizedFileURL) { path, component in
        path.appendingPathComponent(component)
    }
}
