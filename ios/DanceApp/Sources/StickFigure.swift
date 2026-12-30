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

extension StickFigure {
    /// Thin limbs and white joints, over video. A violet underlay keeps it readable on
    /// pale walls.
    static func skeleton(_ p: [SIMD2<Float>], _ c: [Float], _ ctx: GraphicsContext, width: CGFloat, flip: Bool,
                         joints: Bool, map: (SIMD2<Float>) -> CGPoint) {
        guard p.count == Joint.count else { return }
        let bones = DancerPose.bones.filter { min(c[$0.0.rawValue], c[$0.1.rawValue]) > 0.25 }
        let lines = bones.map { a, b in
            Path { $0.move(to: map(p[a.rawValue])); $0.addLine(to: map(p[b.rawValue])) }
        }
        for l in lines {
            ctx.stroke(l, with: .color(Theme.shade.opacity(0.4)), style: StrokeStyle(lineWidth: width * 1.9, lineCap: .round))
        }
        for (l, (a, b)) in zip(lines, bones) {
            ctx.stroke(l, with: .color(color(a, b, flip: flip)), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        guard joints else { return }
        for j in Joint.leftShoulder.rawValue...Joint.rightAnkle.rawValue where c[j] > 0.25 {
            let q = map(p[j]), r = width * 0.95
            ctx.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)), with: .color(Theme.core))
        }
    }
}

/// A solid figure of one key pose, built once and then only moved. Feet at the origin,
/// `height` points for a standing body, so a crouch looks like a crouch.
struct Pictogram {
    static let height: CGFloat = 86
    private let parts: [Path]

    init?(_ s: PoseTrack.Sample?, body: CGFloat) {
        guard let s, body > 0 else { return nil }
        let seen = s.p.indices.filter { s.c[$0] > 0.25 }.map { s.p[$0] }
        guard let x0 = seen.map(\.x).min(), let x1 = seen.map(\.x).max(), let y0 = seen.map(\.y).min(), let y1 = seen.map(\.y).max() else { return nil }
        // Someone right up at the camera still has to fit.
        let k = Self.height / max(body, CGFloat(y1 - y0) / 1.2), w = Self.height * 0.085
        func at(_ j: Joint) -> CGPoint {
            let q = s.p[j.rawValue]
            return CGPoint(x: CGFloat(q.x - (x0 + x1) / 2) * k, y: CGFloat(q.y - y1) * k)
        }
        let legs: Set<Joint> = [.leftHip, .rightHip, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        var parts = DancerPose.bones.filter { ![.head, .neck, .hip].contains($0.0) }.map { a, b in
            Path { $0.move(to: at(a)); $0.addLine(to: at(b)) }
                .strokedPath(StrokeStyle(lineWidth: legs.contains(a) ? w * 1.15 : w, lineCap: .round))
        }
        let torso = Path { $0.addLines([.leftShoulder, .rightShoulder, .rightHip, .leftHip].map(at)); $0.closeSubpath() }
        parts += [torso, torso.strokedPath(StrokeStyle(lineWidth: w, lineJoin: .round))]
        let h = at(.head), n = at(.neck), m = CGPoint(x: h.x * 0.65 + n.x * 0.35, y: h.y * 0.65 + n.y * 0.35)
        parts.append(Path(ellipseIn: CGRect(x: m.x - w, y: m.y - w, width: 2 * w, height: 2 * w)))
        self.parts = parts
    }

    func draw(_ ctx: GraphicsContext, feet: CGPoint, height: CGFloat, color: Color, flip: Bool = false) {
        var c = ctx
        c.translateBy(x: feet.x, y: feet.y)
        c.scaleBy(x: (flip ? -1 : 1) * height / Self.height, y: height / Self.height)
        for p in parts { c.fill(p, with: .color(color)) }
    }
}
