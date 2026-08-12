// Writes one take: the video file, and the pose samples collected while it was recording.
//
// Two queues touch this object. `append` runs on the camera queue (one frame at a time, in
// order); `record(sample:)` runs on the inference queue whenever a frame finishes. Only
// the sample array is shared between them, so it's the only thing behind a lock — the
// writer itself is camera-queue-only.

import AVFoundation
import Foundation

/// `@unchecked Sendable`: safety here is queue confinement plus one lock, not the type
/// system — the writer is camera-queue-only and `samples` is the only cross-queue state.
final class TakeRecorder: @unchecked Sendable {
    /// What the camera queue learns when it hands a frame to the writer: where that frame
    /// sits on the take's timeline, so a pose computed from it can be filed at the same
    /// instant the reviewer will later seek to.
    struct Slot {
        var t: Double
        var frameIndex: Int
    }

    struct Finished {
        var samples: [PoseSample]
        var frameCount: Int
        /// Frames the writer refused (encoder backpressure or a failed writer).
        var droppedFrames: Int
        /// Frames AVFoundation discarded before delivery, keyed by its reason string.
        /// Disjoint from `droppedFrames`: these never reached the writer at all.
        var captureDrops: [String: Int]
        var durationSeconds: Double
        /// The written video's pixel dimensions — also the coordinate space every
        /// landmark in `samples` is expressed in.
        var width: Int
        var height: Int
    }

    let videoURL: URL
    let width: Int
    let height: Int

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let startPTS: CMTime
    private var lastPTS: CMTime
    private var frameCount = 0
    private var droppedFrames = 0
    private var captureDrops: [String: Int] = [:]

    private let samplesLock = NSLock()
    private var samples: [PoseSample] = []

    /// Sized from the first frame's buffer rather than the session preset, so the writer's
    /// geometry can't disagree with the pixels it's fed (rotation already applied).
    init(url: URL, width: Int, height: Int, startPTS: CMTime) throws {
        videoURL = url
        self.width = width
        self.height = height
        self.startPTS = startPTS
        lastPTS = startPTS

        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // H.264 rather than HEVC: takes get pulled onto a Mac and opened by OpenCV/ffmpeg
        // on the Python side, and H.264 in a .mov is the combination nothing argues with.
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw NSError(
                domain: "PoseLab", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "asset writer rejected the video input"])
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error
                ?? NSError(
                    domain: "PoseLab", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "asset writer failed to start"])
        }
        writer.startSession(atSourceTime: startPTS)
    }

    /// Camera queue. Returns the frame's slot on the take timeline, or nil if the writer
    /// couldn't take it (counted as a dropped frame and reported with the take).
    func append(_ sampleBuffer: CMSampleBuffer) -> Slot? {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard writer.status == .writing, input.isReadyForMoreMediaData,
            input.append(sampleBuffer)
        else {
            droppedFrames += 1
            return nil
        }
        lastPTS = pts
        let slot = Slot(t: (pts - startPTS).seconds, frameIndex: frameCount)
        frameCount += 1
        return slot
    }

    /// Camera queue. A frame the capture layer threw away before we saw it — invisible to
    /// `append`, and the drop the pipeline is most likely to have caused by holding the
    /// camera queue too long.
    func noteCaptureDrop(reason: String) {
        captureDrops[reason, default: 0] += 1
    }

    /// Inference queue. Samples arrive in frame order because the inference queue is
    /// serial and only one frame is ever in flight.
    func record(_ sample: PoseSample) {
        samplesLock.lock()
        samples.append(sample)
        samplesLock.unlock()
    }

    var sampleCount: Int {
        samplesLock.lock()
        defer { samplesLock.unlock() }
        return samples.count
    }

    /// Elapsed seconds of video written so far.
    var elapsed: Double { (lastPTS - startPTS).seconds }

    /// Sorted because samples are filed by time, and a take is easier to reason about (and
    /// to bisect in review) when the array is monotonic even if a late frame slipped in.
    private func collectSamples() -> [PoseSample] {
        samplesLock.lock()
        defer { samplesLock.unlock() }
        return samples.sorted { $0.t < $1.t }
    }

    func finish() async -> Finished {
        input.markAsFinished()
        await writer.finishWriting()
        return Finished(
            samples: collectSamples(), frameCount: frameCount, droppedFrames: droppedFrames,
            captureDrops: captureDrops, durationSeconds: max(elapsed, 0),
            width: width, height: height)
    }

    /// Abandon the take (e.g. it captured nothing) and delete the partial file.
    func cancel() async {
        input.markAsFinished()
        await writer.finishWriting()
        try? FileManager.default.removeItem(at: videoURL)
    }
}
