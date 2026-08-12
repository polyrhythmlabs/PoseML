// Renders the reviewer's current frame — image plus skeleton — to a full-resolution PNG.
//
// It rasterizes the same SwiftUI views the screen shows rather than redrawing the skeleton
// against a CGContext, so an exported frame can't disagree with what you just approved
// on screen. Scale 1 means the PNG comes out at video resolution.

import SwiftUI
import UIKit

enum FrameExporter {
    @MainActor
    static func writePNG(_ view: some View, name: String) -> URL? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let data = renderer.uiImage?.pngData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
