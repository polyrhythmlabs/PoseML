// On-disk schema for one recorded take.
//
// A take is a directory holding the raw video plus every pose the pipeline produced while
// it was being recorded. Recorded frames outnumber pose samples on purpose: the video
// captures every frame the camera delivers, while inference runs on whatever it can keep
// up with (see CaptureEngine's drop policy). So a sample is not "frame N" — it carries its
// own presentation time, and the reviewer aligns skeletons to video frames by that time.
//
// Landmark coordinates are in *video pixels* (the recorded buffers and the buffers the
// pipeline saw are the same pixels), which is what makes the review overlay a real check
// on accuracy rather than a re-projection that could hide its own bug.

import CoreGraphics
import Foundation
import PoseMLKit

/// Light index record, written next to the full document so the library list doesn't have
/// to parse thousands of samples to draw a row. Fields here are duplicated in the full
/// document; the document is authoritative.
struct TakeSummary: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var createdAt: Date
    var durationSeconds: Double
    /// Frames written to the video.
    var frameCount: Int
    /// Frames the pipeline actually ran on.
    var sampleCount: Int
    /// Samples that produced a pose (the rest are genuine misses).
    var posedSampleCount: Int
    var width: Int
    var height: Int

    /// Fraction of inferred frames that found a pose — the headline "did it work" number.
    var coverage: Double {
        sampleCount == 0 ? 0 : Double(posedSampleCount) / Double(sampleCount)
    }

    /// Average frames per second the pipeline sustained over the take.
    var inferenceFPS: Double {
        durationSeconds <= 0 ? 0 : Double(sampleCount) / durationSeconds
    }
}

struct TakeDocument: Codable {
    static let currentSchemaVersion = 1

    var schemaVersion = TakeDocument.currentSchemaVersion
    var summary: TakeSummary
    var video: VideoInfo
    var pipeline: PipelineInfo
    /// One entry per inferred frame, ordered by time.
    var samples: [PoseSample]
}

struct VideoInfo: Codable {
    var fileName: String
    var width: Int
    var height: Int
    var durationSeconds: Double
    /// Frames the writer refused because it wasn't ready — the encoder fell behind.
    var droppedFrames: Int
    /// Frames AVFoundation discarded before delivery, keyed by its reason string
    /// (`FrameWasLate`, `OutOfBuffers`, `Discontinuity`, …).
    ///
    /// Read this alongside `droppedFrames`, never instead of it: the two count different
    /// stages and neither implies the other. Writer refusals mean the encoder fell behind;
    /// capture drops mean the frame never arrived. `FrameWasLate` in particular is the one
    /// that *can* implicate inference — the camera queue hands each buffer to the writer
    /// and dispatches inference away, so if it ever does block, this is where it shows up.
    /// Both zero is the only reading that says the recording is clean.
    var captureDrops: [String: Int]
}

struct PipelineInfo: Codable {
    var detectorModel: String
    var landmarkModel: String
    var computeUnits: String
    var roiScale: Double
    var minTrackingConfidence: Double
    var cameraPosition: String
}

struct PoseSample: Codable {
    /// Seconds from the start of the recording — the video's own timeline.
    var t: Double
    /// Index of the captured frame this ran on. Gaps are frames inference skipped.
    var frameIndex: Int
    var inferenceMs: Double
    /// nil when the pipeline reported no pose for this frame (no detection, or tracking
    /// lapsed below `minTrackingConfidence`).
    var pose: PoseRecord?
}

struct PoseRecord: Codable {
    var poseFlag: Double
    /// True when this frame paid for the detector; false on the tracking fast path.
    var ranDetector: Bool
    var roi: ROIBox
    /// 33 body landmarks, x/y in video pixels.
    var landmarks: [LandmarkRecord]
    /// 33 metric (x, y, z) world landmarks, camera-centered.
    var worldLandmarks: [[Double]]

    init(_ result: PoseResult) {
        poseFlag = result.poseFlag
        ranDetector = result.ranDetector
        roi = ROIBox(result.roi)
        let lm = result.landmarks
        landmarks = (0..<lm.imageXY.count).map { i in
            LandmarkRecord(
                x: lm.imageXY[i].x, y: lm.imageXY[i].y, z: lm.z[i],
                visibility: lm.visibility[i], presence: lm.presence[i])
        }
        worldLandmarks = result.worldLandmarks.map { [$0.x, $0.y, $0.z] }
    }
}

extension PoseRecord {
    /// Landmarks as view-drawable points, in video pixels.
    var points: [CGPoint] { landmarks.map { CGPoint(x: $0.x, y: $0.y) } }
    var visibilities: [Double] { landmarks.map(\.visibility) }
}

struct LandmarkRecord: Codable {
    var x: Double
    var y: Double
    /// Image-width-normalized relative depth (smaller = closer to the camera).
    var z: Double
    var visibility: Double
    var presence: Double
}

struct ROIBox: Codable {
    var cx: Double
    var cy: Double
    var size: Double
    var rotation: Double

    init(_ rect: ROIRect) {
        (cx, cy, size, rotation) = (rect.cx, rect.cy, rect.size, rect.rotation)
    }
}
