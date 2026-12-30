// PoseTrack + beats -> a playable routine: a list of scored moves, each with a key pose for
// its pictogram.

import Foundation

public struct Move: Codable, Sendable, Identifiable {
    public var id: Int
    public var start: Double, end: Double   // media seconds
    /// The most readable moment of the move — drawn as the pictogram, and when it "lands".
    public var keyTime: Double
    public var isGold: Bool
    /// Mean limb speed of the reference; drives how much motion counts in scoring.
    public var energy: Float
}

public struct Choreography: Codable, Sendable {
    public var track: PoseTrack
    public var beats: BeatGrid
    public var moves: [Move]

    public init(rawTrack: PoseTrack, beats: BeatGrid) {
        let track = rawTrack.cleaned()
        (self.track, self.beats) = (track, beats)
        let series = FeatureSeries(track: track)
        moves = Self.segment(series: series, beats: beats, duration: track.duration)
    }

    /// Where moves can be: every couple of beats.
    static func windows(_ beats: BeatGrid) -> [(start: Double, end: Double)] {
        guard beats.beats.count > 2 else { return [] }
        // ~1-1.8 s per move: long enough to be a phrase, short enough for snappy feedback.
        let period = 60 / beats.bpm
        let per = [1, 2, 4].first { Double($0) * period >= 0.95 } ?? 4
        return stride(from: 0, to: beats.beats.count - per, by: per).map { (beats.beats[$0], beats.beats[$0 + per]) }
    }

    /// Enough of the dancer in view, and enough dancing.
    static func isMove(_ s: FeatureSeries.Stats) -> Bool { s.coverage > 0.8 && s.energy > 0.35 }

    static func segment(series: FeatureSeries, beats: BeatGrid, duration: Double) -> [Move] {
        var moves: [Move] = []
        for (a, b) in windows(beats) {
            guard b <= duration + 0.05, let stats = series.stats(
                    from: a, to: b,
                    // Keep pictograms apart so the lane stays readable.
                    keyAfter: (moves.last?.keyTime ?? -.infinity) + 0.75 * (b - a)),
                isMove(stats)
            else { continue }
            moves.append(Move(id: moves.count, start: a, end: b, keyTime: stats.keyTime,
                              isGold: false, energy: stats.energy))
        }
        // Gold moves: the biggest moments, spread out, about one in ten.
        let quota = moves.count / 10
        var gold: [Int] = []
        for m in moves.sorted(by: { $0.energy > $1.energy }) where gold.count < quota {
            if gold.allSatisfy({ abs($0 - m.id) >= 5 }) { gold.append(m.id) }
        }
        for g in gold { moves[g].isGold = true }
        return moves
    }
}

/// Body-normalised features over time, sampled at arbitrary times by interpolation.
public struct FeatureSeries: Sendable {
    public private(set) var times: [Double] = []
    public private(set) var features: [PoseFeature] = []

    public init() {}
    public init(track: PoseTrack, shift: Double = 0) {
        let body = BodyShape(track: track)
        for s in track.samples where s.isValid {
            if let f = body.feature(points: s.p, confidence: s.c) { append(f, at: s.t + shift) }
        }
    }

    public mutating func append(_ f: PoseFeature, at t: Double) {
        if let l = times.last, t <= l { return }
        times.append(t); features.append(f)
    }
    public mutating func trim(before t: Double) {
        let n = times.firstIndex { $0 >= t } ?? times.count
        times.removeFirst(n); features.removeFirst(n)
    }

    public func at(_ t: Double) -> PoseFeature? {
        guard let first = times.first, let last = times.last, t >= first - 0.05, t <= last + 0.05
        else { return nil }
        var lo = 0, hi = times.count
        while lo < hi { let m = (lo + hi) / 2; if times[m] <= t { lo = m + 1 } else { hi = m } }
        if lo == 0 { return features[0] }
        if lo == times.count { return features[lo - 1] }
        let a = features[lo - 1], b = features[lo], gap = times[lo] - times[lo - 1]
        guard gap < 0.25 else { return nil }
        let u = Float((t - times[lo - 1]) / gap)
        var out = a
        for k in 0..<Limb.count {
            out.v[k] = a.v[k] + (b.v[k] - a.v[k]) * u
            out.w[k] = min(a.w[k], b.w[k])
        }
        return out
    }

    struct Stats { var coverage: Double, energy: Float, keyTime: Double }
    func stats(from a: Double, to b: Double, keyAfter: Double = -.infinity) -> Stats? {
        let step = 1.0 / 20, h = 1.0 / 15
        var n = 0, ok = 0, energy: Float = 0
        var best = (score: -Float.infinity, t: max((a + b) / 2, min(keyAfter, b)))
        for t in stride(from: a, to: b, by: step) {
            n += 1
            guard let f = at(t), let p = at(t - h), let q = at(t + h) else { continue }
            ok += 1
            var speed: Float = 0, extent: Float = 0, w: Float = 0
            for k in 0..<Limb.count {
                speed += f.w[k] * length(q.v[k] - p.v[k]) / Float(2 * h)
                // How far this limb is from just hanging / standing.
                let rest: SIMD2<Float> = k == Limb.shoulders.rawValue
                    ? f.v[k] : SIMD2(0, k == Limb.torso.rawValue ? -1 : 1)
                extent += f.w[k] * length(f.v[k] - rest)
                w += f.w[k]
            }
            guard w > 0 else { continue }
            speed /= w; extent /= w; energy += speed
            // A pictogram should be a hit pose: far from neutral and momentarily still.
            let s = extent - 0.25 * speed
            if s > best.score, t >= keyAfter { best = (s, t) }
        }
        guard n > 0, ok > 0 else { return nil }
        return Stats(coverage: Double(ok) / Double(n), energy: energy / Float(ok), keyTime: best.t)
    }
}
