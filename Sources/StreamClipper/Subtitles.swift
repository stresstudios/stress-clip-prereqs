import Foundation
import AppKit

// MARK: - Export layout

/// Horizontal keeps the 16:9 frame. Vertical centre-crops to 9:16 for phones and shorts.
enum ClipLayout: String, CaseIterable, Identifiable {
    case horizontal, vertical

    var id: String { rawValue }
    var label: String { self == .horizontal ? "Horizontal 16:9" : "Vertical 9:16" }
}

/// Horizontal: this is the frame height. Vertical: this is the frame width.
enum ClipResolution: Int, CaseIterable, Identifiable {
    case p1080 = 1080
    case p1440 = 1440
    case uhd = 2160

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .p1080: return "1080p"
        case .p1440: return "1440p"
        case .uhd: return "4K"
        }
    }
}

struct OutputSize {
    let width: Int
    let height: Int
}

extension ClipLayout {
    func size(for resolution: ClipResolution) -> OutputSize {
        switch self {
        case .horizontal:
            let height = resolution.rawValue
            return OutputSize(width: height * 16 / 9, height: height)
        case .vertical:
            let width = resolution.rawValue
            return OutputSize(width: width, height: width * 16 / 9)
        }
    }

    /// Crops the source to the chosen box, then scales to the output frame. Upscaling uses lanczos.
    func videoFilter(for resolution: ClipResolution, crop: PixelRect) -> String {
        let s = size(for: resolution)
        return "crop=\(crop.width):\(crop.height):\(crop.x):\(crop.y),scale=\(s.width):\(s.height):flags=lanczos"
    }

    /// Short tag used in file names.
    var tag: String { rawValue }
}

// MARK: - Subtitles

/// Subtitle look. The fill is the logo green (#246030). A white edge keeps it readable on dark footage.
enum SubtitleStyle {
    static let fill = NSColor(srgbRed: 0x24 / 255, green: 0x60 / 255, blue: 0x30 / 255, alpha: 1)
    static let edge = NSColor.white
}

/// One caption burned into a clip. Times are seconds from the clip start.
struct SubtitleOverlay {
    let path: String
    let x: Int
    let y: Int
    let start: Double
    let end: Double
}

enum SubtitleBuilder {
    /// Renders every transcript cue that overlaps the clip window as a tight transparent PNG.
    /// Cues are clipped to the window and shifted so the clip starts at 0.
    @MainActor
    static func overlays(cues: [LoadedCue], clipStart: Double, clipEnd: Double,
                         layout: ClipLayout, resolution: ClipResolution, folder: URL) throws -> [SubtitleOverlay] {
        let frame = layout.size(for: resolution)
        // Horizontal sits low in the frame. Vertical leaves room for the app's own bottom UI.
        let bottomMargin = Double(frame.height) * (layout == .horizontal ? 0.07 : 0.18)
        let fontSize = min(Double(frame.height) * 0.045, Double(frame.width) * 0.065)
        var result: [SubtitleOverlay] = []

        for item in cues where item.cue.startSec < clipEnd && item.cue.endSec > clipStart {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let start = max(item.cue.startSec, clipStart) - clipStart
            let end = min(item.cue.endSec, clipEnd) - clipStart
            guard end - start >= 0.05 else { continue }

            let url = folder.appendingPathComponent("sub_\(result.count).png")
            let box = try renderPNG(text: text, fontSize: fontSize,
                                    maxWidth: Double(frame.width) * 0.84, to: url)
            let x = max(0, (frame.width - box.width) / 2)
            let y = max(0, Int(Double(frame.height) - bottomMargin) - box.height)
            result.append(SubtitleOverlay(path: url.path, x: x, y: y, start: start, end: end))
        }
        return result
    }

    /// Draws one caption centred, wrapped to `maxWidth`, into a transparent PNG.
    @MainActor
    private static func renderPNG(text: String, fontSize: Double, maxWidth: Double, to url: URL) throws -> (width: Int, height: Int) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .bold),
            .foregroundColor: SubtitleStyle.fill,
            .strokeColor: SubtitleStyle.edge,
            .strokeWidth: -5,   // negative = fill and outline; value is a percent of the font size
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let pad = (fontSize * 0.3).rounded(.up)
        let textBox = attributed.boundingRect(
            with: NSSize(width: maxWidth - pad * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let width = Int(ceil(textBox.width + pad * 2))
        let height = Int(ceil(textBox.height + pad * 2))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        attributed.draw(with: NSRect(x: pad, y: pad, width: CGFloat(width) - pad * 2, height: CGFloat(height) - pad * 2),
                        options: [.usesLineFragmentOrigin])
        NSGraphicsContext.restoreGraphicsState()

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url, options: .atomic)
        return (width, height)
    }
}
