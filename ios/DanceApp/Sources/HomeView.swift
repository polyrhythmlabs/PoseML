// Home: the name, the lights and one button. Reference: design/home.html.

import SwiftUI

struct HomeView: View {
    @State private var choosing = false
    @State private var fetching = false
    @State private var video: PickedVideo?
    @State private var opened: Date?
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            if let video {
                LearnView(video: video) { video.discard(); self.video = nil }.id(video.id).transition(.opacity)
            } else {
                home.transition(.opacity)
            }
        }
        .animation(calm ? nil : .easeOut(duration: 0.3), value: video)
        .font(Theme.body(15)).foregroundStyle(Theme.cream)
        .photosVideo($choosing, fetching: $fetching) { video = $0 }
        .onAppear { if opened == nil { opened = .now } }
    }

    private var home: some View {
        GeometryReader { geo in
            let s = geo.safeAreaInsets
            let l = StageLayout(size: CGSize(width: geo.size.width + s.leading + s.trailing, height: geo.size.height + s.top + s.bottom), safe: s)
            let opened = opened      // read here, not in the Canvas, or SwiftUI won't notice it being set
            ZStack(alignment: .bottomLeading) {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: calm)) { timeline in
                    Canvas { ctx, size in
                        lights(ctx, size, calm ? 0 : timeline.date.timeIntervalSinceReferenceDate)
                        name(ctx, l, calm ? 9 : timeline.date.timeIntervalSince(opened ?? timeline.date))
                    }
                }
                .accessibilityElement().accessibilityLabel("Adjust Dance").accessibilityAddTraits(.isHeader)
                Button { choosing = true } label: {
                    HStack(spacing: 10) {
                        if fetching { ProgressView().tint(Theme.ink) }
                        Text(fetching ? "Getting your video" : "Choose a video")
                    }
                }
                .buttonStyle(StageButton(main: true)).disabled(fetching)
                .frame(maxWidth: 420)
                .padding(.leading, l.left + 20 * l.u).padding(.trailing, l.right + 20 * l.u).padding(.bottom, l.bottom + 20 * l.u)
            }
            .frame(width: l.size.width, height: l.size.height)
            .ignoresSafeArea()
        }
    }

    private struct Lamp { var x: Double, color: Color, bright: Double, speed: Double, phase: Double, middle: Double, sweep: Double }
    private static let lamps = [
        Lamp(x: 14, color: Theme.right, bright: 0.38, speed: 0.42, phase: 0, middle: 95, sweep: 130),
        Lamp(x: 376, color: Theme.left, bright: 0.38, speed: 0.36, phase: 2.1, middle: 295, sweep: 130),
        Lamp(x: 120, color: Theme.left, bright: 0.17, speed: 0.27, phase: 4, middle: 150, sweep: 150),
        Lamp(x: 270, color: Theme.right, bright: 0.17, speed: 0.31, phase: 1.2, middle: 240, sweep: 150),
    ]

    /// Four lights sweep slowly at their own pace, crossing behind the name.
    private func lights(_ ctx: GraphicsContext, _ size: CGSize, _ t: Double) {
        let sx = size.width / 390, sy = size.height / 780
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(colors: [Color(hex: 0x3D2375), Theme.ink]), center: CGPoint(x: 195 * sx, y: 300 * sy),
            startRadius: 20 * sy, endRadius: 330 * max(sx, sy)))
        var ctx = ctx
        ctx.blendMode = .screen
        for l in Self.lamps {
            let x = l.x * sx, to = (l.middle + l.sweep * sin(t * l.speed + l.phase)) * sx
            let bright = l.bright * (1 + 0.18 * sin(t * l.speed * 1.7 + l.phase))
            let beam = Path {
                $0.addLines([CGPoint(x: x - 5 * sx, y: -6), CGPoint(x: x + 5 * sx, y: -6),
                             CGPoint(x: to + 88 * sx, y: 660 * sy), CGPoint(x: to - 88 * sx, y: 660 * sy)])
                $0.closeSubpath()
            }
            ctx.fill(beam, with: .linearGradient(Gradient(colors: [l.color.opacity(bright), l.color.opacity(0)]),
                                                 startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: to, y: 640 * sy)))
        }
    }

    /// A pink copy and a blue copy slide together once and become one. Then it stays still.
    private func name(_ ctx: GraphicsContext, _ l: StageLayout, _ t: Double) {
        let u = l.u, apart = pow(1 - clamp((t - 0.35) / 0.8), 3) * 9 * u, solid = clamp((t - 1) / 0.25)
        for (word, v) in [("Adjust", 619.0), ("Dance", 680)] {
            let x = l.left + 20 * u, y = l.y(v)
            if solid < 1 {
                StageDraw.text(ctx, word, x - apart, y, 68 * u, .color(Theme.right))
                var over = ctx
                over.blendMode = .screen
                StageDraw.text(over, word, x + apart, y, 68 * u, .color(Theme.left))
            }
            var top = ctx
            top.opacity = solid
            StageDraw.text(top, word, x, y, 68 * u)
        }
    }
}
