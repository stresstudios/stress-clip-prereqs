import Foundation

enum AppPaths {
    static let supportRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/LocalClipper", isDirectory: true)
    static let projectsDir = supportRoot.appendingPathComponent("Projects", isDirectory: true)
    /// Our own low-res preview copies (never the source video).
    static let previewsDir = supportRoot.appendingPathComponent("Previews", isDirectory: true)
}

enum ProjectStore {
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: AppPaths.projectsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: AppPaths.previewsDir, withIntermediateDirectories: true)
    }

    static func manifestURL(for id: UUID) -> URL {
        AppPaths.projectsDir.appendingPathComponent("\(id.uuidString).json")
    }

    /// Newest first. Unreadable manifests are skipped, never deleted.
    static func loadAll() -> [ProjectManifest] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: AppPaths.projectsDir,
                                                                 includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> ProjectManifest? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(ProjectManifest.self, from: data)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    static func save(_ manifest: ProjectManifest) throws {
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL(for: manifest.id), options: .atomic)
    }

    /// Removes only the manifest file.
    static func delete(id: UUID) throws {
        try FileManager.default.removeItem(at: manifestURL(for: id))
    }
}
