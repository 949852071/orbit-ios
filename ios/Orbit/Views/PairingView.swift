import SwiftUI
import AVFoundation

@MainActor
struct PairingView: View {
    @EnvironmentObject private var store: MachineStore
    @Environment(\.dismiss) private var dismiss
    @State private var link: String
    @State private var error: String?
    @State private var scanning = false

    init(prefill: String?) {
        _link = State(initialValue: prefill ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { scanning = true } label: {
                        Label("扫描电脑上的二维码", systemImage: "qrcode.viewfinder")
                    }
                } footer: {
                    Text("在电脑上运行 orbit-bridge 后，终端里会出现二维码。")
                }
                Section("或者粘贴配对链接") {
                    TextField("orbit://pair?h=…", text: $link, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.footnote, design: .monospaced))
                    Button("从剪贴板粘贴") {
                        if let s = UIPasteboard.general.string { link = s }
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Text("配对链接里带着密钥，谁拿到它谁就能控制你电脑上的代理。只在自己的设备之间传，别发到聊天群里。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .orbitScreen()
            .navigationTitle("添加电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("配对") { pair(link) }.disabled(link.isEmpty)
                }
            }
            .sheet(isPresented: $scanning) {
                QRScannerSheet { code in
                    scanning = false
                    link = code
                    pair(code)
                }
            }
        }
    }

    private func pair(_ text: String) {
        do {
            let info = try PairingInfo.parse(text)
            store.add(info)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
struct QRScannerSheet: View {
    var onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera: CameraAccess = .checking

    enum CameraAccess { case checking, granted, denied }

    var body: some View {
        NavigationStack {
            ZStack {
                switch camera {
                case .checking:
                    ProgressView()
                case .denied:
                    ContentUnavailableView("没有相机权限", systemImage: "camera.fill",
                                           description: Text("请到 iOS 设置 → Orbit 打开相机，或者改用粘贴链接。"))
                case .granted:
                    QRScannerView(onCode: onCode).ignoresSafeArea()
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.9), lineWidth: 3)
                        .frame(width: 240, height: 240)
                }
            }
            .navigationTitle("扫描配对二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task {
                switch AVCaptureDevice.authorizationStatus(for: .video) {
                case .authorized: camera = .granted
                case .notDetermined: camera = await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
                default: camera = .denied
                }
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let vc = ScannerController()
        vc.onCode = onCode
        return vc
    }

    func updateUIViewController(_ vc: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var done = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            view.layer.addSublayer(layer)
            preview = layer
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { if !s.isRunning { s.startRunning() } }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { if s.isRunning { s.stopRunning() } }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !done,
                  let obj = objects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue, value.hasPrefix("orbit://") else { return }
            done = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCode?(value)
        }
    }
}
