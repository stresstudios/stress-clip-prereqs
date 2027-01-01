import Foundation

enum Tools {
    /// ffmpeg and whisper-cli ship inside the app (Contents/Resources/bin). Homebrew copies are a fallback for development.
    static let ffmpegPath = bundledTool("ffmpeg") ?? "/opt/homebrew/bin/ffmpeg"
    static let whisperPath = bundledTool("whisper-cli") ?? "/opt/homebrew/bin/whisper-cli"

    private static func bundledTool(_ name: String) -> String? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("bin/\(name)"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url.path
    }

    static let modelsFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("whisper-models", isDirectory: true)
    /// The model bundled inside the .app wins; otherwise the copy in ~/whisper-models/ is used.
    static var modelPath: URL {
        if let bundled = Bundle.main.url(forResource: "ggml-small.en", withExtension: "bin"),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        return modelsFolder.appendingPathComponent("ggml-small.en.bin")
    }
}

struct DependencyCheck: Identifiable {
    let id = UUID()
    let name: String
    let ok: Bool
    let detail: String
}

struct DependencyStatus {
    let checks: [DependencyCheck]

    var ffmpegOK: Bool { checks.first { $0.name == "ffmpeg" }?.ok ?? false }
    var allOK: Bool { checks.allSatisfy(\.ok) }

    static func check() -> DependencyStatus {
        let fm = FileManager.default
        let ffmpeg = fm.isExecutableFile(atPath: Tools.ffmpegPath)
        let whisper = fm.isExecutableFile(atPath: Tools.whisperPath)
        let folderExists = fm.fileExists(atPath: Tools.modelsFolder.path)
        let modelExists = fm.fileExists(atPath: Tools.modelPath.path)

        return DependencyStatus(checks: [
            DependencyCheck(
                name: "ffmpeg",
                ok: ffmpeg,
                detail: ffmpeg ? Tools.ffmpegPath : "Missing from the app bundle (\(Tools.ffmpegPath)). Reinstall STRESS Clip."
            ),
            DependencyCheck(
                name: "whisper-cli",
                ok: whisper,
                detail: whisper ? Tools.whisperPath : "Missing from the app bundle (\(Tools.whisperPath)). Reinstall STRESS Clip."
            ),
            DependencyCheck(
                name: "ggml-small.en.bin",
                ok: modelExists,
                detail: modelExists
                    ? Tools.modelPath.path
                    : (folderExists
                        ? "Missing: \(Tools.modelPath.path)"
                        : "Folder ~/whisper-models/ does not exist. Place ggml-small.en.bin inside it.")
            )
        ])
    }
}
