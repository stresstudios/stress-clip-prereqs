import Foundation

enum TranscriptionError: LocalizedError {
    case extractFailed(Int32)
    case whisperFailed(Int32)
    case noSpeech

    var errorDescription: String? {
        switch self {
        case .extractFailed(let code): return "ffmpeg could not extract audio (exit \(code))."
        case .whisperFailed(let code): return "whisper-cli failed (exit \(code))."
        case .noSpeech: return "Whisper produced no timestamped speech segments."
        }
    }
}

struct TranscribedCue {
    let cue: Cue
    let text: String
}

/// Thread-safe holder for values written from process output callbacks.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T?

    func set(_ value: T) {
        lock.lock()
        stored = value
        lock.unlock()
    }

    var value: T? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

final class SegmentCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TranscribedCue] = []

    func add(_ item: TranscribedCue) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    func all() -> [TranscribedCue] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

enum WhisperPipeline {
    /// ffmpeg → 16 kHz mono 16-bit WAV in `workDir`, then whisper-cli (small.en).
    static func run(source: URL,
                    duration: Double?,
                    workDir: URL,
                    runner: ProcessRunner,
                    log: @escaping @Sendable (String) -> Void,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscribedCue] {
        let wav = workDir.appendingPathComponent("audio-16k-mono.wav")
        let total = duration ?? 0

        let extractCode = try await runner.run(Tools.ffmpegPath,
                                               FFmpegArgs.extractAudio(input: source, output: wav)) { line in
            if let fraction = FFmpegArgs.progressFraction(line, total: total) {
                progress(0.1 * fraction)
            } else if !FFmpegArgs.isProgressNoise(line) {
                log(line)
            }
        }
        try Task.checkCancellation()
        guard extractCode == 0, FileManager.default.fileExists(atPath: wav.path) else {
            throw TranscriptionError.extractFailed(extractCode)
        }
        progress(0.1)

        let threads = max(2, ProcessInfo.processInfo.activeProcessorCount)
        let collector = SegmentCollector()
        let whisperArgs = [
            "-m", Tools.modelPath.path,
            "-f", wav.path,
            "-l", "en",
            "-t", String(threads),
            "-pp"
        ]
        let whisperCode = try await runner.run(Tools.whisperPath, whisperArgs) { line in
            if let p = WhisperPipeline.percent(line) {
                progress(0.1 + 0.9 * p)
            } else if let segment = WhisperPipeline.parseSegment(line) {
                collector.add(segment)
                log(line)
            } else {
                log(line)
            }
        }
        try Task.checkCancellation()
        guard whisperCode == 0 else { throw TranscriptionError.whisperFailed(whisperCode) }

        let sorted = collector.all().sorted { $0.cue.startSec < $1.cue.startSec }
        let numbered = sorted.enumerated().map { index, item in
            TranscribedCue(
                cue: Cue(id: index + 1, start: item.cue.start, end: item.cue.end,
                         startSec: item.cue.startSec, endSec: item.cue.endSec),
                text: item.text
            )
        }
        progress(1)
        return numbered
    }

    private static let segmentRegex = try? NSRegularExpression(
        pattern: #"^\[(\d+:\d{2}:\d{2}\.\d{3}) --> (\d+:\d{2}:\d{2}\.\d{3})\]\s*(.*)$"#
    )

    /// Parses "[00:00:01.000 --> 00:00:04.000]   text" lines printed by whisper-cli.
    static func parseSegment(_ line: String) -> TranscribedCue? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let regex = segmentRegex,
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let r1 = Range(match.range(at: 1), in: trimmed),
              let r2 = Range(match.range(at: 2), in: trimmed),
              let r3 = Range(match.range(at: 3), in: trimmed),
              let start = TimeCode.parse(String(trimmed[r1])),
              let end = TimeCode.parse(String(trimmed[r2])) else { return nil }

        let text = String(trimmed[r3])
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != "[BLANK_AUDIO]", end > start else { return nil }

        return TranscribedCue(
            cue: Cue(id: 0, start: TimeCode.format(start), end: TimeCode.format(end),
                     startSec: start, endSec: end),
            text: text
        )
    }

    /// "progress = 42%" → 0.42
    static func percent(_ line: String) -> Double? {
        guard let range = line.range(of: #"progress = *\d+%"#, options: .regularExpression) else { return nil }
        let digits = line[range].filter { $0.isNumber }
        return Double(digits).map { $0 / 100 }
    }
}

enum PackWriter {
    static let contractLines: [String] = [
        "---CLIP_CONTRACT_START---",
        "ROLE: Video clip selector for a local FFmpeg clipper.",
        "TASK: Infer the main plot/themes from this transcript, then return ONLY valid JSON matching SCHEMA.",
        "COUNT: 10 to 15 clips (30-90s each, clean sentence boundaries, no overlapping ranges).",
        #"SCHEMA: {"plot_summary":"string","clips":[{"id":1,"title":"short_slug","start":"HH:MM:SS","end":"HH:MM:SS","reason":"1 line"}]}"#,
        "RULES: Use timestamps present in this file only. No markdown fences outside JSON.",
        "---CLIP_CONTRACT_END---"
    ]

    static let copyPrompt = "Follow the contract at the top of this file and return the JSON."

    struct Written {
        let srt: URL
        let timestamps: URL
        let transcript: URL
    }

    /// Writes `<Stream>_full.srt`, `<Stream>_timestamps.json` and `<Stream>_transcript.txt`.
    /// Only these three app-generated files are written; nothing else in the folder is touched.
    static func write(cues: [TranscribedCue], streamName: String, folder: URL) throws -> Written {
        let base = PathSanitizer.component(streamName)

        var srt = contractLines.joined(separator: "\n") + "\n\n"
        srt += cues.map { item in
            "\(item.cue.id)\n\(TimeCode.formatSRT(item.cue.startSec)) --> \(TimeCode.formatSRT(item.cue.endSec))\n\(item.text)"
        }.joined(separator: "\n\n")
        srt += "\n"

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let json = try encoder.encode(cues.map(\.cue))

        let transcript = cues.map(\.text).joined(separator: "\n") + "\n"

        let written = Written(
            srt: folder.appendingPathComponent("\(base)_full.srt"),
            timestamps: folder.appendingPathComponent("\(base)_timestamps.json"),
            transcript: folder.appendingPathComponent("\(base)_transcript.txt")
        )
        try srt.write(to: written.srt, atomically: true, encoding: .utf8)
        try json.write(to: written.timestamps, options: .atomic)
        try transcript.write(to: written.transcript, atomically: true, encoding: .utf8)
        return written
    }
}
