import Foundation

// MARK: - Time codes

enum TimeCode {
    /// Parses "SS", "MM:SS" or "HH:MM:SS" (decimals allowed) into seconds.
    static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value >= 0, value.isFinite else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// "HH:MM:SS.mmm"
    static func format(_ seconds: Double) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d",
                      ms / 3_600_000, (ms % 3_600_000) / 60_000, (ms % 60_000) / 1_000, ms % 1_000)
    }

    /// "HH:MM:SS,mmm" as used in SRT files.
    static func formatSRT(_ seconds: Double) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d",
                      ms / 3_600_000, (ms % 3_600_000) / 60_000, (ms % 60_000) / 1_000, ms % 1_000)
    }

    /// Reads the duration from an ffmpeg "Duration: HH:MM:SS.xx" line.
    static func duration(fromFFmpegLine line: String) -> Double? {
        guard let range = line.range(of: #"Duration: \d+:\d{2}:\d{2}(\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        return parse(String(line[range]).replacingOccurrences(of: "Duration: ", with: ""))
    }
}

// MARK: - File names

enum PathSanitizer {
    private static let illegal: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]

    /// Replaces illegal characters only. Safe to run on every keystroke.
    static func clean(_ text: String) -> String {
        String(text.map { character -> Character in
            let isControl = character.unicodeScalars.contains { $0.value < 0x20 }
            return (illegal.contains(character) || isControl) ? "-" : character
        })
    }

    /// Makes one folder or file name component safe to use on disk.
    static func component(_ text: String, maxLength: Int = 120) -> String {
        var name = clean(text).trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.hasSuffix(".") { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(name.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum UniqueName {
    /// A folder name that does not exist yet inside `parent`: "Base", "Base (2)", "Base (3)"...
    static func folderName(in parent: URL, base: String) -> String {
        let fm = FileManager.default
        var name = base
        var counter = 2
        while fm.fileExists(atPath: parent.appendingPathComponent(name, isDirectory: true).path) {
            name = "\(base) (\(counter))"
            counter += 1
        }
        return name
    }

    /// Same idea for a full directory URL: returns a sibling that does not exist yet.
    static func directory(_ url: URL) -> URL {
        let parent = url.deletingLastPathComponent()
        return parent.appendingPathComponent(folderName(in: parent, base: url.lastPathComponent), isDirectory: true)
    }
}

// MARK: - ffmpeg command lines

enum FFmpegArgs {
    static func extractAudio(input: URL, output: URL) -> [String] {
        [
            "-hide_banner", "-nostdin", "-y",
            "-i", input.path,
            "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
            "-progress", "pipe:1", "-nostats",
            output.path
        ]
    }

    /// Frame-accurate cut. Input -ss with a re-encode decodes from the nearest
    /// keyframe and drops frames up to the exact start. -n never overwrites.
    static func cut(input: URL, start: Double, length: Double, output: URL) -> [String] {
        [
            "-hide_banner", "-nostdin", "-n",
            "-ss", String(format: "%.3f", start),
            "-i", input.path,
            "-t", String(format: "%.3f", length),
            "-c:v", "libx264", "-crf", "18", "-preset", "medium", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k",
            "-movflags", "+faststart",
            "-progress", "pipe:1", "-nostats",
            output.path
        ]
    }

    /// Frame-accurate cut with layout, resolution, frame rate and burned-in captions.
    /// Each caption is a transparent PNG overlaid only during its own time window.
    static func export(input: URL, start: Double, length: Double, layout: ClipLayout,
                       resolution: ClipResolution, fps: Int, crop: PixelRect,
                       overlays: [SubtitleOverlay], watermark: WatermarkPlan?,
                       output: URL) -> [String] {
        var arguments = [
            "-hide_banner", "-nostdin", "-n",
            "-ss", seconds(start),
            "-i", input.path
        ]
        for overlay in overlays {
            arguments += ["-i", overlay.path]
        }
        // Inputs after the captions: the watermark, then the outro (only when the watermark is on).
        let markInput = overlays.count + 1
        let outroInput = overlays.count + 2
        if let watermark {
            if watermark.markLoops {
                arguments += ["-ignore_loop", "0"]
            }
            arguments += ["-i", watermark.markPath, "-i", watermark.outroPath]
        }

        var graph = "[0:v]\(layout.videoFilter(for: resolution, crop: crop)),fps=\(fps),format=yuv420p[v0]"
        for (index, overlay) in overlays.enumerated() {
            let window = "between(t,\(seconds(overlay.start)),\(seconds(overlay.end)))"
            graph += ";[v\(index)][\(index + 1):v]overlay=x=\(overlay.x):y=\(overlay.y):enable='\(window)'[v\(index + 1)]"
        }

        // Watermark goes on top of the captions. The mark runs until the outro starts,
        // then the outro (transparent) plays to the end of the clip. Without a watermark, pass straight through.
        var current = "v\(overlays.count)"
        if let watermark {
            let outroAt = seconds(watermark.outroStart)
            graph += ";[\(markInput):v]format=rgba,scale=\(watermark.markSize):\(watermark.markSize)[mark]"
            graph += ";[\(outroInput):v]format=rgba,scale=\(watermark.outroWidth):\(watermark.outroHeight),"
                + "setpts=PTS+\(outroAt)/TB[outro]"
            if watermark.outroStart > 0 {
                graph += ";[\(current)][mark]overlay=x=\(watermark.markX):y=\(watermark.markY)"
                    + ":enable='between(t,0,\(outroAt))'[wm]"
                current = "wm"
            }
            graph += ";[\(current)][outro]overlay=x=\(watermark.outroX):y=0:enable='gte(t,\(outroAt))'[final]"
        } else {
            graph += ";[\(current)]null[final]"
        }

        arguments += [
            "-filter_complex", graph,
            "-map", "[final]",
            "-map", "0:a:0?",
            "-t", seconds(length),
            "-c:v", "libx264", "-crf", "18", "-preset", "medium", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k",
            "-movflags", "+faststart",
            "-progress", "pipe:1", "-nostats",
            output.path
        ]
        return arguments
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    /// Low-resolution H.264 preview copy, used when AVFoundation can't play the source (MKV).
    static func proxy(input: URL, output: URL) -> [String] {
        [
            "-hide_banner", "-nostdin", "-y",
            "-i", input.path,
            "-map", "0:v:0", "-map", "0:a:0?",
            "-vf", "scale='min(1280,iw)':-2",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "26", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart",
            "-progress", "pipe:1", "-nostats",
            output.path
        ]
    }

    /// Fraction (0...1) from ffmpeg's "out_time_us=" progress line.
    static func progressFraction(_ line: String, total: Double) -> Double? {
        let prefix = "out_time_us="
        guard total > 0, line.hasPrefix(prefix),
              let microseconds = Double(line.dropFirst(prefix.count)) else { return nil }
        return min(1, max(0, microseconds / 1_000_000 / total))
    }

    /// key=value progress lines are shown as progress, not as log text.
    static func isProgressNoise(_ line: String) -> Bool {
        line.range(of: #"^[a-z_]+=\S*$"#, options: .regularExpression) != nil
    }
}
