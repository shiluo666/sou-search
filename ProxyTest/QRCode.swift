import SwiftUI
import UIKit
import AVFoundation
import CoreImage
import PhotosUI

// MARK: - 二维码生成 / 识别

enum QRCodeUtil {
    /// 把文本生成二维码图片（白底黑码，方便扫）
    static func image(from string: String) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 从图片里识别二维码，返回全部内容（截图存相册也能导）
    static func decode(image: UIImage) -> [String] {
        guard let cg = image.cgImage else { return [] }
        let ci = CIImage(cgImage: cg)
        guard let detector = CIDetector(ofType: CIDetectorTypeQRCode,
                                        context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        else { return [] }
        let features = detector.features(in: ci)
        var results: [String] = []
        for f in features {
            if let qr = f as? CIQRCodeFeature, let msg = qr.messageString, !msg.isEmpty {
                results.append(msg)
            }
        }
        return results
    }
}

struct QRDisplayItem: Identifiable {
    var id = UUID()
    var title: String
    var content: String
}

// MARK: - 二维码展示页

struct QRDisplayView: View {
    @Environment(\.dismiss) private var dismiss
    var item: QRDisplayItem
    @State private var copied = false

    var body: some View {
        ZStack {
            FYBackground()
            VStack(spacing: 14) {
                HStack {
                    Button("关闭") { dismiss() }
                        .font(.system(size: 13))
                        .foregroundColor(FY.muted)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .fyGlassButton(cornerRadius: 16)
                        .buttonStyle(FYPressStyle())
                    Spacer()
                    Text("二维码").font(.system(size: 14, weight: .semibold)).foregroundColor(FY.text)
                    Spacer()
                    Text("关闭").font(.system(size: 13)).opacity(0)
                }

                Text(item.title)
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(FY.text)
                    .lineLimit(2).multilineTextAlignment(.center)

                if let img = QRCodeUtil.image(from: item.content) {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 240, height: 240)
                        .padding(16)
                        .background(Color.white)
                        .cornerRadius(20)
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
                } else {
                    Text("内容太长，生成不了二维码，复制链接分享吧")
                        .font(.system(size: 12))
                        .foregroundColor(FY.muted)
                        .padding(.vertical, 40)
                }

                Text(item.content)
                    .font(.system(size: 11))
                    .foregroundColor(FY.muted)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                Button {
                    UIPasteboard.general.string = item.content
                    copied = true
                } label: {
                    Text(copied ? "已复制" : "复制链接")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .fyGlassButton(cornerRadius: 20)
                        .foregroundColor(FY.accent)
                }

                Text("二维码里就是完整链接，别随便发给别人")
                    .font(.system(size: 11))
                    .foregroundColor(FY.muted)

                Spacer()
            }
            .padding(14)
        }
    }
}

// MARK: - 扫码

struct QRScannerView: View {
    @Environment(\.dismiss) private var dismiss
    var onScan: (String) -> Void
    @State private var authState: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var errorText = ""

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch authState {
            case .authorized:
                if errorText.isEmpty {
                    ScannerPreview(onScan: { code in
                        onScan(code)
                        dismiss()
                    }, onError: { msg in errorText = msg })
                    .ignoresSafeArea()
                    VStack {
                        HStack {
                            Button("取消") { dismiss() }
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16).padding(.vertical, 9)
                                .fyGlassButton(cornerRadius: 18)
                                .buttonStyle(FYPressStyle())
                            Spacer()
                        }
                        Spacer()
                        RoundedRectangle(cornerRadius: 20)
                            .stroke(Color.white.opacity(0.85), lineWidth: 2)
                            .frame(width: 240, height: 240)
                        Text("把节点或订阅二维码放进框里")
                            .font(.system(size: 12)).foregroundColor(.white)
                            .padding(.top, 14)
                        Spacer()
                    }
                    .padding(16)
                } else {
                    deniedView(title: "相机打不开", detail: errorText)
                }
            case .denied, .restricted:
                deniedView(title: "没有相机权限",
                           detail: "扫码需要用相机。去系统设置里给「扶摇Pro」打开相机权限，或者回上一页从相册选图识别。")
            default: // .notDetermined
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("正在请求相机权限…").font(.system(size: 12)).foregroundColor(.white)
                }
                .onAppear {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        DispatchQueue.main.async {
                            authState = granted ? .authorized : .denied
                        }
                    }
                }
            }
        }
    }

    private func deniedView(title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.slash")
                .font(.system(size: 22)).foregroundColor(.white)
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
            Text(detail)
                .font(.system(size: 12)).foregroundColor(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if authState == .denied || authState == .restricted {
                Button("去系统设置打开") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .fyGlassButton(cornerRadius: 20, tint: FY.accent, prominent: true)
                .buttonStyle(FYPressStyle())
            }
            Button("取消") { dismiss() }
                .font(.system(size: 13)).foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 16).padding(.vertical, 9)
                .fyGlassButton(cornerRadius: 18)
                .buttonStyle(FYPressStyle())
        }
        .padding(20)
    }
}

private struct ScannerPreview: UIViewControllerRepresentable {
    var onScan: (String) -> Void
    var onError: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let vc = ScannerViewController()
        vc.onScan = onScan
        vc.onError = onError
        return vc
    }
    func updateUIViewController(_ vc: ScannerViewController, context: Context) {}
}

private final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScan: ((String) -> Void)?
    var onError: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            DispatchQueue.main.async { [weak self] in
                self?.onError?("这台设备找不到可用的后置相机，可以回上一页从相册选图识别。")
            }
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            DispatchQueue.main.async { [weak self] in
                self?.onError?("相机不支持扫码，可以回上一页从相册选图识别。")
            }
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !finished,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue, !value.isEmpty else { return }
        finished = true
        session.stopRunning()
        onScan?(value)
    }
}

// MARK: - 相册选图识别按钮

struct PhotoQRButton: View {
    var onDecoded: ([String]) -> Void
    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $pickerItem, matching: .images) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 14))
                Text("相册识别").font(.system(size: 13, weight: .semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .fyGlassButton(cornerRadius: 20)
            .foregroundColor(FY.accent)
        }
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task {
                var codes: [String] = []
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    codes = QRCodeUtil.decode(image: img)
                }
                await MainActor.run {
                    pickerItem = nil
                    onDecoded(codes)
                }
            }
        }
    }
}
