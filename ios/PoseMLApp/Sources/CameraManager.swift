// AVCaptureSession -> upright BGRA CVPixelBuffers, delivered on a serial camera queue.
// alwaysDiscardsLateVideoFrames + synchronous inference in the delegate callback is the
// frame-dropping policy: while the pipeline chews on frame N, AVFoundation silently drops
// N+1..M and the next callback is always the freshest frame.
//
// Session configuration and start/stop all happen on the camera queue — AVCaptureSession
// setup can block for hundreds of milliseconds, so it must never run on the main thread.

import AVFoundation
import CoreVideo

enum CameraError: Error, LocalizedError {
    case noCameraAvailable
    case cannotAddInput
    case cannotAddOutput

    var errorDescription: String? {
        switch self {
        case .noCameraAvailable:
            return "No back camera is available on this device."
        case .cannotAddInput:
            return "The capture session refused the camera input."
        case .cannotAddOutput:
            return "The capture session refused the video output."
        }
    }
}

final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// AVFoundation rotation angle for portrait (0 = landscape-right). Both the delivered
    /// buffers and the preview layer are pinned to this, so the overlay's frame-pixel
    /// coordinates and what's on screen can't disagree.
    static let portraitRotationAngle: CGFloat = 90

    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "poseml.camera", qos: .userInteractive)
    private var isConfigured = false

    /// Called on the camera queue with an upright (portrait) BGRA buffer.
    var frameHandler: ((CVPixelBuffer) -> Void)?

    /// Configure (once) and start the session. `completion` runs on the camera queue and
    /// reports configuration failures — without it, a device with no usable camera just
    /// shows a black screen and no explanation.
    func start(completion: @escaping (Error?) -> Void) {
        queue.async { [self] in
            do {
                if !isConfigured {
                    try configure()
                    isConfigured = true
                }
                if !session.isRunning { session.startRunning() }
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    func stop() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    /// Camera queue only.
    private func configure() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .hd1280x720

        guard
            let device = AVCaptureDevice.default(
                .builtInWideAngleCamera, for: .video, position: .back)
        else { throw CameraError.noCameraAvailable }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
        session.addInput(input)

        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { throw CameraError.cannotAddOutput }
        session.addOutput(output)

        // Rotate buffers to portrait so pipeline coordinates match what's on screen.
        let angle = Self.portraitRotationAngle
        if let connection = output.connection(with: .video),
            connection.isVideoRotationAngleSupported(angle)
        {
            connection.videoRotationAngle = angle
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frameHandler?(pixelBuffer)
    }
}
