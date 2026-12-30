// track <rtm.mlpackage> <detector> <out.json> <video> [personIndex]: analyse a video, report
// speed / coverage / jitter, and write the pose track. personIndex picks the n-th best person
// (0 = most prominent in the picker's opening moment, -1 = the app's automatic choice), which is how we get two people doing the same choreography from one class video.
import AVFoundation
import Foundation
import PoseMLKit

func runTrack(rtm: String, detector: String, out: String, video: String, person: Int) async throws {
    let finder = PersonFinder(fallbackDetectorURL: URL(fileURLWithPath: detector))
    let tracker = DancerTracker(model: try RTMPoseModel(url: URL(fileURLWithPath: rtm)), finder: finder)
    let analyzer = VideoAnalyzer(tracker: tracker, finder: finder)
    var warp: [Double] = [], infer: [Double] = [], acquired = 0
    let t0 = CFAbsoluteTimeGetCurrent()
    var choice: DancerChoice?
    if person >= 0 {
        let found = try await analyzer.suggest(url: URL(fileURLWithPath: video))
        let m = found.moments[found.best], order = m.people.indices.sorted {
            DancerTracker.prominence(m.people[$0], width: 1, height: 1) > DancerTracker.prominence(m.people[$1], width: 1, height: 1)
        }
        guard order.indices.contains(person) else { print("only \(order.count) people"); return }
        choice = m.choice(order[person])
    }
    let track = try await analyzer.analyze(url: URL(fileURLWithPath: video), choice: choice, progress: { frame in
        warp.append(tracker.model.lastWarpMs); infer.append(tracker.model.lastInferMs)
        if frame.pose?.acquired == true { acquired += 1 }
    })
    let dt = CFAbsoluteTimeGetCurrent() - t0
    try JSONEncoder().encode(track).write(to: URL(fileURLWithPath: out))
    print(String(format: "%@ p%d: %.1fs video, %d frames in %.2fs = %.0f fps (%.0fx) | coverage %.1f%% reacq %d | warp p50 %.2f infer p50 %.2f p95 %.2f",
        String((video as NSString).lastPathComponent.prefix(24)) as NSString, person, track.duration, track.samples.count, dt,
        Double(track.samples.count) / dt, track.duration / dt, 100 * track.coverage, acquired,
        pct(warp, 0.5), pct(infer, 0.5), pct(infer, 0.95)))
}
