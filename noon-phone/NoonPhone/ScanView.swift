import AVFoundation
import NoonPhoneKit
import SwiftUI

/// PH22: scans the Mac's pairing code with the plain camera API, which every iPhone and
/// iPad has (VisionKit's scanner needs a recent chip), and says why when it can't.
struct ScanView: View {
    let found: (PhoneLinkPairing) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var camera = Camera.asking
    @State private var words: String?

    private enum Camera { case asking, on, off, missing }

    var body: some View {
        NavigationStack {
            Group {
                switch camera {
                case .asking: Theme.background
                case .on:
                    CameraPreview(found: scanned, trouble: { words = $0 })
                        .overlay {
                            RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.8), lineWidth: 3)
                                .aspectRatio(1, contentMode: .fit).frame(maxWidth: 260).accessibilityHidden(true)
                        }
                        .ignoresSafeArea(edges: .bottom)
                case .off:
                    ContentUnavailableView {
                        Label("Noon can’t use the camera", systemImage: "camera.fill")
                    } description: {
                        Text("Turn on Camera for Noon in Settings. Or click Copy Link on your Mac, get the link to this device, and use Paste Pairing Link.")
                    } actions: {
                        Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                            .buttonStyle(.borderedProminent)
                    }
                case .missing:
                    ContentUnavailableView("No camera", systemImage: "camera.fill", description:
                        Text("This device has no camera Noon can use. Click Copy Link on your Mac, get the link to this device, and use Paste Pairing Link."))
                }
            }
            .safeAreaInset(edge: .bottom) {
                if camera == .on {
                    Text(words ?? "Point the camera at the code in Noon’s Settings on your Mac.")
                        .font(.callout).multilineTextAlignment(.center).padding(14)
                        .frame(maxWidth: .infinity).background(.ultraThinMaterial)
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Scan Code").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            guard AVCaptureDevice.default(for: .video) != nil else { camera = .missing; return }
            // Asks the first time; answers at once after that.
            camera = await AVCaptureDevice.requestAccess(for: .video) ? .on : .off
        }
    }

    /// True once it's a code to pair with; anything else is said, and scanning goes on.
    private func scanned(_ text: String) -> Bool {
        switch PairingCode(text: text) {
        case let .code(link): found(link); return true
        case let .problem(problem): words = problem; return false
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let found: (String) -> Bool
    /// What's wrong with the camera now; nil once it's right again.
    let trouble: (String?) -> Void

    func makeUIView(context: Context) -> PreviewView { PreviewView(found: found, trouble: trouble) }
    func updateUIView(_ view: PreviewView, context: Context) {}
    static func dismantleUIView(_ view: PreviewView, coordinator: ()) { view.stop() }

    final class PreviewView: UIView, AVCaptureMetadataOutputObjectsDelegate {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private let session = AVCaptureSession()
        /// Starting and stopping take a moment and block.
        private let queue = DispatchQueue(label: "dev.thenoonlight.noon.scanner")
        private let found: (String) -> Bool
        private let trouble: (String?) -> Void
        private var done = false
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var angle: NSKeyValueObservation?
        private var observers: [NSObjectProtocol] = []
        private static let unavailable = "The camera isn’t available right now. Close other apps that use it."

        init(found: @escaping (String) -> Bool, trouble: @escaping (String?) -> Void) {
            self.found = found; self.trouble = trouble
            super.init(frame: .zero)
            preview.videoGravity = .resizeAspectFill
            preview.session = session
            start()
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private func start() {
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else { return fail() }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return fail() }
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return fail() }
            output.metadataObjectTypes = [.qr]
            output.setMetadataObjectsDelegate(self, queue: .main)
            // On an iPad beside another app.
            if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
            keepLevel(camera)
            watch()
            queue.async { [session] in session.startRunning() }
        }

        private func fail() { DispatchQueue.main.async { [trouble] in trouble(Self.unavailable) } }

        private func keepLevel(_ camera: AVCaptureDevice) {
            let rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: preview)
            self.rotation = rotation
            angle = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] rotation, _ in
                let angle = rotation.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    guard let connection = self?.preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                    connection.videoRotationAngle = angle
                }
            }
        }

        /// A call, or another app beside this one, takes the camera and gives it back.
        private func watch() {
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
                    let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).flatMap(AVCaptureSession.InterruptionReason.init)
                    // Most iPads give no camera to an app that shares the screen.
                    self?.trouble(reason == .videoDeviceNotAvailableWithMultipleForegroundApps
                                  ? "Make Noon full screen to use the camera." : Self.unavailable)
                },
                center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
                    self?.trouble(nil)
                },
                center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in
                    // Not once the sheet closed.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                        guard let self, !self.done else { return }
                        self.queue.async { [session = self.session] in if !session.isRunning { session.startRunning() } }
                    }
                },
            ]
        }

        func stop() {
            done = true
            angle = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            queue.async { [session] in session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            for case let code as AVMetadataMachineReadableCodeObject in objects {
                guard !done, let text = code.stringValue else { continue }
                if found(text) { stop() }
            }
        }
    }
}
