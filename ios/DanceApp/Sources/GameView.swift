import AVFoundation
import PoseMLKit
import SwiftUI

struct GameView: View {
    let routine: Routine
    var simulated: (url: URL, offset: Double)?
    @Environment(RoutineLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("showStats") private var showStats = true
    @State private var engine: GameEngine?
    @State private var speed: Float = 1
    @State private var failure: String?
    var onFinish: ((GameEngine) -> Void)?

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            if let engine {
                if engine.phase == .finished, let attempt = engine.attempt {
                    ResultsView(attempt: attempt, routine: routine, choreo: engine.choreo,
                                routineVideo: library.videoURL(routine), again: restart) { dismiss() }
                } else {
                    stage(engine)
                }
            } else if let failure {
                ContentUnavailableView("Couldn't open this routine", systemImage: "exclamationmark.triangle", description: Text(failure))
            }
        }
        .overlay(alignment: .topLeading) {
            if engine?.phase != .finished {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.black.opacity(0.45), in: Circle()).padding(12)
            }
        }
        .foregroundStyle(.white)
        .tint(Theme.right)
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; if engine == nil { restart() } }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; engine?.stop(); engine?.discardRecording() }
        .onChange(of: scenePhase) { _, p in p == .active ? engine?.resume() : engine?.pause() }
        .onChange(of: engine?.phase) { _, p in
            guard p == .finished, let engine else { return }
            library.record(score: engine.card.score, for: routine.id)
            onFinish?(engine)
        }
    }

    private func restart() {
        engine?.stop()
        engine?.discardRecording()
        do {
            let e = GameEngine(choreo: try library.choreography(routine), video: library.videoURL(routine),
                               rate: speed, simulated: simulated)
            engine = e
            Task { await e.start() }
        } catch { failure = error.localizedDescription }
    }

    private func stage(_ engine: GameEngine) -> some View {
        GeometryReader { geo in
            let laneHeight = min(max(geo.size.height * 0.17, 84), 140)
            ZStack {
                CoachView(engine: engine)
                VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        Spacer()
                        ScoreBadge(score: engine.card.score, stars: engine.card.stars, combo: engine.card.combo)
                    }
                    .padding(12)
                    Spacer()
                    HStack(alignment: .bottom) {
                        if showStats { stats(engine) }
                        Spacer()
                        PlayerPreview(engine: engine)
                            .frame(width: geo.size.width > geo.size.height ? 190 : 118,
                                   height: geo.size.width > geo.size.height ? 107 : 210)
                    }
                    .padding(.horizontal, 12).padding(.bottom, 8)
                    MoveLane(engine: engine).frame(height: laneHeight)
                }
                FeedbackBurst(feedback: engine.feedback)
                overlay(engine)
            }
        }
    }

    @ViewBuilder private func overlay(_ engine: GameEngine) -> some View {
        switch engine.phase {
        case .loading:
            ProgressView("Warming up").controlSize(.large).padding(28)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 20))
        case .framing:
            VStack(spacing: 18) {
                Text(engine.framingHint).font(.title2.bold()).multilineTextAlignment(.center)
                ProgressView(value: engine.framingProgress).frame(width: 220)
                Picker("Speed", selection: $speed) {
                    Text("50%").tag(Float(0.5)); Text("75%").tag(Float(0.75)); Text("Full speed").tag(Float(1))
                }
                .pickerStyle(.segmented).frame(width: 260)
                .onChange(of: speed) { restart() }
                Button("Start now") { engine.skipFraming() }.buttonStyle(.bordered)
            }
            .padding(26).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 24)).padding(24)
        case .countdown(let n):
            Text("\(n)").font(.system(size: 170, weight: .black, design: .rounded))
                .shadow(radius: 20).id(n).transition(.opacity)
        case .failed(let why):
            VStack(spacing: 14) {
                Text("Can't start").font(.title2.bold())
                Text(why).multilineTextAlignment(.center)
                Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
            }
            .padding(26).background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 24)).padding(24)
        case .finishing:
            ProgressView("Adding up your score").controlSize(.large).padding(28)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 20))
        default: EmptyView()
        }
    }

    private func stats(_ e: GameEngine) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: "pose %.1f ms", e.poseMs))
            Text(String(format: "camera to pose %.0f ms", e.delayMs))
            Text(String(format: "%.0f fps", e.poseFPS))
        }
        .font(.caption2.monospacedDigit()).padding(8)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// The routine video, framed on the dancer, with their limbs lit up.
private struct CoachView: View {
    let engine: GameEngine
    var body: some View {
        GeometryReader { geo in
            // `timeline.date` must be read, or SwiftUI treats the content as unchanged and
            // freezes it on the first frame.
            TimelineView(.animation) { timeline in
                let _ = timeline.date
                let now = max(engine.player.currentTime().seconds, 0)
                let rect = engine.camera.videoRect(at: now, stage: geo.size)
                ZStack {
                    VideoLayer(player: engine.player)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    // Settle bright rooms down so the skeleton and score stay readable.
                    Color.black.opacity(0.22)
                    LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.24))
                    PoseOverlay(sample: engine.choreo.track.sample(at: now),
                                  scale: rect.width / engine.choreo.track.width, origin: rect.origin)
                }
            }
        }
        .clipped()
        .ignoresSafeArea()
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

