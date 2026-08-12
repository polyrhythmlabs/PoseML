// AVCaptureSession -> upright BGRA sample buffers on one serial queue.
//
// The buffers are rotated to portrait on the connection, so the pixels the pipeline sees
// and the pixels written into the video file are the same pixels. That equality is what
// lets the reviewer draw landmarks straight onto a decoded video frame with no correction
// term — if the overlay lands on the body, the landmarks really are right.
//
// alwaysDiscardsLateVideoFrames stays on: the delegate is deliberately cheap (encode +
// dispatch, never inference), so nothing is late in practice, and if something ever does
// stall we drop frames instead of growing an unbounded backlog.

import AVFoundation
import CoreVideo

final class LabCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    /// Every frame lands here, in order. Recording and inference are both driven from it.
    let queue = DispatchQueue(label: "poseml.lab.camera", qos: .userInteractive)

    private let output = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    private(set) var position: AVCaptureDevice.Position = .back

    /// Called on `queue` with an upright BGRA sample buffer.
    var frameHandler: ((CMSampleBuffer) -> Void)?
    /// Called on `queue` when the session can't be built — no camera (simulator), a
    /// device the OS won't hand over, or an output it refuses. Silence here would look
    /// exactly like "the model found no pose", which is the wrong thing to debug.
    var configurationFailed: ((String) -> Void)?
    /// Called on `queue` with AVFoundation's reason string when a frame is discarded
    /// before delivery.
    var frameDropped: ((String) -> Void)?

    /// Configure and start, both on the camera queue — `beginConfiguration` and
    /// `startRunning` are slow enough to visibly hang the UI if run on the main thread.
    func start(position: AVCaptureDevice.Position = .back) {
        queue.async { [self] in
            configure(position: position)
            if !session.isRunning { session.startRunning() }
        }
    }

    /// Camera queue only.
    private func configure(position: AVCaptureDevice.Position) {
        self.position = position
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720

        if let existing = input {
            session.removeInput(existing)
            input = nil
        }
        guard let device = AVCaptureDevice.default(
            .builtInWideAngleCamera, for: .video, position: position)
        else {
            session.commitConfiguration()
            configurationFailed?("No \(position == .front ? "front" : "back") camera available.")
            return
        }
        do {
            let deviceInput = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(deviceInput) else {
                session.commitConfiguration()
                configurationFailed?("The capture session rejected the camera input.")
                return
            }
            session.addInput(deviceInput)
            input = deviceInput
            lockFrameRate(device)
        } catch {
            session.commitConfiguration()
            configurationFailed?("Couldn't open the camera: \(error.localizedDescription)")
            return
        }

        if !session.outputs.contains(output) {
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                configurationFailed?("The capture session rejected the video output.")
                return
            }
            session.addOutput(output)
        }

        if let connection = output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            // Mirror the front camera so the recording matches what the dancer saw.
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = position == .front
            }
        }
        session.commitConfiguration()
    }

    /// Pin capture to 30 fps so takes are comparable across lighting conditions — auto
    /// frame-rate would otherwise quietly drop to 15 fps indoors and skew every timing
    /// number in the take.
    private func lockFrameRate(_ device: AVCaptureDevice, fps: Double = 30) {
        guard let range = device.activeFormat.videoSupportedFrameRateRanges.first,
            range.minFrameRate <= fps, fps <= range.maxFrameRate,
            (try? device.lockForConfiguration()) != nil
        else { return }
        let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
        device.activeVideoMinFrameDuration = duration
        device.activeVideoMaxFrameDuration = duration
        device.unlockForConfiguration()
    }

    /// Restart an already-configured session (returning to the capture tab).
    func resume() {
        queue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    /// Swap the active camera. Callers must not be recording — the writer's dimensions and
    /// mirroring are fixed for the life of a take.
    func flip(completion: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            configure(position: position == .back ? .front : .back)
            if !session.isRunning { session.startRunning() }
            completion()
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        frameHandler?(sampleBuffer)
    }

    /// Frames AVFoundation discarded before they ever reached us. These never touch the
    /// writer, so without this callback a take that visibly stuttered could still report
    /// zero drops — the encoder was never the one that fell behind. The reason string
    /// distinguishes the cases that matter: `FrameWasLate` implicates whatever is
    /// competing for time on the camera queue, `OutOfBuffers` a pool we're holding too
    /// long, `Discontinuity` the session itself.
    func captureOutput(
        _ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let reason = CMGetAttachment(
            sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason,
            attachmentModeOut: nil) as? String
        frameDropped?(reason ?? "Unknown")
    }
}
