// Finds people in a full frame — only used to acquire the dancer, never in steady state.
// Apple's human-rectangle detector returns every person; BlazePose's detector is the
// fallback where Vision is unavailable (notably some simulators).

import CoreML
import CoreVideo
import Foundation
import Vision

public final class PersonFinder {
    private let fallback: BlazeDetector?
    private var visionBroken = false

    public init(fallbackDetectorURL: URL? = nil) {
        fallback = fallbackDetectorURL.flatMap { try? BlazeDetector(url: $0) }
    }

    /// Person boxes in source pixels, top-left origin.
    public func people(in frame: CVPixelBuffer) -> [CGRect] {
        let W = Double(CVPixelBufferGetWidth(frame)), H = Double(CVPixelBufferGetHeight(frame))
        if !visionBroken {
            let request = VNDetectHumanRectanglesRequest()
            request.upperBodyOnly = false
            do {
                try VNImageRequestHandler(cvPixelBuffer: frame).perform([request])
                let boxes = (request.results ?? []).filter { $0.confidence > 0.3 }.map { o -> CGRect in
                    let b = o.boundingBox
                    return CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
                }
                if !boxes.isEmpty { return boxes }
            } catch { visionBroken = true }
        }
        return (try? fallback?.people(in: frame)) ?? []
    }
}

/// BlazePose's detector reduced to "person boxes": the ROI its keypoints describe.
final class BlazeDetector {
    private let model: MLModel
    private let warp = PixelBufferWarp()
    private let anchors = Anchors.generate(.poseDetection)
    private let size = AnchorOptions.poseDetection.inputW

    init(url: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        let compiled = url.pathExtension == "mlmodelc" ? url : try MLModel.compileModel(at: url)
        model = try MLModel(contentsOf: compiled, configuration: cfg)
    }

    func people(in frame: CVPixelBuffer) throws -> [CGRect] {
        let W = Double(CVPixelBufferGetWidth(frame)), H = Double(CVPixelBufferGetHeight(frame))
        guard let (padded, lb) = warp.letterbox(frame, size: size) else { return [] }
        let out = try model.prediction(from: MLDictionaryFeatureProvider(
            dictionary: ["image": MLFeatureValue(pixelBuffer: padded)]))
        guard let boxes = out.featureValue(for: "box_coords")?.multiArrayValue,
            let scores = out.featureValue(for: "box_scores")?.multiArrayValue
        else { return [] }
        return DetectorDecode.detect(
            rawBoxes: MLShapedArray<Float>(converting: boxes).scalars,
            rawScores: MLShapedArray<Float>(converting: scores).scalars, anchors: anchors
        ).map { d in
            let hip = lb.toSourceNorm(d.keypoints[0]), top = lb.toSourceNorm(d.keypoints[1])
            let c = SIMD2(hip.x * W, hip.y * H), t = SIMD2(top.x * W, top.y * H)
            let r = ((t - c) * (t - c)).sum().squareRoot()
            return CGRect(x: c.x - r * 0.75, y: c.y - r, width: r * 1.5, height: r * 2)
        }
    }
}
