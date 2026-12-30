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

    /// Tallest the dancer usually is, in video pixels. 0 if nobody was found.
    var body: CGFloat { bodyHeight }

    /// Where to draw the whole video, in stage coordinates. `top` and `bottom` are bands to
    /// keep the dancer clear of.
    func videoRect(at t: Double, stage: CGSize, top: CGFloat = 0, bottom: CGFloat = 0,
                   anchor: CGFloat = 0.45, fill: CGFloat = 0.52) -> CGRect {
        guard !times.isEmpty else { return Self.frame(video: video, center: nil, body: 0, stage: stage, top: top, bottom: bottom) }
        var lo = 0, hi = times.count
        while lo < hi { let m = (lo + hi) / 2; if times[m] <= t { lo = m + 1 } else { hi = m } }
        let i = min(max(lo - 1, 0), times.count - 1), j = min(i + 1, times.count - 1)
        let u = times[j] > times[i] ? min(max((t - times[i]) / (times[j] - times[i]), 0), 1) : 0
        let c = CGPoint(x: centers[i].x + (centers[j].x - centers[i].x) * u, y: centers[i].y + (centers[j].y - centers[i].y) * u)
        return Self.frame(video: video, center: c, body: bodyHeight, stage: stage, top: top, bottom: bottom, anchor: anchor, fill: fill)
    }

    /// The framing rule: fill the stage, dancer about half its height (`fill`) with their hips
    /// `anchor` of the way down, never so wide their arms leave the screen.
    static func frame(video: CGSize, center: CGPoint?, body: CGFloat, stage: CGSize, top: CGFloat, bottom: CGFloat,
                      anchor: CGFloat = 0.45, fill: CGFloat = 0.52) -> CGRect {
        let fit = min(stage.width / video.width, stage.height / video.height)
        let cover = max(stage.width / video.width, stage.height / video.height)
        let room = max(stage.height - top - bottom, 1)
        let k = body > 0 ? max(cover, min(room * fill / body, stage.width * 0.95 / body, fit * 4)) : cover
        let c = center ?? CGPoint(x: video.width / 2, y: video.height / 2)
        let w = video.width * k, h = video.height * k
        return CGRect(x: min(max(stage.width / 2 - c.x * k, stage.width - w), 0),
                      y: min(max(top + room * anchor - c.y * k, stage.height - h), 0), width: w, height: h)
    }
}

/// The same framing for the live player, using only what has already been seen.
struct LiveFollowCam {
    private(set) var video = CGSize(width: 720, height: 1280)
    private var hip: CGPoint?, center: CGPoint?, body: CGFloat = 0, last = 0.0

    mutating func observe(_ p: [SIMD2<Float>], _ c: [Float], size: CGSize, at t: Double) {
        if size != video { self = LiveFollowCam(); video = size }
        guard c[Joint.hip.rawValue] > 0.3 else { return }
        let now = CGPoint(x: CGFloat(p[Joint.hip.rawValue].x), y: CGFloat(p[Joint.hip.rawValue].y))
        let dt = min(max(t - last, 0), 0.2)
        last = t
        // Two lags in a row: the frame drifts after the dancer and never twitches.
        let a = 1 - exp(-dt / 0.3)
        func ease(_ from: CGPoint?, _ to: CGPoint) -> CGPoint {
            guard let from else { return to }
            return CGPoint(x: from.x + (to.x - from.x) * a, y: from.y + (to.y - from.y) * a)
        }
        hip = ease(hip, now)
        center = ease(center, hip!)
        // Height only from a full body, and slow to shrink, so a crouch doesn't zoom in.
        let whole = [Joint.head, .leftAnkle, .rightAnkle].allSatisfy { c[$0.rawValue] > 0.3 }
        let ys = p.indices.filter { c[$0] > 0.3 }.map { p[$0].y }
        if whole, let lo = ys.min(), let hi = ys.max() {
            let h = CGFloat(hi - lo)
            body = body == 0 ? h : body + (h - body) * (1 - exp(-dt / (h > body ? 0.5 : 8)))
        }
    }

    var bodyHeight: CGFloat { body }
    func videoRect(stage: CGSize, top: CGFloat = 0, bottom: CGFloat = 0, anchor: CGFloat = 0.45, fill: CGFloat = 0.52) -> CGRect {
        FollowCam.frame(video: video, center: center, body: body, stage: stage, top: top, bottom: bottom, anchor: anchor, fill: fill)
    }
}
