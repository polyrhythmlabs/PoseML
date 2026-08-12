// The camera -> pipeline -> recorder wiring, and the only place that knows which queue
// anything runs on.
//
// Per frame, on the camera queue: hand the buffer to the writer (cheap, hardware-encoded),
// then hand it to inference *only if the previous frame has finished*. Inference is the
// slow stage, so it samples the stream rather than gating it — the video stays smooth at
// 30 fps and the pose track is as dense as the model can manage. Each sample remembers the
// timeline slot its frame occupied, which is what lets review line the two rates back up.
//
// The pipeline object itself is single-threaded by contract (it carries tracking state),
// which the serial inference queue plus the one-in-flight rule guarantee.

import AVFoundation
import CoreVideo
import Foundation
import PoseMLKit

/// Everything the live overlay needs from one processed frame.
struct OverlayState {
    var points: [CGPoint]  // 33 landmarks, frame-pixel coords
    var visibility: [Double]
    var frameSize: CGSize
    var poseFlag: Double
    var latencyMs: Double
    var fps: Double
    var ranDetector: Bool
}

/// `@unchecked Sendable`: every stored property is confined to exactly one queue (marked
/// below), which the compiler can't see but the frame path depends on.
final class CaptureEngine: @unchecked Sendable {
    private let camera = LabCamera()
    private let inferenceQueue = DispatchQueue(label: "poseml.lab.inference", qos: .userInitiated)

    // Inference-queue state.
    private var pipeline: PosePipeline?
    private var smoothedFPS: Double = 0
    private var lastFrameTime: CFAbsoluteTime = 0
    private var lastHadPose = false

    // Camera-queue state.
    private var recorder: TakeRecorder?
    private var pendingStart: URL?
    private var inferenceBusy = false
    private var tickCounter = 0

    /// Callbacks are delivered on the main actor.
    var onOverlay: ((OverlayState?) -> Void)?
    var onError: ((String) -> Void)?
    var onRecordingTick: ((Double, Int) -> Void)?

    var session: AVCaptureSession { camera.session }
    var cameraPosition: AVCaptureDevice.Position { camera.position }

    // MARK: - Lifecycle

    /// Loads the models and starts the preview. Throws if the camera is denied or the
    /// bundled models are missing — both are setup mistakes worth surfacing verbatim.
    func start() async throws {
        guard await Self.requestCameraAccess() else {
            throw LabError.message("Camera access denied — enable it in Settings.")
        }
        // Safe to assign directly: no frame can reach the inference queue until the
        // handler below is installed, and that dispatch establishes visibility.
        pipeline = try Self.loadPipeline()
        camera.frameHandler = { [weak self] sampleBuffer in
            self?.handle(sampleBuffer)
        }
        camera.configurationFailed = { [weak self] message in
            self?.report(message)
        }
        // Delivered on the camera queue, the same queue that owns `recorder`.
        camera.frameDropped = { [weak self] reason in
            self?.recorder?.noteCaptureDrop(reason: reason)
        }
        camera.start()
    }

    /// Re-run the session after the capture screen was backgrounded by a tab switch.
    func resume() {
        camera.resume()
    }

    func stop() {
        camera.stop()
    }

    func flipCamera(completion: @escaping () -> Void) {
        camera.flip { [weak self] in
            // A new camera is a new scene: drop the track so the next frame re-detects
            // instead of chasing an ROI from the other lens.
            self?.inferenceQueue.async { self?.pipeline?.reset() }
            DispatchQueue.main.async(execute: completion)
        }
    }

    // MARK: - Recording

    /// Arms recording. The writer is created on the next frame, from that frame's actual
    /// dimensions and presentation time.
    func startRecording(to url: URL) {
        camera.queue.async { [weak self] in
            guard let self, recorder == nil else { return }
            pendingStart = url
        }
    }

    /// Stops, drains any in-flight inference so its sample isn't lost, and returns the
    /// finished take. nil if nothing was recording.
    func stopRecording() async -> TakeRecorder.Finished? {
        let recorder: TakeRecorder? = await withCheckedContinuation { continuation in
            camera.queue.async { [weak self] in
                let current = self?.recorder
                self?.recorder = nil
                self?.pendingStart = nil
                continuation.resume(returning: current)
            }
        }
        guard let recorder else { return nil }
        // The inference queue is serial and no new work can be queued for this recorder
        // (the camera queue has already let go of it), so a round trip through the queue
        // means every frame still in the pipeline has filed its sample.
        await withCheckedContinuation { continuation in
            inferenceQueue.async { continuation.resume() }
        }
        return await recorder.finish()
    }

