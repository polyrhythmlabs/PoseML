// A dancer's motion over time: the output of analysing a choreography video.

import Foundation

public struct PoseTrack: Codable, Sendable {
    public struct Sample: Codable, Sendable {
        public var t: Double                 // seconds, media time
        public var p: [SIMD2<Float>]         // 26 joints, video pixels
        public var c: [Float]                // 26 confidences; all zero where the dancer was lost
        public init(t: Double, p: [SIMD2<Float>], c: [Float]) { (self.t, self.p, self.c) = (t, p, c) }
        public var isValid: Bool { !p.isEmpty }
    }

    public var width: Double, height: Double
    public var duration: Double
    public var samples: [Sample]             // ascending t; lost frames have empty p

    public init(width: Double, height: Double, duration: Double, samples: [Sample]) {
        (self.width, self.height, self.duration, self.samples) = (width, height, duration, samples)
    }

    /// Fraction of frames where the dancer was found.
    public var coverage: Double {
        samples.isEmpty ? 0 : Double(samples.filter(\.isValid).count) / Double(samples.count)
    }

    /// Linear interpolation; nil when the dancer is missing around t.
    public func sample(at t: Double) -> Sample? {
        guard let i = index(before: t) else { return nil }
        let a = samples[i]
        guard a.isValid else { return nil }
        guard i + 1 < samples.count, samples[i + 1].isValid else { return abs(t - a.t) < 0.1 ? a : nil }
        let b = samples[i + 1]
        let u = Float(min(max((t - a.t) / max(b.t - a.t, 1e-6), 0), 1))
        return Sample(
            t: t, p: zip(a.p, b.p).map { $0 + ($1 - $0) * u }, c: zip(a.c, b.c).map { min($0, $1) })
    }

    /// Index of the last sample at or before t (clamped to the first).
    public func index(before t: Double) -> Int? {
        guard !samples.isEmpty else { return nil }
        var lo = 0, hi = samples.count
        while lo < hi { let m = (lo + hi) / 2; if samples[m].t <= t { lo = m + 1 } else { hi = m } }
        return max(lo - 1, 0)
    }

    /// Offline clean-up: bridge short dropouts, then confidence-weighted zero-phase Gaussian
    /// smoothing (non-causal, so it removes jitter without adding lag).
    public func cleaned(maxGap: Double = 0.35, sigma: Double = 0.035) -> PoseTrack {
        var s = samples
        var i = 0
        while i < s.count {
            guard !s[i].isValid else { i += 1; continue }
            var j = i
            while j < s.count, !s[j].isValid { j += 1 }
            if i > 0, j < s.count, s[j].t - s[i - 1].t <= maxGap {
                let a = s[i - 1], b = s[j]
                for k in i..<j {
                    let u = Float((s[k].t - a.t) / (b.t - a.t))
                    s[k].p = zip(a.p, b.p).map { $0 + ($1 - $0) * u }
                    s[k].c = zip(a.c, b.c).map { min($0, $1) * 0.5 }
                }
            }
            i = j
        }
        var out = s
        let reach = 3 * sigma
        for i in s.indices where s[i].isValid {
            var sum = [SIMD2<Float>](repeating: .zero, count: Joint.count)
            var wsum = [Float](repeating: 0, count: Joint.count)
            func add(_ k: Int) -> Bool {
                let dt = s[k].t - s[i].t
                guard abs(dt) <= reach, s[k].isValid else { return false }
                let g = Float(exp(-0.5 * dt * dt / (sigma * sigma)))
                for j in 0..<Joint.count {
                    let w = g * max(s[k].c[j], 0.02)
                    sum[j] += s[k].p[j] * w; wsum[j] += w
                }
                return true
            }
            _ = add(i)
            var k = i - 1; while k >= 0, add(k) { k -= 1 }
            k = i + 1; while k < s.count, add(k) { k += 1 }
            for j in 0..<Joint.count { out[i].p[j] = sum[j] / wsum[j] }
        }
        return PoseTrack(width: width, height: height, duration: duration, samples: out)
    }
}
