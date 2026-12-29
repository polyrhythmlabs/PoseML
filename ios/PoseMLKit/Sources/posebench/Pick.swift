// pick <detector> <out.jpg> <videos...>: one row per video of what the dancer picker shows,
// everyone outlined and the suggestion in red; first column is the opening moment.
import CoreGraphics
import Foundation
import ImageIO
import PoseMLKit

func runPick(rtm: String, detector: String, out: String, videos: [String]) async throws {
    let finder = PersonFinder(fallbackDetectorURL: URL(fileURLWithPath: detector))
    let tracker = DancerTracker(model: try RTMPoseModel(url: URL(fileURLWithPath: rtm)), finder: finder)
    let analyzer = VideoAnalyzer(tracker: tracker, finder: finder)
    let cell = 230, cols = 7
    let ctx = CGContext(data: nil, width: cell * cols, height: cell * videos.count, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (row, v) in videos.enumerated() {
        let t = CFAbsoluteTimeGetCurrent()
        let s = try await analyzer.suggest(url: URL(fileURLWithPath: v))
        print(String(format: "%@ %.2fs, %d moments, best %d", (v as NSString).lastPathComponent, CFAbsoluteTimeGetCurrent() - t, s.moments.count, s.best))
        for (col, i) in ([s.best] + stride(from: 0, to: s.moments.count, by: 2)).prefix(cols).enumerated() where s.moments.indices.contains(i) {
            let m = s.moments[i], k = Double(cell - 6) / Double(max(m.image.width, m.image.height))
            let w = Double(m.image.width) * k, h = Double(m.image.height) * k
            let x = Double(col * cell) + (Double(cell) - w) / 2, y = Double((videos.count - 1 - row) * cell) + (Double(cell) - h) / 2
            ctx.draw(m.image, in: CGRect(x: x, y: y, width: w, height: h))
            for (j, b) in m.people.enumerated() {
                let mine = j == m.suggested
                ctx.setStrokeColor(mine ? CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1) : CGColor(gray: 1, alpha: 1))
                ctx.setLineWidth(mine ? 4 : 1.5)
                ctx.stroke(CGRect(x: x + b.minX * w, y: y + (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
            }
        }
    }
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
}

// compare <routine video> <routine.json> <player video> <player.json>: how a submitted video
// lines up (music + dancing, music only, dancing only) and what it scores.
func runCompare(_ a: [String]) async throws {
    func load(_ p: String) throws -> PoseTrack { try JSONDecoder().decode(PoseTrack.self, from: Data(contentsOf: URL(fileURLWithPath: p))) }
    let rv = URL(fileURLWithPath: a[0]), pv = URL(fileURLWithPath: a[2])
    let choreo = Choreography(rawTrack: try load(a[1]), beats: try await BeatTracker.analyze(url: rv))
    let player = try load(a[3]).cleaned()
    let ra = await BeatTracker.envelope(url: rv), pa = await BeatTracker.envelope(url: pv)
    let rf = FeatureSeries(track: choreo.track), pf = FeatureSeries(track: player)
    print("\((a[1] as NSString).lastPathComponent) <- \((a[3] as NSString).lastPathComponent)")
    let t = CFAbsoluteTimeGetCurrent()
    for (name, x, y) in [("both", ra, pa), ("dancing only", [], [])] {
        guard let r = Aligner.align(routine: rf, routineAudio: x, player: pf, playerAudio: y) else { print("  \(name): none"); continue }
        let p = Performance(choreo: choreo, player: player, offset: r.offset)
        print(String(format: "  %@ offset %+.3f music %.2f%@ motion %.2f z %.1f | score %d (%d moves, %d skipped, mirrored %@)",
            name.padding(toLength: 12, withPad: " ", startingAt: 0) as NSString, r.offset, r.music, r.fromMusic ? "*" : " ", r.motion, r.motionZ,
            p.card.score, p.card.results.count, p.skipped, "\(p.mirrored)"))
    }
    print(String(format: "  %.2fs", CFAbsoluteTimeGetCurrent() - t))
}
