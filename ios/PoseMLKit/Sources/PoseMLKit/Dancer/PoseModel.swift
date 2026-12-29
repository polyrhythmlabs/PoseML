// RTMPose behind one call: (frame, crop) -> 26 joints in frame pixels.

import CoreML
import CoreVideo
import Foundation

public final class RTMPoseModel {
    public static let inputW = 192, inputH = 256
    private let model: MLModel
    private let warp = PixelBufferWarp()
    /// Stage timings of the last call, ms.
    public private(set) var lastWarpMs = 0.0, lastInferMs = 0.0, lastDecodeMs = 0.0

    public init(url: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = computeUnits
        let compiled = url.pathExtension == "mlmodelc" ? url : try MLModel.compileModel(at: url)
        model = try MLModel(contentsOf: compiled, configuration: cfg)
        let desc = model.modelDescription
        for name in ["simcc_x", "simcc_y"] where desc.outputDescriptionsByName[name] == nil {
            throw PoseMLError.missingModelFeature(
                model: "rtmpose", feature: name, available: Array(desc.outputDescriptionsByName.keys))
        }
    }

    public func infer(_ frame: CVPixelBuffer, crop: CropRect) throws -> DancerPose? {
        let t0 = CFAbsoluteTimeGetCurrent()
        let sx = crop.w / Double(Self.inputW), sy = crop.h / Double(Self.inputH)
        let ox = crop.cx - crop.w / 2, oy = crop.cy - crop.h / 2
        let affine = Affine2D(a: sx, b: 0, c: ox, d: 0, e: sy, f: oy)
        guard let input = warp.warp(frame, dstToSrc: affine, width: Self.inputW, height: Self.inputH)
        else { return nil }
        let t1 = CFAbsoluteTimeGetCurrent()
        let out = try model.prediction(from: MLDictionaryFeatureProvider(
            dictionary: ["image": MLFeatureValue(pixelBuffer: input)]))
        let t2 = CFAbsoluteTimeGetCurrent()
        guard let xs = out.featureValue(for: "simcc_x")?.multiArrayValue,
            let ys = out.featureValue(for: "simcc_y")?.multiArrayValue
        else { return nil }
        let px = SimCC.peaks(xs), py = SimCC.peaks(ys)
        var points = [SIMD2<Float>](), conf = [Float]()
        points.reserveCapacity(Joint.count); conf.reserveCapacity(Joint.count)
        for j in 0..<Joint.count {
            // Two bins per input pixel.
            points.append(SIMD2(
                Float(ox + Double(px[j].pos) / 2 * sx), Float(oy + Double(py[j].pos) / 2 * sy)))
            conf.append(min(px[j].score, py[j].score))
        }
        let t3 = CFAbsoluteTimeGetCurrent()
        (lastWarpMs, lastInferMs, lastDecodeMs) = ((t1 - t0) * 1e3, (t2 - t1) * 1e3, (t3 - t2) * 1e3)
        return DancerPose(points: points, confidence: conf, crop: crop)
    }
}
