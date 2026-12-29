// Keeps the dancer large and centred whatever shape the video is: players read this screen
// from across the room.

import PoseMLKit
import SwiftUI

struct FollowCam {
    private var times: [Double] = [], centers: [CGPoint] = []
    private let video: CGSize
    private var bodyHeight: CGFloat = 0

    init(track: PoseTrack) {
        video = CGSize(width: track.width, height: track.height)
        var raw: [(Double, CGPoint)] = [], heights: [CGFloat] = []
        for s in track.samples where s.isValid {
            let ys = s.p.indices.filter { s.c[$0] > 0.3 }.map { s.p[$0].y }
            guard let lo = ys.min(), let hi = ys.max() else { continue }
            let hip = s.p[Joint.hip.rawValue]
            raw.append((s.t, CGPoint(x: CGFloat(hip.x), y: CGFloat(hip.y))))
            heights.append(CGFloat(hi - lo))
        }
        guard !raw.isEmpty else { return }
        bodyHeight = heights.sorted()[Int(Double(heights.count - 1) * 0.9)]
        // Heavy smoothing via two box passes: the frame should drift, never twitch.
        func box(_ v: [CGFloat], _ r: Int) -> [CGFloat] {
            var cum: [CGFloat] = [0]; for x in v { cum.append(cum.last! + x) }
            return v.indices.map { i in
                let a = max(0, i - r), b = min(v.count, i + r + 1)
                return (cum[b] - cum[a]) / CGFloat(b - a)
            }
        }
        let xs = box(box(raw.map(\.1.x), 15), 15), ys = box(box(raw.map(\.1.y), 30), 30)
        times = raw.map(\.0)
        centers = zip(xs, ys).map { CGPoint(x: $0, y: $1) }
    }

    /// Where to draw the whole video, in stage coordinates.
    func videoRect(at t: Double, stage: CGSize) -> CGRect {
        let fit = min(stage.width / video.width, stage.height / video.height)
        guard !times.isEmpty, bodyHeight > 0 else {
            let s = CGSize(width: video.width * fit, height: video.height * fit)
            return CGRect(x: (stage.width - s.width) / 2, y: (stage.height - s.height) / 2, width: s.width, height: s.height)
        }
        // Dancer about half the stage tall, but never so wide their arms leave the screen.
        let wanted = min(stage.height * 0.52 / bodyHeight, stage.width * 0.95 / (bodyHeight * 1.0))
        let k = min(max(wanted, fit), fit * 4)
        var lo = 0, hi = times.count
        while lo < hi { let m = (lo + hi) / 2; if times[m] <= t { lo = m + 1 } else { hi = m } }
        let i = min(max(lo - 1, 0), times.count - 1), j = min(i + 1, times.count - 1)
        let u = times[j] > times[i] ? min(max((t - times[i]) / (times[j] - times[i]), 0), 1) : 0
        let c = CGPoint(x: centers[i].x + (centers[j].x - centers[i].x) * u, y: centers[i].y + (centers[j].y - centers[i].y) * u)
        let w = video.width * k, h = video.height * k
        func origin(_ center: CGFloat, _ size: CGFloat, _ stage: CGFloat, _ anchor: CGFloat) -> CGFloat {
            size <= stage ? (stage - size) * anchor : min(max(stage * anchor - center * k, stage - size), 0)
        }
        return CGRect(x: origin(c.x, w, stage.width, 0.5), y: origin(c.y, h, stage.height, 0.42), width: w, height: h)
    }
}
