// The gameplay picture: one video filling the screen in a lit room, the other small, then the
// ribbons, skeleton, score and pose timeline. Reference: design/balanced.html.
//
// Everything that moves is drawn at most 60 times a second from one clock. The lights are
// plain gradients and one pre-drawn beam, so they cost the GPU almost nothing beside the
// video, and pose tracking (Neural Engine, its own queue) never waits for them.

import AVFoundation
import PoseMLKit
import SwiftUI

enum StageSide: String, CaseIterable {
    case choreo, me
    var label: String { self == .choreo ? "Choreo" : "Me" }
    var other: StageSide { self == .choreo ? .me : .choreo }
}

/// Where things sit. The mockup is 390 x 780 with no notch; `u` scales it, and the insets keep
/// it clear of the Dynamic Island and the home bar.
struct StageLayout {
    let size: CGSize, u: CGFloat, top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat

    init(size: CGSize, safe: EdgeInsets) {
        self.size = size
        u = min(size.width, size.height) / 390
        top = max(safe.top - 18, 0)
        bottom = safe.bottom / 2
        (left, right) = (safe.leading, safe.trailing)
    }
    var lane: CGFloat { 128 * u }
    var laneY: CGFloat { size.height - bottom - lane }
    var small: CGRect { CGRect(x: size.width - right - 104 * u, y: laneY - 166 * u, width: 90 * u, height: 150 * u) }
}

/// Maps a pose in video pixels to a view showing that video.
private struct ViewMap {
    let rect: CGRect, k: CGFloat, mirror: Bool, width: CGFloat
    func callAsFunction(_ p: SIMD2<Float>) -> CGPoint {
        let x = rect.minX + CGFloat(p.x) * k
        return CGPoint(x: mirror ? width - x : x, y: rect.minY + CGFloat(p.y) * k)
    }
    /// The video's frame as it appears, after mirroring.
    var shown: CGRect { mirror ? CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect }
}

struct StageView: View {
    let engine: GameEngine, effects: StageEffects
    let skeleton: Bool
    /// Show the routine video left-right reversed, with everything drawn from it.
    var flip = false
    @Binding var main: StageSide
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var swapped = Date.distantPast
    @State private var figures: [Int: Pictogram] = [:]

