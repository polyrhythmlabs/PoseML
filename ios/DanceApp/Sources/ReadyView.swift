// Ready to dance: the routine playing in the lit room, its parts, and the two ways to dance it.
// Reference: design/home.html.

import AVFoundation
import PoseMLKit
import SwiftUI

struct ReadyView: View {
    let routine: Routine, close: () -> Void
    private let parts: [RoutinePart]
    @State private var preview: Preview
    @State private var current = 0
    /// The words are one part behind while they slide out.
    @State private var shown = 0
    @State private var sliding = false
    @State private var direction: CGFloat = 1
    @State private var began = Date.now
    @State private var switched = Date.distantPast
    @State private var leaving: Date?
    @State private var stills: [RoutinePart.Kind: CGImage] = [:]
    @State private var live = false
    @State private var choosing = false
    @State private var fetching = false
    @State private var submission: PickedVideo?
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.scenePhase) private var scenePhase

    init(routine: Routine, close: @escaping () -> Void) {
        (self.routine, self.close) = (routine, close)
        parts = routine.choreo.parts
        _preview = State(initialValue: Preview(routine))
    }

    var body: some View {
        ZStack {
            // Not a full screen cover: opened just after the Photos sheet, one gets the wrong
            // safe area and the score ends up under the notch.
            if let submission {
                SubmitView(routine: routine.only(parts[current]), video: submission) {
                    submission.discard()
                    self.submission = nil
                }
                .transition(.opacity)
            } else {
                ready.transition(.opacity)
            }
        }
        .animation(calm ? nil : .easeOut(duration: 0.25), value: submission)
        .task { await loadStills() }
        .onAppear { play() }
        .onDisappear { preview.pause() }
        .onChange(of: isBusy) { if isBusy { preview.pause() } else { leaving = nil; play() } }
        .onChange(of: scenePhase) { _, p in if p == .active { play() } else { preview.pause() } }
        .photosVideo($choosing, fetching: $fetching) { submission = $0 }
        .fullScreenCover(isPresented: $live) { GameView(routine: routine.only(parts[current])) }
    }

    private var ready: some View {
        RoomScreen(away: leaving != nil, close: close) { l, size, date in
            room(l, size, date)
        } foot: { l in
            foot(l)
        }
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { g in
            let dx = g.translation.width
            if parts.count > 1, leaving == nil, abs(dx) > 36, abs(dx) > abs(g.translation.height) { pick(current + (dx < 0 ? 1 : -1)) }
        })
    }

    /// Something else has the screen or the sound.
    private var isBusy: Bool { live || choosing || submission != nil }

    private func moves(_ p: RoutinePart) -> ArraySlice<Move> { routine.choreo.moves[p.moves] }

    // MARK: Choosing a part

    private func play() {
        guard !isBusy else { return }
        let m = moves(parts[current])
        // The start of a whole routine is often someone walking into place.
        let from = parts[current].kind == .full ? m[m.startIndex + m.count / 4].start : m.first!.start
        preview.play(m.first!.start...m.last!.end, from: from)
    }

    private func pick(_ i: Int) {
        let i = (i + parts.count) % parts.count
        guard i != current else { return }
        direction = i > current ? 1 : -1
        (current, switched) = (i, .now)
        withAnimation(calm ? nil : .easeOut(duration: 0.2)) { sliding = true }
        Task {
            if !calm { try? await Task.sleep(for: .milliseconds(200)) }
            guard current == i else { return }      // another was picked meanwhile
            shown = i
            play()
            withAnimation(calm ? nil : .timingCurve(0.2, 0.9, 0.3, 1, duration: 0.35)) { sliding = false }
        }
    }

    /// The lights go down, then the game takes over.
    private func dance() {
        withAnimation(calm ? nil : .easeOut(duration: 0.3)) { leaving = .now }
        Task {
            if !calm { try? await Task.sleep(for: .seconds(0.45)) }
            // Appears at once instead of sliding up.
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { live = true }
        }
    }

    // MARK: The room

    @ViewBuilder private func room(_ l: StageLayout, _ size: CGSize, _ date: Date) -> some View {
        let lit = calm ? 1 : clamp(date.timeIntervalSince(began) / 0.7), since = date.timeIntervalSince(switched)
        let beat = routine.choreo.beats.position(at: preview.now)
        // Between parts: down, change the video in the dark, and up with a flash.
        let dark = calm ? 0 : since < 0.22 ? since / 0.22 : 1 - clamp((since - 0.32) / 0.45)
        let flash = calm ? 0 : max(0.8 * (1 - clamp(date.timeIntervalSince(began) / 0.8)), since > 0.32 ? 0.5 * (1 - clamp((since - 0.32) / 0.58)) : 0)
        DancerPanel(side: preview.side, moves: routine.choreo.moves, shift: 0, size: size, date: date,
                    lighting: .init(dim: mix(0.85, 0.5, lit), show: lit, beat: beat, pulse: calm ? 0 : exp(-(beat - beat.rounded(.down)) * 5)),
                    top: l.top, anchor: 0.5, fill: 0.6, u: l.u, calm: calm)
        Theme.shade.opacity(max(dark, leaving.map { 0.86 * clamp(date.timeIntervalSince($0) / 0.45) } ?? 0))
        EdgeLights(width: 60 * l.u).opacity(flash)
    }

    // MARK: The words

    private func foot(_ l: StageLayout) -> some View {
        let u = l.u, part = parts[shown], m = moves(part), seconds = Int((m.last!.end - m.first!.start).rounded())
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8 * u) {
                Text(part.kind == .full ? "Ready to dance" : part.name).font(Theme.display(46 * u)).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Text("\(part.kind == .full && parts.count > 1 ? "Full routine, " : "")\(m.count) \(m.count == 1 ? "move" : "moves"), \(seconds) seconds")
                    .foregroundStyle(Theme.soft)
            }
            .opacity(sliding ? 0 : 1).offset(x: sliding ? -24 * u * direction : 0)
            if parts.count > 1 {
                HStack(alignment: .top, spacing: 8 * u) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { i, p in thumb(p, i == current, u) { pick(i) } }
                    ForEach(parts.count..<4, id: \.self) { _ in Color.clear.frame(height: 1) }
                }
                .padding(.top, 18 * u)
                .accessibilityElement(children: .contain).accessibilityLabel("What to dance")
            }
            HStack(spacing: 8 * u) {
                Button("Dance it live") { dance() }.buttonStyle(StageButton(main: true))
                Button(fetching ? "Getting it" : "Score a video") { choosing = true }.buttonStyle(StageButton())
            }
            .disabled(fetching)
            .padding(.top, 20 * u)
        }
    }

    private func thumb(_ p: RoutinePart, _ on: Bool, _ u: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6 * u) {
                GeometryReader { geo in
                    let r = routine.camera.videoRect(at: stillTime(p), stage: geo.size, anchor: 0.5, fill: 0.8)
                    ZStack {
                        Theme.panel
                        if let still = stills[p.kind] {
                            Image(decorative: still, scale: 1).resizable().frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
                        }
                    }
                }
                .frame(height: 70 * u).clipShape(RoundedRectangle(cornerRadius: 12 * u))
                .opacity(on ? 1 : 0.6)
                .overlay { if on { RoundedRectangle(cornerRadius: 12 * u).inset(by: -1.25 * u).stroke(Theme.cream, lineWidth: 2.5 * u) } }
                Text(p.name).font(.custom("Figtree-SemiBold", fixedSize: 14 * u)).foregroundStyle(on ? Theme.cream : Theme.soft)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).accessibilityLabel(p.name).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func stillTime(_ p: RoutinePart) -> Double {
        let m = moves(p)
        // The full routine starts with its first half, so show something else from it.
        return m[m.startIndex + (p.kind == .full ? m.count / 3 : min(2, m.count - 1))].keyTime
    }

    private func loadStills() async {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: routine.video))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: 960, height: 960)
        maker.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 15)
        maker.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 15)
        for p in parts {
            if let image = try? await maker.image(at: CMTime(seconds: stillTime(p), preferredTimescale: 600)).image { stills[p.kind] = image }
        }
    }
}

