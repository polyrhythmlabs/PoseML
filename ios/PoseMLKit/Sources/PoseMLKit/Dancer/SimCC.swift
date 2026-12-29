// SimCC decode: each joint is two 1-D classifications (x over 384 half-pixel bins, y over
// 512). Argmax + a parabola through the peak's neighbours for sub-bin precision.

import Accelerate
import CoreML

enum SimCC {
    /// Peaks of a [1, joints, bins] tensor as (position in bins, score).
    static func peaks(_ array: MLMultiArray) -> [(pos: Float, score: Float)] {
        let joints = array.shape[1].intValue, bins = array.shape[2].intValue
        // Core ML may pad rows, so walk by stride rather than assuming a packed buffer.
        let rowStride = array.strides[1].intValue, colStride = array.strides[2].intValue
        precondition(colStride == 1, "unexpected SimCC layout")
        var out = [(pos: Float, score: Float)](repeating: (0, 0), count: joints)
        var row = [Float](repeating: 0, count: bins)
        array.withUnsafeBytes { raw in
            for j in 0..<joints {
                if array.dataType == .float16 {
                    var src = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: raw.baseAddress! + j * rowStride * 2),
                        height: 1, width: vImagePixelCount(bins), rowBytes: bins * 2)
                    row.withUnsafeMutableBytes { dst in
                        var d = vImage_Buffer(
                            data: dst.baseAddress!, height: 1, width: vImagePixelCount(bins),
                            rowBytes: bins * 4)
                        vImageConvert_Planar16FtoPlanarF(&src, &d, 0)
                    }
                } else {
                    let p = raw.baseAddress!.assumingMemoryBound(to: Float.self) + j * rowStride
                    for i in 0..<bins { row[i] = p[i] }
                }
                var best: Float = 0
                var idx: vDSP_Length = 0
                vDSP_maxvi(row, 1, &best, &idx, vDSP_Length(bins))
                let i = Int(idx)
                var pos = Float(i)
                if i > 0, i < bins - 1 {
                    let l = row[i - 1], r = row[i + 1], d = l - 2 * best + r
                    if d < -1e-6 { pos += min(max(0.5 * (l - r) / d, -0.5), 0.5) }
                }
                out[j] = (pos, best)
            }
        }
        return out
    }
}
