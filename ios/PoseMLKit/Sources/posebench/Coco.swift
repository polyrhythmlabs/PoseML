// Accuracy on single-dominant-person COCO images: PCK (fraction of joints within a
// fraction of torso length of ground truth), limbs only, for each model + Apple Vision.
import CoreImage
import CoreML
import Foundation
import PoseMLKit
import Vision

struct CocoItem: Decodable { var file: String; var w: Int; var h: Int; var kp: [Double] }

/// COCO joint -> BlazePose index, limbs + torso only (5...16).
let cocoToBlaze: [(Int, Int)] = [
    (5, 11), (6, 12), (7, 13), (8, 14), (9, 15), (10, 16),
    (11, 23), (12, 24), (13, 25), (14, 26), (15, 27), (16, 28),
]
let cocoToVision: [Int: VNHumanBodyPoseObservation.JointName] = [
    5: .leftShoulder, 6: .rightShoulder, 7: .leftElbow, 8: .rightElbow,
    9: .leftWrist, 10: .rightWrist, 11: .leftHip, 12: .rightHip,
    13: .leftKnee, 14: .rightKnee, 15: .leftAnkle, 16: .rightAnkle,
]

struct PCK {
    var n = 0, hit10 = 0, hit20 = 0, missing = 0, images = 0
    mutating func add(_ item: CocoItem, _ joint: (Int) -> SIMD2<Double>?) {
        images += 1
        func gt(_ j: Int) -> SIMD2<Double> { SIMD2(item.kp[3 * j], item.kp[3 * j + 1]) }
        let torso = max(dist(gt(5), gt(12)), dist(gt(6), gt(11)))
        var any = false
        for (c, _) in cocoToBlaze where item.kp[3 * c + 2] > 0 {
            n += 1
            guard let p = joint(c) else { continue }
            any = true
            let e = dist(p, gt(c)) / torso
            if e < 0.1 { hit10 += 1 }
            if e < 0.2 { hit20 += 1 }
        }
        if !any { missing += 1 }
    }
    func line(_ name: String) -> String {
        String(format: "%-22@ PCK@.1 %.1f%%  PCK@.2 %.1f%%  no-person %d/%d",
            name.padding(toLength: 22, withPad: " ", startingAt: 0) as NSString, 100 * Double(hit10) / Double(n), 100 * Double(hit20) / Double(n),
            missing, images)
    }
}

func dist(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let d = a - b
    return (d.x * d.x + d.y * d.y).squareRoot()
}

let rawContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
func loadBuffer(_ url: URL) -> CVPixelBuffer? {
    guard let img = CIImage(contentsOf: url, options: [.colorSpace: NSNull()]) else { return nil }
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, Int(img.extent.width), Int(img.extent.height), kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pb)
    guard let pb else { return nil }
    rawContext.render(img, to: pb, bounds: img.extent, colorSpace: nil)
    return pb
}

func runCoco(json: String, dir: String, detector: String, landmark: String) throws {
    let items = try JSONDecoder().decode([CocoItem].self, from: Data(contentsOf: URL(fileURLWithPath: json)))
    var pck = PCK(), tracked = PCK()
    if landmark == "vision" {
        for it in items {
            guard let pb = loadBuffer(URL(fileURLWithPath: dir).appending(path: it.file)) else { continue }
            let req = VNDetectHumanBodyPoseRequest()
            try VNImageRequestHandler(cvPixelBuffer: pb).perform([req])
            func pts(_ o: VNHumanBodyPoseObservation) -> [Int: SIMD2<Double>] {
                var r: [Int: SIMD2<Double>] = [:]
                for (c, name) in cocoToVision {
                    if let p = try? o.recognizedPoint(name), p.confidence > 0.1 {
                        r[c] = SIMD2(p.location.x * Double(it.w), (1 - p.location.y) * Double(it.h))
                    }
                }
                return r
            }
            // Dominant person = largest skeleton.
            let best = (req.results ?? []).map(pts).max { a, b in extent(a) < extent(b) }
            pck.add(it) { best?[$0] }
        }
        print(pck.line("vision"))
        return
    }
    if landmark.contains("rtm") || landmark.contains("tanh") || landmark.contains("silu") {
        for (label, units) in [("ane", MLComputeUnits.cpuAndNeuralEngine), ("gpu", .cpuAndGPU)] {
            let tracker = DancerTracker(
                model: try RTMPoseModel(url: URL(fileURLWithPath: landmark), computeUnits: units),
                finder: PersonFinder(fallbackDetectorURL: URL(fileURLWithPath: detector)))
            var first = PCK(), settled = PCK()
            var ms: [[Double]] = [[], [], []]
            for it in items {
                guard let pb = loadBuffer(URL(fileURLWithPath: dir).appending(path: it.file)) else { continue }
                tracker.reset()
                let a = try tracker.process(pb)
                first.add(it) { j in a.map { SIMD2<Double>($0.points[j]) } }
                _ = try tracker.process(pb)
                let b = try tracker.process(pb)
                settled.add(it) { j in b.map { SIMD2<Double>($0.points[j]) } }
                ms[0].append(tracker.model.lastWarpMs); ms[1].append(tracker.model.lastInferMs)
                ms[2].append(tracker.model.lastDecodeMs)
            }
            let n = URL(fileURLWithPath: landmark).deletingPathExtension().lastPathComponent + " " + label
            print(first.line(n + " 1st") + "\n" + settled.line(n + " trk")
                + String(format: "  warp %.2f infer %.2f decode %.2f", pct(ms[0], 0.5), pct(ms[1], 0.5), pct(ms[2], 0.5)))
        }
        return
    }
    let pipe = try PosePipeline(
        detectorURL: URL(fileURLWithPath: detector), landmarkURL: URL(fileURLWithPath: landmark))
    let map = Dictionary(uniqueKeysWithValues: cocoToBlaze)
    for it in items {
        guard let pb = loadBuffer(URL(fileURLWithPath: dir).appending(path: it.file)) else { continue }
        pipe.reset()
        let a = try pipe.process(pb)
        pck.add(it) { a?.landmarks.imageXY[map[$0]!] }
        var b = try pipe.process(pb)
        b = try pipe.process(pb)
        tracked.add(it) { b?.landmarks.imageXY[map[$0]!] }
    }
    let name = URL(fileURLWithPath: landmark).deletingPathExtension().lastPathComponent
    print(pck.line(name + " 1st") + "\n" + tracked.line(name + " tracked"))
}

private func extent(_ p: [Int: SIMD2<Double>]) -> Double {
    let ys = p.values.map(\.y), xs = p.values.map(\.x)
    guard let a = ys.min(), let b = ys.max(), let c = xs.min(), let d = xs.max() else { return 0 }
    return max(b - a, d - c)
}
