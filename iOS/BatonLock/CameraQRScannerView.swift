import AVFoundation
import SwiftUI
import UIKit

/// Full-screen offline live QR scanner sheet for scanning one or more Baton Keys cards in a row.
struct CameraQRScannerSheet: View {
    @ObservedObject var model: UnlockModel
    @Environment(\.dismiss) private var dismiss

    @State private var torchOn = false
    @State private var cameraState: CameraPermissionState = .checking
    @State private var toast: (isError: Bool, text: String)?
    @State private var lastScannedRaw: String = ""
    @State private var lastScannedAt: Date = .distantPast
    @State private var isDismissing = false

    enum CameraPermissionState {
        case checking
        case authorized
        case denied
        case unavailable
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch cameraState {
            case .authorized:
                QRScannerRepresentable(torchOn: $torchOn) { code in
                    handleScannedCode(code)
                }
                .ignoresSafeArea()

                scannerOverlay

            case .checking:
                ProgressView("Starting camera…")
                    .tint(.white)
                    .foregroundStyle(.white)

            case .denied:
                permissionFallback(
                    icon: "camera.fill",
                    title: "Camera access needed",
                    body: "Allow camera access in Settings to scan Key QR codes offline, or import a Key PDF or photo instead.",
                    showSettings: true
                )

            case .unavailable:
                permissionFallback(
                    icon: "camera.metering.unknown",
                    title: "Camera unavailable",
                    body: "This device doesn’t have an active camera. You can still import Key PDFs, choose photos, or type a backup code.",
                    showSettings: false
                )
            }
        }
        .task {
            await resolveCameraPermission()
        }
    }

    private var scannerOverlay: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(.black.opacity(0.55)))
                }
                .accessibilityLabel("Close scanner")

                Spacer()

                // Live share progress pill
                HStack(spacing: 6) {
                    Image(systemName: "key.horizontal.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Heirloom.emeraldGlow)
                    if model.sharesNeeded > 0 {
                        Text("\(model.sharesHave) of \(model.sharesNeeded) shares")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    } else {
                        Text("Point at a Key QR")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(.black.opacity(0.65)))
                .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))

                Spacer()

                Button {
                    torchOn.toggle()
                } label: {
                    Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(torchOn ? Heirloom.brassLight : .white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(.black.opacity(0.55)))
                }
                .accessibilityLabel(torchOn ? "Turn flashlight off" : "Turn flashlight on")
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            Spacer()

            // Reticle
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Heirloom.emeraldGlow.opacity(0.92), lineWidth: 2.5)
                    .frame(width: 252, height: 252)
                    .shadow(color: .black.opacity(0.45), radius: 12)
            }

            Spacer()

            // Toast / guidance footer
            VStack(spacing: 10) {
                if let toast {
                    HStack(spacing: 8) {
                        Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(toast.isError ? Color(red: 1, green: 0.55, blue: 0.55) : Heirloom.emeraldGlow)
                        Text(toast.text)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.black.opacity(0.78)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(toast.isError ? Color.red.opacity(0.45) : Heirloom.emeraldGlow.opacity(0.45), lineWidth: 1)
                    )
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                Text("Hold each recovery key card in the frame. Scanning stays 100% offline.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .padding(.bottom, 34)
        }
        .animation(.easeOut(duration: 0.2), value: toast?.text)
    }

    private func permissionFallback(icon: String, title: String, body: String, showSettings: Bool) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Heirloom.emeraldGlow)
            Text(title)
                .font(Heirloom.serif(24, weight: .medium))
                .foregroundStyle(.white)
            Text(body)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            HStack(spacing: 12) {
                if showSettings, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") {
                        UIApplication.shared.open(settingsURL)
                    }
                    .buttonStyle(EmeraldPillButtonStyle())
                }
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(VellumPillButtonStyle())
            }
            .padding(.top, 8)
        }
        .padding(24)
    }

    private func resolveCameraPermission() async {
        guard AVCaptureDevice.default(for: .video) != nil else {
            cameraState = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraState = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraState = granted ? .authorized : .denied
        default:
            cameraState = .denied
        }
    }

    private func handleScannedCode(_ raw: String) {
        guard !isDismissing else { return }
        let now = Date()
        if raw == lastScannedRaw && now.timeIntervalSince(lastScannedAt) < 2.2 {
            return
        }
        lastScannedRaw = raw
        lastScannedAt = now

        let outcome = model.ingestPayload(raw, sourceLabel: "Camera QR")
        switch outcome {
        case .added:
            isDismissing = true
            dismiss()
        case .duplicate:
            toast = (false, "Already scanned — point at a different trustee’s key.")
        case .error(let msg):
            toast = (true, msg)
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    @Binding var torchOn: Bool
    let onCode: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onCode = onCode
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {
        uiViewController.setTorch(torchOn)
    }
}

private final class CaptureController: NSObject, @unchecked Sendable, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.batonkeys.BatonLock.camera")
    private var isConfigured = false
    private let onCode: @Sendable (String) -> Void

    init(onCode: @escaping @Sendable (String) -> Void) {
        self.onCode = onCode
        super.init()
    }

    func configureAndStart() {
        queue.async {
            if !self.isConfigured {
                self.isConfigured = true
                self.session.beginConfiguration()
                if let device = AVCaptureDevice.default(for: .video),
                   let input = try? AVCaptureDeviceInput(device: device),
                   self.session.canAddInput(input) {
                    self.session.addInput(input)
                    let output = AVCaptureMetadataOutput()
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                        output.setMetadataObjectsDelegate(self, queue: self.queue)
                        if output.availableMetadataObjectTypes.contains(.qr) {
                            output.metadataObjectTypes = [.qr]
                        }
                    }
                }
                self.session.commitConfiguration()
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async {
            self.setTorchLocked(false)
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func setTorch(_ on: Bool) {
        queue.async {
            self.setTorchLocked(on)
        }
    }

    private func setTorchLocked(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        try? device.lockForConfiguration()
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              readable.type == .qr,
              let value = readable.stringValue,
              !value.isEmpty else {
            return
        }
        onCode(value)
    }
}

private final class QRScannerViewController: UIViewController {
    var onCode: (@MainActor (String) -> Void)?

    private var controller: CaptureController?
    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let capture = CaptureController { [weak self] value in
            Task { @MainActor [weak self] in
                self?.onCode?(value)
            }
        }
        controller = capture

        let preview = AVCaptureVideoPreviewLayer(session: capture.session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        controller?.configureAndStart()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        controller?.stop()
    }

    func setTorch(_ on: Bool) {
        controller?.setTorch(on)
    }
}
