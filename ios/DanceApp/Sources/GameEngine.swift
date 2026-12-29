// The live game. Frames are inferred and scored on the pose queue; the main actor only sees
// finished results.

import AVFoundation
import Observation
import PoseMLKit
import SwiftUI

@MainActor @Observable
final class GameEngine {
    enum Phase: Equatable { case loading, framing, countdown(Int), playing, finishing, finished, failed(String) }
    struct LivePose { var points: [SIMD2<Float>]; var confidence: [Float]; var size: CGSize }

    private(set) var phase = Phase.loading
    private(set) var card: ScoreCard
    private(set) var attempt: Attempt?
    private(set) var feedback: (id: Int, rating: Rating, gold: Bool)?
    private(set) var live: LivePose?
    private(set) var framingHint = "Step back until your whole body is in view"
    private(set) var framingProgress = 0.0
    private(set) var poseMs = 0.0
    private(set) var delayMs = 0.0
    private(set) var poseFPS = 0.0
    private(set) var playerImage: CGImage?   // simulated player only

    let choreo: Choreography
    let camera: FollowCam
    let player: AVPlayer
    let rate: Float
    private(set) var source: PlayerSource?
    private var worker: Worker?
    private var endObserver: NSObjectProtocol?
    private var countdownTask: Task<Void, Never>?
    private let simulated: (url: URL, offset: Double)?

    init(choreo: Choreography, video: URL, rate: Float = 1, simulated: (url: URL, offset: Double)? = nil) {
        self.choreo = choreo
        camera = FollowCam(track: choreo.track)
        self.rate = rate
        self.simulated = simulated
        let item = AVPlayerItem(url: video)
        item.audioTimePitchAlgorithm = .timeDomain
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        card = ScoreCard(moves: choreo.moves)
    }

