// The score at the end, for live and submitted performances alike, with the two dancers side
// by side underneath.

import AVFoundation
import Observation
import PoseMLKit
import SwiftUI

struct ResultsView: View {
    let attempt: Attempt, routine: Routine, choreo: Choreography
    let again: (() -> Void)?, done: () -> Void
    @State private var comparison: Comparison?
    private var card: ScoreCard { attempt.card }

    init(attempt: Attempt, routine: Routine, choreo: Choreography, routineVideo: URL,
         flipped: Bool = false, again: (() -> Void)?, done: @escaping () -> Void) {
        (self.attempt, self.routine, self.choreo, self.again, self.done) = (attempt, routine, choreo, again, done)
        _comparison = State(initialValue: attempt.footage.map {
            Comparison(routine: routineVideo, player: $0.video, playerTrack: $0.track, choreo: choreo,
                       offset: attempt.offset, mirrored: attempt.mirrored, flipped: flipped)
        })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text(routine.title).font(.headline).foregroundStyle(.secondary)
                Text("\(card.score)").font(.system(size: 84, weight: .black, design: .rounded)).monospacedDigit()
                StarRow(stars: card.stars).font(.largeTitle)
                if !attempt.recognised {
                    Text("This doesn't look like the same routine, so the score may not mean much.")
                        .font(.subheadline).multilineTextAlignment(.center).padding(14)
                        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                }
                tally
                if let comparison { SideBySide(model: comparison) }
                timeline
                VStack(spacing: 6) {
                    Text("Longest streak: \(card.bestCombo) moves")
                    if let timingHint { Text(timingHint) }
                    if attempt.skipped > 0 {
                        Text("Scored on the \(card.results.count) of \(choreo.moves.count) moves in your video")
                    }
                }
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("Done", action: done).buttonStyle(.bordered)
                    if let again { Button("Dance again", action: again).buttonStyle(.borderedProminent) }
                    if attempt.isLive, let footage = attempt.footage {
                        ShareLink(item: footage.video) { Image(systemName: "square.and.arrow.up") }
                            .buttonStyle(.bordered).accessibilityLabel("Share your recording")
                    }
                }
                .controlSize(.large)
            }
            .padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .onDisappear { comparison?.pause() }
        .task { if DevTools.args.contains("-play") { comparison?.play(from: 5) } }
    }

    private var tally: some View {
        HStack(spacing: 10) {
            ForEach(Rating.allCases.reversed(), id: \.self) { r in
                VStack(spacing: 4) {
                    Text("\(card.results.filter { $0.rating == r }.count)").font(.title2.bold()).monospacedDigit()
                    Text(r.label).font(.caption)
                }
                .foregroundStyle(r.color).frame(maxWidth: .infinity)
            }
        }
        .padding(16).background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    /// One bar per move. Tap one to watch it.
    private var timeline: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Move by move").font(.subheadline.bold())
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(card.results) { r in
                    Color.clear.overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(r.isGold ? Theme.gold : r.rating.color)
                            .frame(height: 8 + 62 * CGFloat(r.quality))
                    }
                    .opacity(comparison.map { !$0.isPlaying || $0.move == nil || $0.move == r.id } ?? true ? 1 : 0.45)
                    .contentShape(Rectangle())
                    .onTapGesture { comparison?.play(from: choreo.moves[r.id].start - 0.3) }
                    .accessibilityElement().accessibilityLabel("Move \(r.id + 1), \(r.rating.label)").accessibilityAddTraits(.isButton)
                }
            }
            .frame(height: 70)
            if comparison != nil { Text("Tap a bar to watch that move").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timingHint: String? {
        guard attempt.timingKnown else { return nil }
        let lags = card.results.filter { $0.rating >= .good }.map(\.lag).sorted()
        guard lags.count >= 5 else { return nil }
        let m = lags[lags.count / 2]
        if m > 0.12 { return "You're usually about \(Int(m * 1000)) ms behind the dancer" }
        if m < -0.12 { return "You're usually about \(Int(-m * 1000)) ms ahead of the dancer" }
        return "Your timing is right with the dancer"
    }
}

/// Two videos locked to the routine's timeline.
@MainActor @Observable
final class Comparison {
    struct Side { var player: AVPlayer; var track: PoseTrack; var camera: FollowCam; var flip: Bool }
    let coach: Side, you: Side
    let range: ClosedRange<Double>
    private(set) var now: Double
    private(set) var isPlaying = false
    private(set) var move: Int?
    var slow = false { didSet { if isPlaying { play(from: now) } } }
    @ObservationIgnored private let offset: Double
    @ObservationIgnored private let moves: [Move]
    @ObservationIgnored private var ticker: Any?
    @ObservationIgnored private var starting: Task<Void, Never>?

