import SwiftUI
import AppKit

/// Plays the rotating STRESS logo GIF, looping, at a fixed size.
struct AnimatedGIFView: NSViewRepresentable {
    let url: URL?

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.image = url.flatMap { NSImage(contentsOf: $0) }
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image == nil, let url { view.image = NSImage(contentsOf: url) }
    }
}
