import Foundation

/// Where photos come from: the ones bundled with the app, or ones the user picked
/// (copied into Application Support so the original can move or disappear).
enum PhotoLibrary {
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "webp"]

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Marble", isDirectory: true)
    }

    /// Generate's pictures: on the wallpaper, but not among the photos (see AppDelegate.generatePhoto).
    static var generatedDir: URL { supportDir.appendingPathComponent("Generated", isDirectory: true) }

    /// Bundled photos (app Resources/Photos, or ./Photos during development), sorted by name.
    static func bundled() -> [URL] {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("Photos")) }
        dirs.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Photos"))
        for dir in dirs {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            let photos = files.filter { extensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !photos.isEmpty { return photos }
        }
        return []
    }

    static func ref(forBundled url: URL) -> String { "bundle:" + url.lastPathComponent }

    /// Photos the user picked before (copies in Application Support), sorted by name.
    static func imported() -> [URL] {
        let dir = supportDir.appendingPathComponent("Photos", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func resolve(_ ref: String) -> URL? {
        if ref.hasPrefix("bundle:") {
            let name = String(ref.dropFirst(7))
            return bundled().first { $0.lastPathComponent == name }
        }
        let url = URL(fileURLWithPath: ref)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Copies a user-chosen photo into Application Support and returns the copy.
    static func importPhoto(_ url: URL) throws -> URL {
        let dir = supportDir.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        if dest.standardizedFileURL == url.standardizedFileURL { return dest }
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    static func displayName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}
