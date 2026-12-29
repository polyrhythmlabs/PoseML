// One Euro filter over a pose, for *display* only: steady when you hold still, no visible lag
// when you move fast. Scoring uses unfiltered poses.

import Foundation

public struct PoseSmoother {
    private var x: [SIMD2<Float>] = [], dx: [SIMD2<Float>] = []
    private var lastT = 0.0
    private let minCutoff: Float = 2.0, beta: Float = 0.06, dCutoff: Float = 1.0
    public init() {}

    public mutating func filter(_ p: [SIMD2<Float>], at t: Double, bodySize: Float) -> [SIMD2<Float>] {
        let dt = Float(t - lastT)
        defer { lastT = t }
        guard x.count == p.count, dt > 0, dt < 0.3, bodySize > 0 else {
            x = p; dx = [SIMD2<Float>](repeating: .zero, count: p.count)
            return p
        }
        func alpha(_ cutoff: Float) -> Float { let r = 2 * .pi * cutoff * dt; return r / (r + 1) }
        for i in p.indices {
            let v = (p[i] - x[i]) / dt
            dx[i] += (v - dx[i]) * alpha(dCutoff)
            // Speed in body-percent per second, so tuning doesn't depend on distance.
            let speed = length(dx[i]) / bodySize * 100
            x[i] += (p[i] - x[i]) * alpha(minCutoff + beta * speed)
        }
        return x
    }
}