    var body: some View {
        GeometryReader { geo in
            let s = geo.safeAreaInsets
            let size = CGSize(width: geo.size.width + s.leading + s.trailing, height: geo.size.height + s.top + s.bottom)
            let layout = StageLayout(size: size, safe: s)
            ZStack {
                TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
                    scene(layout, timeline.date)
                }
                Button { swap() } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .frame(width: layout.small.width + 24, height: layout.small.height + 24)
                    .position(x: layout.small.midX, y: layout.small.midY)
                    .accessibilityLabel("Make \(main.other.label) the main view")
            }
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        }
        .background(Theme.ink.ignoresSafeArea())
        .task {
            let track = engine.choreo.track, body = engine.camera.body
            figures = engine.choreo.moves.reduce(into: [:]) { $0[$1.id] = Pictogram(track.sample(at: $1.keyTime), body: body) }
        }
    }

    private func swap() {
        swapped = .now
        main = main.other
    }

    // MARK: One frame

    private struct Moment {
        var now: Double, age: Double, hit: Double, room: Double, miss: Double, pulse: Double, beat: Double
        var figures: [Int: Pictogram]   // read here, not in the Canvas, or SwiftUI won't notice them arrive
        var mainMap: ViewMap, spotlight: CGPoint, body: CGFloat
    }

    private func scene(_ l: StageLayout, _ date: Date) -> some View {
        let now = max(engine.player.currentTime().seconds, 0)
        // Swapping: the small video grows to fill the screen, then the other pops in.
        let since = max(date.timeIntervalSince(swapped), 0)
        let grow = calm ? 1 : 1 - pow(1 - clamp(since / 0.38), 3)
        let pop = calm ? 1 : 1 - pow(1 - clamp((since - 0.38) / 0.16), 3)
        let growing = grow < 1
        let full = CGRect(origin: .zero, size: l.size)
        let mainRect = CGRect(x: mix(l.small.minX, 0, grow), y: mix(l.small.minY, 0, grow),
                              width: mix(l.small.width, full.width, grow), height: mix(l.small.height, full.height, grow))
        let mainMap = map(main, now, mainRect.size, l.top * grow, l.bottom * grow)
        let otherMap = growing ? map(main.other, now, full.size, l.top, l.bottom) : map(main.other, now, l.small.size, 0, 0)

        let hip = sample(main, now).flatMap { p, c in c[Joint.hip.rawValue] > 0.25 ? mainMap(p[Joint.hip.rawValue]) : nil }
        effects.step(date, spotlight: hip.map { CGPoint(x: $0.x + mainRect.minX, y: $0.y + mainRect.minY) }
            ?? effects.spotlight ?? CGPoint(x: l.size.width / 2, y: l.size.height * 0.45))
        let age = effects.age(date), beat = beat(at: now)
        let m = Moment(now: now, age: age, hit: clamp(1 - age / 0.7), room: effects.room,
                       miss: effects.hit?.rating == .miss ? clamp(1 - age / 0.9) : 0,
                       pulse: calm ? 0 : exp(-(beat - beat.rounded(.down)) * 5), beat: beat,
                       figures: figures, mainMap: mainMap, spotlight: effects.spotlight!,
                       body: (main == .choreo ? engine.camera.body : engine.liveCamera.bodyHeight) * mainMap.k)

        return ZStack {
            ForEach(StageSide.allCases, id: \.self) { side in
                if side == main {
                    tile(side, mainMap, mainRect, radius: 16 * (1 - grow), small: false).zIndex(growing ? 1 : 0)
                } else {
                    tile(side, otherMap, growing ? full : l.small, radius: growing ? 0 : 14 * l.u, small: !growing, u: l.u)
                        .scaleEffect(growing ? 1 : pop, anchor: UnitPoint(x: l.small.midX / l.size.width, y: l.small.midY / l.size.height))
                        .zIndex(growing ? 0 : 3)
                }
            }
            lights(l, m).zIndex(2)
            Canvas { ctx, _ in figure(ctx, mainRect.origin, m) }.zIndex(2)
            Canvas { ctx, _ in hud(ctx, l, m) }.zIndex(4)
                .accessibilityElement()
                .accessibilityLabel("Score \(effects.score), \(effects.stars) of 5 stars, \(effects.combo) in a row")
        }
        .allowsHitTesting(false)
    }

    // MARK: Video

    private func map(_ side: StageSide, _ now: Double, _ size: CGSize, _ top: CGFloat, _ bottom: CGFloat) -> ViewMap {
        if side == .choreo {
            let r = engine.camera.videoRect(at: now, stage: size, top: top, bottom: bottom)
            return ViewMap(rect: r, k: r.width / engine.choreo.track.width, mirror: flip, width: size.width)
        }
        let r = engine.liveCamera.videoRect(stage: size, top: top, bottom: bottom)
        return ViewMap(rect: r, k: r.width / engine.liveCamera.video.width, mirror: engine.source?.isCamera ?? false, width: size.width)
    }

    private func sample(_ side: StageSide, _ now: Double) -> ([SIMD2<Float>], [Float])? {
        side == .choreo ? engine.choreo.track.sample(at: now).map { ($0.p, $0.c) } : engine.live.map { ($0.points, $0.confidence) }
    }

    private func tile(_ side: StageSide, _ map: ViewMap, _ frame: CGRect, radius: CGFloat, small: Bool, u: CGFloat = 1) -> some View {
        ZStack {
            Theme.ink
            Group {
                if side == .choreo { VideoLayer(player: engine.player).scaleEffect(x: flip ? -1 : 1) }
                else if let camera = engine.source as? CameraSource { CameraLayer(source: camera).id(ObjectIdentifier(camera)) }
                else if let image = engine.playerImage { Image(decorative: image, scale: 1).resizable() }
            }
            .frame(width: map.shown.width, height: map.shown.height)
            .position(x: map.shown.midX, y: map.shown.midY)
            if small {
                if skeleton, let (p, c) = sample(side, max(engine.player.currentTime().seconds, 0)) {
                    Canvas { ctx, _ in StickFigure.skeleton(p, c, ctx, width: 2.5 * u, flip: map.mirror, joints: false) { map($0) } }
                }
                Text(side.label).font(Theme.display(18 * u)).foregroundStyle(.white)
                    .shadow(color: Theme.shade.opacity(0.8), radius: 3)
                    .padding(.leading, 8 * u).padding(.bottom, 4 * u)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 10 * u, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22 * u, height: 22 * u).background(Theme.shade.opacity(0.75), in: Circle())
                    .padding(6 * u).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay { if small { RoundedRectangle(cornerRadius: radius).stroke(Theme.cream, lineWidth: 2.5 * u) } }
        .position(x: frame.midX, y: frame.midY)
    }

    // MARK: Light on the room

    @ViewBuilder private func lights(_ l: StageLayout, _ m: Moment) -> some View {
        let look = Tuning.shared.look, w = l.size.width, h = l.size.height
        let reach = m.body > 0 ? m.body : h * 0.5
        ZStack {
            // The room goes dark around the dancer, who keeps their real colour.
            Rectangle()
                .fill(RadialGradient(stops: [.init(color: Theme.shade.opacity(0), location: 0),
                                             .init(color: Theme.shade.opacity(0.55), location: 0.45),
                                             .init(color: Theme.shade, location: 1)],
                                     center: UnitPoint(x: m.spotlight.x / w, y: m.spotlight.y / h),
                                     startRadius: reach * 0.38, endRadius: reach * 1.05))
                .opacity(clamp(look.roomDim * m.room * (1 - m.miss * 0.8)))
            // Pink from the left, blue from the right.
            let beam = look.lights * clamp(m.room * 1.6 - 0.6) * (1 - m.miss) * (1 + 0.25 * m.pulse)
            ForEach(0..<2, id: \.self) { i in
                let x = w * (i == 0 ? 0.04 : 0.96), drop = h * 0.62
                let sway = calm ? 0 : sin(m.beat * .pi / 8 + Double(i) * 2.1) * 22
                let aim = mix(x, m.spotlight.x, 0.12) + sway
                Image(decorative: i == 0 ? Beam.pink : Beam.blue, scale: 1).resizable()
                    .frame(width: 104 * l.u, height: hypot(drop, aim - x))
                    .rotationEffect(.radians(-atan2(aim - x, drop)), anchor: .top)
                    .position(x: x, y: hypot(drop, aim - x) / 2 - 6)
                    .opacity(clamp(beam * 1.7))
                    .blendMode(.screen)
            }
            // A good hit spills in from the edges.
            let r = Double(effects.hit?.rating.rawValue ?? 0)
            let spill = r > 1 ? look.edgeFlash * m.hit * (r - 1) / 3 : 0
            HStack(spacing: 0) {
                LinearGradient(colors: [Theme.right, Theme.right.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 46 * l.u)
                Spacer(minLength: 0)
                LinearGradient(colors: [Theme.left.opacity(0), Theme.left], startPoint: .leading, endPoint: .trailing).frame(width: 46 * l.u)
            }
            .opacity(spill)
            // Shade behind the score and the timeline.
            VStack(spacing: 0) {
                LinearGradient(stops: [.init(color: Theme.shade.opacity(0.78), location: 0),
                                       .init(color: Theme.shade.opacity(0.62), location: l.top / (l.top + 130 * l.u)),
                                       .init(color: Theme.shade.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: l.top + 130 * l.u)
                Spacer(minLength: 0)
                LinearGradient(colors: [Theme.shade.opacity(0), Theme.shade.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 56 * l.u)
                Theme.shade.opacity(0.9).frame(height: l.lane - 30 * l.u + l.bottom)
            }
        }
    }

    // MARK: On the body

    private func figure(_ ctx: GraphicsContext, _ origin: CGPoint, _ m: Moment) {
        var ctx = ctx
        ctx.translateBy(x: origin.x, y: origin.y)
        ribbons(ctx, m)
        if skeleton, let (p, c) = sample(main, m.now) {
            StickFigure.skeleton(p, c, ctx, width: 5, flip: m.mainMap.mirror, joints: true) { m.mainMap($0) }
        }
    }

    /// Fade in and out around gold moves, and flash at every tenth hit in a row.
    private func ribbons(_ ctx: GraphicsContext, _ m: Moment) {
        var show = 0.0
        for g in engine.choreo.moves where g.isGold {
            show = max(show, clamp((m.now - g.start) / 0.2) * clamp((g.end + 0.45 - m.now) / 0.35))
        }
        if let hit = effects.hit, hit.gold || hit.streak { show = max(show, clamp((0.9 - m.age) / 0.35)) }
        let look = Tuning.shared.look
        guard show * look.ribbonOpacity > 0.02 else { return }
        for joint in [Joint.leftWrist, .rightWrist] {
            // (point, 0 at the hand ... 1 at the tail)
            var path: [(CGPoint, Double)] = []
            let length = 0.42
            if main == .choreo {
                for i in 0...32 {
                    guard let q = engine.choreo.track.joint(joint, at: m.now - Double(i) / 32 * length) else { break }
                    path.append((m.mainMap(q), Double(i) / 32))
                }
            } else if let t = engine.trail.last?.time {
                for p in engine.trail.reversed() where t - p.time <= length {
                    guard p.confidence[joint.rawValue] > 0.3 else { break }
                    path.append((m.mainMap(p.points[joint.rawValue]), (t - p.time) / length))
                }
            }
            guard path.count > 3, let a = path.first?.0, let b = path.last?.0, hypot(a.x - b.x, a.y - b.y) >= 8 else { continue }
            func outline(_ width: Double) -> Path {
                var one: [CGPoint] = [], two: [CGPoint] = []
                for (i, (q, u)) in path.enumerated() {
                    let p = path[max(i - 1, 0)].0, n = path[min(i + 1, path.count - 1)].0
                    let dx = n.x - p.x, dy = n.y - p.y, len = max(hypot(dx, dy), 0.001), f = width / 2 * (1 - u)
                    one.append(CGPoint(x: q.x - dy / len * f, y: q.y + dx / len * f))
                    two.append(CGPoint(x: q.x + dy / len * f, y: q.y - dx / len * f))
                }
                return Path { $0.addLines(one + two.reversed()); $0.closeSubpath() }
            }
            func fade(_ c: Color, _ o: Double) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: [c.opacity(o), c.opacity(0)]), startPoint: a, endPoint: b)
            }
            var layer = ctx
            layer.opacity = show
            layer.fill(outline(look.ribbonWidth + 5), with: fade(Theme.ribbonEdge, look.ribbonOpacity * 0.3))
            layer.fill(outline(look.ribbonWidth), with: fade(Theme.ribbon, look.ribbonOpacity))
        }
    }

    // MARK: Score, rating, timeline

    /// Text by its baseline, like the mockup's canvas.
    private func text(_ ctx: GraphicsContext, _ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                      _ shading: GraphicsContext.Shading = .color(Theme.cream), trailing: Bool = false) {
        var t = ctx.resolve(Text(s).font(Theme.display(size)))
        t.shading = shading
        let box = CGSize(width: 2000, height: 400)
        ctx.draw(t, at: CGPoint(x: x, y: y - t.firstBaseline(in: box)), anchor: trailing ? .topTrailing : .topLeading)
    }

    private func hud(_ ctx: GraphicsContext, _ l: StageLayout, _ m: Moment) {
        let u = l.u, w = l.size.width, x0 = l.left + 20 * u, x1 = w - l.right - 18 * u
        text(ctx, Int(effects.shownScore.rounded()).formatted(), x0, l.top + 62 * u, 48 * u)
        for i in 0..<5 {
            let on = i < effects.stars
            ctx.fill(Self.star(CGPoint(x: x1 - CGFloat(4 - i) * 24 * u - 10 * u, y: l.top + 36 * u), (on ? 11 : 8) * u),
                     with: .color(on ? Theme.star : .white.opacity(0.38)))
        }
        if effects.combo > 2 { text(ctx, "\(effects.combo) in a row", x1, l.top + 72 * u, 23 * u, trailing: true) }
        timeline(ctx, l, m)
        rating(ctx, l, m, x0)
    }

    private func timeline(_ ctx: GraphicsContext, _ l: StageLayout, _ m: Moment) {
        let u = l.u, w = l.size.width, ring = l.left + 66 * u
        for v in engine.choreo.moves {
            let d = v.keyTime - m.now, x = ring + d * 94 * u
            guard x > -50 * u, x < w + 60 * u, let figure = m.figures[v.id] else { continue }
            let near = clamp(1 - abs(d) / 0.35)
            let color = d < -0.18 ? Theme.past : v.isGold ? Theme.gold : near > 0.05 ? .white : Theme.upcoming
            figure.draw(ctx, feet: CGPoint(x: x, y: l.laneY + l.lane - 17 * u), height: (86 + 10 * near) * u, color: color, flip: flip)
        }
        let lit = m.hit > 0 ? effects.hit.map { $0.gold ? Theme.gold : $0.rating.color } : nil
        ctx.stroke(Path(roundedRect: CGRect(x: ring - 46 * u, y: l.laneY + 8 * u, width: 92 * u, height: l.lane - 18 * u), cornerRadius: 18 * u),
                   with: .color(lit ?? Theme.cream), lineWidth: (3 + 2 * m.pulse + 3 * m.hit) * u)
        // A gold move sweeps light along the top of the timeline.
        if effects.hit?.gold == true, m.age < 1.1, !calm {
            let x = mix(-60, w + 60, m.age / 0.7)
            ctx.fill(Path(CGRect(x: 0, y: l.laneY - 3 * u, width: w, height: 5 * u)),
                     with: .linearGradient(Gradient(colors: [Theme.gold.opacity(0), Theme.gold.opacity(0.75), Theme.gold.opacity(0)]),
                                           startPoint: CGPoint(x: x - 70 * u, y: 0), endPoint: CGPoint(x: x + 70 * u, y: 0)))
        }
    }

    private func rating(_ ctx: GraphicsContext, _ l: StageLayout, _ m: Moment, _ x: CGFloat) {
        let look = Tuning.shared.look, a = m.age
        guard let hit = effects.hit, a < look.ratingTime else { return }
        let u = l.u, k = calm ? 1 : mix(1.3, 1, clamp(a / 0.12))
        var c = ctx
        c.opacity = clamp(a / 0.06) * clamp((look.ratingTime - a) / 0.25)
        c.addFilter(.shadow(color: Theme.shade.opacity(0.7), radius: 7))
        // Grows down from its cap line, so a bigger size never climbs into the score.
        let size = (hit.gold ? (hit.rating == .perfect ? 96 : 82) : hit.rating.displaySize) * look.ratingSize
        c.translateBy(x: x, y: l.top + (152 + max(size - 96, 0) * 0.75) * u)
        c.scaleBy(x: k * u, y: k * u)
        var fill = GraphicsContext.Shading.color(hit.rating.color)
        if hit.gold {
            // A shine passes across the word.
            let s = calm ? 90 : mix(-60, 260, clamp(a / 0.75))
            fill = .linearGradient(Gradient(colors: [Theme.gold, Color(hex: 0xFFFBE6), Theme.gold]),
                                   startPoint: CGPoint(x: s - 60, y: 0), endPoint: CGPoint(x: s + 60, y: -30))
        }
        text(c, hit.gold ? "Gold" : hit.rating.label, 0, 0, size, fill)
    }

    private static func star(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path { p in
            p.addLines((0..<10).map { i in
                let a = Double(i) * .pi / 5 - .pi / 2, q = i % 2 == 1 ? r * 0.45 : r
                return CGPoint(x: c.x + cos(a) * q, y: c.y + sin(a) * q)
            })
            p.closeSubpath()
        }
    }

    /// Beats since the start, with the fraction towards the next one.
    private func beat(at t: Double) -> Double {
        let b = engine.choreo.beats.beats
        guard b.count > 1 else { return 0 }
        var lo = 0, hi = b.count
        while lo < hi { let m = (lo + hi) / 2; if b[m] <= t { lo = m + 1 } else { hi = m } }
        let i = min(max(lo - 1, 0), b.count - 2)
        return Double(i) + min(clamp((t - b[i]) / max(b[i + 1] - b[i], 0.01)), 0.999)
    }
}

extension PoseTrack {
    /// One joint at a time, nil where it isn't seen. Cheaper than `sample` for a trail.
    func joint(_ j: Joint, at t: Double) -> SIMD2<Float>? {
        guard t >= 0, let i = index(before: t), samples[i].isValid, samples[i].c[j.rawValue] > 0.3 else { return nil }
        let a = samples[i]
        guard i + 1 < samples.count, samples[i + 1].isValid else { return a.p[j.rawValue] }
        let b = samples[i + 1], u = Float(clamp((t - a.t) / max(b.t - a.t, 1e-6)))
        return a.p[j.rawValue] + (b.p[j.rawValue] - a.p[j.rawValue]) * u
    }
}

/// A spotlight beam, narrow and bright at the lamp, wide and gone at the floor.
private enum Beam {
    static let pink = draw(255, 120, 176), blue = draw(88, 211, 242)
    private static func draw(_ r: Double, _ g: Double, _ b: Double) -> CGImage {
        let w = 208, h = 512
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let v = Double(y) / Double(h), half = mix(8, 94, v), soft = mix(3, 12, v)
            for x in 0..<w {
                let a = (1 - v) * clamp((half - abs(Double(x) + 0.5 - Double(w) / 2)) / soft + 0.5), i = (y * w + x) * 4
                (px[i], px[i + 1], px[i + 2], px[i + 3]) = (UInt8(r * a), UInt8(g * a), UInt8(b * a), UInt8(255 * a))
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
