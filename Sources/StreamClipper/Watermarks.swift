import Foundation

// MARK: - Crop

/// Where the crop box sits inside the source frame. Zoom 1 is the largest box that fits;
/// higher zoom makes it smaller. `centerX`/`centerY` are 0...1 across the source frame.
struct CropSettings: Equatable {
    var zoom: Double = 1
    var centerX: Double = 0.5
    var centerY: Double = 0.5
}

/// A crop rectangle in source pixels. Width and height are even for yuv420p.
struct PixelRect: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

extension ClipLayout {
    /// Width divided by height of the output frame.
    var aspect: Double { self == .horizontal ? 16.0 / 9.0 : 9.0 / 16.0 }

    /// The crop box for this layout, clamped inside the source frame.
    func cropRect(sourceWidth: Int, sourceHeight: Int, settings: CropSettings) -> PixelRect {
        let sw = Double(sourceWidth)
        let sh = Double(sourceHeight)
        // The largest box with this layout's aspect that fits the source.
        let (fitWidth, fitHeight): (Double, Double) = sw / sh >= aspect
            ? (sh * aspect, sh)
            : (sw, sw / aspect)
        let zoom = max(1, settings.zoom)
        let width = fitWidth / zoom
        let height = fitHeight / zoom
        let x = min(max(0, settings.centerX * sw - width / 2), sw - width)
        let y = min(max(0, settings.centerY * sh - height / 2), sh - height)
        return PixelRect(x: Self.even(x), y: Self.even(y), width: Self.even(width), height: Self.even(height))
    }

    private static func even(_ value: Double) -> Int {
        Int(value) / 2 * 2
    }
}

// MARK: - Watermark assets

enum WatermarkAssets {
    /// Looks in the app bundle first, then in the user's "stress logo" folder.
    static func find(_ fileName: String) -> URL? {
        let name = fileName as NSString
        if let url = Bundle.main.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension) {
            return url
        }
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/stress logo", isDirectory: true)
        let url = folder.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var stressMark: URL? { find("stress-mark.png") }
    static var rotation: URL? { find("stress-rotation.gif") }
    static var outro: URL? { find("outro_v3_alpha_1080x1920.mov") }

    /// Names of any missing files, for the export blocker message.
    static var missing: [String] {
        [("stress-mark.png", stressMark), ("stress-rotation.gif", rotation), ("outro_v3_alpha_1080x1920.mov", outro)]
            .filter { $0.1 == nil }
            .map(\.0)
    }
}

// MARK: - Watermark plan

/// Placement of the watermark and the outro in one output frame.
/// Positions come from measuring the outro: its opening logo sits at x 88, y 1550 in a 1080x1920 frame,
/// about 292 px tall. Everything scales from that reference (`u` = output height / 1920).
struct WatermarkPlan {
    let markPath: String
    let markLoops: Bool
    let markSize: Int
    let markX: Int
    let markY: Int
    let outroPath: String
    let outroWidth: Int
    let outroHeight: Int
    let outroX: Int
    /// Seconds from the start of the clip when the outro begins. It runs to the end of the clip.
    let outroStart: Double

    static let outroDuration = 7.5

    /// Measured geometry of a square mark image: canvas size, and where its visible logo starts.
    private struct MarkGeometry {
        let canvas: Double
        let contentLeft: Double
        let contentTop: Double
        let contentHeight: Double

        // stress-mark.png (1000 px canvas)
        static let stressMark = MarkGeometry(canvas: 1000, contentLeft: 198, contentTop: 166, contentHeight: 658)
        // stress-rotation.gif (522 px canvas)
        static let rotation = MarkGeometry(canvas: 522, contentLeft: 152, contentTop: 140, contentHeight: 237)
    }

    static func make(layout: ClipLayout, resolution: ClipResolution, clipLength: Double,
                     markURL: URL, outroURL: URL) -> WatermarkPlan {
        let frame = layout.size(for: resolution)
        let u = Double(frame.height) / 1920
        let geometry: MarkGeometry = layout == .vertical ? .stressMark : .rotation

        // Scale the mark so its visible logo matches the outro's opening logo, bottom-left.
        let scale = (292 * u) / geometry.contentHeight
        let size = Int((geometry.canvas * scale).rounded())
        let markX = Int((88 * u - geometry.contentLeft * scale).rounded())
        let markY = Int((1550 * u - geometry.contentTop * scale).rounded())

        // Vertical: the outro fills the frame exactly. Horizontal: full height, centred.
        let outroWidth = layout == .vertical
            ? frame.width
            : Int((Double(frame.height) * 1080 / 1920).rounded())
        let outroX = (frame.width - outroWidth) / 2

        return WatermarkPlan(
            markPath: markURL.path,
            markLoops: layout == .horizontal,
            markSize: size,
            markX: markX,
            markY: markY,
            outroPath: outroURL.path,
            outroWidth: outroWidth,
            outroHeight: frame.height,
            outroX: outroX,
            outroStart: max(0, clipLength - outroDuration)
        )
    }
}
