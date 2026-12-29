import AVFoundation
import PoseMLKit
import SwiftUI

struct GameView: View {
    let routine: Routine
    var simulated: (url: URL, offset: Double)?
    @Environment(RoutineLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("showTiming") private var showTiming = false
    @AppStorage("skeleton") private var skeleton = false
    @State private var engine: GameEngine?
    @State private var effects = StageEffects()
    @State private var main = StageSide.choreo
    @State private var speed: Float = 1
    @State private var flip = false
    @State private var failure: String?
    var onFinish: ((GameEngine) -> Void)?

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            if let engine {
                if engine.phase == .finished, let attempt = engine.attempt {
                    ResultsView(attempt: attempt, routine: routine, choreo: engine.choreo,
                                routineVideo: library.videoURL(routine), flipped: flip, again: restart) { dismiss() }
                } else {
                    StageView(engine: engine, effects: effects, skeleton: skeleton, flip: flip, main: $main)
                        .id(ObjectIdentifier(engine))
                    controls(engine)
                    overlay(engine)
                }
            } else if let failure {
                StageCard {
                    Text("Couldn't open this routine").font(Theme.display(34))
                    Text(failure).multilineTextAlignment(.center)
                    Button("Close") { dismiss() }.buttonStyle(StageButton(main: true))
                }
            }
        }
        .font(Theme.body(17))
        .foregroundStyle(Theme.cream)
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; if engine == nil { restart() } }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; engine?.stop(); engine?.discardRecording() }
        .onChange(of: scenePhase) { _, p in if p != .active { engine?.pause() } }
        .onChange(of: engine?.feedback?.id) {
            guard let engine, let f = engine.feedback else { return }
            effects.fire(f.rating, gold: f.gold, combo: engine.card.combo, score: engine.card.score, stars: engine.card.stars)
        }
        .onChange(of: engine?.phase) { _, p in
            guard p == .finished, let engine else { return }
            onFinish?(engine)
        }
    }

    private func restart() {
        engine?.stop()
        engine?.discardRecording()
        effects.reset()
        do {
            let e = GameEngine(choreo: try library.choreography(routine), video: library.videoURL(routine),
                               rate: speed, simulated: simulated)
            engine = e
            Task { await e.start() }
        } catch { failure = error.localizedDescription }
    }

    /// Pause sits low on the left, across from the small video.
    @ViewBuilder private func controls(_ engine: GameEngine) -> some View {
        if engine.phase == .playing, !engine.isPaused {
            VStack(alignment: .leading, spacing: 10) {
                if showTiming { TimingReadout(engine: engine) }
                Button("Pause", systemImage: "pause.fill") { engine.pause() }.buttonStyle(StageIconButton())
            }
            .stageControls()
        }
    }

    @ViewBuilder private func overlay(_ engine: GameEngine) -> some View {
        if engine.isPaused {
            StageCard {
                Text("Paused").font(Theme.display(48))
                Group {
                    Toggle("Skeleton", isOn: $skeleton)
                    Toggle("Flip the video", isOn: $flip)
                }
                .tint(Theme.right).frame(width: 220)
                Button("Keep dancing") { engine.resume() }.buttonStyle(StageButton(main: true))
                Button("Start again") { restart() }.buttonStyle(StageButton())
                Button("Leave") { dismiss() }.buttonStyle(StageButton())
            }
        } else {
            switch engine.phase {
            case .loading:
                StageCard {
                    ProgressView("Warming up").controlSize(.large)
                    Button("Leave") { dismiss() }.buttonStyle(StageButton())
                }
            case .framing:
                StageCard {
                    Text(engine.framingHint).font(Theme.display(30)).multilineTextAlignment(.center)
                    ProgressView(value: engine.framingProgress).tint(Theme.cream).frame(width: 220)
                    HStack(spacing: 8) {
                        ForEach([Float(0.5), 0.75, 1], id: \.self) { v in
                            Button("\(Int(v * 100))%") { speed = v; restart() }.buttonStyle(StageButton(main: speed == v, compact: true))
                                .accessibilityLabel("\(Int(v * 100)) percent speed").accessibilityAddTraits(speed == v ? .isSelected : [])
                        }
                    }
                    Toggle("Flip the video", isOn: $flip).tint(Theme.right).frame(width: 220)
                    Button("Start now") { engine.skipFraming() }.buttonStyle(StageButton(main: true))
                    Button("Leave") { dismiss() }.buttonStyle(StageButton())
                }
                // High enough to leave the small video in view: it's how you see where you're standing.
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, 60)
            case .countdown(let n):
                Text("\(n)").font(Theme.display(220)).shadow(color: Theme.shade.opacity(0.7), radius: 14)
                    .id(n).transition(.opacity)
            case .failed(let why):
                StageCard {
                    Text("Can't start").font(Theme.display(34))
                    Text(why).multilineTextAlignment(.center)
                    Button("Close") { dismiss() }.buttonStyle(StageButton(main: true))
                }
            case .finishing:
                StageCard { ProgressView("Adding up your score").controlSize(.large) }
            default: EmptyView()
            }
        }
    }
}

