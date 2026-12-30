// Watch the performance back against the routine: "Me" is the main view, the move strip is the
// scrubber. Reference: design/results.html.

import PoseMLKit
import SwiftUI

struct ReplayView: View {
    let model: Comparison, choreo: Choreography, results: [MoveResult], figures: [Int: Pictogram]
    let flipped: Bool
    /// Routine time minus the player's video time.
    let shift: Double
    let close: () -> Void
    /// The routine's moves that were scored, in step with `results`.
    private let moves: [Move]

    @State private var main = StageSide.me
    @State private var split = false
    @State private var skeleton = false
    @State private var swapped = Date.distantPast
    /// Whether to carry on playing after a scrub; nil when no finger is down.
    @State private var resume: Bool?
    @Environment(\.accessibilityReduceMotion) private var calm

    init(model: Comparison, choreo: Choreography, results: [MoveResult], figures: [Int: Pictogram], flipped: Bool,
         shift: Double, close: @escaping () -> Void) {
        (self.model, self.choreo, self.results, self.figures) = (model, choreo, results, figures)
        (self.flipped, self.shift, self.close) = (flipped, shift, close)
        let all = Dictionary(uniqueKeysWithValues: choreo.moves.map { ($0.id, $0) })
        moves = results.compactMap { all[$0.id] }
    }

