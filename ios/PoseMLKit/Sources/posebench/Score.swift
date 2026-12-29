// score <ref.json> <ref video for beats> <offsetSec> <player.json>: quality distribution for the
// real pairing vs. controls (wrong moment, standing still).
import Foundation
import PoseMLKit

func runScore(ref: String, video: String, offset: Double, player: String, mirror: Bool) async throws {
    func load(_ p: String) throws -> PoseTrack {
        try JSONDecoder().decode(PoseTrack.self, from: Data(contentsOf: URL(fileURLWithPath: p)))
    }
    let choreo = Choreography(rawTrack: try load(ref), beats: try await BeatTracker.analyze(url: URL(fileURLWithPath: video)))
    let refSeries = FeatureSeries(track: choreo.track)
    let raw = FeatureSeries(track: try load(player))
    func shifted(_ dt: Double, still: Bool = false) -> FeatureSeries {
        var s = FeatureSeries()
        // "still": hold the player's most neutral pose.
        let neutral = raw.features.min { a, b in neutrality(a) < neutrality(b) }!
        for (t, f) in zip(raw.times, raw.features) { s.append(still ? neutral : f, at: t + dt) }
        return s
    }
    func run(_ name: String, _ s: FeatureSeries) {
        var scorer = MoveScorer(reference: refSeries, mirror: mirror)
        var q: [Double] = [], po: [Double] = [], mo: [Double] = [], lag: [Double] = [], h = [0, 0, 0, 0, 0]
        for m in choreo.moves {
            guard let r = scorer.score(m, player: s) else { continue }
            q.append(Double(r.quality)); po.append(Double(r.pose)); mo.append(Double(r.motion)); lag.append(r.lag)
            h[r.rating.rawValue] += 1
        }
        print(String(format: "  %@ n=%2d q p10 %.2f p50 %.2f p90 %.2f | pose %.2f motion %.2f | lag %+.2f | miss..perfect ",
            name.padding(toLength: 9, withPad: " ", startingAt: 0) as NSString, q.count,
            pct(q, 0.1), pct(q, 0.5), pct(q, 0.9), pct(po, 0.5), pct(mo, 0.5), pct(lag, 0.5)) + "\(h)")
    }
    print("\((ref as NSString).lastPathComponent) <- \((player as NSString).lastPathComponent): \(choreo.moves.count) moves, \(Int(choreo.beats.bpm)) bpm")
    run("match", shifted(offset))
    run("wrong+5s", shifted(offset + 5.1))
    run("wrong-9s", shifted(offset - 9.3))
    run("still", shifted(offset, still: true))
}
private func neutrality(_ f: PoseFeature) -> Float {
    var s: Float = 0
    for limb in Limb.allCases where limb != .shoulders {
        let r = SIMD2<Float>(0, limb == .torso ? -1 : 1), d = f.v[limb.rawValue] - r
        s += d.x * d.x + d.y * d.y
    }
    return s
}
