// Body-size-independent pose features. A pose becomes a set of limb vectors, each divided by
// that limb's own full length for that person, so different bodies, distances and camera
// heights compare directly and a limb pointing at the camera is *short* rather than a wild
// angle (the failure mode of comparing joint angles in 2-D).

import Foundation

public enum Limb: Int, CaseIterable, Sendable {
    case leftUpperArm, leftForearm, rightUpperArm, rightForearm
    case leftThigh, leftShin, rightThigh, rightShin
    case torso, shoulders

    var ends: (Joint, Joint) {
        switch self {
        case .leftUpperArm: return (.leftShoulder, .leftElbow)
        case .leftForearm: return (.leftElbow, .leftWrist)
        case .rightUpperArm: return (.rightShoulder, .rightElbow)
        case .rightForearm: return (.rightElbow, .rightWrist)
        case .leftThigh: return (.leftHip, .leftKnee)
        case .leftShin: return (.leftKnee, .leftAnkle)
        case .rightThigh: return (.rightHip, .rightKnee)
        case .rightShin: return (.rightKnee, .rightAnkle)
        case .torso: return (.hip, .neck)
        case .shoulders: return (.leftShoulder, .rightShoulder)
        }
    }
    /// Arms carry most of what reads as "the move", then legs, then body line.
    var weight: Float {
        switch self {
        case .leftUpperArm, .rightUpperArm: return 1.2
        case .leftForearm, .rightForearm: return 1.4
        case .leftThigh, .rightThigh: return 1.0
        case .leftShin, .rightShin: return 0.8
        case .torso: return 0.8
        case .shoulders: return 0.5
        }
    }
    /// Typical limb length relative to the torso (hip centre to neck).
    var typicalRatio: Float {
        switch self {
        case .leftUpperArm, .rightUpperArm: return 0.55
        case .leftForearm, .rightForearm: return 0.50
        case .leftThigh, .rightThigh: return 0.82
        case .leftShin, .rightShin: return 0.80
        case .torso: return 1.0
        case .shoulders: return 0.68
        }
    }
    var mirrored: Limb {
        switch self {
        case .leftUpperArm: return .rightUpperArm
        case .leftForearm: return .rightForearm
        case .rightUpperArm: return .leftUpperArm
        case .rightForearm: return .leftForearm
        case .leftThigh: return .rightThigh
        case .leftShin: return .rightShin
        case .rightThigh: return .leftThigh
        case .rightShin: return .leftShin
        case .torso, .shoulders: return self
        }
    }
    static let count = Limb.allCases.count
}

/// Limb vectors in units of full limb length, plus per-limb confidence.
public struct PoseFeature: Sendable {
    public var v: [SIMD2<Float>]
    public var w: [Float]

    /// The same pose as seen in a mirror.
    public var mirrored: PoseFeature {
        var out = self
        for limb in Limb.allCases {
            let s = v[limb.mirrored.rawValue]
            // `shoulders` runs left->right, so mirroring negates x *and* swaps its ends.
            out.v[limb.rawValue] = limb == .shoulders ? SIMD2(s.x, -s.y) : SIMD2(-s.x, s.y)
            out.w[limb.rawValue] = w[limb.mirrored.rawValue]
        }
        return out
    }
    /// Same picture, opposite left/right labels: resolves front-vs-back facing ambiguity.
    public var relabeled: PoseFeature {
        var out = self
        for limb in Limb.allCases {
            let s = v[limb.mirrored.rawValue]
            out.v[limb.rawValue] = limb == .shoulders ? -s : s
            out.w[limb.rawValue] = w[limb.mirrored.rawValue]
        }
        return out
    }
}

/// Person-specific limb lengths. `scale` is a torso length in pixels.
public struct BodyShape: Sendable {
    public private(set) var torso: Float = 0
    private var recent: [Float] = []
    private var cursor = 0
    private let capacity: Int

    public init(capacity: Int = 240) { self.capacity = capacity }

    public init(track: PoseTrack) {
        self.init(capacity: max(track.samples.count, 1))
        for s in track.samples where s.isValid { observe(points: s.p, confidence: s.c) }
    }

    /// Feed every pose. Uses a high percentile, because foreshortening only ever makes a
    /// limb look shorter, never longer.
    public mutating func observe(points p: [SIMD2<Float>], confidence c: [Float]) {
        var best: Float = 0
        for limb in [Limb.torso, .leftThigh, .rightThigh, .leftShin, .rightShin] {
            let (a, b) = limb.ends
            guard min(c[a.rawValue], c[b.rawValue]) > 0.4 else { continue }
            best = max(best, length(p[b.rawValue] - p[a.rawValue]) / limb.typicalRatio)
        }
        guard best > 0 else { return }
        if recent.count < capacity { recent.append(best) } else { recent[cursor % capacity] = best }
        cursor += 1
        if recent.count < 30 || cursor % 15 == 0 {
            let s = recent.sorted()
            torso = s[Int(Double(s.count - 1) * 0.7)]
        }
    }

    public func feature(points p: [SIMD2<Float>], confidence c: [Float]) -> PoseFeature? {
        guard torso > 0, !p.isEmpty else { return nil }
        var v = [SIMD2<Float>](), w = [Float]()
        for limb in Limb.allCases {
            let (a, b) = limb.ends
            v.append((p[b.rawValue] - p[a.rawValue]) / (torso * limb.typicalRatio))
            let conf = min(c[a.rawValue], c[b.rawValue])
            w.append(limb.weight * min(max((conf - 0.2) / 0.3, 0), 1))
        }
        return PoseFeature(v: v, w: w)
    }
}

func length(_ v: SIMD2<Float>) -> Float { (v.x * v.x + v.y * v.y).squareRoot() }
