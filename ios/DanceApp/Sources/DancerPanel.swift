// One dancer's video in a lit room, for the results and the replay. The live game has its own
// version in StageView, tied to the camera.

import PoseMLKit
import SwiftUI

struct DancerPanel: View {
    let side: Comparison.Side, moves: [Move]
    /// Routine time minus this video's time.
    let shift: Double
    let size: CGSize
    /// This frame's time. Everything else can stay the same while the video moves on, and
    /// SwiftUI would then skip the redraw.
    let date: Date
    var lighting: RoomLight.Lighting? = .init()     // nil for a small, plain video
    var skeleton = false
    var top: CGFloat = 0, anchor: CGFloat = 0.45, fill: CGFloat = 0.52
    var u: CGFloat = 1, calm = false

    var body: some View {
        let t = max(side.player.currentTime().seconds, 0)
        let r = side.camera.videoRect(at: t, stage: size, top: top, anchor: anchor, fill: fill)
        let map = ViewMap(rect: r, k: r.width / side.track.width, mirror: side.flip, width: size.width)
        let sample = side.track.sample(at: t)
        ZStack {
            Theme.ink
            VideoLayer(player: side.player).scaleEffect(x: side.flip ? -1 : 1)
                .frame(width: map.shown.width, height: map.shown.height)
                .position(x: map.shown.midX, y: map.shown.midY)
            if let lighting {
                RoomLight(lighting: lighting, size: size,
                          hip: sample.map { map($0.p[Joint.hip.rawValue]) } ?? CGPoint(x: size.width / 2, y: size.height / 2),
                          reach: side.camera.body > 0 ? side.camera.body * map.k : size.height * 0.5, u: u, calm: calm)
            }
            Canvas { ctx, _ in
                if lighting != nil { ribbons(ctx, t, map) }
                if skeleton, let sample {
                    let width = lighting == nil ? 2.5 : size.width < 250 * u ? 3.5 : 5
                    StickFigure.skeleton(sample.p, sample.c, ctx, width: width * u, flip: side.flip, joints: lighting != nil) { map($0) }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func ribbons(_ ctx: GraphicsContext, _ t: Double, _ map: ViewMap) {
        let show = StageDraw.goldGlow(moves, t + shift)
        guard show > 0.02 else { return }
        for joint in [Joint.leftWrist, .rightWrist] {
            var path: [(CGPoint, Double)] = []
            for i in 0...32 {
                guard let q = side.track.joint(joint, at: t - Double(i) / 32 * 0.42) else { break }
                path.append((map(q), Double(i) / 32))
            }
            StageDraw.ribbon(ctx, path, show)
        }
    }
}

/// The room around a dancer: darkness with a soft spotlight on them, and beams from above.
struct RoomLight: View {
    struct Lighting {
        /// How dark the room is around the dancer.
        var dim = 0.42
        /// Four full beams at 1, or nil for the two quiet ones at the sides.
        var show: Double?
        var beat = 0.0, pulse = 0.0
    }
    let lighting: Lighting, size: CGSize
    let hip: CGPoint, reach: CGFloat
    var u: CGFloat = 1, calm = false

    var body: some View {
        let l = lighting, w = size.width, h = size.height
        Rectangle()
            .fill(RadialGradient(stops: [.init(color: Theme.shade.opacity(0), location: 0),
                                         .init(color: Theme.shade.opacity(0.55), location: 0.45),
                                         .init(color: Theme.shade, location: 1)],
                                 center: UnitPoint(x: hip.x / w, y: hip.y / h), startRadius: reach * 0.38, endRadius: reach * 1.05))
            .opacity(l.dim)
        // Pink from the left, blue from the right.
        let lamps = l.show == nil ? [0.04, 0.96] : [0.02, 0.98, 0.2, 0.8]
        ForEach(lamps, id: \.self) { at in
            let left = at < 0.5, wide = l.show != nil, x = w * at, drop = h * 0.75
            let sway = calm ? 0 : sin(l.beat * .pi / 8 + at * 9) * (wide ? 34 : 20)
            let lean = ((left ? -1 : 1) * (wide ? -14 : -10) + sway) * u
            Image(decorative: left ? Beam.pink : Beam.blue, scale: 1).resizable()
                .frame(width: 104 * u, height: hypot(drop, lean))
                .rotationEffect(.radians(-atan2(lean, drop)), anchor: .top)
                .position(x: x, y: hypot(drop, lean) / 2 - 6)
                .opacity(clamp((l.show ?? 0.8) * 0.27 * (1 + 0.25 * l.pulse) * 1.8))
                .blendMode(.screen)
        }
    }
}
