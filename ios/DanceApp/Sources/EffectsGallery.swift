// Fire any rating, streak or gold move over a looping routine, without dancing, and adjust how
// strong each effect is. Tracking runs throughout, so the timing readout is the real cost.

import PoseMLKit
import SwiftUI

struct EffectsGallery: View {
    let routine: Routine
    @Environment(RoutineLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("showTiming") private var showTiming = false
    @AppStorage("skeleton") private var skeleton = false
    @State private var engine: GameEngine?
    @State private var effects = StageEffects()
    @State private var main = StageSide.choreo
    @State private var combo = 0
    @State private var points = 0.0
    @State private var bare = false
    @State private var tuning = false
    @State private var auto = false
    @State private var flip = false
    @State private var camera = true
    @State private var speed: Float = 1

    #if targetEnvironment(simulator)
    private static let hasCamera = false
    #else
    private static let hasCamera = true
    #endif

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            if let engine {
                StageView(engine: engine, effects: effects, skeleton: skeleton, flip: flip, main: $main).id(ObjectIdentifier(engine))
                // Clear of the sliders, so effects can be fired while they're adjusted.
                panel(engine).stageControls().offset(y: tuning ? -96 : 0).animation(.snappy, value: tuning)
                if engine.phase == .loading { StageCard { ProgressView("Warming up").controlSize(.large) } }
                if case .failed(let why) = engine.phase {
                    StageCard {
                        Text(why).multilineTextAlignment(.center)
                        if camera { Button("Use the routine video instead") { camera = false }.buttonStyle(StageButton(main: true)) }
                        Button("Close") { dismiss() }.buttonStyle(StageButton())
                    }
                }
            }
        }
        .font(Theme.body(16)).foregroundStyle(Theme.cream)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .sheet(isPresented: $tuning) {
            TuningSheet(skeleton: $skeleton, flip: $flip, showTiming: $showTiming, auto: $auto, camera: $camera, speed: $speed, hasCamera: Self.hasCamera)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; if engine == nil { open(); launchOptions() } }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; engine?.stop() }
        .onChange(of: camera) { open() }
        .onChange(of: speed) { open() }
        .onChange(of: scenePhase) { _, p in
            guard DevTools.value("-stills") == nil else { return }
            p == .active ? engine?.resume() : engine?.pause()
        }
        .task(id: auto) { if auto { await scoreByItself() } }
    }

    private func open() {
        let at = engine?.player.currentTime().seconds ?? 0
        engine?.stop()
        guard let choreo = try? library.choreography(routine) else { return dismiss() }
        let video = library.videoURL(routine)
        let e = GameEngine(choreo: choreo, video: video, rate: speed,
                           simulated: camera && Self.hasCamera ? nil : (video, 0), rehearsal: true)
        engine = e
        Task { await e.start(); if at > 0 { await e.seek(to: at) } }
    }

    // MARK: Firing

    private func fire(_ rating: Rating, gold: Bool = false) {
        guard let engine else { return }
        let most = engine.choreo.moves.reduce(0) { $0 + ($1.isGold ? 2.0 : 1) }
        combo = rating >= .good ? combo + 1 : 0
        points = min(points + rating.points * (gold ? 2 : 1), most)
        let score = Int((points / most * 10_000).rounded())
        effects.fire(rating, gold: gold, combo: combo, score: score, stars: [2000, 3500, 5000, 6500, 8000].filter { score >= $0 }.count)
    }

    /// Jump to the hit that makes this streak.
    private func streak(_ n: Int) { combo = n - 1; fire(.great) }

    /// The mockup's made-up performance, one rating as each move ends.
    private func scoreByItself() async {
        let script = [2, 3, 3, 4, 3, 4, 4, 3, 4, 4, 4, 3, 4, 4, 4, 4, 4, 4, 3, 4, 1, 3, 0, 2, 3, 4, 3, 4, 4, 4, 4, 3, 4, 4]
        (combo, points) = (0, 0)
        effects.reset()
        var before = engine?.player.currentTime().seconds ?? 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
            guard let engine else { continue }
            let now = engine.player.currentTime().seconds
            if now < before { (combo, points) = (0, 0); effects.reset() }
            for m in engine.choreo.moves where m.end > before && m.end <= now {
                fire(Rating(rawValue: script[m.id % script.count])!, gold: m.isGold)
            }
            before = now
        }
    }

    // MARK: Controls

    @ViewBuilder private func panel(_ engine: GameEngine) -> some View {
        if bare {
            Button("Show controls", systemImage: "slider.horizontal.3") { bare = false }.buttonStyle(StageIconButton())
                .opacity(DevTools.value("-stills") == nil ? 1 : 0)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if showTiming { TimingReadout(engine: engine) }
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow { chip("Miss") { fire(.miss) }; chip("OK") { fire(.ok) }; chip("Good") { fire(.good) } }
                    GridRow { chip("Great") { fire(.great) }; chip("Perfect") { fire(.perfect) }; chip("Gold") { fire(.perfect, gold: true) } }
                    GridRow { chip("3 in a row") { streak(3) }; chip("10 in a row") { streak(10) }; chip("Tune") { tuning = true } }
                    if !tuning { GridRow { chip(engine.isPaused ? "Play" : "Freeze") { engine.isPaused ? engine.resume() : engine.pause() }
                        chip("Hide") { bare = true }; chip("Close") { dismiss() } } }
                }
            }
            .frame(width: 252)
        }
    }

    private func chip(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(name, action: action).buttonStyle(Chip())
    }

    private struct Chip: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.custom("Figtree-Bold", fixedSize: 14)).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(Theme.cream)
                .background(Theme.shade.opacity(configuration.isPressed ? 0.95 : 0.7), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    /// See DevTools: holds a list of exact moments, one after another, for screenshots.
    private func launchOptions() {
        let a = DevTools.args
        if a.contains("-tune") { tuning = true }
        if a.contains("-auto") { (auto, bare) = (true, true) }
        guard let list = DevTools.value("-stills"), let engine else { return }
        bare = true
        engine.pause()
        Task {
            while engine.phase == .loading { try? await Task.sleep(for: .milliseconds(50)) }
            for (n, still) in list.split(separator: ",").enumerated() {
                let f = still.split(separator: "/").map(String.init)   // time/rating/age/streak/score[/me][/skeleton][/flip]
                guard f.count >= 5, let t = Double(f[0]), let age = Double(f[2]), let streak = Int(f[3]), let score = Double(f[4]) else { continue }
                await engine.seek(to: t)
                // Wait for a pose from here, not one still on its way from before the jump.
                try? await Task.sleep(for: .milliseconds(300))
                engine.dropTrail()
                while engine.live == nil { try? await Task.sleep(for: .milliseconds(50)) }
                main = f.contains("me") ? .me : .choreo
                skeleton = f.contains("skeleton")
                flip = f.contains("flip")
                (combo, points) = (streak - 1, score / 10_000 * engine.choreo.moves.reduce(0) { $0 + ($1.isGold ? 2.0 : 1) })
                effects.heldAge = age
                fire(Rating.allCases.first { $0.label.lowercased() == f[1] } ?? .perfect, gold: f[1] == "gold")
                try? await Task.sleep(for: .seconds(1.8))
                DevTools.say("still \(n)")
                try? await Task.sleep(for: .seconds(2.2))
            }
            skeleton = false
            DevTools.say("stills done")
        }
    }
}

