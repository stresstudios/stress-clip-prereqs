import Foundation
import AppKit
import AVFoundation

enum AIRowField {
    case title, start, end
}

/// One editable row of the AI clips table.
struct AIClipRow: Identifiable, Equatable {
    let uid = UUID()
    let aiId: Int
    var title: String
    let reason: String
    var enabled = true
    let aiStart: Double
    let aiEnd: Double
    var startText: String
    var endText: String
    var startEdited = false
    var endEdited = false

    var id: UUID { uid }
}

private struct ExportItem {
    let aiId: Int
    let title: String
    let start: Double
    let end: Double
}

/// One open project: its preview player, Stage 1 (transcribe & pack), Stage 2 (AI clips), and exports.
@MainActor
final class ProjectModel: ObservableObject {
    let id: UUID
    @Published private(set) var manifest: ProjectManifest
    @Published private(set) var deps = DependencyStatus.check()
    @Published private(set) var duration: Double?
    @Published var errorMessage: String?

    // Preview
    let player = AVPlayer()
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var previewStatus = ""
    private var timeObserver: Any?
    private var keyMonitor: Any?

    // Manual clip
    @Published var markInText = ""
    @Published var markOutText = ""
    @Published var manualTitle = ""

    // Stage 1
    @Published private(set) var isTranscribing = false
    @Published private(set) var transcribeProgress = 0.0
    @Published private(set) var transcribeStatus = ""
    @Published var showRetranscribeConfirm = false
    @Published private(set) var cues: [LoadedCue] = []

    // Stage 2
    @Published private(set) var plotSummary: String?
    @Published private(set) var rows: [AIClipRow] = []
    @Published private(set) var importErrors: [String] = []
    @Published private(set) var importWarnings: [String] = []
    @Published private(set) var loadedAIFileName: String?

    // Export and log
    @Published private(set) var isExporting = false
    @Published private(set) var exportProgress = 0.0
    @Published private(set) var exportStatus = ""
    @Published private(set) var exportedFolder: URL?
    @Published private(set) var logLines: [String] = []

    // Export settings, applied to both Stage 2 batch exports and manual clips.
    @Published var exportLayouts: Set<ClipLayout> = [.horizontal]
    @Published var exportResolution: ClipResolution = .p1080
    @Published var exportFPS = 30
    @Published var burnSubtitles = true

    // Crop per layout, set by dragging the preview. Source size comes from ffmpeg's probe.
    @Published private(set) var sourceSize: CGSize?
    @Published var cropPreview: ClipLayout = .vertical
    @Published private(set) var crops: [ClipLayout: CropSettings] = [:]

    private var transcribeTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var activeRunner: ProcessRunner?

    enum MarkKind {
        case inPoint, outPoint
    }

    init(manifest: ProjectManifest) {
        self.id = manifest.id
        self.manifest = manifest
        self.markInText = manifest.markInSec.map(TimeCode.format) ?? ""
        self.markOutText = manifest.markOutSec.map(TimeCode.format) ?? ""
    }

    // MARK: - Derived state

    var isBusy: Bool { isTranscribing || isExporting }
    var sourceExists: Bool { FileManager.default.fileExists(atPath: manifest.sourcePath) }
    var clipsFolder: URL { manifest.outputFolderURL.appendingPathComponent("clips", isDirectory: true) }
    var packFolder: URL { manifest.outputFolderURL.appendingPathComponent("transcript_pack", isDirectory: true) }
    var snapToCues: Bool { manifest.snapToCues ?? true }
    var markIn: Double? { manifest.markInSec }
    var markOut: Double? { manifest.markOutSec }
    var aiLoaded: Bool { !rows.isEmpty && importErrors.isEmpty }

    var manualRangeValid: Bool {
        guard let start = markIn, let end = markOut, end > start else { return false }
        if let duration { return end <= duration + 0.05 }
        return true
    }

    var canManualClip: Bool {
        manualRangeValid && !isBusy && sourceExists && deps.ffmpegOK
    }

    var enabledRows: [AIClipRow] { rows.filter(\.enabled) }

