// Single-dancer pose tracking. Steady state is exactly one small model on a crop predicted
// from the previous frames; the person finder only runs to acquire or re-acquire.
//
// Not thread-safe: call from one serial queue.

import CoreVideo
import Foundation

public final class DancerTracker {
    public struct Config: Sendable {
        /// Crop padding around the joints' bounding box.
        public var trackPadding = 1.35
        /// Crop padding around a detector box (RTMPose's training value).
        public var acquirePadding = 1.25
        /// Mean torso+limb confidence below which the track is dropped.
        public var minConfidence: Float = 0.3
        /// While nobody is found, run the finder only every n-th frame.
        public var searchInterval = 3
        public init() {}
    }

    public let model: RTMPoseModel
    private let finder: PersonFinder
    private let config: Config
    private var nextCrop: CropRect?
    private var last: (center: SIMD2<Double>, size: Double)?
    private var velocity = SIMD2<Double>()
    private var framesSinceSearch = Int.max / 2
    /// What the dancer is wearing: slow-moving torso colour, used to stay on the same person
    /// when others cross in front.
    private var outfit: OutfitColor?
    private var suspicion = 0, doubts = 0
    /// Someone picked this person: if they leave, wait for them rather than follow another.
    private var loyal = false
    private var framesLost = 0
    /// Overall colour of the picture when the outfit last matched: tells a lighting change from
    /// a different person.
    private var scene: OutfitColor?

    public init(model: RTMPoseModel, finder: PersonFinder, config: Config = Config()) {
        (self.model, self.finder, self.config) = (model, finder, config)
    }

    public func reset() {
        (nextCrop, last, velocity, framesSinceSearch) = (nil, nil, .zero, Int.max / 2)
        (outfit, suspicion, doubts, loyal, framesLost, scene) = (nil, 0, 0, false, 0, nil)
    }

    /// Start tracking a specific person (e.g. one the user tapped or an analyzer picked).
    public func seed(box: CGRect, in frame: CVPixelBuffer) {
        reset()
        outfit = OutfitColor(rect: Self.chest(box), frame: frame)
        loyal = true
        nextCrop = CropRect(box: box, padding: config.acquirePadding)
    }

    public func process(_ frame: CVPixelBuffer) throws -> DancerPose? {
        if let crop = nextCrop, let pose = try model.infer(frame, crop: crop), accept(pose) {
            framesLost = 0
            guard looksLikeSomeoneElse(pose, frame) else { return pose }
            // Sustained colour change: either the light changed or we're on another dancer.
            // Only switch if the original outfit is visibly somewhere else in frame.
            suspicion = 0
            let kept = (nextCrop, last, velocity)
            guard let outfit, let match = matchOutfit(outfit, finder.people(in: frame), frame, under: 0.18),
                !match.box.contains(CGPoint(x: CGFloat(pose[.hip].x), y: CGFloat(pose[.hip].y)))
            else {
                // They may just be hidden for a moment, so check a few times before deciding.
                doubts += 1
                guard doubts >= 3 || !loyal else { return pose }
                doubts = 0
                if loyal, let was = scene, let now = Self.scene(frame), was.distance(to: now) < 0.12 {
                    // The room looks the same, so this is someone else: let go and wait.
                    nextCrop = nil
                    return nil
                }
                self.outfit = OutfitColor(pose: pose, frame: frame) ?? outfit
                scene = Self.scene(frame)
                return pose
            }
            (last, velocity) = (nil, .zero)
            guard accept(match.pose) else { (nextCrop, last, velocity) = kept; return pose }
            var moved = match.pose
            moved.acquired = true
            doubts = 0
            return moved
        }
        nextCrop = nil
        framesSinceSearch += 1
        guard framesSinceSearch >= config.searchInterval else { return nil }
        framesSinceSearch = 0

        let W = Double(CVPixelBufferGetWidth(frame)), H = Double(CVPixelBufferGetHeight(frame))
        let boxes = finder.people(in: frame)
        framesLost += config.searchInterval
        let previous = last
        var found: DancerPose?
        if let outfit, loyal || boxes.count > 1 {
            found = matchOutfit(outfit, boxes, frame, under: 0.13)?.pose
            if found == nil, loyal { return nil }
        }
        if found == nil, let box = Self.mainPerson(boxes, width: W, height: H, near: last?.center) {
            found = try model.infer(frame, crop: CropRect(box: box, padding: config.acquirePadding))
        }
        last = nil  // a fresh acquisition isn't subject to the jump test
        velocity = .zero
        guard var pose = found, accept(pose) else {
            last = previous
            return nil
        }
        framesLost = 0
        framesSinceSearch = Int.max / 2  // if this track breaks, search immediately
        pose.acquired = true
        return pose
    }

