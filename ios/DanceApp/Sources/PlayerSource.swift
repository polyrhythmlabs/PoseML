// Where the player's frames come from: the front camera, or (for testing without a person) a
// video file replayed in sync with the song.

import AVFoundation
import PoseMLKit
import UIKit

protocol PlayerSource: AnyObject {
    /// (frame, media time of the routine when it was captured, capture host time in seconds)
    var onFrame: ((CVPixelBuffer, Double, Double) -> Void)? { get set }
    /// Whether the player's view should be shown and scored as a mirror by default.
    var isCamera: Bool { get }
    func start(item: AVPlayerItem) async throws
    func stop()
}

final class CameraSource: NSObject, PlayerSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    let isCamera = true
    var onFrame: ((CVPixelBuffer, Double, Double) -> Void)?
    private let output = AVCaptureVideoDataOutput()
    private let queue: DispatchQueue
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservers: [NSKeyValueObservation] = []
    private var item: AVPlayerItem?

    /// Frames are delivered (and inferred) on `queue`; late frames are dropped, so the pose
    /// is always computed from the newest image.
    init(queue: DispatchQueue) { self.queue = queue }

    func start(item: AVPlayerItem) async throws {
        self.item = item
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw NSError(domain: "Dance", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Camera access is off. Turn it on in Settings to be scored."])
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        else {
            throw NSError(domain: "Dance", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No front camera is available on this device."])
        }
        self.device = device
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do { try configure(device); session.startRunning(); done.resume() }
                catch { done.resume(throwing: error) }
            }
        }
    }

    private func configure(_ device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.automaticallyConfiguresApplicationAudioSession = false
        session.sessionPreset = .inputPriority
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw NSError(domain: "Dance", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "The front camera is busy. Close other camera apps and try again."])
        }
        session.addInput(input)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)

        // 720p60, widest field of view available: people play in small rooms.
        let formats = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            // 8-bit formats only: 10-bit HDR would need a conversion on every frame.
            return d.height >= 720 && d.height <= 1080
                && f.formatDescription.mediaSubType.rawValue == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
        }
        func rank(_ f: AVCaptureDevice.Format) -> (Float, Int32) {
            (f.videoFieldOfView.rounded(), -CMVideoFormatDescriptionGetDimensions(f.formatDescription).height)
        }
        if let best = formats.max(by: { rank($0) < rank($1) }) {
            try device.lockForConfiguration()
            device.activeFormat = best
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
            // Let exposure drop to 30 fps in dim rooms instead of going noisy and dark.
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            device.unlockForConfiguration()
        }
        if let c = output.connection(with: .video), c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
    }

    /// Keep both the analysed frames and the preview upright as the phone turns.
    @MainActor func attach(preview: AVCaptureVideoPreviewLayer) {
        guard let device else { return }
        let r = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        rotation = r
        func rotate(_ c: AVCaptureConnection?, _ angle: CGFloat) {
            if let c, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        }
        // The preview follows the interface; the analysed frames follow gravity.
        rotationObservers = [
            r.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak preview] r, _ in
                rotate(preview?.connection, r.videoRotationAngleForHorizonLevelPreview)
            },
            r.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] r, _ in
                rotate(self?.output.connection(with: .video), r.videoRotationAngleForHorizonLevelCapture)
            },
        ]
    }

    func stop() {
        rotationObservers = []
        onFrame = nil
        queue.async { [session] in if session.isRunning { session.stopRunning() } }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput sample: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sample) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let clock = session.synchronizationClock ?? CMClockGetHostTimeClock()
        // What moment of the song was playing when the shutter fired — so processing time
        // never counts against the player.
        // (No timebase yet means the video is still loading; framing runs regardless.)
        let media = item?.timebase.map { CMSyncConvertTime(pts, from: clock, to: $0).seconds } ?? 0
        let host = CMSyncConvertTime(pts, from: clock, to: CMClockGetHostTimeClock()).seconds
        onFrame?(pb, media, host)
    }
}

/// Plays a video file as if it were the person in front of the camera.
final class FilePlayerSource: PlayerSource, @unchecked Sendable {
    let isCamera = false
    var onFrame: ((CVPixelBuffer, Double, Double) -> Void)?
    private let url: URL, offset: Double, queue: DispatchQueue
    private var running = true

    /// `offset`: routine time = file time + offset.
    init(url: URL, offset: Double, queue: DispatchQueue) {
        (self.url, self.offset, self.queue) = (url, offset, queue)
    }

    func start(item: AVPlayerItem) async throws {
        let reader = try await VideoSource(url: url).reader(from: max(0, item.currentTime().seconds - offset))
        let thread = Thread { [self] in
            guard var frame = try? reader.next() else { return }
            while running {
                let now = item.currentTime().seconds
                // Skip to the frame that is "live" now, as a camera would.
                while frame.1 + offset + 1.0 / 30 < now {
                    guard let n = try? reader.next() else { return }
                    frame = n
                }
                let f = frame
                queue.sync {
                    let playing = now > 0.01
                    self.onFrame?(f.0, playing ? f.1 + self.offset : now, CACurrentMediaTime())
                }
                Thread.sleep(forTimeInterval: 1.0 / 60)
            }
        }
        thread.start()
    }
    func stop() { running = false; onFrame = nil }
}