    /// Timing problems among enabled rows, re-checked after every edit.
    var rowIssues: [String] {
        var issues: [String] = []
        var spans: [(id: Int, start: Double, end: Double)] = []
        for row in enabledRows {
            guard let start = TimeCode.parse(row.startText) else {
                issues.append("Clip \(row.aiId): start is not a valid time.")
                continue
            }
            guard let end = TimeCode.parse(row.endText) else {
                issues.append("Clip \(row.aiId): end is not a valid time.")
                continue
            }
            if end <= start {
                issues.append("Clip \(row.aiId): end must be after start.")
            }
            if let duration, end > duration + 0.05 {
                issues.append("Clip \(row.aiId): end is past the video length.")
            }
            spans.append((row.aiId, start, end))
        }
        let sorted = spans.sorted { $0.start < $1.start }
        for (previous, next) in zip(sorted, sorted.dropFirst()) where next.start < previous.end {
            issues.append("Clips \(previous.id) and \(next.id) overlap.")
        }
        return issues
    }

    /// Stage 2 gate: empty while the AI file is not loaded and valid.
    var exportBlockers: [String] {
        var reasons: [String] = []
        if !aiLoaded {
            reasons.append("Waiting for AI clips JSON file from File 1")
        } else if enabledRows.isEmpty {
            reasons.append("enable at least one clip")
        } else if !rowIssues.isEmpty {
            reasons.append("fix the clip timing issues")
        }
        if !sourceExists { reasons.append("source video is missing") }
        if !deps.ffmpegOK { reasons.append("ffmpeg is missing") }
        if isBusy { reasons.append("another task is running") }
        if exportLayouts.isEmpty { reasons.append("pick at least one export layout") }
        if sourceSize == nil { reasons.append("could not read the source video size") }
        if WatermarkSettings.enabled, !WatermarkAssets.missing.isEmpty {
            reasons.append("watermark file missing: " + WatermarkAssets.missing.joined(separator: ", "))
        }
        return reasons
    }

    // MARK: - Crop

    func crop(for layout: ClipLayout) -> CropSettings { crops[layout] ?? CropSettings() }

    var sourcePixelSize: (width: Int, height: Int) {
        let size = sourceSize ?? CGSize(width: 1920, height: 1080)
        return (Int(size.width), Int(size.height))
    }

    func cropRect(for layout: ClipLayout) -> PixelRect {
        let source = sourcePixelSize
        return layout.cropRect(sourceWidth: source.width, sourceHeight: source.height, settings: crop(for: layout))
    }

    func setCropCenter(_ layout: ClipLayout, x: Double, y: Double) {
        var settings = crop(for: layout)
        settings.centerX = min(1, max(0, x))
        settings.centerY = min(1, max(0, y))
        crops[layout] = settings
    }

    func setCropZoom(_ layout: ClipLayout, _ zoom: Double) {
        var settings = crop(for: layout)
        settings.zoom = min(3, max(1, zoom))
        crops[layout] = settings
    }

    func resetCrop(_ layout: ClipLayout) {
        crops[layout] = CropSettings()
    }

    /// Layouts in display order, so file names and progress stay predictable.
    var selectedLayouts: [ClipLayout] { ClipLayout.allCases.filter { exportLayouts.contains($0) } }

    var canBurnSubtitles: Bool { !cues.isEmpty }

    var canExportAI: Bool { exportBlockers.isEmpty }

    // MARK: - Lifecycle

    func prepare() async {
        refreshDependencies()
        installKeyMonitor()
        installTimeObserver()

        if !sourceExists {
            previewStatus = "Source video not found: \(manifest.sourcePath)"
            appendLog(previewStatus)
        }

        if sourceExists {
            let probed = await probeDuration()
            duration = probed ?? manifest.durationSec
            sourceSize = await probeSize()
            if let probed, manifest.durationSec != probed {
                manifest.durationSec = probed
                saveManifest()
            }
            await loadPreview()
        }

        loadCuesFromPack()

        if let path = manifest.aiClipsPath {
            if FileManager.default.fileExists(atPath: path) {
                loadAIClips(from: URL(fileURLWithPath: path), persist: false)
            } else {
                manifest.aiClipsPath = nil
                saveManifest()
                appendLog("The previously loaded AI clips file is missing; load it again.")
            }
        }

        if let playhead = manifest.lastPlayheadSec, playhead > 0 {
            seek(to: playhead)
        }
    }

