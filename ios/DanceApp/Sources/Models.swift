// One shared set of loaded models. Loading takes a moment the first time (the Neural Engine
// compiles them), so it's kicked off at launch.

import Foundation
import PoseMLKit

final class Engines: @unchecked Sendable {
    let tracker: DancerTracker
    let finder: PersonFinder
    let analyzer: VideoAnalyzer
    /// The tracker carries per-video state: everything that touches it runs here.
    let queue = DispatchQueue(label: "dance.pose", qos: .userInteractive)

    private init() throws {
        guard let pose = Bundle.main.url(forResource: "rtmpose_m", withExtension: "mlmodelc") else {
            throw NSError(domain: "Dance", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Pose model missing from the app. Run `make rtmpose` and rebuild."])
        }
        finder = PersonFinder(
            fallbackDetectorURL: Bundle.main.url(forResource: "pose_detection", withExtension: "mlmodelc"))
        tracker = DancerTracker(model: try RTMPoseModel(url: pose), finder: finder)
        analyzer = VideoAnalyzer(tracker: tracker, finder: finder, queue: queue)
    }

    static let shared = Task.detached(priority: .userInitiated) { try Engines() }
}
