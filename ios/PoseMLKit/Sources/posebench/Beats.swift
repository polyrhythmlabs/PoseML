import Foundation
import PoseMLKit
func runBeats(files: [String]) async throws {
    for f in files {
        let t = CFAbsoluteTimeGetCurrent()
        let g = try await BeatTracker.analyze(url: URL(fileURLWithPath: f))
        print("\((f as NSString).lastPathComponent)\t\(g.bpm)\t\(g.fromMusic)\t\(Int((CFAbsoluteTimeGetCurrent() - t) * 1000))ms\t\(g.beats.map { String(format: "%.3f", $0) }.joined(separator: ","))")
    }
}
