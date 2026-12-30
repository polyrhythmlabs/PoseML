// One performance, live or submitted: its score and what's needed to replay it against the
// routine.

import AVFoundation
import PoseMLKit

struct Attempt {
    var card: ScoreCard
    var isLive: Bool
    /// The player's video and pose track; nil if recording failed.
    var footage: (video: URL, track: PoseTrack)?
    /// routine time = player time + offset
    var offset = 0.0
    var mirrored = false
    var skipped = 0
    /// Whether early/late can be judged (not when timing was fitted to the dancing).
    var timingKnown = true
    /// False when the submitted video doesn't look like this routine at all.
    var recognised = true
    /// The only stretch worth replaying, when a video covers more than the part that was scored.
    var span: ClosedRange<Double>?

    /// Mark a submitted video.
    static func grade(video: URL, dancer: DancerChoice?, routine: Routine,
                      progress: @escaping (AnalyzedFrame) -> Void) async throws -> Attempt {
        let choreo = routine.choreo
        let engines = try await Engines.shared.value
        async let heard = BeatTracker.envelope(url: video)
        async let song = BeatTracker.envelope(url: routine.video)
        let track = try await engines.analyzer.analyze(url: video, choice: dancer, progress: progress).cleaned()
        guard let fit = Aligner.align(
            routine: FeatureSeries(track: choreo.track), routineAudio: await song,
            player: FeatureSeries(track: track), playerAudio: await heard)
        else {
            throw NSError(domain: "Dance", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "That video is too short to compare. Include at least a few seconds of the routine."])
        }
        let p = Performance(choreo: choreo, player: track, offset: fit.offset)
        guard !p.card.results.isEmpty else {
            throw NSError(domain: "Dance", code: 7, userInfo: [
                NSLocalizedDescriptionKey: routine.span == nil
                    ? "That video doesn't cover any full moves of this routine." : "That video doesn't reach this part of the routine."])
        }
        return Attempt(card: p.card, isLive: false, footage: (video, track), offset: fit.offset, mirrored: p.mirrored,
                       skipped: p.skipped, timingKnown: fit.fromMusic, recognised: fit.isConfident, span: routine.span)
    }
}

/// Records the player on the song's own timeline: frame times are routine times.
/// Call from one queue.
final class PerformanceRecorder: @unchecked Sendable {
    private var writer: AVAssetWriter?, input: AVAssetWriterInput?, adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size = CGSize.zero, first = 0.0, last = -Double.infinity, lastHost = -Double.infinity
    private var samples: [PoseTrack.Sample] = []

    func add(_ frame: CVPixelBuffer, pose: DancerPose?, media: Double, host: Double) {
        let s = CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        // Before the song starts and after it ends the media clock stands still.
        guard media >= 0, media > last else { return }
        if size == .zero { start(s, at: media) }
        guard s == size else { return }   // phone was turned mid-song
        samples.append(.init(t: media - first, p: pose?.points ?? [], c: pose?.confidence ?? []))
        last = media
        // 30 fps is plenty to watch back, and leaves the camera's buffers free.
        guard host - lastHost > 1.0 / 40, let input, input.isReadyForMoreMediaData, writer?.status == .writing else { return }
        lastHost = host
        adaptor?.append(frame, withPresentationTime: CMTime(seconds: media, preferredTimescale: 60000))
    }

    private func start(_ s: CGSize, at t: Double) {
        (size, first) = (s, t)
        let url = Scratch.file("mp4")
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: s.width, AVVideoHeightKey: s.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoAllowFrameReorderingKey: false],
        ])
        i.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
        w.add(i)
        guard w.startWriting() else { return }
        w.startSession(atSourceTime: CMTime(seconds: t, preferredTimescale: 60000))
        (writer, input) = (w, i)
    }

    /// The finished footage and its offset on the routine timeline.
    func finish() async -> (video: URL, track: PoseTrack, offset: Double)? {
        guard let writer, writer.status == .writing, samples.count > 30 else { cancel(); return nil }
        input?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { cancel(); return nil }
        let track = PoseTrack(width: size.width, height: size.height, duration: last - first, samples: samples)
        return (writer.outputURL, track.cleaned(), first)
    }
    func cancel() {
        guard let writer else { return }
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)
    }
}
