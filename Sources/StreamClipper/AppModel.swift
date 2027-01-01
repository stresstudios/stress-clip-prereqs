import Foundation
import AppKit
import Combine

/// Launcher state: the list of saved projects and which project is open.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var projects: [ProjectManifest] = []
    @Published private(set) var active: ProjectModel?
    @Published var showNewProject = false
    @Published var alertMessage: String?
    @Published private(set) var deps = DependencyStatus.check()

    static let supportedExtensions = ["mp4", "mov", "mkv"]
    private static let lastParentKey = "lastParentFolderPath"

    init() {
        do {
            try ProjectStore.ensureDirectories()
        } catch {
            alertMessage = "Could not create the app data folder: \(error.localizedDescription)"
        }
        reload()
    }

    func reload() {
        projects = ProjectStore.loadAll()
    }

    func refreshDependencies() {
        deps = DependencyStatus.check()
    }

    var rememberedParent: URL? {
        guard let path = UserDefaults.standard.string(forKey: Self.lastParentKey),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func rememberParent(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: Self.lastParentKey)
    }

    /// Creates the output folder (suffixed if the name is taken) and the manifest, then opens the project.
    @discardableResult
    func createProject(name: String, source: URL, parent: URL) -> Bool {
        let clean = PathSanitizer.component(name)
        guard !clean.isEmpty else {
            alertMessage = "Enter a project name."
            return false
        }
        guard Self.supportedExtensions.contains(source.pathExtension.lowercased()) else {
            alertMessage = "Choose a .mp4, .mov or .mkv video."
            return false
        }

        let now = Date()
        let manifest = ProjectManifest(
            id: UUID(),
            name: clean,
            folderName: UniqueName.folderName(in: parent, base: clean),
            sourcePath: source.path,
            parentFolderPath: parent.path,
            createdAt: now,
            updatedAt: now,
            durationSec: nil,
            transcript: nil,
            aiClipsPath: nil,
            snapToCues: nil,
            lastPlayheadSec: nil,
            markInSec: nil,
            markOutSec: nil
        )

        do {
            try FileManager.default.createDirectory(at: manifest.outputFolderURL, withIntermediateDirectories: false)
            try ProjectStore.save(manifest)
        } catch {
            alertMessage = "Could not create the project: \(error.localizedDescription)"
            return false
        }

        rememberParent(parent)
        reload()
        open(manifest)
        return true
    }

    func open(_ manifest: ProjectManifest) {
        active = ProjectModel(manifest: manifest)
    }

    /// Returns to the launcher. Refused while an export or transcription is running.
    func closeProject() {
        guard let active, !active.isBusy else { return }
        active.close()
        self.active = nil
        reload()
    }

    /// Removes the manifest and our own preview copy. Never touches the source video or exported files.
    func deleteProject(_ manifest: ProjectManifest) {
        do {
            try ProjectStore.delete(id: manifest.id)
        } catch {
            alertMessage = "Could not delete the project file: \(error.localizedDescription)"
            return
        }
        try? FileManager.default.removeItem(
            at: AppPaths.previewsDir.appendingPathComponent("\(manifest.id.uuidString).mp4")
        )
        reload()
    }
}
