// Who should we follow? Looks at a dozen moments across a video, finds everyone in each, and
// suggests the central dancer. The UI shows the same moments so a tap can override it.

import AVFoundation
import CoreImage
import Foundation

/// One person at one moment; tracking runs forwards and backwards from here.
public struct DancerChoice: Codable, Equatable, Sendable {
    public var time: Double
    public var box: CGRect   // 0...1, upright, top-left origin
    public init(time: Double, box: CGRect) { (self.time, self.box) = (time, box) }
}

public struct DancerSuggestions: @unchecked Sendable {
    public struct Moment: Identifiable {
        public var id: Int
        public var time: Double
        public var image: CGImage
        public var people: [CGRect]      // 0...1, upright, top-left origin
        public var suggested: Int?       // index into people
        public func choice(_ i: Int) -> DancerChoice { DancerChoice(time: time, box: people[i]) }

        /// The person under a tap (the smallest box if several overlap), or the nearest one
        /// if the tap just misses.
        public func person(at p: CGPoint) -> Int? {
            let hits = people.indices.filter { people[$0].contains(p) }
            if let i = hits.min(by: { people[$0].width * people[$0].height < people[$1].width * people[$1].height }) { return i }
            func gap(_ r: CGRect) -> CGFloat {
                hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
            }
            return people.indices.min { gap(people[$0]) < gap(people[$1]) }.flatMap { gap(people[$0]) < 0.06 ? $0 : nil }
        }
    }
    public var moments: [Moment]
    /// The clearest moment to show first.
    public var best: Int

    public var choice: DancerChoice? {
        guard moments.indices.contains(best), let i = moments[best].suggested else { return nil }
        return moments[best].choice(i)
    }
    /// The suggested dancer as early in the video as they're seen, so tracking can run through
    /// it in order. For when there's nobody to mix them up with.
    public var earliest: DancerChoice? {
        moments.first { $0.suggested != nil }.map { $0.choice($0.suggested!) }
    }
    public var hasSeveralPeople: Bool { moments.contains { $0.people.count > 1 } }
}

enum DancerPicker {
    static func suggest(url: URL, duration: Double, maxSide: Double, finder: PersonFinder,
                        on queue: DispatchQueue?) async -> DancerSuggestions {
        let context = CIContext()
        var groups: [(color: OutfitColor, score: Double)] = []
        var moments: [DancerSuggestions.Moment] = []
        var members: [[(person: Int, group: Int, score: Double)]] = []

        for (cg, time) in await stills(url: url, duration: duration, maxSide: maxSide) {
            if Task.isCancelled { break }
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, cg.width, cg.height, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            guard let frame = made else { continue }
            context.render(CIImage(cgImage: cg), to: frame)
            let W = Double(cg.width), H = Double(cg.height)
            let boxes = queue?.sync { finder.people(in: frame) } ?? finder.people(in: frame)

            // Group people by outfit across moments.
            var here: [(person: Int, group: Int, score: Double)] = []
            for (i, box) in boxes.enumerated() {
                guard let color = OutfitColor(rect: DancerTracker.chest(box), frame: frame) else { continue }
                let score = DancerTracker.prominence(box, width: W, height: H)
                let near = groups.indices.min { groups[$0].color.distance(to: color) < groups[$1].color.distance(to: color) }
                if let near, groups[near].color.distance(to: color) < 0.13 {
                    groups[near].color = groups[near].color.blended(with: color, 0.2)
                    here.append((i, near, score))
                } else {
                    groups.append((color, 0)); here.append((i, groups.count - 1, score))
                }
            }
            // Each group counts once per moment.
            for g in Set(here.map(\.group)) { groups[g].score += here.filter { $0.group == g }.map(\.score).max() ?? 0 }
            members.append(here)
            moments.append(.init(id: moments.count, time: time, image: cg, people: boxes.map {
                CGRect(x: $0.minX / W, y: $0.minY / H, width: $0.width / W, height: $0.height / H)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            }, suggested: nil))
        }

        // The suggestion is the most central, clearly visible person, nudged towards outfits
        // that stay central across the video. (Outfit alone would favour whatever colour the
        // crowd is wearing.)
        let top = max(groups.map(\.score).max() ?? 1, 1e-6)
        let most = Double(moments.map(\.people.count).max() ?? 1)
        var best = (index: 0, group: -1, score: -1.0)
        for (m, here) in members.enumerated() {
            for one in here {
                let me = moments[m].people[one.person]
                let covered = moments[m].people.indices.filter { $0 != one.person }.map { i -> Double in
                    let o = me.intersection(moments[m].people[i])
                    return o.isNull ? 0 : Double(o.width * o.height / max(me.width * me.height, 1e-6))
                }.max() ?? 0
                // Prefer moments that also show the alternatives.
                let s = one.score * (1 - covered) * (groups[one.group].score / top).squareRoot()
                    * (0.7 + 0.3 * Double(moments[m].people.count) / max(most, 1))
                if s > best.score { best = (m, one.group, s) }
            }
        }
        for (m, here) in members.enumerated() {
            moments[m].suggested = here.filter { $0.group == best.group }.max { $0.score < $1.score }?.person
        }
        return DancerSuggestions(moments: moments, best: best.index)
    }

    /// Snaps to nearby keyframes, so it's cheap even on 4K.
    private static func stills(url: URL, duration: Double, maxSide: Double) async -> [(CGImage, Double)] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        let slack = CMTime(seconds: duration / 24, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        let times = (0..<12).map { CMTime(seconds: duration * (Double($0) + 0.5) / 12, preferredTimescale: 600) }
        var out: [(CGImage, Double)] = []
        for await r in generator.images(for: times) {
            guard let image = try? r.image, let t = try? r.actualTime.seconds else { continue }
            if out.contains(where: { abs($0.1 - t) < 0.02 }) { continue }
            out.append((image, t))
        }
        return out.sorted { $0.1 < $1.1 }
    }
}
