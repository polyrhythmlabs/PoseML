// Draws poses: pictograms (fitted to a box) and overlays (mapped onto video).

import PoseMLKit
import SwiftUI

enum StickFigure {
    /// Limb colour by body side. `flip` swaps sides, used for the player's mirrored view so
    /// both figures are coloured by where the limb is on screen.
    static func color(_ a: Joint, _ b: Joint, flip: Bool) -> Color {
        let isLeft = [a, b].contains { "\($0)".hasPrefix("left") }
        let isRight = [a, b].contains { "\($0)".hasPrefix("right") }
        if !isLeft && !isRight { return Theme.core }
        return isLeft != flip ? Theme.left : Theme.right
    }

    /// Pictogram: body-centred, same scale for every pose so a crouch looks like a crouch.
    static func draw(points p: [SIMD2<Float>], confidence c: [Float], in ctx: GraphicsContext, size: CGSize,
                     tint: Color? = nil) {
        guard p.count == Joint.count else { return }
        let ys = p.indices.filter { c[$0] > 0.25 }.map { p[$0].y }
        let xs = p.indices.filter { c[$0] > 0.25 }.map { p[$0].x }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return }
        let k = min(size.width * 0.86 / CGFloat(max(x1 - x0, 1)), size.height * 0.86 / CGFloat(max(y1 - y0, 1)))
        let mid = SIMD2((x0 + x1) / 2, (y0 + y1) / 2)
        stroke(p, c, ctx, width: max(3, size.height * 0.06), flip: false, tint: tint) {
            CGPoint(x: size.width / 2 + CGFloat($0.x - mid.x) * k, y: size.height / 2 + CGFloat($0.y - mid.y) * k)
        }
    }

    static func stroke(_ p: [SIMD2<Float>], _ c: [Float], _ ctx: GraphicsContext, width: CGFloat,
                       flip: Bool, tint: Color? = nil, threshold: Float = 0.25, map: (SIMD2<Float>) -> CGPoint) {
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        for (a, b) in DancerPose.bones where min(c[a.rawValue], c[b.rawValue]) > threshold && b != .neck {
            var path = Path()
            path.move(to: map(p[a.rawValue])); path.addLine(to: map(p[b.rawValue]))
            ctx.stroke(path, with: .color(tint ?? color(a, b, flip: flip)), style: style)
        }
        if min(c[Joint.head.rawValue], c[Joint.neck.rawValue]) > threshold {
            let h = map(p[Joint.head.rawValue]), n = map(p[Joint.neck.rawValue])
            let r = max(width * 0.8, hypot(h.x - n.x, h.y - n.y) * 0.36)
            let m = CGPoint(x: h.x * 0.6 + n.x * 0.4, y: h.y * 0.6 + n.y * 0.4)
            ctx.fill(Path(ellipseIn: CGRect(x: m.x - r, y: m.y - r, width: 2 * r, height: 2 * r)),
                     with: .color(tint ?? Theme.core))
        }
    }
}
