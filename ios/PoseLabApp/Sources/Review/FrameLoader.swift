// Decodes one exact video frame at a time for the review scrubber.
//
// Frame-accurate on purpose: a scrubber that silently shows the neighbouring frame would
// make a correct skeleton look off by one body-length of motion, which is precisely the
// error this app exists to detect. The tolerance below is a rounding allowance (sample
// times are stored in seconds), not a seek convenience — at 30 fps it's a twentieth of the
// gap between frames, far too small to land on a neighbour.

import AVFoundation
import CoreGraphics
import Foundation

@MainActor
final class FrameLoader: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var isLoading = false

    private let generator: AVAssetImageGenerator
    private var task: Task<Void, Never>?
    /// Scrubbing sweeps back and forth over the same frames; decoding each one once keeps
    /// that responsive.
    private let cache = NSCache<NSNumber, CGImage>()

    init(videoURL: URL) {
        let asset = AVURLAsset(url: videoURL)
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let slack = CMTime(value: 1, timescale: 120)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        cache.countLimit = 60
    }

    func load(index: Int, time: Double) {
        let key = NSNumber(value: index)
        if let cached = cache.object(forKey: key) {
            task?.cancel()
            image = cached
            isLoading = false
            return
        }
        task?.cancel()
        isLoading = true
        task = Task { [generator] in
            let requested = CMTime(seconds: max(time, 0), preferredTimescale: 600)
            let decoded = try? await generator.image(at: requested).image
            guard !Task.isCancelled else { return }
            if let decoded {
                cache.setObject(decoded, forKey: key)
                image = decoded
            }
            isLoading = false
        }
    }
}
