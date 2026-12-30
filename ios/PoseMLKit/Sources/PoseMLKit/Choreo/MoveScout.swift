// Finds a routine's moves while its video is still being tracked, so there's something to show.
// Uses the same windows and thresholds as the finished `Choreography`, which remains the final
// word: it sees the whole dancer, and also spaces out the key poses and picks the gold moves.

import Foundation

public final class MoveScout: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(start: Double, end: Double)] = []
    private var beatsKnown = false
    private var body = BodyShape()
    /// Tracking runs forwards from the chosen moment, then backwards from it.
    private var after: [PoseTrack.Sample] = [], before: [PoseTrack.Sample] = []

    public init() {}

    /// The music is usually read long before the dancing. Until then samples just pile up.
    public func begin(beats: BeatGrid) {
        lock.withLock { waiting = Choreography.windows(beats); beatsKnown = true }
    }

    /// Add one tracked frame. Returns the key poses of the moves it completes.
    public func add(_ s: PoseTrack.Sample, duration: Double) -> [PoseTrack.Sample] {
        lock.withLock {
            if let first = after.first, s.t < first.t { before.append(s) } else { after.append(s) }
            if s.isValid { body.observe(points: s.p, confidence: s.c) }
            guard beatsKnown, let lo = (before.last ?? after.first)?.t, let hi = after.last?.t else { return [] }
            // A little either side, for speed and smoothing.
            let margin = 0.2
            var found: [PoseTrack.Sample] = []
            waiting.removeAll { w in
                guard hi >= min(w.end + margin, duration - 0.1), lo <= max(w.start - margin, 0.1) else { return false }
                if w.end <= duration + 0.05, let key = key(w, margin) { found.append(key) }
                return true
            }
            return found
        }
    }

    private func key(_ w: (start: Double, end: Double), _ margin: Double) -> PoseTrack.Sample? {
        let near = { (s: PoseTrack.Sample) in s.t >= w.start - margin && s.t <= w.end + margin }
        let part = PoseTrack(width: 1, height: 1, duration: 1, samples: before.filter(near).reversed() + after.filter(near)).cleaned()
        var series = FeatureSeries()
        for s in part.samples where s.isValid {
            if let f = body.feature(points: s.p, confidence: s.c) { series.append(f, at: s.t) }
        }
        guard let stats = series.stats(from: w.start, to: w.end), Choreography.isMove(stats) else { return nil }
        return part.sample(at: stats.keyTime)
    }
}
