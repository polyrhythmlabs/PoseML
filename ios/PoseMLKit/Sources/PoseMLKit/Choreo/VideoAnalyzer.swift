// Choreography video -> PoseTrack, as fast as the hardware allows. Decode runs on its own
// thread into a small bounded queue so the video decoder and the Neural Engine overlap.

import AVFoundation
import Foundation

public enum ChoreoError: Error, LocalizedError {
    case noVideoTrack, unreadable(String), noDancer
    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "That file has no video track."
        case .unreadable(let why): return "Couldn't read the video: \(why)"
        case .noDancer: return "Couldn't find a dancer to follow in this video."
        }
    }
}

public struct AnalyzerOptions: Sendable {
    public var maxFPS = 30.0
    /// Longest side frames are decoded to: 4K carries no extra signal into a 256 px crop.
    public var maxSide = 1280.0
    public init() {}
}

/// A video opened for analysis: hands out readers of upright BGRA frames for any time range.
public final class VideoSource {
    public let size: CGSize          // upright decoded size
    public let naturalSize: CGSize   // upright full-resolution size
    public let duration: Double
    let minStep: Double
    fileprivate let asset: AVURLAsset, track: AVAssetTrack, composition: AVVideoComposition

    public init(url: URL, options: AnalyzerOptions = AnalyzerOptions()) async throws {
        asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ChoreoError.noVideoTrack
        }
        self.track = track
        let (natural, transform, fps, range) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        naturalSize = CGSize(width: abs(box.width), height: abs(box.height))
        duration = range.end.seconds
        let k = min(1, options.maxSide / max(naturalSize.width, naturalSize.height))
        func even(_ v: Double) -> Double { max(2, (v * k / 2).rounded() * 2) }
        size = CGSize(width: even(naturalSize.width), height: even(naturalSize.height))

        // The composition does rotation + downscale on the GPU and resamples to a steady rate.
        let composition = AVMutableVideoComposition()
        composition.renderSize = size
        let rate = min(options.maxFPS, fps > 0 ? Double(fps) : options.maxFPS)
        composition.frameDuration = CMTime(seconds: 1 / rate, preferredTimescale: 60000)
        let instruction = AVMutableVideoCompositionInstruction()
        // Must span the whole asset (audio can outlast video) or AVFoundation rejects it.
        let assetEnd = try await asset.load(.duration)
        instruction.timeRange = CMTimeRange(start: .zero, end: CMTimeMaximum(range.end, assetEnd))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let fix = transform
            .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            .concatenating(CGAffineTransform(
                scaleX: size.width / naturalSize.width, y: size.height / naturalSize.height))
        layer.setTransform(fix, at: .zero)
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]
        // Tone-map HDR phone footage to SDR so the model sees normal-looking pixels.
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        self.composition = composition
        minStep = 0.5 / rate
    }

    /// Frames with `start <= t < end`; the whole video by default.
    public func reader(from start: Double = 0, to end: Double = .infinity) throws -> VideoFrameReader {
        try VideoFrameReader(asset: asset, track: track, composition: composition, minStep: minStep, start: start, end: end)
    }
}

/// Sequentially decodes upright BGRA frames.
public final class VideoFrameReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderVideoCompositionOutput
    private let minStep: Double, start: Double, end: Double
    private var lastT = -Double.infinity

    public convenience init(url: URL, options: AnalyzerOptions = AnalyzerOptions()) async throws {
        let s = try await VideoSource(url: url, options: options)
        try self.init(asset: s.asset, track: s.track, composition: s.composition, minStep: s.minStep, start: 0, end: .infinity)
    }

    fileprivate init(asset: AVAsset, track: AVAssetTrack, composition: AVVideoComposition,
                     minStep: Double, start: Double, end: Double) throws {
        (self.minStep, self.start, self.end) = (minStep, start, end)
        reader = try AVAssetReader(asset: asset)
        if start > 0 || end < .infinity {
            let from = CMTime(seconds: start, preferredTimescale: 60000)
            reader.timeRange = CMTimeRange(start: from, end: end < .infinity
                ? CMTime(seconds: end, preferredTimescale: 60000) : .positiveInfinity)
        }
        output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [track],
            videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ChoreoError.unreadable("unsupported format") }
        reader.add(output)
        guard reader.startReading() else {
            throw ChoreoError.unreadable(reader.error?.localizedDescription ?? "unknown")
        }
    }

    /// nil at the end of the video.
    public func next() throws -> (CVPixelBuffer, Double)? {
        while let sample = output.copyNextSampleBuffer() {
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard t >= start - 1e-4, t < end - 1e-4, t - lastT >= minStep, let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            lastT = t
            return (pb, t)
        }
        if reader.status == .failed {
            throw ChoreoError.unreadable(reader.error?.localizedDescription ?? "decode failed")
        }
        return nil
    }

    public func cancel() { reader.cancelReading() }
}

/// One frame as it's tracked. `image` belongs to the video decoder: copy it, don't keep it.
public struct AnalyzedFrame {
    public var image: CVPixelBuffer, pose: DancerPose?
    public var time: Double, duration: Double
    /// How much of the video is done, 0...1. Frames don't arrive in order.
    public var progress: Double
}

public final class VideoAnalyzer: @unchecked Sendable {
    private let tracker: DancerTracker
    private let finder: PersonFinder
    private let queue: DispatchQueue?

    /// `queue`: where every use of the tracker and finder runs, if they're shared.
    public init(tracker: DancerTracker, finder: PersonFinder, queue: DispatchQueue? = nil) {
        (self.tracker, self.finder, self.queue) = (tracker, finder, queue)
    }

    private func exclusive<T>(_ body: () throws -> T) rethrows -> T { try queue?.sync(execute: body) ?? body() }

