// How well did the player do this move? Compares body-normalised limb vectors and their
// velocities over the move's window, tolerant to being a little early or late.

import Foundation

public enum Rating: Int, Codable, Sendable, CaseIterable, Comparable {
    case miss, ok, good, great, perfect
    public static func < (a: Rating, b: Rating) -> Bool { a.rawValue < b.rawValue }

    /// Calibrated with `posebench score` on real class footage. Median quality: same routine,
    /// same dancer 0.84; same routine, different dancers 0.59-0.69; wrong moment 0.32 (p90
    /// 0.43); standing still 0.25.
    public init(quality q: Float) {
        switch q {
        case 0.72...: self = .perfect
        case 0.60..<0.72: self = .great
        case 0.48..<0.60: self = .good
        case 0.40..<0.48: self = .ok
        default: self = .miss
        }
    }
    /// Share of a move's points.
    public var points: Double { [0, 0.3, 0.6, 0.85, 1][rawValue] }
}

public struct MoveScore: Sendable {
    public var quality: Float        // 0...1
    public var pose: Float, motion: Float
    /// Player lateness in seconds at the best alignment.
    public var lag: Double
    public var mirrored: Bool
    public var rating: Rating { Rating(quality: quality) }

    public init(quality: Float, pose: Float, motion: Float, lag: Double, mirrored: Bool) {
        (self.quality, self.pose, self.motion, self.lag, self.mirrored) = (quality, pose, motion, lag, mirrored)
    }
}

public struct MoveScorer {
    /// Timing search half-width.
    public var maxLag = 0.4
    /// Expected constant lateness (reaction, audio route); refined as the song plays.
    public private(set) var typicalLag = 0.0
    private var mirrorVotes: Float = 0
    /// nil = work out whether the player mirrors the coach; otherwise fixed.
    public var mirror: Bool?
    private let reference: FeatureSeries
    private let step = 1.0 / 15, h = 1.0 / 15

    public init(reference: FeatureSeries, mirror: Bool? = nil) {
        (self.reference, self.mirror) = (reference, mirror)
    }

    /// Score one move against the player's features (media-time stamped). nil if the player
    /// was mostly out of view.
    public mutating func score(_ move: Move, player: FeatureSeries) -> MoveScore? {
        let times = Array(stride(from: move.start, to: move.end, by: step))
        let ref = times.map { t in Self.window(reference, t, h) }
        guard ref.contains(where: { $0 != nil }) else { return nil }

        // Mirrored hypothesis first; then unmirrored if undecided.
        let options: [Bool] = mirror.map { [$0] } ?? [true, false]
        var results: [Bool: MoveScore] = [:]
        for m in options {
            if let r = best(ref, times, player, mirrored: m) { results[m] = r }
        }
        guard !results.isEmpty else { return nil }
        if let a = results[true], let b = results[false] {
            mirrorVotes = 0.85 * mirrorVotes + (a.quality - b.quality)
        }
        // Commit to one orientation per performance rather than cherry-picking per move.
        let chosen = mirror ?? (mirrorVotes >= 0)
        guard let r = results[chosen] ?? results.values.first else { return nil }
        if r.quality > 0.45 { typicalLag += 0.15 * (r.lag - typicalLag) }
        return r
    }

    private struct Window { var f: PoseFeature, d: [SIMD2<Float>] }
    private static func window(_ s: FeatureSeries, _ t: Double, _ h: Double) -> Window? {
        guard let f = s.at(t), let p = s.at(t - h), let q = s.at(t + h) else { return nil }
        return Window(f: f, d: zip(p.v, q.v).map { ($1 - $0) / Float(2 * h) })
    }

    private func best(
        _ ref: [Window?], _ times: [Double], _ player: FeatureSeries, mirrored: Bool
    ) -> MoveScore? {
        var best: MoveScore?
        for lag in stride(from: typicalLag - maxLag, through: typicalLag + maxLag, by: 1.0 / 30) {
            var live = [Window?]()
            for t in times {
                guard var w = Self.window(player, t + lag, h) else { live.append(nil); continue }
                if mirrored { w = Self.map(w) { $0.mirrored } }
                live.append(w)
            }
            // The model can disagree about left/right when someone turns; the picture is what
            // matters, so allow a consistent relabelling across the move at a small cost.
            for relabel in [false, true] {
                let l = relabel ? live.map { $0.map { Self.map($0) { $0.relabeled } } } : live
                guard var s = Self.compare(ref, l) else { continue }
                s.lag = lag; s.mirrored = mirrored
                let off = Float(abs(lag - typicalLag) / maxLag)
                s.quality *= 1 - 0.12 * off * off
                if relabel { s.quality *= 0.95 }
                if s.quality > (best?.quality ?? -1) { best = s }
            }
        }
        return best
    }

    private static func map(_ w: Window, _ f: (PoseFeature) -> PoseFeature) -> Window {
        Window(f: f(w.f), d: f(PoseFeature(v: w.d, w: w.f.w)).v)
    }

    private static func compare(_ ref: [Window?], _ live: [Window?]) -> MoveScore? {
        var poseSum: Float = 0, poseW: Float = 0, n = 0, total = 0
        var dot: Float = 0, er: Float = 0, el: Float = 0
        for (r, l) in zip(ref, live) {
            guard let r else { continue }
            total += 1
            guard let l else { continue }
            n += 1
            for k in 0..<Limb.count {
                let w = min(r.f.w[k], l.f.w[k])
                guard w > 0 else { continue }
                let e = r.f.v[k] - l.f.v[k]
                poseSum += w * exp(-(e.x * e.x + e.y * e.y) / (0.5 * 0.5)); poseW += w
                dot += w * (r.d[k].x * l.d[k].x + r.d[k].y * l.d[k].y)
                er += w * (r.d[k].x * r.d[k].x + r.d[k].y * r.d[k].y)
                el += w * (l.d[k].x * l.d[k].x + l.d[k].y * l.d[k].y)
            }
        }
        guard total > 0, Double(n) / Double(total) > 0.6, poseW > 0 else { return nil }
        let pose = poseSum / poseW
        // Correlated movement, scaled down if the player barely moves.
        let corr = max(0, dot / max((er * el).squareRoot(), 1e-4))
        let effort = min(1, (el / max(er, 1e-4)).squareRoot() / 0.6)
        let motion = corr * effort
        return MoveScore(quality: combine(pose: pose, motion: motion), pose: pose, motion: motion,
                         lag: 0, mirrored: false)
    }

    static func combine(pose: Float, motion: Float) -> Float { 0.5 * pose + 0.5 * motion }
}
