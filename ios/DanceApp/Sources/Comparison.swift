// The player's video and the routine's, locked to the routine's timeline. Drives the
// highlights behind the score and the replay.

import AVFoundation
import Observation
import PoseMLKit

@MainActor @Observable
final class Comparison {
    struct Side { var player: AVPlayer; var track: PoseTrack; var camera: FollowCam; var flip: Bool }
    let coach: Side, you: Side
    /// The part of the routine both videos cover.
    let range: ClosedRange<Double>
    private(set) var isPlaying = false
    private(set) var speed: Float = 1
    /// The move being repeated.
    private(set) var loop: Move?
    /// Clips played one after another, over and over, without sound.
    @ObservationIgnored private var reel: [ClosedRange<Double>] = []
    @ObservationIgnored private var clip = 0
    /// A loop that slowed the video down puts the speed back when it ends.
    @ObservationIgnored private var practising = false
    @ObservationIgnored private let offset: Double
    @ObservationIgnored private var ticker: Any?
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// Where we're heading, while the videos are still getting there.
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var seeking = false

    init(routine: URL, player: URL, playerTrack: PoseTrack, choreo: Choreography, offset: Double, mirrored: Bool,
         flipped: Bool = false, span: ClosedRange<Double>? = nil) {
        func make(_ url: URL) -> AVPlayer {
            let item = AVPlayerItem(url: url)
            item.audioTimePitchAlgorithm = .timeDomain
            let p = AVPlayer(playerItem: item)
            p.automaticallyWaitsToMinimizeStalling = false   // required for host-time sync
            p.actionAtItemEnd = .pause
            return p
        }
        // Mirrored dancers are flipped so both move the same way on screen.
        coach = Side(player: make(routine), track: choreo.track, camera: FollowCam(track: choreo.track), flip: flipped)
        you = Side(player: make(player), track: playerTrack, camera: FollowCam(track: playerTrack), flip: mirrored != flipped)
        you.player.isMuted = true
        self.offset = offset
        let lo = max(0, offset, span?.lowerBound ?? 0)
        let hi = min(choreo.track.duration, playerTrack.duration + offset, span?.upperBound ?? .infinity)
        range = lo...max(hi, lo + 0.1)
        ticker = coach.player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
    }
    isolated deinit { if let ticker { coach.player.removeTimeObserver(ticker) } }

    /// The moment of the routine on screen. Read once per display frame.
    var now: Double { inRange(wanted ?? coach.player.currentTime().seconds) }

    private func inRange(_ t: Double) -> Double { min(max(t, range.lowerBound), range.upperBound) }

    private func tick(_ t: Double) {
        guard isPlaying, starting == nil else { return }
        if DevTools.args.contains("-play") {
            DevTools.say(String(format: "sync at %.2f drift %.0f ms", t, (you.player.currentTime().seconds + offset - coach.player.currentTime().seconds) * 1000))
        }
        // The videos stop dead at their end, so turn round just before it.
        let end = range.upperBound - 0.1
        if !reel.isEmpty {
            if t >= min(reel[clip].upperBound, end) {
                clip = (clip + 1) % reel.count
                start(at: reel[clip].lowerBound)
            }
        } else if let loop {
            if t >= min(loop.end + 0.35, end) || t < loop.start - 1.2 { start(at: loop.start - 0.5) }
        } else if t >= end { start(at: range.lowerBound) }
    }

    // MARK: What to play

    /// The player's best moments, slowed a little, behind the score.
    func playHighlights(_ moves: [Move]) {
        stopLoop()
        reel = moves.map { ($0.start - 0.7)...($0.end + 0.7) }
        guard !reel.isEmpty else { return pause() }
        (clip, speed) = (0, 0.75)
        coach.player.isMuted = true
        start(at: reel[0].lowerBound)
    }

    /// Watch from here at full speed.
    func watch(from t: Double) {
        leaveHighlights()
        stopLoop()
        speed = 1
        start(at: t)
    }

    /// One move, over and over, at half speed.
    func practise(_ move: Move) {
        leaveHighlights()
        (loop, practising, speed) = (move, true, 0.5)
        start(at: move.start - 0.5)
    }

    func repeatMove(_ move: Move) { loop = move }

    func stopLoop() {
        loop = nil
        if practising { practising = false; setSpeed(1) }
    }

    func setSpeed(_ s: Float) {
        speed = s
        if isPlaying { start(at: now) }
    }

    func toggle() { if isPlaying { pause() } else { start(at: now) } }

    func pause() {
        starting?.cancel(); starting = nil
        coach.player.pause(); you.player.pause()
        isPlaying = false
    }

    private func leaveHighlights() {
        reel = []
        coach.player.isMuted = false
    }

    // MARK: Moving about

    /// Show this moment, paused. Safe to call on every movement of a finger: the videos go to
    /// the newest place asked for as soon as they've shown the last one.
    func scrub(to t: Double) {
        pause()
        wanted = inRange(t)
        chase()
    }
    private func chase() {
        guard !seeking, starting == nil, let t = wanted else { return }
        seeking = true
        seek(t) { [weak self] in
            guard let self else { return }
            seeking = false
            if wanted != t { chase() }
        }
    }

    /// Calls back once, on the main actor, when both videos have arrived or given up.
    private func seek(_ t: Double, _ done: @escaping @MainActor () -> Void) {
        let slack = CMTime(value: 1, timescale: 60)
        var left = 2
        for (p, at) in [(coach.player, t), (you.player, t - offset)] {
            p.seek(to: CMTime(seconds: at, preferredTimescale: 60000), toleranceBefore: slack, toleranceAfter: slack) { _ in
                DispatchQueue.main.async { left -= 1; if left == 0 { done() } }
            }
        }
    }

    private func start(at time: Double) {
        pause()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        // Never so late that there's nothing left to watch.
        let t = inRange(min(time, range.upperBound - 0.3))
        wanted = t
        isPlaying = true
        starting = Task {
            // A player that isn't ready yet refuses to start at a set time.
            for p in [coach.player, you.player] {
                while p.currentItem?.status == .unknown, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            }
            guard !Task.isCancelled else { return }
            guard coach.player.currentItem?.status == .readyToPlay, you.player.currentItem?.status == .readyToPlay else { return pause() }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in seek(t) { c.resume() } }
            guard !Task.isCancelled else { return }
            // Start both on the same tick of the host clock.
            let host = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(value: 1, timescale: 8))
            coach.player.setRate(speed, time: CMTime(seconds: t, preferredTimescale: 60000), atHostTime: host)
            you.player.setRate(speed, time: CMTime(seconds: t - offset, preferredTimescale: 60000), atHostTime: host)
            (starting, wanted) = (nil, nil)
        }
    }
}
