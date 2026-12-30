// One segment per move in its rating colour: the shape of the performance on the results, and
// the scrubber in the replay.

import PoseMLKit
import SwiftUI

struct MoveStrip: View {
    let results: [MoveResult]
    /// 0...1 along the strip.
    var playhead: Double?
    /// Drawn at full strength; the rest are muted.
    var current: Int?
    /// Everything but `current` steps right back.
    var focused = false
    /// Seconds since the segments started to grow. They ripple up from the left.
    var growing = Double.infinity
    var u: CGFloat = 1

    var body: some View {
        Canvas { ctx, size in
            let pitch = size.width / CGFloat(max(results.count, 1)), gap = min(2 * u, pitch * 0.3)
            let delay = min(0.009, 0.5 / Double(max(results.count, 1)))
            for (i, r) in results.enumerated() {
                let grown = 1 - pow(1 - clamp((growing - Double(i) * delay) / 0.5), 3)
                let h = size.height * [0.25, 0.45, 0.65, 0.85, 1][r.rating.rawValue] * grown
                var c = ctx
                c.opacity = r.id == current ? 1 : focused ? 0.25 : 0.7
                c.fill(Path(roundedRect: CGRect(x: CGFloat(i) * pitch, y: size.height - h, width: pitch - gap, height: h),
                            cornerRadius: min(2 * u, (pitch - gap) / 2)), with: .color(r.stripColor))
            }
        }
        .overlay {
            if let playhead {
                GeometryReader { geo in
                    Capsule().fill(.white).frame(width: 3 * u, height: geo.size.height + 10 * u)
                        .position(x: geo.size.width * playhead, y: geo.size.height / 2)
                }
            }
        }
    }

    /// Which move, and how far into it, a touch at `x` of `width` means.
    static func hit(_ x: CGFloat, _ width: CGFloat, count: Int) -> (index: Int, part: Double) {
        let p = clamp(x / max(width, 1), 0, 0.9999) * Double(count)
        return (Int(p), p - p.rounded(.down))
    }
}

extension MoveResult {
    var stripColor: Color { isGold && rating >= .good ? Theme.gold : rating.color }
}

extension View {
    /// Room for a finger above and below something thin.
    func tallTouch(_ extra: CGFloat) -> some View {
        padding(.vertical, extra).contentShape(Rectangle()).padding(.vertical, -extra)
    }
}

/// 83 -> "1:23"
func clock(_ t: Double) -> String { "\(Int(t) / 60):" + String(format: "%02d", Int(t) % 60) }