    /// Updates the outfit model; true once the colour has been wrong for a while.
    private func looksLikeSomeoneElse(_ pose: DancerPose, _ frame: CVPixelBuffer) -> Bool {
        guard let now = OutfitColor(pose: pose, frame: frame) else { return false }
        guard let known = outfit else { outfit = now; return false }
        if known.distance(to: now) > 0.22 {
            suspicion += 1
            return suspicion >= 6
        }
        (suspicion, doubts) = (0, 0)
        if loyal { scene = Self.scene(frame) }
        outfit = known.blended(with: now, 0.03)
        return false
    }

    /// The person whose clothes best match the outfit, or nil if nobody is close. Poses the
    /// likeliest few people to know where their shirt and legs are; this only runs when the
    /// dancer has been lost or is in doubt.
    private func matchOutfit(
        _ outfit: OutfitColor, _ boxes: [CGRect], _ frame: CVPixelBuffer, under limit: Float
    ) -> (box: CGRect, pose: DancerPose)? {
        let W = Double(CVPixelBufferGetWidth(frame)), H = Double(CVPixelBufferGetHeight(frame))
        func rank(_ b: CGRect) -> Double { Self.prominence(b, width: W, height: H, near: last?.center) }
        let scored = boxes.sorted { rank($0) > rank($1) }.prefix(6).compactMap { b -> (box: CGRect, pose: DancerPose, d: Float)? in
            guard let pose = try? model.infer(frame, crop: CropRect(box: b, padding: config.acquirePadding)),
                let c = OutfitColor(pose: pose, frame: frame) else { return nil }
            return (b, pose, outfit.distance(to: c))
        }
        guard let best = scored.map(\.d).min(), best < limit else { return nil }
        // Several people in similar clothes: the best placed among them.
        return scored.filter { $0.d < best + 0.05 }.max { rank($0.box) < rank($1.box) }.map { ($0.box, $0.pose) }
    }

    /// Largest person, discounted by distance from the centre of frame and for being cut off
    /// by its edge — or, when re-acquiring, by distance from where the dancer was last seen.
    public static func mainPerson(
        _ boxes: [CGRect], width: Double, height: Double, near: SIMD2<Double>? = nil
    ) -> CGRect? {
        boxes.max {
            prominence($0, width: width, height: height, near: near)
                < prominence($1, width: width, height: height, near: near)
        }
    }

    public static func prominence(
        _ b: CGRect, width: Double, height: Double, near: SIMD2<Double>? = nil
    ) -> Double {
        let size = Double(b.height) / height
        if let near {
            let d = SIMD2(Double(b.midX), Double(b.midY)) - near
            return size * exp(-2 * (d * d).sum().squareRoot() / max(Double(b.height), 1))
        }
        let off = abs(Double(b.midX) / width - 0.5) * 2
        let cut = Double(b.minX) < 0.01 * width || Double(b.maxX) > 0.99 * width
        return size * exp(-3 * off * off) * (cut ? 0.8 : 1)
    }

    private static func scene(_ frame: CVPixelBuffer) -> OutfitColor? {
        OutfitColor(rect: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(frame) - 1, height: CVPixelBufferGetHeight(frame) - 1), frame: frame)
    }

    /// Chest region of an upright person box.
    static func chest(_ b: CGRect) -> CGRect {
        CGRect(x: b.minX + b.width * 0.35, y: b.minY + b.height * 0.22,
               width: b.width * 0.3, height: b.height * 0.2)
    }

    private static let core: [Joint] = [
        .leftShoulder, .rightShoulder, .leftHip, .rightHip, .leftKnee, .rightKnee,
        .leftElbow, .rightElbow,
    ]

    /// Validate a pose and, if good, set up the next frame's crop.
    private func accept(_ pose: DancerPose) -> Bool {
        let mean = Self.core.reduce(Float(0)) { $0 + pose.conf($1) } / Float(Self.core.count)
        guard mean >= config.minConfidence else { return false }

        var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
        for j in 0..<Joint.count where pose.confidence[j] >= 0.3 {
            let p = SIMD2<Double>(pose.points[j])
            lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
        }
        guard hi.x > lo.x, hi.y > lo.y else { return false }
        let hip = SIMD2<Double>(pose[.hip])
        // Body scale that doesn't collapse when limbs fold: longest of box height and 3 torsos.
        let torso = SIMD2<Double>(pose[.neck]) - hip
        let size = max(hi.y - lo.y, 3 * (torso * torso).sum().squareRoot())

        if let last {
            // People don't teleport: a big hip jump means we latched onto someone else.
            let d = hip - (last.center + velocity)
            if (d * d).sum().squareRoot() > 0.45 * max(size, last.size) { return false }
            velocity = 0.5 * velocity + 0.5 * (hip - last.center)
        }
        last = (hip, last.map { 0.8 * $0.size + 0.2 * size } ?? size)

        // Fast limbs leave the box between frames, so pad and lead by the body velocity.
        let minSide = 0.35 * last!.size
        let w = max(hi.x - lo.x, minSide), h = max(hi.y - lo.y, minSide)
        let c = (lo + hi) / 2 + velocity
        nextCrop = CropRect(
            box: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h),
            padding: config.trackPadding)
        return true
    }
}
