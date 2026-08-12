// End-to-end pipeline checks against the real exported .mlpackage models (skipped when
// models/coreml is empty — run `make coreml` first). The synthetic-frame test validates
// model loading, input/output feature names, and the full frame path; set
// POSEML_TEST_IMAGE=/path/to/person.jpg to also assert a real pose end-to-end (the Swift
// analogue of `make pose`).

import CoreImage
import CoreML
import XCTest

@testable import PoseMLKit

final class PipelineIntegrationTests: XCTestCase {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // -> PoseMLKitTests/
        .deletingLastPathComponent()  // -> Tests/
        .deletingLastPathComponent()  // -> PoseMLKit/
        .deletingLastPathComponent()  // -> ios/
        .deletingLastPathComponent()  // -> repo root
    static let detectorURL = repoRoot.appending(path: "models/coreml/pose_detection.mlpackage")
    static let landmarkURL = repoRoot.appending(path: "models/coreml/pose_landmark_full.mlpackage")

    // Compile once for the whole suite; MLModel.compileModel takes a few seconds.
    static let pipeline: Result<PosePipeline, Error> = {
        Result {
            guard FileManager.default.fileExists(atPath: detectorURL.path) else {
                throw XCTSkip("models/coreml not built — run `make coreml`")
            }
            return try PosePipeline(detectorURL: detectorURL, landmarkURL: landmarkURL)
        }
    }()

    private func makePipeline() throws -> PosePipeline {
        let pipeline = try Self.pipeline.get()
        pipeline.reset()
        return pipeline
    }

    func testNoPersonInSyntheticFrame() throws {
        let pipeline = try makePipeline()
        // A flat gray frame exercises letterbox -> detector -> decode; no person expected.
        let frame = makeBGRABuffer(width: 640, height: 480) { _, _ in (128, 128, 128) }

        for _ in 0..<2 {  // twice: also covers the "no track -> detector again" path
            XCTAssertNil(try pipeline.process(frame))
        }
    }

    func testRealImageEndToEnd() throws {
        let pipeline = try makePipeline()
        guard let path = ProcessInfo.processInfo.environment["POSEML_TEST_IMAGE"] else {
            throw XCTSkip("set POSEML_TEST_IMAGE=/path/to/person.jpg for the full check")
        }
        let image = try XCTUnwrap(CIImage(contentsOf: URL(fileURLWithPath: path)))
        let w = Int(image.extent.width), h = Int(image.extent.height)
        let frame = makeBGRABuffer(width: w, height: h) { _, _ in (0, 0, 0) }
        CIContext(options: [.workingColorSpace: NSNull()])
            .render(image, to: frame, bounds: image.extent, colorSpace: nil)

        // Frame 1 runs the detector; frame 2 must ride the tracking fast path.
        let first = try XCTUnwrap(try pipeline.process(frame), "no pose found in test image")
        XCTAssertTrue(first.ranDetector)
        XCTAssertGreaterThanOrEqual(first.poseFlag, 0.5)
        let visible = first.landmarks.visibility.filter { $0 >= 0.5 }.count
        XCTAssertGreaterThanOrEqual(visible, 20, "only \(visible)/33 landmarks visible")

        let second = try XCTUnwrap(try pipeline.process(frame))
        XCTAssertFalse(second.ranDetector, "tracking should skip the detector")
        // Same still frame, but the two ROIs are seeded differently — frame 1 from the
        // detector's keypoints, frame 2 from the landmark model's aux points — so the crops
        // genuinely differ and the landmarks drift a little. The numpy reference drifts by
        // the same ~1% of the ROI side on the same input, so this is model behaviour, not a
        // port bug; the bound is relative to the ROI (an absolute pixel bound would be
        // meaningless across image sizes) and is here to catch a *broken* tracking ROI,
        // which lands landmarks tens of percent away.
        let tolerance = 0.03 * first.roi.size
        for i in 0..<33 {
            XCTAssertEqual(
                second.landmarks.imageXY[i].x, first.landmarks.imageXY[i].x,
                accuracy: tolerance, "landmark \(i) x")
            XCTAssertEqual(
                second.landmarks.imageXY[i].y, first.landmarks.imageXY[i].y,
                accuracy: tolerance, "landmark \(i) y")
        }
    }

    /// The landmark model only runs when a person is found, so the detector-only tests
    /// above never exercise it. Drive it directly to cover its real I/O contract: output
    /// element counts, the fp16 -> Float normalization, and a decode that yields finite
    /// numbers. Catches a mis-exported or mismatched landmark model without needing a
    /// photo of a person.
    func testLandmarkModelOutputContract() throws {
        guard FileManager.default.fileExists(atPath: Self.landmarkURL.path) else {
            throw XCTSkip("models/coreml not built — run `make coreml`")
        }
        let model = try MLModel(contentsOf: try MLModel.compileModel(at: Self.landmarkURL))
        let size = try XCTUnwrap(
            model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint)
        XCTAssertEqual(size.pixelsWide, 256)

        // A synthetic gradient crop — the pose is meaningless, the tensor shapes are not.
        let crop = makeBGRABuffer(width: size.pixelsWide, height: size.pixelsHigh) { x, y in
            (UInt8(x % 256), UInt8(y % 256), 128)
        }
        let out = try model.prediction(
            from: MLDictionaryFeatureProvider(dictionary: [
                "image": MLFeatureValue(pixelBuffer: crop)
            ]))
        func scalars(_ name: String) throws -> [Float] {
            let array = try XCTUnwrap(out.featureValue(for: name)?.multiArrayValue, name)
            return MLShapedArray<Float>(converting: array).scalars
        }
        let raw = try scalars("landmarks")
        let world = try scalars("world_landmarks")
        XCTAssertEqual(raw.count, 39 * 5, "landmarks tensor")
        XCTAssertEqual(world.count, 39 * 3, "world_landmarks tensor")
        XCTAssertEqual(try scalars("pose_flag").count, 1)
        XCTAssertTrue(raw.allSatisfy { $0.isFinite }, "non-finite landmark output")

        let affine = ROI.cropAffine(
            ROIRect(cx: 320, cy: 240, size: 400, rotation: 0.4), outSize: 256)
        let decoded = LandmarkDecode.decode(raw: raw, affine: affine, imageW: 640)
        XCTAssertEqual(decoded.imageXY.count, 33)
        XCTAssertTrue(decoded.imageXY.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertTrue(decoded.visibility.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertEqual(
            LandmarkDecode.worldLandmarks(raw: world, rotation: 0.4).count, 33)
    }
}