    /// Persists playhead and tears down observers. Called when returning to the launcher.
    func close() {
        if player.rate != 0 { player.pause() }
        manifest.lastPlayheadSec = currentTime
        saveManifest()
        if let token = timeObserver {
            player.removeTimeObserver(token)
            timeObserver = nil
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    func refreshDependencies() {
        deps = DependencyStatus.check()
    }

    // MARK: - Preview

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleKey(event) ?? event
            }
        }
    }

    /// Space, I and O. Keys go to the text field when one is being edited.
    private func handleKey(_ event: NSEvent) -> NSEvent? {
        if NSApp.keyWindow?.firstResponder is NSTextView { return event }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        guard modifiers.isEmpty, let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
        switch key {
        case " ":
            togglePlay()
        case "i":
            markInNow()
        case "o":
            markOutNow()
        default:
            return event
        }
        return nil
    }

    private func installTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                self.isPlaying = self.player.rate != 0
            }
        }
    }

    func togglePlay() {
        if player.rate != 0 {
            player.pause()
            manifest.lastPlayheadSec = currentTime
            saveManifest()
        } else {
            player.play()
        }
        isPlaying = player.rate != 0
    }

    func seek(to seconds: Double) {
        var target = max(0, seconds)
        if let duration { target = min(target, duration) }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = target
    }

    private func setPlayerItem(_ url: URL) {
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
    }

    /// MP4 and MOV play directly. MKV gets a low-res H.264 preview copy in Application Support.
    private func loadPreview() async {
        let source = manifest.sourceURL
        let ext = source.pathExtension.lowercased()
        if ext == "mp4" || ext == "mov" {
            setPlayerItem(source)
            return
        }

        let proxy = AppPaths.previewsDir.appendingPathComponent("\(id.uuidString).mp4")
        if !FileManager.default.fileExists(atPath: proxy.path) {
            previewStatus = "Preparing a preview copy (MKV can't play natively)…"
            let total = duration ?? 0
            let runner = ProcessRunner()
            activeRunner = runner
            let code = (try? await runner.run(Tools.ffmpegPath, FFmpegArgs.proxy(input: source, output: proxy)) { line in
                if let fraction = FFmpegArgs.progressFraction(line, total: total) {
                    Task { @MainActor in self.previewStatus = "Preparing preview… \(Int(fraction * 100))%" }
                }
            }) ?? -1
            activeRunner = nil
            guard code == 0 else {
                previewStatus = "Could not prepare a preview (ffmpeg exit \(code)). Transcription and export still work."
                appendLog(previewStatus)
                return
            }
        }
        previewStatus = ""
        setPlayerItem(proxy)
    }

    /// Reads the first video stream's size from ffmpeg's "Stream ... Video: ... 1920x1080" line.
    private func probeSize() async -> CGSize? {
        let box = LockedBox<String>()
        _ = try? await ProcessRunner().run(Tools.ffmpegPath,
                                           ["-hide_banner", "-nostdin", "-i", manifest.sourcePath]) { line in
            guard line.contains("Video:"), box.value == nil,
                  let range = line.range(of: #"\d{2,5}x\d{2,5}"#, options: .regularExpression) else { return }
            box.set(String(line[range]))
        }
        guard let parts = box.value?.split(separator: "x"), parts.count == 2,
              let width = Double(parts[0]), let height = Double(parts[1]) else { return nil }
        return CGSize(width: width, height: height)
    }

    private func probeDuration() async -> Double? {
        let box = LockedBox<Double>()
        _ = try? await ProcessRunner().run(Tools.ffmpegPath,
                                           ["-hide_banner", "-nostdin", "-i", manifest.sourcePath]) { line in
            if let seconds = TimeCode.duration(fromFFmpegLine: line) {
                box.set(seconds)
            }
        }
        return box.value
    }

    // MARK: - Marks

    func markInNow() { setMark(.inPoint, currentTime) }
    func markOutNow() { setMark(.outPoint, currentTime) }

    func commitMarkText(_ kind: MarkKind) {
        let text = kind == .inPoint ? markInText : markOutText
        guard let value = TimeCode.parse(text) else {
            errorMessage = "Type a time as HH:MM:SS.mmm (or plain seconds)."
            return
        }
        setMark(kind, value)
    }

    private func setMark(_ kind: MarkKind, _ value: Double) {
        let clamped = duration.map { min(max(0, value), $0) } ?? max(0, value)
        switch kind {
        case .inPoint:
            manifest.markInSec = clamped
            markInText = TimeCode.format(clamped)
        case .outPoint:
            manifest.markOutSec = clamped
            markOutText = TimeCode.format(clamped)
        }
        saveManifest()
    }

    // MARK: - Stage 1: transcribe & pack

    func requestTranscribe() {
        if manifest.transcript != nil {
            showRetranscribeConfirm = true
        } else {
            startTranscribe()
        }
    }

    func startTranscribe() {
        refreshDependencies()
        guard deps.allOK else {
            let missing = deps.checks.filter { !$0.ok }.map(\.detail).joined(separator: "\n")
            errorMessage = "Install or place these before transcribing:\n" + missing
            return
        }
        guard sourceExists else {
            errorMessage = "The source video is missing, so it can't be transcribed."
            return
        }
        guard !isBusy else { return }
        isTranscribing = true
        transcribeProgress = 0
        transcribeStatus = "Starting…"
        transcribeTask = Task { await self.runTranscribe() }
    }

    func cancelTranscription() {
        transcribeTask?.cancel()
        activeRunner?.terminate()
    }

    private func runTranscribe() async {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("LocalClipper-\(UUID().uuidString)", isDirectory: true)
        let runner = ProcessRunner()
        activeRunner = runner

        defer {
            try? fm.removeItem(at: workDir)
            activeRunner = nil
            isTranscribing = false
        }

        do {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            transcribeStatus = "Extracting audio, then transcribing with whisper-cli (small.en)…"
            appendLog(transcribeStatus)

            let result = try await WhisperPipeline.run(
                source: manifest.sourceURL,
                duration: duration,
                workDir: workDir,
                runner: runner,
                log: { line in Task { @MainActor in self.appendLog(line) } },
                progress: { value in Task { @MainActor in self.transcribeProgress = value } }
            )
            guard !result.isEmpty else { throw TranscriptionError.noSpeech }

            try fm.createDirectory(at: packFolder, withIntermediateDirectories: true)
            let written = try PackWriter.write(cues: result, streamName: manifest.name, folder: packFolder)
            manifest.transcript = TranscriptPack(
                folderPath: packFolder.path,
                srtPath: written.srt.path,
                timestampsPath: written.timestamps.path,
                transcriptPath: written.transcript.path,
                cueCount: result.count,
                createdAt: Date()
            )
            saveManifest()
            loadCuesFromPack()

            transcribeStatus = "Done: \(result.count) cues written to transcript_pack/"
            appendLog(transcribeStatus)
        } catch is CancellationError {
            transcribeStatus = "Cancelled"
            appendLog("Transcription cancelled.")
        } catch {
            transcribeStatus = "Failed"
            appendLog("Transcription failed: \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    private func loadCuesFromPack() {
        guard let pack = manifest.transcript else {
            cues = []
            applySnap()
            return
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: pack.timestampsPath)),
              let list = try? JSONDecoder().decode([Cue].self, from: data) else {
            cues = []
            appendLog("The transcript pack timestamps file is missing. Run Stage 1 again.")
            return
        }
        let text = (try? String(contentsOfFile: pack.transcriptPath, encoding: .utf8)) ?? ""
        let lines = text.components(separatedBy: "\n")
        cues = list.enumerated().map { index, cue in
            LoadedCue(cue: cue, text: index < lines.count ? lines[index] : "")
        }
        applySnap()
    }

    func copyPromptAndRevealPack() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PackWriter.copyPrompt, forType: .string)
        NSWorkspace.shared.open(packFolder)
        appendLog("Copied the AI prompt and opened transcript_pack/.")
    }

    // MARK: - Stage 2: AI clips

    func importAIClips(from url: URL) {
        loadAIClips(from: url, persist: true)
    }

    func loadAIClips(from url: URL, persist: Bool) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            clearAI()
            importErrors = ["Could not read \(url.lastPathComponent) as UTF-8 text."]
            importWarnings = []
            return
        }

        let report = AIClipsImporter.parse(text, videoDuration: duration)
        importWarnings = report.warnings
        importErrors = report.errors

        guard report.errors.isEmpty, let document = report.document else {
            clearAI()
            appendLog("AI clips file rejected with \(report.errors.count) error(s).")
            return
        }

        plotSummary = document.plot_summary
        rows = document.clips.map { dto in
            AIClipRow(
                aiId: dto.id,
                title: dto.title,
                reason: dto.reason,
                aiStart: TimeCode.parse(dto.start) ?? 0,
                aiEnd: TimeCode.parse(dto.end) ?? 0,
                startText: "",
                endText: ""
            )
        }.sorted { $0.aiStart < $1.aiStart }
        loadedAIFileName = url.lastPathComponent
        applySnap()

        if persist {
            manifest.aiClipsPath = url.path
            saveManifest()
        }
        appendLog("Loaded \(rows.count) clip(s) from \(url.lastPathComponent).")
    }

    func unloadAIClips() {
        clearAI()
        importErrors = []
        importWarnings = []
        manifest.aiClipsPath = nil
        saveManifest()
    }

    private func clearAI() {
        rows = []
        plotSummary = nil
        loadedAIFileName = nil
    }

    func setSnap(_ on: Bool) {
        manifest.snapToCues = on
        saveManifest()
        applySnap()
    }

    /// Fills start/end from the AI times, or from the nearest Whisper cue boundary when snapping.
    /// Rows the user edited by hand keep their typed values.
    func applySnap() {
        let starts = cues.map { $0.cue.startSec }
        let ends = cues.map { $0.cue.endSec }
        let useSnap = snapToCues && !cues.isEmpty
        for index in rows.indices {
            if !rows[index].startEdited {
                let value = useSnap ? (CueSnapper.nearest(rows[index].aiStart, in: starts) ?? rows[index].aiStart)
                                    : rows[index].aiStart
                rows[index].startText = TimeCode.format(value)
            }
            if !rows[index].endEdited {
                let value = useSnap ? (CueSnapper.nearest(rows[index].aiEnd, in: ends) ?? rows[index].aiEnd)
                                    : rows[index].aiEnd
                rows[index].endText = TimeCode.format(value)
            }
        }
    }

    func updateRow(_ rowID: UUID, _ field: AIRowField, _ text: String) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        switch field {
        case .title:
            rows[index].title = text
        case .start:
            rows[index].startText = text
            rows[index].startEdited = true
        case .end:
            rows[index].endText = text
            rows[index].endEdited = true
        }
    }

    func toggleRow(_ rowID: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        rows[index].enabled.toggle()
    }

    func jump(to row: AIClipRow) {
        seek(to: TimeCode.parse(row.startText) ?? row.aiStart)
    }

    func exportAIClips() {
        guard canExportAI else { return }
        let items: [ExportItem] = enabledRows.compactMap { row in
            guard let start = TimeCode.parse(row.startText), let end = TimeCode.parse(row.endText) else { return nil }
            return ExportItem(aiId: row.aiId, title: row.title, start: start, end: end)
        }
        isExporting = true
        exportProgress = 0
        exportedFolder = nil
        exportStatus = "Preparing…"
        exportTask = Task { await self.runAIExport(items) }
    }

    private func runAIExport(_ items: [ExportItem]) async {
        defer {
            activeRunner = nil
            isExporting = false
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: clipsFolder, withIntermediateDirectories: true)
        } catch {
            exportStatus = "Could not create clips/: \(error.localizedDescription)"
            appendLog(exportStatus)
            return
        }
        exportedFolder = clipsFolder

        var succeeded = 0
        let total = items.count
        let layoutCount = max(1, selectedLayouts.count)
        let jobTotal = total * layoutCount
        if burnSubtitles && !canBurnSubtitles {
            appendLog("No transcript pack loaded, so these clips have no subtitles. Run Stage 1 first.")
        }
        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }

            let title = PathSanitizer.component(item.title).isEmpty ? "clip" : PathSanitizer.component(item.title)
            let folder = UniqueName.directory(clipsFolder.appendingPathComponent("\(item.aiId)_\(title)", isDirectory: true))
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            } catch {
                appendLog("Could not create \(folder.lastPathComponent): \(error.localizedDescription)")
                continue
            }

            exportStatus = "Exporting \(index + 1) of \(total): \(title)"
            let written = await renderLayouts(start: item.start, end: item.end, fileBase: title, folder: folder,
                                              jobOffset: index * layoutCount, jobTotal: jobTotal)
            if written > 0 {
                succeeded += 1
                writeTranscriptSlice(start: item.start, end: item.end, folder: folder)
            } else {
                // The folder was created by this export, so removing it is safe; the source is never touched.
                try? fm.removeItem(at: folder)
            }
            exportProgress = Double(index + 1) / Double(total)
        }

        exportStatus = Task.isCancelled
            ? "Cancelled after \(succeeded) of \(total) clips."
            : "Done: \(succeeded) of \(total) clips exported."
        appendLog(exportStatus)
    }

    private func writeTranscriptSlice(start: Double, end: Double, folder: URL) {
        guard !cues.isEmpty else {
            appendLog("No transcript pack loaded, so transcript.txt was skipped for this clip.")
            return
        }
        let lines = cues
            .filter { $0.cue.startSec < end && $0.cue.endSec > start }
            .map(\.text)
        let body = lines.isEmpty ? "(no dialogue in this range)" : lines.joined(separator: "\n")
        do {
            try (body + "\n").write(to: folder.appendingPathComponent("transcript.txt"),
                                    atomically: true, encoding: .utf8)
        } catch {
            appendLog("Could not write transcript.txt: \(error.localizedDescription)")
        }
    }

    // MARK: - Manual clip

    func exportManualClip() {
        guard canManualClip, let start = markIn, let end = markOut else { return }
        let title = PathSanitizer.component(manualTitle)
        let range = "\(TimeCode.format(start).replacingOccurrences(of: ":", with: "-"))_to_"
            + TimeCode.format(end).replacingOccurrences(of: ":", with: "-")
        let name = title.isEmpty ? range : title

        isExporting = true
        exportProgress = 0
        exportedFolder = nil
        exportStatus = "Exporting manual clip…"
        exportTask = Task { await self.runManualExport(start: start, end: end, name: name) }
    }

    private func runManualExport(start: Double, end: Double, name: String) async {
        defer {
            activeRunner = nil
            isExporting = false
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: clipsFolder, withIntermediateDirectories: true)
        } catch {
            exportStatus = "Could not create clips/: \(error.localizedDescription)"
            appendLog(exportStatus)
            return
        }
        exportedFolder = clipsFolder

        let folder = UniqueName.directory(clipsFolder.appendingPathComponent("manual_\(name)", isDirectory: true))
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            exportStatus = "Could not create \(folder.lastPathComponent): \(error.localizedDescription)"
            appendLog(exportStatus)
            return
        }

        let written = await renderLayouts(start: start, end: end, fileBase: name, folder: folder,
                                          jobOffset: 0, jobTotal: max(1, selectedLayouts.count))
        if written > 0 {
            exportStatus = "Done: manual clip saved to clips/\(folder.lastPathComponent)/"
        } else {
            try? fm.removeItem(at: folder)
            exportStatus = "Manual clip failed. Check the log for ffmpeg output."
        }
        exportProgress = 1
        appendLog(exportStatus)
    }

    /// Exports one clip in every selected layout into `folder`. Returns how many files were written.
    /// `jobOffset`/`jobTotal` place this clip's encodes inside the whole run's progress bar.
    private func renderLayouts(start: Double, end: Double, fileBase: String, folder: URL,
                               jobOffset: Int, jobTotal: Int) async -> Int {
        let fm = FileManager.default
        let subtitleFolder = fm.temporaryDirectory
            .appendingPathComponent("LocalClipper-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: subtitleFolder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: subtitleFolder) }

        var written = 0
        for (position, layout) in selectedLayouts.enumerated() {
            if Task.isCancelled { break }

            var overlays: [SubtitleOverlay] = []
            if burnSubtitles && canBurnSubtitles {
                do {
                    overlays = try SubtitleBuilder.overlays(
                        cues: cues, clipStart: start, clipEnd: end, layout: layout,
                        resolution: exportResolution, folder: subtitleFolder)
                } catch {
                    appendLog("Subtitle rendering failed, exporting without captions: \(error.localizedDescription)")
                }
            }

            let fileName = "\(fileBase)_\(layout.tag)_\(exportResolution.label)_\(exportFPS)fps.mp4"
            let file = folder.appendingPathComponent(fileName)
            appendLog("ffmpeg → \(folder.lastPathComponent)/\(fileName)")

            let watermark: WatermarkPlan?
            if WatermarkSettings.enabled {
                guard let markURL = layout == .vertical ? WatermarkAssets.stressMark : WatermarkAssets.rotation,
                      let outroURL = WatermarkAssets.outro else {
                    appendLog("Watermark files are missing, so \(fileName) was not exported.")
                    continue
                }
                watermark = WatermarkPlan.make(layout: layout, resolution: exportResolution,
                                               clipLength: end - start, markURL: markURL, outroURL: outroURL)
            } else {
                watermark = nil
            }

            let job = jobOffset + position
            let code = await encode(start: start, end: end, layout: layout, crop: cropRect(for: layout),
                                    overlays: overlays, watermark: watermark,
                                    destination: file) { fraction in
                Task { @MainActor in self.exportProgress = (Double(job) + fraction) / Double(jobTotal) }
            }

            if code == 0, fm.fileExists(atPath: file.path) {
                written += 1
            } else {
                appendLog("✗ \(fileName) failed (exit \(code))")
                // This file was created by this export, so removing it is safe.
                try? fm.removeItem(at: file)
            }
        }
        return written
    }

    /// Runs one libx264/AAC export through ffmpeg. Returns the process exit status.
    private func encode(start: Double, end: Double, layout: ClipLayout, crop: PixelRect,
                        overlays: [SubtitleOverlay], watermark: WatermarkPlan?,
                        destination: URL, progress: @escaping @Sendable (Double) -> Void) async -> Int32 {
        let runner = ProcessRunner()
        activeRunner = runner
        let length = end - start
        let arguments = FFmpegArgs.export(input: manifest.sourceURL, start: start, length: length,
                                          layout: layout, resolution: exportResolution, fps: exportFPS,
                                          crop: crop, overlays: overlays, watermark: watermark,
                                          output: destination)
        return (try? await runner.run(Tools.ffmpegPath, arguments) { line in
            if let fraction = FFmpegArgs.progressFraction(line, total: length) {
                progress(fraction)
            } else if !FFmpegArgs.isProgressNoise(line) {
                Task { @MainActor in self.appendLog(line) }
            }
        }) ?? -1
    }

    func cancelExport() {
        exportTask?.cancel()
        activeRunner?.terminate()
    }

    func revealClips() {
        try? FileManager.default.createDirectory(at: clipsFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(clipsFolder)
    }

    // MARK: - Persistence and logging

    private func saveManifest() {
        manifest.updatedAt = Date()
        do {
            try ProjectStore.save(manifest)
        } catch {
            errorMessage = "Could not save the project: \(error.localizedDescription)"
        }
    }

    private func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 2_000 {
            logLines.removeFirst(logLines.count - 2_000)
        }
    }
}
