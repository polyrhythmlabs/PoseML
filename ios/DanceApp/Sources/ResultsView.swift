// The score at the end, for live and submitted performances alike. A three-second reveal, then
// what the player did well and what to practise. Reference: design/results.html.

import PoseMLKit
import SwiftUI

struct ResultsView: View {
    let attempt: Attempt, choreo: Choreography, flipped: Bool
    let again: (() -> Void)?, done: () -> Void
    private let summary: RunSummary
    @State private var comparison: Comparison?
    @State private var figures: [Int: Pictogram] = [:]
    @State private var started = Date.now
    @State private var revealed: Date?
    @State private var replaying = false
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.scenePhase) private var scenePhase
    private var card: ScoreCard { attempt.card }

    /// Seconds from the end of the dance to the words arriving.
    private static let reveal = 2.9

    init(attempt: Attempt, choreo: Choreography, routineVideo: URL, flipped: Bool = false,
         again: (() -> Void)?, done: @escaping () -> Void) {
        (self.attempt, self.choreo, self.flipped, self.again, self.done) = (attempt, choreo, flipped, again, done)
        summary = RunSummary(results: attempt.card.results, moves: choreo.moves, timingKnown: attempt.timingKnown)
        _comparison = State(initialValue: attempt.footage.map {
            Comparison(routine: routineVideo, player: $0.video, playerTrack: $0.track, choreo: choreo,
                       offset: attempt.offset, mirrored: attempt.mirrored, flipped: flipped, span: attempt.span)
        })
    }

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            if replaying, let comparison {
                ReplayView(model: comparison, choreo: choreo, results: card.results, figures: figures, flipped: flipped,
                           shift: attempt.offset) { replaying = false }
                    .transition(.opacity)
            } else {
                GeometryReader { geo in
                    let s = geo.safeAreaInsets
                    screen(StageLayout(size: CGSize(width: geo.size.width + s.leading + s.trailing,
                                                    height: geo.size.height + s.top + s.bottom), safe: s))
                        .ignoresSafeArea()
                }
                .transition(.opacity)
            }
        }
        .animation(calm ? nil : .easeOut(duration: 0.25), value: replaying)
        .font(Theme.body(15)).foregroundStyle(Theme.cream)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .task {
            figures = Pictogram.all(choreo, body: FollowCam(track: choreo.track).body)
            if calm { return show() }
            try? await Task.sleep(for: .seconds(Self.reveal))
            if !Task.isCancelled { show() }
        }
        .onAppear {
            highlights()
            if DevTools.args.contains("-play") { open { $0.watch(from: 5) } }
        }
        .onDisappear { comparison?.pause() }
        .onChange(of: replaying) { if !replaying { highlights() } }
        .onChange(of: scenePhase) { _, p in
            if p != .active { comparison?.pause() } else if !replaying { highlights() }
        }
    }

    private func highlights() { comparison?.playHighlights(choreo.moves.filter { summary.best.contains($0.id) }) }

    /// The end of the reveal, or a tap that skips to it.
    private func show() {
        guard revealed == nil else { return }
        started = min(started, .now - Self.reveal)
        withAnimation(calm ? nil : .timingCurve(0.2, 0.9, 0.3, 1, duration: 0.55)) { revealed = .now }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func open(_ play: (Comparison) -> Void) {
        guard let comparison else { return }
        replaying = true
        play(comparison)
    }

    // MARK: Layout

    private func screen(_ l: StageLayout) -> some View {
        // On its side, the dancer takes the left half and the words the right.
        let wide = l.size.width > l.size.height, u = l.u
        let stage = wide ? CGSize(width: l.size.width / 2, height: l.size.height)
                         : CGSize(width: l.size.width, height: l.size.height - l.bottom - 306 * u)
        return ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
                show(l, stage, wide, timeline.date)
            }
            .contentShape(Rectangle())
            .onTapGesture { show() }
            sheet(l)
                .padding(.leading, wide ? 0 : l.left).padding(.trailing, l.right)
                .frame(width: wide ? l.size.width / 2 : l.size.width, height: min(362 * u, l.size.height - l.bottom))
                .offset(y: revealed == nil ? 362 * u * 0.12 : 0)
                .opacity(revealed == nil ? 0 : 1)
                .allowsHitTesting(revealed != nil).accessibilityHidden(revealed == nil)
                .padding(.bottom, l.bottom)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            Button("Done", systemImage: "xmark", action: done).buttonStyle(StageIconButton())
                .padding(.top, l.top + 16 * u).padding(.trailing, l.right + 16 * u)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .frame(width: l.size.width, height: l.size.height)
    }

    // MARK: The show

    /// When the count passes this score, in seconds from the start. The inverse of `counted`.
    private func reached(_ score: Int) -> Double {
        0.35 + 1.6 * (1 - pow(1 - Double(score) / Double(max(card.score, 1)), 1 / 2.4))
    }
    private func counted(_ t: Double) -> Int {
        Int((Double(card.score) * (1 - pow(1 - clamp((t - 0.35) / 1.6), 2.4))).rounded())
    }

    private func show(_ l: StageLayout, _ stage: CGSize, _ wide: Bool, _ date: Date) -> some View {
        let t = calm ? 9 : DevTools.value("-hold").flatMap(Double.init) ?? max(date.timeIntervalSince(started), 0)
        let lit = clamp((t - 1.7) / 0.7), u = l.u
        // Full lights for a strong run, gentler ones for a weaker one.
        let level = mix(0.25, card.stars >= 4 ? 1 : 0.65, lit)
        let beat = choreo.beats.position(at: comparison?.now ?? 0)
        let earned = ScoreCard.starScores.filter { card.score >= $0 }
        let flash = calm ? 0 : earned.enumerated().reduce(0.0) { most, s in
            let age = t - reached(s.element)
            return age > 0 ? max(most, clamp(1 - age / 0.45) * (0.35 + Double(s.offset) * 0.11)) : most
        }
        return ZStack(alignment: .topLeading) {
            Theme.ink
            ZStack(alignment: .topLeading) {
                if let comparison {
                    DancerPanel(side: comparison.you, moves: choreo.moves, shift: attempt.offset, size: stage, date: date,
                                lighting: .init(dim: mix(0.97, 0.6, lit), show: level, beat: beat,
                                                pulse: calm ? 0 : exp(-(beat - beat.rounded(.down)) * 5)),
                                top: l.top, anchor: 0.62, fill: 0.6, u: u, calm: calm)
                }
                Theme.shade.opacity(0.62 * (1 - lit))
                EdgeLights(width: 60 * u).opacity(flash)
                LinearGradient(colors: [Theme.shade.opacity(0.8), Theme.shade.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: l.top + 190 * u)
                if wide {
                    LinearGradient(colors: [Theme.ink.opacity(0), Theme.ink], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 80 * u).frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    LinearGradient(colors: [Theme.ink.opacity(0), Theme.ink], startPoint: .top, endPoint: .bottom)
                        .frame(height: 120 * u).frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: stage.width, height: stage.height)
            Canvas { ctx, _ in score(ctx, l, t, earned.count) }
                .accessibilityElement()
                .accessibilityLabel("Score \(card.score), \(card.stars) of 5 stars")
        }
    }

    /// The score grows out of the spot it held during the dance.
    private func score(_ ctx: GraphicsContext, _ l: StageLayout, _ t: Double, _ stars: Int) {
        let u = l.u, grow = 1 - pow(1 - clamp(t / 0.35), 3), x = l.left + 20 * u
        StageDraw.text(ctx, counted(t).formatted(), x, l.top + mix(62, 102, grow) * u, mix(48, 98, grow) * u)
        for (i, needed) in ScoreCard.starScores.enumerated() {
            let c = CGPoint(x: x + (14 + CGFloat(i) * 32) * u, y: l.top + 136 * u)
            ctx.fill(StageDraw.star(c, 10 * u), with: .color(.white.opacity(0.3)))
            let age = t - reached(needed)
            guard i < stars, age > 0 else { continue }
            ctx.fill(StageDraw.star(c, 15 * u * (calm ? 1 : 1 + 1.1 * max(0, 1 - age / 0.28))), with: .color(Theme.star))
            if age < 0.5, !calm {
                let r = (15 + age * 60) * u
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(Theme.star.opacity(1 - age / 0.5)), lineWidth: 2.5 * u)
            }
        }
    }

    // MARK: The words

    private func sheet(_ l: StageLayout) -> some View {
        let u = l.u
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7 * u) {
                Text(headline).font(Theme.display(29 * u)).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty { Text(detail).foregroundStyle(Theme.soft).lineLimit(2).minimumScaleFactor(0.8) }
            }
            Spacer(minLength: 0)
            VStack(spacing: 16 * u) {
                TimelineView(.animation(paused: revealed.map { $0 < .now - 1.2 } ?? true)) { timeline in
                    MoveStrip(results: card.results, growing: calm ? .infinity : revealed.map { timeline.date.timeIntervalSince($0) } ?? 0, u: u)
                }
                .frame(height: 12 * u).tallTouch(14 * u)
                .overlay {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).onTapGesture { p in
                            let r = card.results[MoveStrip.hit(p.x, geo.size.width, count: card.results.count).index]
                            if let m = choreo.moves.first(where: { $0.id == r.id }) { open { $0.watch(from: m.start - 0.3) } }
                        }
                    }
                    .padding(.vertical, -14 * u)
                }
                .accessibilityHidden(true)      // the replay's own strip can be stepped through
                tally(u)
            }
            Spacer(minLength: 0)
            if !summary.weakest.isEmpty, comparison != nil {
                VStack(alignment: .leading, spacing: 10 * u) {
                    Text("Practise these next").font(Theme.body(15, "Bold"))
                    HStack(spacing: 8 * u) {
                        ForEach(choreo.moves.filter { summary.weakest.contains($0.id) }) { fix($0, u) }
                        ForEach(summary.weakest.count..<3, id: \.self) { _ in Color.clear.frame(height: 1) }
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8 * u) {
                if comparison != nil {
                    Button("Watch replay") { open { $0.watch(from: $0.range.lowerBound) } }.buttonStyle(StageButton(main: true))
                }
                if let again { Button("Dance again", action: again).buttonStyle(StageButton(main: comparison == nil)) }
            }
        }
        .padding(.horizontal, 20 * u).padding(.top, 4 * u).padding(.bottom, 18 * u)
    }

    private func tally(_ u: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Rating.allCases.reversed(), id: \.self) { r in
                if r != .perfect { Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 4 * u) {
                    Text("\(card.results.filter { $0.rating == r }.count)").font(Theme.display(30 * u))
                    Text(r.label).font(Theme.body(14))
                }
                .foregroundStyle(r.color).accessibilityElement(children: .combine)
            }
        }
    }

    private func fix(_ m: Move, _ u: CGFloat) -> some View {
        let rating = card.results.first { $0.id == m.id }?.rating ?? .miss
        return Button { open { $0.practise(m) } } label: {
            HStack(spacing: 6 * u) {
                let figure = figures[m.id]
                Canvas { ctx, size in
                    figure?.draw(ctx, feet: CGPoint(x: size.width / 2, y: size.height - 4 * u), height: 52 * u, color: Theme.upcoming, flip: flipped)
                }
                .frame(width: 48 * u, height: 66 * u)
                VStack(alignment: .leading, spacing: 3 * u) {
                    Text(clock(m.start))
                    Text(rating.label).foregroundStyle(rating.color)
                }
                .font(Theme.body(14, "Bold")).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6 * u).frame(maxWidth: .infinity).frame(height: 70 * u)
            .background(Theme.upcoming.opacity(0.2), in: RoundedRectangle(cornerRadius: 14 * u))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Practise the move at \(clock(m.start)), \(rating.label)")
    }

    // MARK: What it says

    private var hasStreak: Bool { summary.streak.count >= 3 }

    private var headline: String {
        if hasStreak { return "\(summary.streak.count) moves in a row" }
        let landed = card.results.filter { $0.rating >= .good }.count
        return landed > 0 ? "\(landed) of \(card.results.count) moves landed" : "Give it another go"
    }

    private var detail: String {
        if !attempt.recognised { return "This doesn't look like the same routine, so the score may not mean much." }
        var out: [String] = []
        if hasStreak, let first = choreo.moves.first(where: { $0.id == summary.streak[0] }) { out.append("Best streak, from \(clock(first.start)).") }
        switch summary.timing {
        case .on: out.append("Your timing is on.")
        case .late: out.append("You're running a little late.")
        case .early: out.append("You're running a little early.")
        case nil: break
        }
        if attempt.skipped > 0 { out.append("Scored on the \(card.results.count) moves in your video.") }
        return out.joined(separator: " ")
    }
}

/// Only the press, for buttons that draw themselves.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}
