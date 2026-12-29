// Lines a player's video up with the routine. Two independent clues: the music (onset
// envelopes correlate even phone-in-a-room vs studio audio) and the dancing itself. Songs
// loop and choreography repeats, so each proposes several offsets and they vote.

import Accelerate
import Foundation

public struct Alignment: Sendable {
    /// routine time = player time + offset
    public var offset: Double
    /// Whether the offset came from the music. If not, it was fitted to the dancing, so
    /// "early" and "late" can't be judged.
    public var fromMusic: Bool
    public var music: Float          // correlation at the offset, 0...1
    public var motion: Float         // similarity of the dancing at the offset, 0...1
    /// How far `motion` stands above a typical wrong offset, in standard deviations.
    public var motionZ: Float
    /// Real matches measured motion > 0.6, z > 11; unrelated dances motion < 0.3, z < 4, music < 0.25.
    public var isConfident: Bool { motion > 0.45 || motionZ > 6 || music > 0.4 }
}

public enum Aligner {
    public static func align(
        routine: FeatureSeries, routineAudio: [Float], player: FeatureSeries, playerAudio: [Float]
    ) -> Alignment? {
        let motion = MotionMatcher(routine, player)
        let coarse = motion.scan()
        guard !coarse.isEmpty else { return nil }
        let mean = coarse.map(\.score).reduce(0, +) / Float(coarse.count)
        let sd = (coarse.map { ($0.score - mean) * ($0.score - mean) }.reduce(0, +) / Float(coarse.count)).squareRoot()

        let audio = musicScan(routineAudio, playerAudio)
        var best: (total: Float, a: Alignment)?
        for (offset, r) in peaks(audio, apart: 0.12, count: 8) + peaks(coarse, apart: 0.3, count: 6).map({ ($0.offset, 0) }) {
            // People dance a little off the beat, so look for the motion match nearby.
            let near = motion.refine(around: offset)
            // A fitted offset may sit on a musical match too.
            let heard = r > 0 ? r : 0
            let total = near.score + 0.5 * heard
            if total > (best?.total ?? -1) {
                let music = heard > 0.3
                best = (total, Alignment(
                    offset: music ? offset : near.offset, fromMusic: music, music: heard, motion: near.score,
                    motionZ: (near.score - mean) / max(sd, 1e-4)))
            }
        }
        return best?.a
    }

    typealias Peak = (offset: Double, score: Float)

    static func peaks(_ s: [Peak], apart: Double, count: Int) -> [Peak] {
        var out: [Peak] = []
        for p in s.sorted(by: { $0.score > $1.score }) where out.allSatisfy({ abs($0.offset - p.offset) >= apart }) {
            out.append(p)
            if out.count == count { break }
        }
        return out
    }

    /// Normalised cross-correlation of onset envelopes at every offset.
    static func musicScan(_ a: [Float], _ b: [Float]) -> [Peak] {
        let need = max(Int(BeatTracker.frameRate * 4), min(a.count, b.count) * 2 / 5)
        guard min(a.count, b.count) >= need else { return [] }
        func energy(_ x: [Float]) -> [Float] {
            var c: [Float] = [0]; c.reserveCapacity(x.count + 1)
            for v in x { c.append(c.last! + v * v) }
            return c
        }
        let ea = energy(a), eb = energy(b)
        var out: [Peak] = []
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                for k in (need - b.count)...(a.count - need) {   // a index = b index + k
                    let j0 = max(0, -k), j1 = min(b.count, a.count - k)
                    guard j1 - j0 >= need else { continue }
                    var dot: Float = 0
                    vDSP_dotpr(pa.baseAddress! + j0 + k, 1, pb.baseAddress! + j0, 1, &dot, vDSP_Length(j1 - j0))
                    let e = (ea[j1 + k] - ea[j0 + k]) * (eb[j1] - eb[j0])
                    out.append((Double(k) / BeatTracker.frameRate, dot / max(e.squareRoot(), 1e-6)))
                }
            }
        }
        return out
    }
}