private struct TuningSheet: View {
    @Binding var skeleton: Bool
    @Binding var flip: Bool
    @Binding var showTiming: Bool
    @Binding var auto: Bool
    @Binding var camera: Bool
    @Binding var speed: Float
    let hasCamera: Bool
    @Bindable var tuning = Tuning.shared
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                slider("Room darkness", $tuning.look.roomDim, 0...1)
                slider("Light beams", $tuning.look.lights, 0...0.6)
                slider("Edge flash", $tuning.look.edgeFlash, 0...1)
                slider("Ribbon strength", $tuning.look.ribbonOpacity, 0...1)
                slider("Ribbon width", $tuning.look.ribbonWidth, 2...20)
                slider("Rating size", $tuning.look.ratingSize, 0.6...1.4)
                slider("Rating time", $tuning.look.ratingTime, 0.5...2)
                HStack {
                    Button(copied ? "Copied" : "Copy values", action: copy).buttonStyle(StageButton(main: true, compact: true))
                    Button("Back to the design") { tuning.look = Look() }.buttonStyle(StageButton(compact: true))
                }
                Group {
                    Toggle("Score by itself", isOn: $auto)
                    Toggle("Skeleton", isOn: $skeleton)
                    Toggle("Flip the video", isOn: $flip)
                    Toggle("Tracking speed", isOn: $showTiming)
                    if hasCamera { Toggle("Me is the camera", isOn: $camera) }
                }
                .tint(Theme.right)
                Picker("Speed", selection: $speed) {
                    Text("50%").tag(Float(0.5)); Text("75%").tag(Float(0.75)); Text("100%").tag(Float(1))
                }
                .pickerStyle(.segmented)
            }
            .padding(20)
        }
        .font(Theme.body(15)).foregroundStyle(Theme.cream)
        .presentationDetents([.height(230), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.shade.opacity(0.92))
        .presentationBackgroundInteraction(.enabled(upThrough: .height(230)))
        .onChange(of: tuning.look) { copied = false }
    }

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).frame(width: 118, alignment: .leading)
            Slider(value: value, in: range).tint(Theme.upcoming).accessibilityLabel(name)
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(2)))).monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }

    private func copy() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        UIPasteboard.general.string = (try? e.encode(tuning.look)).flatMap { String(data: $0, encoding: .utf8) }
        copied = true
    }
}
