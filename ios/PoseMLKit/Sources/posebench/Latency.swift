// Per-stage latency (p50/p95/p99) of the model alone, by compute unit.
import CoreML
import Foundation
import PoseMLKit

func pct(_ v: [Double], _ p: Double) -> Double {
    let s = v.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))]
}
func runLatency(models: [String]) throws {
    for path in models {
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: path))
        for (label, units) in [("ane", MLComputeUnits.cpuAndNeuralEngine), ("gpu", .cpuAndGPU), ("all", .all)] {
            let cfg = MLModelConfiguration(); cfg.computeUnits = units
            let model = try MLModel(contentsOf: compiled, configuration: cfg)
            let size = model.modelDescription.inputDescriptionsByName["image"]!.imageConstraint!
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, size.pixelsWide, size.pixelsHigh, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pb!)])
            var t: [Double] = []
            for i in 0..<330 {
                let s = CFAbsoluteTimeGetCurrent()
                _ = try model.prediction(from: input)
                if i >= 30 { t.append((CFAbsoluteTimeGetCurrent() - s) * 1000) }
            }
            print(String(format: "%-28@ %@  p50 %.2f  p95 %.2f  p99 %.2f ms",
                (path as NSString).lastPathComponent as NSString, label, pct(t, 0.5), pct(t, 0.95), pct(t, 0.99)))
        }
    }
}