    func start() async {
        guard phase == .loading else { return }
        do {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            let engines = try await Engines.shared.value
            let worker = Worker(engines: engines, choreo: choreo)
            self.worker = worker
            let source: PlayerSource = simulated.map {
                FilePlayerSource(url: $0.url, offset: $0.offset, queue: engines.queue)
            } ?? CameraSource(queue: engines.queue)
            engines.queue.sync { worker.begin(mirror: source.isCamera ? nil : false) }
            source.onFrame = { [weak self] frame, media, captured in
                let update = worker.process(frame, media: media, captured: captured, wantsImage: !source.isCamera)
                Task { @MainActor [weak self] in self?.apply(update) }
            }
            try await source.start(item: player.currentItem!)
            self.source = source
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.4))
                    self?.finish()
                }
            }
            phase = .framing
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func skipFraming() { if phase == .framing { beginCountdown() } }

    private func beginCountdown() {
        phase = .countdown(3)
        countdownTask = Task {
            for n in [3, 2, 1] {
                phase = .countdown(n)
                try? await Task.sleep(for: .seconds(0.8))
                if Task.isCancelled { return }
            }
            phase = .playing
            worker?.startScoring()
            player.playImmediately(atRate: rate)
        }
    }

    func pause() { player.pause() }
    func resume() { if phase == .playing { player.playImmediately(atRate: rate) } }

    /// Ends the session. Safe to call more than once.
    func stop() {
        halt()
        if phase != .finished, phase != .finishing { worker?.discard() }
    }
    /// Throw away the recording once nobody needs it.
    func discardRecording() { if let v = attempt?.footage?.video { try? FileManager.default.removeItem(at: v) } }

    private func halt() {
        countdownTask?.cancel()
        player.pause()
        source?.stop()
        source = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }

    private func finish() {
        guard phase == .playing, let worker else { return }
        phase = .finishing
        source?.onFrame = nil
        // The media clock stops at the end of the video, so the last moves are still open.
        let end = worker.flush()
        record(end.results)
        halt()
        Task {
            let r = await worker.recorder.finish()
            attempt = Attempt(card: card, isLive: true, footage: r.map { ($0.video, $0.track) },
                              offset: r?.offset ?? 0, mirrored: end.mirrored)
            phase = .finished
        }
    }

    private func apply(_ u: Worker.Update) {
        live = u.pose
        poseMs = u.poseMs; delayMs = u.delayMs; poseFPS = u.fps
        if let image = u.image { playerImage = image }
        if phase == .framing {
            framingHint = u.framing.hint
            framingProgress = u.framing.progress
            if u.framing.progress >= 1 { beginCountdown() }
        }
        if phase == .playing { record(u.results) }
    }

    private func record(_ new: [MoveResult]) {
        for r in new where !card.results.contains(where: { $0.id == r.id }) {
            card.add(r)
            feedback = (r.id, r.rating, r.isGold)
        }
    }

    /// Pose-queue side of the game.
    final class Worker: @unchecked Sendable {
        struct Framing { var hint = ""; var progress = 0.0 }
        struct Update {
            var pose: LivePose?; var poseMs: Double; var delayMs: Double; var fps: Double
            var framing: Framing; var results: [MoveResult]; var image: CGImage?
        }
        private let engines: Engines, moves: [Move], reference: FeatureSeries
        private var scorer: MoveScorer
        private var body = BodyShape(), series = FeatureSeries(), smoother = PoseSmoother()
        private var next = 0, scoring = false, goodSince: Double?, lastFrame = 0.0, fps = 0.0
        private let ci = CIContext()
        let recorder = PerformanceRecorder()
        private var mirrorVotes = 0

        init(engines: Engines, choreo: Choreography) {
            self.engines = engines
            moves = choreo.moves
            reference = FeatureSeries(track: choreo.track)
            scorer = MoveScorer(reference: reference)
        }
        func begin(mirror: Bool?) { engines.tracker.reset(); scorer.mirror = mirror }
        func startScoring() { engines.queue.async { self.scoring = true } }

        func process(_ frame: CVPixelBuffer, media: Double, captured: Double, wantsImage: Bool) -> Update {
            let t0 = CACurrentMediaTime()
            let size = CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
            let pose = autoreleasepool { try? engines.tracker.process(frame) }
            var shown: LivePose?
            if let pose {
                body.observe(points: pose.points, confidence: pose.confidence)
                shown = LivePose(points: smoother.filter(pose.points, at: captured, bodySize: body.torso * 3),
                                 confidence: pose.confidence, size: size)
                if scoring, let f = body.feature(points: pose.points, confidence: pose.confidence) {
                    series.append(f, at: media)
                }
            }
            if scoring { recorder.add(frame, pose: pose, media: media, host: captured) }
            var results: [MoveResult] = []
            // Score as soon as the move plus a little lateness has been seen.
            while scoring, next < moves.count, media > moves[next].end + max(scorer.typicalLag, 0) + 0.18 {
                results.append(scoreNext())
            }
            let t1 = CACurrentMediaTime()
            if lastFrame > 0 { let i = 1 / max(t1 - lastFrame, 1e-3); fps = fps == 0 ? i : fps * 0.95 + i * 0.05 }
            lastFrame = t1
            var image: CGImage?
            if wantsImage {
                let i = CIImage(cvPixelBuffer: frame).transformed(by: .init(scaleX: 0.3, y: 0.3))
                image = ci.createCGImage(i, from: i.extent)
            }
            return Update(pose: shown, poseMs: (t1 - t0) * 1000, delayMs: (t1 - captured) * 1000, fps: fps,
                          framing: framing(pose, now: captured), results: results, image: image)
        }

        private func scoreNext() -> MoveResult {
            let m = moves[next]; next += 1
            let s = scorer.score(m, player: series)
            series.trim(before: m.start - 1)
            if let s { mirrorVotes += s.mirrored ? 1 : -1 }
            return MoveResult(m, s)
        }
        /// Score everything left at the end of the song.
        func flush() -> (results: [MoveResult], mirrored: Bool) {
            engines.queue.sync {
                var out: [MoveResult] = []
                while next < moves.count { out.append(scoreNext()) }
                scoring = false
                return (out, mirrorVotes > 0)
            }
        }
        func discard() { engines.queue.async { self.scoring = false; self.recorder.cancel() } }

        private func framing(_ pose: DancerPose?, now: Double) -> Framing {
            guard let pose else { goodSince = nil; return Framing(hint: "Step into view of the camera") }
            let feet = min(pose.conf(.leftAnkle), pose.conf(.rightAnkle)) > 0.35
            let hands = min(pose.conf(.leftElbow), pose.conf(.rightElbow)) > 0.35
            guard feet, pose.conf(.head) > 0.35 else {
                goodSince = nil
                return Framing(hint: feet ? "Tilt the phone so your head is in view" : "Step back until your feet are in view")
            }
            guard hands else { goodSince = nil; return Framing(hint: "Face the camera with your arms free") }
            if goodSince == nil { goodSince = now }
            return Framing(hint: "Hold it there", progress: min((now - goodSince!) / 1.0, 1))
        }
    }
}
