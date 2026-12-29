// The pose type the dancer pipeline produces: RTMPose's Halpe-26 layout (COCO-17 plus
// head/neck/hip centres and feet), in source-image pixels.

import Foundation

public enum Joint: Int, CaseIterable, Sendable, Codable {
    case nose, leftEye, rightEye, leftEar, rightEar
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle
    case head, neck, hip
    case leftBigToe, rightBigToe, leftSmallToe, rightSmallToe, leftHeel, rightHeel

    public static let count = 26

    /// The anatomically opposite joint (self for midline joints).
    public var mirrored: Joint { Joint(rawValue: Self.mirrorTable[rawValue])! }
    static let mirrorTable = [
        0, 2, 1, 4, 3, 6, 5, 8, 7, 10, 9, 12, 11, 14, 13, 16, 15, 17, 18, 19, 21, 20, 23, 22, 25, 24,
    ]
}

public struct DancerPose: Sendable {
    /// 26 joints, source-image pixels, top-left origin.
    public var points: [SIMD2<Float>]
    /// Per-joint confidence, roughly [0, 1]; > 0.3 is a usable joint.
    public var confidence: [Float]
    /// The crop the model saw.
    public var crop: CropRect
    /// True if this frame had to (re)acquire the person rather than track them.
    public var acquired: Bool

    public init(points: [SIMD2<Float>], confidence: [Float], crop: CropRect, acquired: Bool = false) {
        (self.points, self.confidence, self.crop, self.acquired) = (points, confidence, crop, acquired)
    }

    public subscript(_ j: Joint) -> SIMD2<Float> { points[j.rawValue] }
    public func conf(_ j: Joint) -> Float { confidence[j.rawValue] }

    /// Limb segments for drawing.
    public static let bones: [(Joint, Joint)] = [
        (.head, .neck), (.neck, .hip),
        (.neck, .leftShoulder), (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.neck, .rightShoulder), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.hip, .leftHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle), (.leftAnkle, .leftBigToe),
        (.hip, .rightHip), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle), (.rightAnkle, .rightBigToe),
    ]
}

/// Axis-aligned 3:4 crop in source pixels (centre + size).
public struct CropRect: Equatable, Sendable {
    public var cx: Double, cy: Double, w: Double, h: Double
    public init(cx: Double, cy: Double, w: Double, h: Double) {
        (self.cx, self.cy, self.w, self.h) = (cx, cy, w, h)
    }

    /// Smallest model-aspect crop containing a person box, padded.
    public init(box: CGRect, padding: Double, aspect: Double = 192.0 / 256.0) {
        var w = Double(box.width), h = Double(box.height)
        if w > h * aspect { h = w / aspect } else { w = h * aspect }
        self.init(cx: Double(box.midX), cy: Double(box.midY), w: w * padding, h: h * padding)
    }
}