/// How far the pose trails the camera, for choosing how to handle the delay.
struct TimingReadout: View {
    let engine: GameEngine
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: "pose %.1f ms", engine.poseMs))
            Text(String(format: "camera to pose %.0f ms", engine.delayMs))
            Text(String(format: "%.0f fps", engine.poseFPS))
        }
        .font(.caption2.monospacedDigit()).padding(8)
        .background(Theme.shade.opacity(0.62), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct StageCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 14) { content }
            .padding(24).frame(maxWidth: 330)
            .background(Theme.shade.opacity(0.88), in: RoundedRectangle(cornerRadius: 24)).padding(20)
    }
}

struct StageButton: ButtonStyle {
    var main = false, compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.body(16, "Bold")).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, compact ? 6 : 14)
            .frame(maxWidth: .infinity, minHeight: compact ? 44 : 50)
            .foregroundStyle(main ? Theme.ink : Theme.cream)
            .background(main ? Theme.cream : Theme.upcoming.opacity(0.2), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct StageIconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.cream)
            .frame(width: 46, height: 46).background(Theme.shade.opacity(0.62), in: RoundedRectangle(cornerRadius: 14))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
    }
}

extension View {
    /// Bottom left, just above the pose timeline.
    func stageControls() -> some View {
        GeometryReader { geo in
            let s = geo.safeAreaInsets
            let l = StageLayout(size: CGSize(width: geo.size.width + s.leading + s.trailing, height: geo.size.height + s.top + s.bottom), safe: s)
            frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.leading, 16).padding(.bottom, l.lane + l.bottom + 16 * l.u - s.bottom)
        }
    }
}

struct PoseOverlay: View {
    let sample: PoseTrack.Sample?, scale: CGFloat, origin: CGPoint
    var width: CGFloat = 6, flip = false
    var body: some View {
        Canvas { ctx, _ in
            guard let sample else { return }
            ctx.opacity = 0.8
            StickFigure.stroke(sample.p, sample.c, ctx, width: width, flip: flip) {
                CGPoint(x: origin.x + CGFloat($0.x) * scale, y: origin.y + CGFloat($0.y) * scale)
            }
        }
    }
}

struct StarRow: View {
    let stars: Int
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Image(systemName: i < stars ? "star.fill" : "star").foregroundStyle(i < stars ? Theme.star : .white.opacity(0.4))
            }
        }
        .accessibilityElement().accessibilityLabel("\(stars) of 5 stars")
    }
}

struct VideoLayer: UIViewRepresentable {
    let player: AVPlayer
    final class V: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> V {
        let v = V(); v.playerLayer.videoGravity = .resizeAspect; v.playerLayer.player = player; return v
    }
    func updateUIView(_ v: V, context: Context) { if v.playerLayer.player !== player { v.playerLayer.player = player } }
}

struct CameraLayer: UIViewRepresentable {
    let source: CameraSource
    final class V: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> V {
        let v = V()
        v.preview.session = source.session
        v.preview.videoGravity = .resizeAspectFill
        if let c = v.preview.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = true
        }
        source.attach(preview: v.preview)
        return v
    }
    func updateUIView(_ v: V, context: Context) {}
}
