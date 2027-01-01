import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Project Manager

struct LauncherView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        ZStack {
            AnimatedGIFView(url: WatermarkAssets.rotation)
                .frame(width: 320, height: 320)
                .clipped()
                .allowsHitTesting(false)
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Projects").font(.largeTitle.bold())
                    Text("Each project keeps its own source, transcript pack and clips.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    app.showNewProject = true
                } label: {
                    Label("New Project", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            if !app.deps.allOK {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(app.deps.checks.filter { !$0.ok }) { check in
                        Label("\(check.name): \(check.detail)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            if app.projects.isEmpty {
                // Empty state. Written by hand: ContentUnavailableView needs macOS 14.
                VStack(spacing: 8) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("No projects yet")
                        .font(.title3.bold())
                    Text("Click New Project to start from a long video.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 16) {
                        ForEach(app.projects) { manifest in
                            ProjectCard(manifest: manifest)
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $app.showNewProject) {
            NewProjectSheet()
        }
        .onAppear { app.refreshDependencies() }
    }
}

struct ProjectCard: View {
    @EnvironmentObject private var app: AppModel
    let manifest: ProjectManifest
    @State private var confirmDelete = false

    private var sourceMissing: Bool {
        !FileManager.default.fileExists(atPath: manifest.sourcePath)
    }

    var body: some View {
        Button {
            app.open(manifest)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    if sourceMissing {
                        Label("Source missing", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }
                }
                Text(manifest.name)
                    .font(.headline)
                    .lineLimit(2)
                Text(manifest.sourceURL.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    statusBadge("Transcript pack", done: manifest.transcript != nil)
                    statusBadge("AI clips", done: manifest.aiClipsPath != nil)
                }
                Text("Updated \(manifest.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open") { app.open(manifest) }
            Button("Delete Project…", role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog("Delete project \"\(manifest.name)\"?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Project", role: .destructive) { app.deleteProject(manifest) }
        } message: {
            Text("This removes only the project file in Application Support. Your source video and exported clips are not touched.")
        }
    }

    private func statusBadge(_ title: String, done: Bool) -> some View {
        Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
            .font(.caption2)
            .foregroundStyle(done ? Color.green : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }
}

// MARK: - New Project

struct NewProjectSheet: View {
    @EnvironmentObject private var app: AppModel
    @State private var name = ""
    @State private var source: URL?
    @State private var parent: URL?
    @State private var isTargeted = false
    @State private var localError: String?

    private var cleanName: String { PathSanitizer.component(name) }

    private var predictedFolder: String? {
        guard let parent, !cleanName.isEmpty else { return nil }
        return UniqueName.folderName(in: parent, base: cleanName)
    }

    private var previewText: String {
        guard let parent else { return "Choose a parent folder to see the output path." }
        guard let folder = predictedFolder else { return "Enter a project name to see the output path." }
        return parent.appendingPathComponent(folder, isDirectory: true).path + "/"
    }

    private var canCreate: Bool {
        source != nil && parent != nil && !cleanName.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Project").font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("Project name (becomes the Stream Name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("e.g. Sunday Stream", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: name) { newValue in
                        let cleaned = PathSanitizer.clean(newValue)
                        if cleaned != newValue { name = cleaned }
                    }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.5),
                                  style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .frame(height: 80)
                Text(source?.lastPathComponent ?? "Drop a .mp4, .mov or .mkv video here")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 12)
            }
            .contentShape(Rectangle())
            .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                acceptDrop(providers)
            }

            HStack {
                Button("Choose Video…") { chooseVideo() }
                Spacer()
            }

            HStack {
                Button("Choose Parent Output Folder…") { chooseParent() }
                Spacer()
            }
            Text(parent?.path ?? "No parent folder chosen")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)

            VStack(alignment: .leading, spacing: 4) {
                Text("Output preview").font(.caption).foregroundStyle(.secondary)
                Text(previewText)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }

            if let localError {
                Text(localError).font(.callout).foregroundStyle(Color.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { app.showNewProject = false }
                    .keyboardShortcut(.cancelAction)
                Button("Create Project") { create() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear {
            if parent == nil { parent = app.rememberedParent }
        }
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in setSource(url) }
        }
        return true
    }

    private func setSource(_ url: URL) {
        guard AppModel.supportedExtensions.contains(url.pathExtension.lowercased()) else {
            localError = "Choose a .mp4, .mov or .mkv file."
            return
        }
        source = url
        localError = nil
        if cleanName.isEmpty {
            name = PathSanitizer.clean(url.deletingPathExtension().lastPathComponent)
        }
    }

    private func chooseVideo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "mkv") ?? .movie]
        panel.message = "Choose the source video for this project"
        if panel.runModal() == .OK, let url = panel.url {
            setSource(url)
        }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the parent output folder. A folder named after the project is created inside it."
        if panel.runModal() == .OK, let url = panel.url {
            parent = url
            app.rememberParent(url)
        }
    }

    private func create() {
        guard let source, let parent else { return }
        if app.createProject(name: cleanName, source: source, parent: parent) {
            app.showNewProject = false
        }
    }
}
