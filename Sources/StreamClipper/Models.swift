import Foundation

// MARK: - Project manifest (JSON in Application Support)

struct TranscriptPack: Codable, Equatable {
    var folderPath: String
    var srtPath: String
    var timestampsPath: String
    var transcriptPath: String
    var cueCount: Int
    var createdAt: Date
}

struct ProjectManifest: Codable, Identifiable, Equatable {
    var id: UUID
    /// Stream Name, sanitized.
    var name: String
    /// Folder actually created on disk (may carry a " (2)" suffix).
    var folderName: String
    var sourcePath: String
    var parentFolderPath: String
    var createdAt: Date
    var updatedAt: Date
    var durationSec: Double?
    var transcript: TranscriptPack?
    var aiClipsPath: String?
    var snapToCues: Bool?
    var lastPlayheadSec: Double?
    var markInSec: Double?
    var markOutSec: Double?

    var sourceURL: URL { URL(fileURLWithPath: sourcePath) }

    var outputFolderURL: URL {
        URL(fileURLWithPath: parentFolderPath, isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }
}

// MARK: - Stage 1 artifacts

/// One Whisper segment. The timestamps JSON file is an array of these.
struct Cue: Codable, Equatable {
    let id: Int
    let start: String
    let end: String
    let startSec: Double
    let endSec: Double
}

struct LoadedCue: Equatable {
    let cue: Cue
    let text: String
}

// MARK: - Stage 2 AI clips file (schema from the contract in File 1)

struct AIClipDTO: Decodable {
    let id: Int
    let title: String
    let start: String
    let end: String
    let reason: String
}

struct AIClipsDocument: Decodable {
    let plot_summary: String
    let clips: [AIClipDTO]
}

struct AIClipsReport {
    var document: AIClipsDocument?
    var errors: [String] = []
    var warnings: [String] = []
}

enum AIClipsImporter {
    static func parse(_ raw: String, videoDuration: Double?) -> AIClipsReport {
        var report = AIClipsReport()

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.firstIndex(of: "{"), let close = trimmed.lastIndex(of: "}"), open <= close else {
            report.errors.append("No JSON object found. Load the JSON the AI returned; it must start with { and end with }.")
            return report
        }
        let json = String(trimmed[open...close])

        let document: AIClipsDocument
        do {
            document = try JSONDecoder().decode(AIClipsDocument.self, from: Data(json.utf8))
        } catch {
            report.errors.append("Schema error: " + describe(error))
            return report
        }

        if document.plot_summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            report.errors.append("plot_summary is empty.")
        }
        if document.clips.isEmpty {
            report.errors.append("clips is empty.")
        }

        var seenIDs = Set<Int>()
        var spans: [(id: Int, start: Double, end: Double)] = []

        for (index, clip) in document.clips.enumerated() {
            let label = "clips[\(index)] (id \(clip.id))"
            if !seenIDs.insert(clip.id).inserted {
                report.errors.append("Duplicate id \(clip.id).")
            }
            if clip.title.trimmingCharacters(in: .whitespaces).isEmpty {
                report.errors.append("\(label): title is empty.")
            }
            guard let start = TimeCode.parse(clip.start) else {
                report.errors.append("\(label): start \"\(clip.start)\" is not HH:MM:SS.")
                continue
            }
            guard let end = TimeCode.parse(clip.end) else {
                report.errors.append("\(label): end \"\(clip.end)\" is not HH:MM:SS.")
                continue
            }
            if end <= start {
                report.errors.append("\(label): end must be after start.")
                continue
            }
            if let duration = videoDuration, end > duration + 0.05 {
                report.errors.append("\(label): end is past the video length (\(TimeCode.format(duration))).")
            }
            let length = end - start
            if length < 30 || length > 90 {
                report.warnings.append("\(label): \(Int(length.rounded()))s is outside the 30–90s guideline.")
            }
            spans.append((clip.id, start, end))
        }

        if !(10...15).contains(document.clips.count) {
            report.warnings.append("Found \(document.clips.count) clips; the contract asks for 10 to 15.")
        }

        let sorted = spans.sorted { $0.start < $1.start }
        for (previous, next) in zip(sorted, sorted.dropFirst()) where next.start < previous.end {
            report.errors.append("Clips \(previous.id) and \(next.id) overlap.")
        }

        report.document = document
        return report
    }

    static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }

        func path(_ context: DecodingError.Context) -> String {
            var out = ""
            for key in context.codingPath {
                if let index = key.intValue {
                    out += "[\(index)]"
                } else {
                    out += out.isEmpty ? key.stringValue : ".\(key.stringValue)"
                }
            }
            return out.isEmpty ? "top level" : out
        }

        switch decoding {
        case .keyNotFound(let key, let context):
            return "missing required field \"\(key.stringValue)\" at \(path(context))."
        case .typeMismatch(_, let context):
            return "wrong type at \(path(context)) (\(context.debugDescription))."
        case .valueNotFound(_, let context):
            return "empty value at \(path(context))."
        case .dataCorrupted(let context):
            return "\(context.debugDescription) at \(path(context))."
        @unknown default:
            return error.localizedDescription
        }
    }
}

enum CueSnapper {
    static func nearest(_ value: Double, in candidates: [Double]) -> Double? {
        candidates.min { abs($0 - value) < abs($1 - value) }
    }
}