    var body: some View {
        GeometryReader { geo in
            let s = geo.safeAreaInsets
            let size = CGSize(width: geo.size.width + s.leading + s.trailing, height: geo.size.height + s.top + s.bottom)
            let l = StageLayout(size: size, safe: s)
            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in scene(l, timeline.date) }
                    .allowsHitTesting(false)
                if !split {
                    let r = small(l)
                    Button { swapped = .now; main = main.other } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .frame(width: r.width + 24, height: r.height + 24).position(x: r.midX, y: r.midY)
                        .accessibilityLabel("Make \(main.other.label) the main view")
                }
                topBar(l)
                controls(l)
            }
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        }
    }

    // MARK: Layout, up from the bottom of the mockup's 780 pt

    private func small(_ l: StageLayout) -> CGRect {
        CGRect(x: l.size.width - l.right - 104 * l.u, y: l.y(436), width: 90 * l.u, height: 142 * l.u)
    }
    /// Which scored move we're in, or coming up to.
    private func index(at t: Double) -> Int { moves.firstIndex { $0.end > t } ?? max(moves.count - 1, 0) }

    // MARK: One frame

    private func scene(_ l: StageLayout, _ date: Date) -> some View {
        let t = model.now, u = l.u, beat = choreo.beats.position(at: t)
        let stage = CGSize(width: l.size.width, height: l.y(624))
        let light = RoomLight.Lighting(beat: beat, pulse: calm ? 0 : exp(-(beat - beat.rounded(.down)) * 5))
        // Swapping: the small video grows to fill the screen, then the other pops in.
        let since = max(date.timeIntervalSince(swapped), 0)
        let grow = calm || split ? 1 : 1 - pow(1 - clamp(since / 0.38), 3), growing = grow < 1
        let inset = small(l), full = CGRect(origin: .zero, size: stage)
        let mainRect = CGRect(x: mix(inset.minX, 0, grow), y: mix(inset.minY, 0, grow),
                              width: mix(inset.width, full.width, grow), height: mix(inset.height, full.height, grow))
        return ZStack(alignment: .topLeading) {
            Theme.ink
            ForEach(StageSide.allCases, id: \.self) { side in
                let half = CGRect(x: side == .choreo ? 0 : stage.width / 2 + 1, y: 0, width: stage.width / 2 - 1, height: stage.height)
                let isMain = side == main, isSmall = !split && !isMain && !growing
                let frame = split ? half : isMain ? mainRect : growing ? full : inset
                let radius = split ? 0 : isMain ? 14 * u * (1 - grow) : isSmall ? 14 * u : 0
                DancerPanel(side: side == .choreo ? model.coach : model.you, moves: choreo.moves, shift: side == .choreo ? 0 : shift,
                            size: frame.size, date: date, lighting: isSmall ? nil : light, skeleton: skeleton,
                            top: isSmall ? 0 : l.top * grow, u: u, calm: calm)
                    .overlay { if isSmall { SmallVideoLabel(side: side, u: u) } }
                    .clipShape(RoundedRectangle(cornerRadius: radius))
                    .overlay { if isSmall { RoundedRectangle(cornerRadius: radius).stroke(Theme.cream, lineWidth: 2.5 * u) } }
                    .position(x: frame.midX, y: frame.midY)
                    .zIndex(isSmall ? 2 : isMain && growing ? 1 : 0)
            }
            VStack(spacing: 0) {
                LinearGradient(colors: [Theme.shade.opacity(0.7), Theme.shade.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(l.top + 170 * u, stage.height - 60 * u))
                Spacer(minLength: 0)
                LinearGradient(colors: [Theme.ink.opacity(0), Theme.ink], startPoint: .top, endPoint: .bottom).frame(height: 60 * u)
            }
            .frame(height: stage.height).zIndex(1)
            let figures = figures      // read here, not in the Canvas, or SwiftUI won't notice them arrive
            Canvas { ctx, _ in hud(ctx, l, t, stage, figures) }.zIndex(3).accessibilityHidden(true)
        }
    }

    private func hud(_ ctx: GraphicsContext, _ l: StageLayout, _ t: Double, _ stage: CGSize, _ figures: [Int: Pictogram]) {
        let u = l.u
        if split {
            StageDraw.text(ctx, StageSide.choreo.label, l.left + 20 * u, stage.height - 40 * u, 22 * u, .color(.white))
            StageDraw.text(ctx, StageSide.me.label, stage.width / 2 + 16 * u, stage.height - 40 * u, 22 * u, .color(.white))
        }
        rating(ctx, l, t)
        let ring = CGPoint(x: l.left + 58 * u, y: l.y(672))
        StageDraw.poses(ctx, choreo.moves, figures, now: t, ring: ring, pace: 84 * u, height: 60 * u, grow: 6 * u,
                        width: l.size.width, flip: flipped)
        ctx.stroke(Path(roundedRect: CGRect(x: ring.x - 36 * u, y: l.y(600), width: 72 * u, height: 78 * u), cornerRadius: 14 * u),
                   with: .color(Theme.cream), lineWidth: 3 * u)
    }

    /// The move just finished. Worked out from the video's time, so it's right when scrubbing.
    private func rating(_ ctx: GraphicsContext, _ l: StageLayout, _ t: Double) {
        guard let i = moves.lastIndex(where: { $0.end <= t }), t - moves[i].end < 0.9 else { return }
        let age = t - moves[i].end, r = results[i], gold = r.isGold && r.rating >= .good
        let k = l.u * (calm ? 1 : mix(1.25, 1, clamp(age / 0.12)))
        var c = ctx
        c.opacity = clamp((0.9 - age) / 0.25)
        c.addFilter(.shadow(color: Theme.shade.opacity(0.7), radius: 7))
        c.translateBy(x: l.left + 20 * l.u, y: l.top + 140 * l.u)
        c.scaleBy(x: k, y: k)
        StageDraw.text(c, gold ? "Gold" : r.rating.label, 0, 0, gold ? 90 : r.rating.displaySize * 0.9, .color(r.stripColor))
    }

    // MARK: Controls

    private func topBar(_ l: StageLayout) -> some View {
        HStack(spacing: 8 * l.u) {
            Button("Results", action: close).buttonStyle(ReplayButton(u: l.u, overVideo: true))
            // On its side, the right-hand corner belongs to the small video.
            if l.size.width < l.size.height { Spacer(minLength: 0) }
            if let loop = model.loop {
                Button("Looping \(clock(loop.start)). Stop") { model.stopLoop() }.buttonStyle(ReplayButton(u: l.u, overVideo: true))
            }
        }
        .padding(.top, l.top + 16 * l.u).padding(.leading, l.left + 16 * l.u).padding(.trailing, l.right + 16 * l.u)
    }

    private func controls(_ l: StageLayout) -> some View {
        let u = l.u
        return VStack(spacing: 10 * u) {
            strip(u)
            HStack(spacing: 0) {
                Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.toggle() }
                    .buttonStyle(ReplayButton(u: u, icon: true))
                Spacer(minLength: 0)
                Button("\(Int(model.speed * 100))%") { model.setSpeed(model.speed == 1 ? 0.75 : model.speed == 0.75 ? 0.5 : 1) }
                    .buttonStyle(ReplayButton(u: u, width: 70)).accessibilityLabel("Speed, \(Int(model.speed * 100)) percent")
                Spacer(minLength: 0)
                Button("Skeleton") { skeleton.toggle() }.buttonStyle(ReplayButton(u: u, on: skeleton))
                Spacer(minLength: 0)
                Button("Side by side", systemImage: "rectangle.split.2x1") { split.toggle(); swapped = .distantPast }
                    .buttonStyle(ReplayButton(u: u, on: split, icon: true))
                Spacer(minLength: 0)
                Button("Loop this move", systemImage: "repeat") {
                    if model.loop != nil { model.stopLoop() } else if !moves.isEmpty { model.repeatMove(moves[index(at: model.now)]) }
                }
                .buttonStyle(ReplayButton(u: u, on: model.loop != nil, icon: true))
            }
        }
        .padding(.leading, l.left + 16 * u).padding(.trailing, l.right + 16 * u).padding(.bottom, l.bottom + 16 * u)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func strip(_ u: CGFloat) -> some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1 / 60)) { _ in
                let t = model.now, i = index(at: t), m = moves[i]
                let part = clamp((t - m.start) / max(m.end - m.start, 0.01))
                MoveStrip(results: results, playhead: (Double(i) + part) / Double(moves.count),
                          current: model.loop?.id ?? m.id, focused: model.loop != nil, u: u)
            }
            .tallTouch(14 * u)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if resume == nil { resume = model.isPlaying; model.stopLoop() }
                let (i, part) = MoveStrip.hit(g.location.x, geo.size.width, count: moves.count)
                model.scrub(to: mix(moves[i].start, moves[i].end, part))
            }.onEnded { _ in
                if resume == true { model.toggle() }
                resume = nil
            })
        }
        .frame(height: 10 * u)
        .accessibilityElement()
        .accessibilityLabel("Position in the routine").accessibilityValue(clock(model.now))
        .accessibilityAdjustableAction { way in
            model.stopLoop()
            let i = index(at: model.now) + (way == .increment ? 1 : -1)
            model.scrub(to: moves[min(max(i, 0), moves.count - 1)].start)
        }
    }
}

private struct ReplayButton: ButtonStyle {
    var u: CGFloat, on = false, icon = false, width: CGFloat? = nil, overVideo = false
    func makeBody(configuration: Configuration) -> some View {
        Group {
            if icon { configuration.label.labelStyle(.iconOnly).font(.system(size: 18 * u, weight: .bold)) }
            else { configuration.label.font(.custom("Figtree-Bold", fixedSize: 16 * u)).monospacedDigit().lineLimit(1) }
        }
        .padding(.horizontal, icon || width != nil ? 0 : 14 * u)
        .frame(width: icon ? 46 * u : width.map { $0 * u }, height: 46 * u)
        .foregroundStyle(on ? Theme.ink : Theme.cream)
        .background(on ? Theme.cream : overVideo ? Theme.shade.opacity(0.62) : Theme.upcoming.opacity(0.2),
                    in: RoundedRectangle(cornerRadius: 14 * u))
        .contentShape(Rectangle())
        .scaleEffect(configuration.isPressed ? 0.97 : 1)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