/// Upcoming moves slide toward the ring; the pose lands when it reaches it.
private struct MoveLane: View {
    let engine: GameEngine
    var body: some View {
        let track = engine.choreo.track
        TimelineView(.animation) { timeline in
            let _ = timeline.date
            let now = max(engine.player.currentTime().seconds, 0)
            Canvas { ctx, size in
                let side = size.height * 0.86, hitX = side * 0.75, speed = side * 1.05
                let ring = CGRect(x: hitX - side / 2, y: (size.height - side) / 2, width: side, height: side)
                ctx.stroke(Path(roundedRect: ring, cornerRadius: side * 0.22), with: .color(.white.opacity(0.85)), lineWidth: 3)
                for m in engine.choreo.moves {
                    let x = hitX + (m.keyTime - now) * speed / Double(max(engine.rate, 0.1))
                    guard x > -side / 2, x < size.width + side, let s = track.sample(at: m.keyTime) else { continue }
                    var c = ctx
                    c.opacity = x < hitX ? max(0, 1 - (hitX - x) / (side * 0.6)) : 1
                    c.translateBy(x: x - side / 2, y: (size.height - side) / 2)
                    if m.isGold {
                        c.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 5, dy: 5), cornerRadius: side * 0.18),
                               with: .color(Theme.gold.opacity(0.28)))
                    }
                    StickFigure.draw(points: s.p, confidence: s.c, in: c, size: CGSize(width: side, height: side),
                                     tint: m.isGold ? Theme.gold : nil)
                }
            }
        }
        .background { Theme.ink.opacity(0.88).ignoresSafeArea() }
        .ignoresSafeArea(edges: .horizontal)
    }
}

private struct ScoreBadge: View {
    let score: Int, stars: Int, combo: Int
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text("\(score)").font(.system(size: 34, weight: .heavy, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText()).animation(.easeOut(duration: 0.25), value: score)
            StarRow(stars: stars).font(.caption)
            if combo >= 3 { Text("\(combo) in a row").font(.subheadline.bold()).foregroundStyle(Theme.left) }
        }
        .shadow(color: .black.opacity(0.7), radius: 6)
    }
}

struct StarRow: View {
    let stars: Int
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Image(systemName: i < stars ? "star.fill" : "star").foregroundStyle(i < stars ? Theme.gold : .white.opacity(0.4))
            }
        }
        .accessibilityElement().accessibilityLabel("\(stars) of 5 stars")
    }
}

extension Rating {
    var label: String { ["Miss", "OK", "Good", "Great", "Perfect"][rawValue] }
    var color: Color { [Color.gray, .white, Theme.left, Color(red: 0.45, green: 0.95, blue: 0.55), Theme.right][rawValue] }
}

private struct FeedbackBurst: View {
    let feedback: (id: Int, rating: Rating, gold: Bool)?
    @State private var visible = false
    var body: some View {
        ZStack {
            if let f = feedback, visible {
                Text(f.gold && f.rating >= .good ? "Gold! \(f.rating.label)" : f.rating.label)
                    .font(.system(size: 52, weight: .black, design: .rounded))
                    .foregroundStyle(f.gold && f.rating >= .good ? Theme.gold : f.rating.color)
                    .shadow(color: .black.opacity(0.8), radius: 8)
                    .id(f.id).transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 84)
        .allowsHitTesting(false)
        .task(id: feedback?.id) {
            guard feedback != nil else { return }
            withAnimation(.easeOut(duration: 0.12)) { visible = true }
            try? await Task.sleep(for: .seconds(0.7))
            if !Task.isCancelled { withAnimation(.easeIn(duration: 0.2)) { visible = false } }
        }
    }
}

/// What the camera sees, mirrored, with the tracked skeleton.
private struct PlayerPreview: View {
    let engine: GameEngine
    var body: some View {
        ZStack {
            // In an overlay so an oversized image can't stretch the layout.
            Color.black.overlay {
                if let camera = engine.source as? CameraSource { CameraLayer(source: camera).id(ObjectIdentifier(camera)) }
                else if let image = engine.playerImage { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            Canvas { ctx, size in
                guard let live = engine.live else { return }
                let mirror = engine.source?.isCamera ?? false
                let k = max(size.width / live.size.width, size.height / live.size.height)
                StickFigure.stroke(live.points, live.confidence, ctx, width: 4, flip: mirror, threshold: 0.3) {
                    let x = (CGFloat($0.x) - live.size.width / 2) * k
                    return CGPoint(x: size.width / 2 + (mirror ? -x : x),
                                   y: size.height / 2 + (CGFloat($0.y) - live.size.height / 2) * k)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.35), lineWidth: 1))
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