/// Plays one stretch of the routine, round and round.
@MainActor
final class Preview {
    let side: Comparison.Side
    private var player: AVPlayer { side.player }
    private var range = 0.0...0.0, from = 0.0
    private var seeking = 0
    private var ticker: Any?

    init(_ routine: Routine) {
        let p = AVPlayer(url: routine.video)
        p.actionAtItemEnd = .pause
        side = Comparison.Side(player: p, track: routine.choreo.track, camera: routine.camera, flip: false)
        ticker = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.seeking == 0, self.player.rate > 0, t.seconds >= self.range.upperBound else { return }
                self.go()
            }
        }
    }
    isolated deinit { if let ticker { side.player.removeTimeObserver(ticker) } }

    var now: Double { max(player.currentTime().seconds, 0) }

    func play(_ range: ClosedRange<Double>, from: Double) {
        // The video stops dead at its end, so turn round just before it.
        self.range = range.lowerBound...max(min(range.upperBound, side.track.duration - 0.15), range.lowerBound)
        self.from = from
        // Only a preview: respects the silent switch, unlike the dance itself.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        go()
    }
    func pause() { player.pause() }

    private func go() {
        seeking += 1
        player.seek(to: CMTime(seconds: from, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { self?.seeking -= 1 }
        }
        player.play()
    }
}