    /// Recorded with every take so a result can be tied back to the configuration that
    /// produced it — the point of the lab app is comparing across model builds.
    var pipelineInfo: PipelineInfo {
        let config = PosePipeline.Config()
        return PipelineInfo(
            detectorModel: "pose_detection",
            landmarkModel: "pose_landmark_full",
            computeUnits: "all",
            roiScale: config.roiScale,
            minTrackingConfidence: config.minTrackingConfidence,
            cameraPosition: camera.position == .front ? "front" : "back")
    }

    // MARK: - Frame path

    /// Camera queue. Must stay cheap: everything expensive is dispatched away.
    private func handle(_ sampleBuffer: CMSampleBuffer) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if let url = pendingStart {
            pendingStart = nil
            do {
                recorder = try TakeRecorder(
                    url: url,
                    width: CVPixelBufferGetWidth(buffer),
                    height: CVPixelBufferGetHeight(buffer),
                    startPTS: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            } catch {
                report("Couldn't start recording: \(error.localizedDescription)")
            }
        }

        var slot: TakeRecorder.Slot?
        if let recorder {
            slot = recorder.append(sampleBuffer)
            tickCounter += 1
            if tickCounter % 5 == 0 {
                let (elapsed, samples) = (recorder.elapsed, recorder.sampleCount)
                DispatchQueue.main.async { [weak self] in
                    self?.onRecordingTick?(elapsed, samples)
                }
            }
        }

        // One frame in flight at a time. Anything arriving while the model is busy is
        // shown in the video but never inferred — that gap is exactly what `frameIndex`
        // records.
        guard !inferenceBusy else { return }
        inferenceBusy = true
        let target = recorder
        inferenceQueue.async { [weak self] in
            guard let self else { return }
            infer(buffer, slot: slot, recorder: target)
            camera.queue.async { [weak self] in self?.inferenceBusy = false }
        }
    }

    /// Inference queue.
    private func infer(_ buffer: CVPixelBuffer, slot: TakeRecorder.Slot?, recorder: TakeRecorder?) {
        guard let pipeline else { return }
        let start = CFAbsoluteTimeGetCurrent()
        var result: PoseResult?
        var failure: String?
        do {
            result = try pipeline.process(buffer)
        } catch {
            // A throw is a real inference failure (bad model, ANE fault) — not the same
            // thing as "no pose in frame", and it shouldn't be recorded as one.
            failure = "Inference failed: \(error)"
        }
        let now = CFAbsoluteTimeGetCurrent()
        let latencyMs = (now - start) * 1000

        if lastFrameTime > 0 {
            let instant = 1.0 / max(now - lastFrameTime, 1e-6)
            smoothedFPS = smoothedFPS == 0 ? instant : 0.9 * smoothedFPS + 0.1 * instant
        }
        lastFrameTime = now

        if let failure {
            report(failure)
            return
        }

        if let slot, let recorder {
            recorder.record(
                PoseSample(
                    t: slot.t, frameIndex: slot.frameIndex, inferenceMs: latencyMs,
                    pose: result.map(PoseRecord.init)))
        }

        // Publish pose frames, plus the single frame where the pose disappears so the
        // overlay clears; skip the steady-state empty frames.
        let changed = result != nil || lastHadPose
        lastHadPose = result != nil
        guard changed else { return }
        let overlay = result.map { pose in
            OverlayState(
                points: pose.landmarks.imageXY.map { CGPoint(x: $0.x, y: $0.y) },
                visibility: pose.landmarks.visibility,
                frameSize: CGSize(
                    width: CVPixelBufferGetWidth(buffer),
                    height: CVPixelBufferGetHeight(buffer)),
                poseFlag: pose.poseFlag,
                latencyMs: latencyMs,
                fps: smoothedFPS,
                ranDetector: pose.ranDetector)
        }
        DispatchQueue.main.async { [weak self] in self?.onOverlay?(overlay) }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
    }

    // MARK: - Setup helpers

    private static func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    private static func loadPipeline() throws -> PosePipeline {
        // Xcode compiles the bundled .mlpackage sources into .mlmodelc resources.
        guard
            let detector = Bundle.main.url(forResource: "pose_detection", withExtension: "mlmodelc"),
            let landmark = Bundle.main.url(
                forResource: "pose_landmark_full", withExtension: "mlmodelc")
        else {
            throw LabError.message(
                "Compiled models missing from the bundle — run `make coreml` before building.")
        }
        return try PosePipeline(detectorURL: detector, landmarkURL: landmark)
    }
}

struct LabError: LocalizedError {
    var errorDescription: String?
    static func message(_ text: String) -> LabError { LabError(errorDescription: text) }
}
