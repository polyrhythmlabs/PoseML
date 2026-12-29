// A cheap appearance signature: mean torso and thigh colour from ~50 pixels. Not re-ID, just
// enough to tell "white tee, cream trousers" from "white tee, black trousers" when dancers cross.

import CoreVideo
import Foundation

struct OutfitColor {
    var top: SIMD3<Float>        // 0...1
    var legs: SIMD3<Float>?      // nil when they couldn't be seen

    init?(pose: DancerPose, frame: CVPixelBuffer) {
        let corners: [Joint] = [.leftShoulder, .rightShoulder, .rightHip, .leftHip]
        guard corners.allSatisfy({ pose.conf($0) > 0.35 }) else { return nil }
        let ls = pose[.leftShoulder], rs = pose[.rightShoulder]
        let lh = pose[.leftHip], rh = pose[.rightHip]
        // Shrunk toward the middle so we sample shirt, not background or arms.
        guard let top = Self.mean(frame, { u, v in
            let a = 0.25 + 0.5 * u, b = 0.15 + 0.5 * v
            let t = ls + (rs - ls) * a, bottom = lh + (rh - lh) * a
            return t + (bottom - t) * b
        }) else { return nil }
        self.top = top
        if min(pose.conf(.leftKnee), pose.conf(.rightKnee)) > 0.35 {
            let lk = pose[.leftKnee], rk = pose[.rightKnee]
            // Along the middle of each thigh.
            legs = Self.mean(frame) { u, v in
                u < 0.5 ? lh + (lk - lh) * (0.25 + 0.6 * v) : rh + (rk - rh) * (0.25 + 0.6 * v)
            }
        }
    }

    init?(rect: CGRect, frame: CVPixelBuffer) {
        guard let top = Self.mean(frame, { u, v in
            SIMD2(Float(rect.minX) + u * Float(rect.width), Float(rect.minY) + v * Float(rect.height))
        }) else { return nil }
        self.top = top
    }

    private static func mean(_ frame: CVPixelBuffer, _ point: (Float, Float) -> SIMD2<Float>) -> SIMD3<Float>? {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
        else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self)
        else { return nil }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        let stride = CVPixelBufferGetBytesPerRow(frame)
        var sum = SIMD3<Float>(), n: Float = 0
        for i in 0..<5 {
            for j in 0..<5 {
                let p = point(Float(i) / 4, Float(j) / 4)
                guard p.x >= 0, p.y >= 0, Int(p.x) < w, Int(p.y) < h else { continue }
                let q = base + Int(p.y) * stride + Int(p.x) * 4
                sum += SIMD3(Float(q[2]), Float(q[1]), Float(q[0])); n += 1
            }
        }
        return n >= 12 ? sum / n / 255 : nil
    }

    func distance(to o: OutfitColor) -> Float {
        func gap(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = a - b; return (d * d).sum().squareRoot() }
        let t = gap(top, o.top)
        guard let a = legs, let b = o.legs else { return t }
        return max(t, 0.75 * gap(a, b))
    }
    func blended(with o: OutfitColor, _ a: Float) -> OutfitColor {
        var r = self
        r.top += (o.top - top) * a
        if let l = legs, let ol = o.legs { r.legs = l + (ol - l) * a } else { r.legs = legs ?? o.legs }
        return r
    }
}
