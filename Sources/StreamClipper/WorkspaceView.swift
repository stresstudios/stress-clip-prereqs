import SwiftUI
import AppKit
import AVKit
import UniformTypeIdentifiers

/// The open project: preview and manual clipper on the left, the two-stage AI workflow on the right.
struct WorkspaceView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var project: ProjectModel

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PreviewCard(project: project)
                    ManualClipCard(project: project)
                }
                .padding(16)
            }
            .frame(minWidth: 460, maxWidth: .infinity)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Stage1Card(project: project)
                    ExportSettingsCard(project: project)
                    Stage2Card(project: project)
                    Card("Live log") {
                        LogView(lines: project.logLines)
                    }
                }
                .padding(16)
            }
            .frame(minWidth: 520, maxWidth: .infinity)
        }
        .navigationTitle(project.manifest.name)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    app.closeProject()
                } label: {
                    Label("Projects", systemImage: "chevron.left")
                }
                .disabled(project.isBusy)
                .help("Back to the project list")
            }
        }
        .task { await project.prepare() }
        .alert("Notice", isPresented: Binding(
            get: { project.errorMessage != nil },
            set: { if !$0 { project.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(project.errorMessage ?? "")
        }
    }
}

// MARK: - Preview

struct PreviewCard: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        Card("Preview") {
            ZStack {
                PlayerSurface(player: project.player)
                    .background(Color.black)
                CropOverlay(project: project)
                if !project.previewStatus.isEmpty {
                    Text(project.previewStatus)
                        .font(.callout)
                        .padding(8)
                        .background(.thinMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .frame(height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 12) {
                Picker("Crop for", selection: $project.cropPreview) {
                    ForEach(ClipLayout.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
                Text("Zoom").font(.caption)
                Slider(
                    value: Binding(
                        get: { project.crop(for: project.cropPreview).zoom },
                        set: { project.setCropZoom(project.cropPreview, $0) }
                    ),
                    in: 1...3
                )
                .frame(width: 160)
                Button("Center") { project.resetCrop(project.cropPreview) }
                Spacer()
            }
            Text("Drag on the video to move the \(project.cropPreview == .vertical ? "9:16" : "16:9") crop box. Zoom in to crop tighter. Exports use this box.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    project.togglePlay()
                } label: {
                    Image(systemName: project.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18)
                }
                .help("Play / pause (Space)")
                .disabled(!project.sourceExists)

                Text(TimeCode.format(project.currentTime))
                    .font(.system(.body, design: .monospaced))
                Text("/ \(TimeCode.format(project.duration ?? 0))")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Slider(
                value: Binding(get: { project.currentTime }, set: { project.seek(to: $0) }),
                in: 0...max(project.duration ?? 1, 0.1)
            )
            .disabled(project.duration == nil)

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        project.markInNow()
                    } label: {
                        Label("Mark In (I)", systemImage: "arrow.down.to.line")
                    }
                    TextField("HH:MM:SS.mmm", text: $project.markInText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .onSubmit { project.commitMarkText(.inPoint) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        project.markOutNow()
                    } label: {
                        Label("Mark Out (O)", systemImage: "arrow.up.to.line")
                    }
                    TextField("HH:MM:SS.mmm", text: $project.markOutText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .onSubmit { project.commitMarkText(.outPoint) }
                }
                Spacer()
            }

            Text("Space = play/pause · I = mark In · O = mark Out. Shortcuts pause while you type in a field.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Draws the crop box for the selected layout over the video, and moves it when dragged.
struct CropOverlay: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        GeometryReader { geometry in
            let source = project.sourcePixelSize
            let fit = Self.fittedRect(in: geometry.size, aspect: CGFloat(source.width) / CGFloat(source.height))
            let layout = project.cropPreview
            let rect = project.cropRect(for: layout)
            let box = CGRect(
                x: fit.minX + CGFloat(rect.x) / CGFloat(source.width) * fit.width,
                y: fit.minY + CGFloat(rect.y) / CGFloat(source.height) * fit.height,
                width: CGFloat(rect.width) / CGFloat(source.width) * fit.width,
                height: CGFloat(rect.height) / CGFloat(source.height) * fit.height
            )

            ZStack {
                Path { path in
                    path.addRect(fit)
                    path.addRect(box)
                }
                .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))

                Path { path in path.addRect(box) }
                    .stroke(Color(red: 0x24 / 255, green: 0x60 / 255, blue: 0x30 / 255), lineWidth: 2)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard fit.width > 0, fit.height > 0 else { return }
                        project.setCropCenter(
                            layout,
                            x: Double((value.location.x - fit.minX) / fit.width),
                            y: Double((value.location.y - fit.minY) / fit.height)
                        )
                    }
            )
        }
    }

    /// The rectangle the video occupies inside the player (resizeAspect letterboxing).
    static func fittedRect(in size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        var width = size.width
        var height = size.width / aspect
        if height > size.height {
            height = size.height
            width = size.height * aspect
        }
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
}

/// Hosts AVPlayer without its built-in controls; the app draws its own transport.
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }
}

// MARK: - Manual clip

struct ManualClipCard: View {
    @ObservedObject var project: ProjectModel

    private func fmt(_ value: Double?) -> String {
        value.map(TimeCode.format) ?? "—"
    }

    private var lengthText: String {
        guard let start = project.markIn, let end = project.markOut, end > start else { return "—" }
        return TimeCode.format(end - start)
    }

    var body: some View {
        Card("Manual clip") {
            TextField("Clip title (optional)", text: $project.manualTitle)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 18) {
                Text("In: \(fmt(project.markIn))").font(.system(.body, design: .monospaced))
                Text("Out: \(fmt(project.markOut))").font(.system(.body, design: .monospaced))
                Text("Length: \(lengthText)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Button {
                project.exportManualClip()
            } label: {
                Label("Clip Selection", systemImage: "scissors")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!project.canManualClip)

            if !project.manualRangeValid {
                Text("Set Mark In and Mark Out first (Out must be after In).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Saved to <Project>/clips/manual_<title or timecode>/. Re-encoded with libx264 (crf 18) and AAC. The source video is never modified.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Stage 1

struct Stage1Card: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        Card("Stage 1 · Transcribe & Pack") {
            if let pack = project.manifest.transcript {
                Label("Pack ready · \(pack.cueCount) cues · \(pack.createdAt.formatted(date: .abbreviated, time: .shortened))",
                      systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Color.green)
                Text(pack.folderPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.head)
            } else {
                Label("Not transcribed yet", systemImage: "circle.dashed")
                    .foregroundStyle(.secondary)
            }

            ForEach(project.deps.checks.filter { !$0.ok }) { check in
                Label("\(check.name): \(check.detail)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            }

            HStack(spacing: 12) {
                Button {
                    project.requestTranscribe()
                } label: {
                    Label("Transcribe & Generate Pack", systemImage: "waveform")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!project.deps.allOK || project.isBusy || !project.sourceExists)

                if project.isTranscribing {
                    Button("Cancel", role: .cancel) { project.cancelTranscription() }
                }
            }

            if project.isTranscribing || project.transcribeProgress > 0 {
                ProgressView(value: project.transcribeProgress)
                if !project.transcribeStatus.isEmpty {
                    Text(project.transcribeStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button {
                    project.copyPromptAndRevealPack()
                } label: {
                    Label("Copy AI Prompt + Reveal Pack", systemImage: "doc.on.clipboard")
                }
                .disabled(project.manifest.transcript == nil)
                Spacer()
            }
        }
        .confirmationDialog("Replace the existing transcript pack?",
                            isPresented: $project.showRetranscribeConfirm, titleVisibility: .visible) {
            Button("Replace Pack", role: .destructive) { project.startTranscribe() }
        } message: {
            Text("Running again overwrites the three files in transcript_pack/. Your source video is not changed.")
        }
    }
}

// MARK: - Stage 2

/// Layout, resolution, frame rate and captions. Applies to Stage 2 batch exports and manual clips.
struct ExportSettingsCard: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        Card("Export settings") {
            HStack(spacing: 16) {
                Text("Layout").frame(width: 80, alignment: .leading)
                ForEach(ClipLayout.allCases) { layout in
                    Toggle(layout.label, isOn: Binding(
                        get: { project.exportLayouts.contains(layout) },
                        set: { on in
                            if on { project.exportLayouts.insert(layout) } else { project.exportLayouts.remove(layout) }
                        }
                    ))
                }
                Spacer()
            }

            HStack(spacing: 16) {
                Text("Resolution").frame(width: 80, alignment: .leading)
                Picker("Resolution", selection: $project.exportResolution) {
                    ForEach(ClipResolution.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
                Spacer()
            }

            HStack(spacing: 16) {
                Text("Frame rate").frame(width: 80, alignment: .leading)
                Picker("Frame rate", selection: $project.exportFPS) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
                Spacer()
            }

            Toggle("Burn in subtitles (logo green)", isOn: $project.burnSubtitles)
                .disabled(!project.canBurnSubtitles)

            Text(project.canBurnSubtitles
                 ? "Subtitles come from the Stage 1 transcript. Captions use the logo green with a white edge for contrast."
                 : "Run Stage 1 first. Subtitles come from the transcript.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Vertical centre-crops the 16:9 frame to 9:16. 4K and 60 fps upscale the source, which adds pixels but no new detail, and encode much slower than 1080p.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Files are named like clip_vertical_4K_60fps.mp4 and saved beside transcript.txt.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct Stage2Card: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        Card("Stage 2 · Ingest AI points & batch clip") {
            if project.aiLoaded {
                Label("Loaded \(project.rows.count) clips from \(project.loadedAIFileName ?? "file")",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
            } else {
                Label("Waiting for AI clips JSON file from File 1", systemImage: "hourglass")
                    .foregroundStyle(Color.orange)
            }

            HStack(spacing: 12) {
                Button {
                    chooseAIFile()
                } label: {
                    Label("Load AI Clips JSON…", systemImage: "doc.badge.plus")
                }
                if project.aiLoaded || !project.importErrors.isEmpty {
                    Button("Unload", role: .destructive) { project.unloadAIClips() }
                }
                Spacer()
            }

            ForEach(project.importErrors, id: \.self) { message in
                Label(message, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(Color.red)
            }
            ForEach(project.importWarnings, id: \.self) { message in
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            }

            if let plot = project.plotSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Plot summary").font(.caption.bold())
                    Text(plot)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }

            if project.aiLoaded {
                Toggle(isOn: Binding(get: { project.snapToCues }, set: { project.setSnap($0) })) {
                    Text("Snap to nearest Whisper cue boundary")
                }
                .disabled(project.cues.isEmpty)
                Text(project.cues.isEmpty
                     ? "Run Stage 1 first to enable snapping. With snapping off, the exact AI times are kept."
                     : "With snapping off, the exact AI times are kept. Rows you edit by hand are never overwritten.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Text("On").frame(width: 30, alignment: .leading)
                    Text("#").frame(width: 36, alignment: .leading)
                    Text("Title / reason")
                    Spacer()
                    Text("Start").frame(width: 110, alignment: .leading)
                    Text("End").frame(width: 110, alignment: .leading)
                    Text("").frame(width: 20)
                }
                .font(.caption.bold())
                .foregroundStyle(.secondary)

                ForEach(project.rows) { row in
                    AIClipRowView(row: row, project: project)
                }

                ForEach(project.rowIssues, id: \.self) { issue in
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(Color.red)
                }
            }

            HStack(spacing: 12) {
                Button {
                    project.exportAIClips()
                } label: {
                    Label("Export AI Clips", systemImage: "square.and.arrow.up.on.square")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!project.canExportAI)

                if project.isExporting {
                    Button("Cancel", role: .cancel) { project.cancelExport() }
                }
                Spacer()
                if project.exportedFolder != nil, !project.isExporting {
                    Button {
                        project.revealClips()
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                }
            }

            if !project.canExportAI {
                Text("Export locked: " + project.exportBlockers.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if project.isExporting || project.exportProgress > 0 {
                ProgressView(value: project.exportProgress)
            }
            if !project.exportStatus.isEmpty {
                Text(project.exportStatus).font(.callout)
            }
        }
    }

    private func chooseAIFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json, .plainText]
        panel.message = "Choose the JSON the AI returned for File 1 (.json or .txt)"
        if panel.runModal() == .OK, let url = panel.url {
            project.importAIClips(from: url)
        }
    }
}

struct AIClipRowView: View {
    let row: AIClipRow
    @ObservedObject var project: ProjectModel

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle("", isOn: Binding(get: { row.enabled }, set: { _ in project.toggleRow(row.id) }))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .frame(width: 30, alignment: .leading)

            Text("#\(row.aiId)")
                .font(.system(.body, design: .monospaced))
                .frame(width: 36, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { project.jump(to: row) }
                .help("Click to jump the preview to this clip")

            VStack(alignment: .leading, spacing: 2) {
                TextField("Title", text: Binding(get: { row.title }, set: { project.updateRow(row.id, .title, $0) }))
                    .textFieldStyle(.roundedBorder)
                Text(row.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            TextField("Start", text: Binding(get: { row.startText }, set: { project.updateRow(row.id, .start, $0) }))
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
            TextField("End", text: Binding(get: { row.endText }, set: { project.updateRow(row.id, .end, $0) }))
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)

            Button {
                project.jump(to: row)
            } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderless)
            .help("Jump the preview to this clip")
            .frame(width: 20)
        }
        .opacity(row.enabled ? 1 : 0.45)
    }
}