    /// Everyone in the video at a dozen moments, with the central dancer suggested.
    public func suggest(url: URL, options: AnalyzerOptions = AnalyzerOptions()) async throws -> DancerSuggestions {
        let source = try await VideoSource(url: url, options: options)
        return await DancerPicker.suggest(
            url: url, duration: source.duration, maxSide: options.maxSide, finder: finder, on: queue)
    }

    /// Follows one dancer through the whole video: `choice`, or the suggested one if nil.
    /// Starts where they were chosen and works outwards in both directions, so the person
    /// tapped is the person tracked.
    public func analyze(
        url: URL, options: AnalyzerOptions = AnalyzerOptions(), choice: DancerChoice? = nil,
        progress: ((AnalyzedFrame) -> Void)? = nil
    ) async throws -> PoseTrack {
        let source = try await VideoSource(url: url, options: options)
        var chosen = choice
        if chosen == nil { chosen = try await suggest(url: url, options: options).choice }
        let pivot = min(max(chosen?.time ?? 0, 0), max(source.duration - 0.2, 0))
        let box = chosen.map {
            CGRect(x: $0.box.minX * source.size.width, y: $0.box.minY * source.size.height,
                   width: $0.box.width * source.size.width, height: $0.box.height * source.size.height)
        }

        let frames = FrameQueue(limit: 4)
        let decode = Thread {
            do {
                let forward = try source.reader(from: pivot)
                var starts = true
                while !frames.isCancelled, let f = try forward.next() {
                    frames.push(.init(image: f.0, t: f.1, starts: starts)); starts = false
                }
                // Backwards: decode short runs forwards, hand them over last frame first.
                // Copied so a long run never holds on to the decoder's own small set of buffers.
                let copies = FrameCopier()
                var end = pivot
                starts = true
                while end > 0.01, !frames.isCancelled {
                    let begin = max(0, end - 0.5)
                    let part = try source.reader(from: begin, to: end)
                    var run: [(CVPixelBuffer, Double)] = []
                    while let f = try part.next(), let own = copies.copy(f.0) { run.append((own, f.1)) }
                    for f in run.reversed() { frames.push(.init(image: f.0, t: f.1, starts: starts)); starts = false }
                    end = begin
                }
                frames.finish(nil)
            } catch { frames.finish(error) }
        }
        decode.qualityOfService = .userInitiated
        decode.start()
        defer { frames.cancel() }

        var samples: [PoseTrack.Sample] = []
        while let f = try frames.pop() {
            try Task.checkCancellation()
            let pose = try autoreleasepool {
                try exclusive { () -> DancerPose? in
                    if f.starts {
                        if let box { tracker.seed(box: box, in: f.image) } else { tracker.reset() }
                    }
                    return try tracker.process(f.image)
                }
            }
            samples.append(.init(t: f.t, p: pose?.points ?? [], c: pose?.confidence ?? []))
            let done = f.t >= pivot ? f.t - pivot : source.duration - f.t
            progress?(AnalyzedFrame(image: f.image, pose: pose, time: f.t, duration: source.duration,
                                    progress: min(done / max(source.duration, 0.01), 1)))
        }
        samples.sort { $0.t < $1.t }
        var last = -Double.infinity
        samples = samples.filter { s in
            guard s.t - last >= source.minStep else { return false }
            last = s.t; return true
        }
        let track = PoseTrack(
            width: source.size.width, height: source.size.height, duration: source.duration, samples: samples)
        guard track.coverage > 0.2 else { throw ChoreoError.noDancer }
        return track
    }
}

/// Copies BGRA frames into recycled buffers of its own.
private final class FrameCopier {
    private var pool: CVPixelBufferPool?

    func copy(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let h = CVPixelBufferGetHeight(src)
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: CVPixelBufferGetWidth(src), kCVPixelBufferHeightKey: h,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true,
            ] as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let dst = made else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly); CVPixelBufferLockBaseAddress(dst, [])
        defer { CVPixelBufferUnlockBaseAddress(dst, []); CVPixelBufferUnlockBaseAddress(src, .readOnly) }
        guard let a = CVPixelBufferGetBaseAddress(src), let b = CVPixelBufferGetBaseAddress(dst) else { return nil }
        let ra = CVPixelBufferGetBytesPerRow(src), rb = CVPixelBufferGetBytesPerRow(dst)
        if ra == rb { memcpy(b, a, ra * h) } else { for y in 0..<h { memcpy(b + y * rb, a + y * ra, min(ra, rb)) } }
        return dst
    }
}

/// Bounded blocking hand-off between the decode thread and inference.
private final class FrameQueue: @unchecked Sendable {
    /// `starts`: tracking (re)starts from the chosen dancer here.
    struct Item { var image: CVPixelBuffer, t: Double, starts: Bool }
    private let cond = NSCondition()
    private var items: [Item] = []
    private var done = false, cancelled = false
    private var error: Error?
    private let limit: Int
    init(limit: Int) { self.limit = limit }

    var isCancelled: Bool { cond.lock(); defer { cond.unlock() }; return cancelled }
    func push(_ f: Item) {
        cond.lock(); defer { cond.unlock() }
        while items.count >= limit, !cancelled { cond.wait() }
        items.append(f); cond.broadcast()
    }
    func finish(_ e: Error?) { cond.lock(); done = true; error = e; cond.broadcast(); cond.unlock() }
    func cancel() { cond.lock(); cancelled = true; items = []; cond.broadcast(); cond.unlock() }
    func pop() throws -> Item? {
        cond.lock(); defer { cond.unlock() }
        while items.isEmpty, !done, !cancelled { cond.wait() }
        if !items.isEmpty { let f = items.removeFirst(); cond.broadcast(); return f }
        if let error { throw error }
        return nil
    }
}