/// Dense similarity of two performances at a given time shift, on a shared 30 Hz grid.
private struct MotionMatcher {
    private static let rate = 30.0, n = Limb.count
    private struct Grid {
        var v: [SIMD2<Float>] = [], d: [SIMD2<Float>] = [], w: [Float] = []
        var start = 0, count = 0   // start in grid steps
    }
    private let a: Grid, bs: [Grid]   // player as is, and mirrored

    init(_ routine: FeatureSeries, _ player: FeatureSeries) {
        a = Self.grid(routine) { $0 }
        bs = [Self.grid(player) { $0 }, Self.grid(player) { $0.mirrored }]
    }

    private static func grid(_ s: FeatureSeries, _ map: (PoseFeature) -> PoseFeature) -> Grid {
        guard let t0 = s.times.first, let t1 = s.times.last else { return Grid() }
        var g = Grid()
        g.start = Int((t0 * rate).rounded(.up)); g.count = max(Int(t1 * rate) - g.start + 1, 0)
        let f = (0..<g.count).map { s.at(Double(g.start + $0) / rate).map(map) }
        for i in 0..<g.count {
            let p = i >= 2 ? f[i - 2] : nil, q = i + 2 < g.count ? f[i + 2] : nil
            for k in 0..<n {
                if let c = f[i], let p, let q {
                    g.v.append(c.v[k]); g.w.append(c.w[k]); g.d.append((q.v[k] - p.v[k]) * Float(rate / 4))
                } else { g.v.append(.zero); g.d.append(.zero); g.w.append(0) }
            }
        }
        return g
    }

    /// Same measure as MoveScorer, over the whole overlap. nil if they barely overlap.
    private func similarity(_ b: Grid, shift: Int, stride step: Int) -> Float? {
        // grid time in routine = grid time in player + shift
        let lo = max(a.start, b.start + shift), hi = min(a.start + a.count, b.start + b.count + shift)
        let shorter = min(a.count, b.count)
        guard hi - lo >= max(Int(Self.rate * 4), shorter * 2 / 5) else { return nil }
        var pose: Float = 0, total: Float = 0, dot: Float = 0, ea: Float = 0, eb: Float = 0
        a.v.withUnsafeBufferPointer { av in a.d.withUnsafeBufferPointer { ad in
        b.v.withUnsafeBufferPointer { bv in b.d.withUnsafeBufferPointer { bd in
            for t in Swift.stride(from: lo, to: hi, by: step) {
                let i = (t - a.start) * Self.n, j = (t - shift - b.start) * Self.n
                for k in 0..<Self.n {
                    let w = min(a.w[i + k], b.w[j + k])
                    guard w > 0 else { continue }
                    let e = av[i + k] - bv[j + k], x = ad[i + k], y = bd[j + k]
                    pose += w * exp(-(e.x * e.x + e.y * e.y) * 4); total += w
                    dot += w * (x.x * y.x + x.y * y.y)
                    ea += w * (x.x * x.x + x.y * x.y); eb += w * (y.x * y.x + y.y * y.y)
                }
            }
        }}}}
        guard total > 0 else { return nil }
        let s = MoveScorer.combine(pose: pose / total, motion: max(0, dot / max((ea * eb).squareRoot(), 1e-4)))
        // Short overlaps match by luck more easily.
        return s * pow(Float(hi - lo) / Float(shorter), 0.15)
    }

    func scan() -> [Aligner.Peak] {
        guard a.count > 0, bs[0].count > 0 else { return [] }
        let lo = a.start - bs[0].start - bs[0].count, hi = a.start + a.count - bs[0].start
        return Swift.stride(from: lo, through: hi, by: 3).compactMap { k in
            bs.compactMap { similarity($0, shift: k, stride: 3) }.max().map { (Double(k) / Self.rate, $0) }
        }
    }

    func refine(around offset: Double) -> Aligner.Peak {
        let c = Int((offset * Self.rate).rounded())
        return (c - 5...c + 5).compactMap { k in
            bs.compactMap { similarity($0, shift: k, stride: 1) }.max().map { (Double(k) / Self.rate, $0) }
        }.max { $0.1 < $1.1 } ?? (offset, 0)
    }
}