    init(routine: URL, player: URL, playerTrack: PoseTrack, choreo: Choreography, offset: Double, mirrored: Bool,
         flipped: Bool = false) {
        func make(_ url: URL) -> AVPlayer {
            let item = AVPlayerItem(url: url)
            item.audioTimePitchAlgorithm = .timeDomain
            let p = AVPlayer(playerItem: item)
            p.automaticallyWaitsToMinimizeStalling = false   // required for host-time sync
            p.actionAtItemEnd = .pause
            return p
        }
        coach = Side(player: make(routine), track: choreo.track, camera: FollowCam(track: choreo.track), flip: flipped)
        you = Side(player: make(player), track: playerTrack, camera: FollowCam(track: playerTrack), flip: mirrored != flipped)
        you.player.isMuted = true
        self.offset = offset
        moves = choreo.moves
        let lo = max(0, offset), hi = min(choreo.track.duration, playerTrack.duration + offset)
        range = lo...max(hi, lo + 0.1)
        now = lo
        show(at: moves.first { $0.start >= lo }?.keyTime ?? lo)
        ticker = coach.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }
    isolated deinit { if let ticker { coach.player.removeTimeObserver(ticker) } }

    private func tick(_ t: Double) {
        guard isPlaying, starting == nil else { return }
        now = min(max(t, range.lowerBound), range.upperBound)
        move = moves.last { $0.start <= now && now < $0.end }?.id
        if DevTools.args.contains("-play") {
            DevTools.say(String(format: "sync at %.2f drift %.0f ms", t, (you.player.currentTime().seconds + offset - coach.player.currentTime().seconds) * 1000))
        }
        if t >= range.upperBound - 0.05 { pause() }
    }

    func toggle() {
        if isPlaying { pause() } else { play(from: now > range.upperBound - 0.3 ? range.lowerBound : now) }
    }
    func pause() {
        starting?.cancel(); starting = nil
        coach.player.pause(); you.player.pause()
        isPlaying = false
    }
    /// Scrub without playing.
    func show(at t: Double) {
        pause()
        now = min(max(t, range.lowerBound), range.upperBound)
        move = moves.last { $0.start <= now && now < $0.end }?.id
        seek(now) { _ in }
    }
    private func seek(_ t: Double, _ done: @escaping (Bool) -> Void) {
        let slack = CMTime(value: 1, timescale: 60)
        for (p, at) in [(coach.player, t), (you.player, t - offset)] {
            p.seek(to: CMTime(seconds: at, preferredTimescale: 60000), toleranceBefore: slack, toleranceAfter: slack, completionHandler: done)
        }
    }
    func play(from t: Double) {
        pause()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let t = min(max(t, range.lowerBound), range.upperBound)
        now = t; isPlaying = true
        starting = Task {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                var left = 2
                seek(t) { _ in DispatchQueue.main.async { left -= 1; if left == 0 { c.resume() } } }
            }
            guard !Task.isCancelled else { return }
            // Start both on the same tick of the host clock.
            let rate: Float = slow ? 0.5 : 1
            let host = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(value: 1, timescale: 8))
            coach.player.setRate(rate, time: CMTime(seconds: t, preferredTimescale: 60000), atHostTime: host)
            you.player.setRate(rate, time: CMTime(seconds: t - offset, preferredTimescale: 60000), atHostTime: host)
            starting = nil
        }
    }
}

private struct SideBySide: View {
    @Bindable var model: Comparison
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                panel(model.coach, "Dancer")
                panel(model.you, "You")
            }
            .frame(height: 300)
            .contentShape(Rectangle())
            .onTapGesture { model.toggle() }
            HStack(spacing: 14) {
                Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") { model.toggle() }
                    .labelStyle(.iconOnly).font(.title2).frame(width: 44, height: 44)
                Slider(value: .init(get: { model.now }, set: { model.show(at: $0) }), in: model.range)
                    .accessibilityLabel("Position in the routine")
                Button("Half speed") { model.slow.toggle() }
                    .font(.caption.bold()).buttonStyle(.bordered).tint(model.slow ? Theme.right : .gray)
            }
        }
    }

    private func panel(_ side: Comparison.Side, _ name: String) -> some View {
        GeometryReader { geo in
            TimelineView(.animation) { timeline in
                let _ = timeline.date
                let t = max(side.player.currentTime().seconds, 0)
                let rect = side.camera.videoRect(at: t, stage: geo.size)
                ZStack {
                    VideoLayer(player: side.player).frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                    Color.black.opacity(0.2)
                    PoseOverlay(sample: side.track.sample(at: t), scale: rect.width / side.track.width, origin: rect.origin,
                                width: 4, flip: side.flip)
                }
                // Mirrored dancers are flipped so both move the same way on screen.
                .scaleEffect(x: side.flip ? -1 : 1)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .topLeading) {
            Text(name).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule()).padding(8)
        }
    }
}
