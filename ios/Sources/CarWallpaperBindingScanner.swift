// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
import UIKit

enum CarWallpaperBindingQR {
    static func code(from value: String) -> String? {
        guard let url = URLComponents(string: value),
              url.scheme == "carvista", url.host == "bind-car",
              url.path.isEmpty, url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              let items = url.queryItems, items.count == 1, items[0].name == "code",
              let code = items[0].value,
              code.range(of: "^[A-HJ-NP-Z2-9]{8}$", options: .regularExpression) != nil else { return nil }
        return code
    }
}

struct CarWallpaperBindingScanner: UIViewControllerRepresentable {
    let completion: (String?) -> Void

    func makeUIViewController(context: Context) -> Host { Host(completion: completion) }
    func updateUIViewController(_ host: Host, context: Context) {}
    static func dismantleUIViewController(_ host: Host, coordinator: ()) { host.stopCamera() }

    final class Host: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "CarVista.binding-camera")
        private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
        private var configured = false
        private var visible = false
        private var completion: ((String?) -> Void)?

        init(completion: @escaping (String?) -> Void) {
            self.completion = completion
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { return nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview.frame = view.bounds
            guard let connection = preview.connection, connection.isVideoOrientationSupported else { return }
            switch view.window?.windowScene?.interfaceOrientation ?? .portrait {
            case .landscapeLeft: connection.videoOrientation = .landscapeLeft
            case .landscapeRight: connection.videoOrientation = .landscapeRight
            case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
            default: connection.videoOrientation = .portrait
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visible = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.visible else { return }
                    if granted { self.startCamera() }
                    else { self.finish(nil) }
                }
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            stopCamera()
        }

        func stopCamera() {
            visible = false
            queue.async { [session] in if session.isRunning { session.stopRunning() } }
        }

        private func startCamera() {
            queue.async { [weak self] in
                guard let self else { return }
                if !self.configured { self.configured = self.configure() }
                if self.configured {
                    if !self.session.isRunning { self.session.startRunning() }
                    DispatchQueue.main.async { self.view.setNeedsLayout() }
                } else {
                    DispatchQueue.main.async { self.finish(nil) }
                }
            }
        }

        private func configure() -> Bool {
            guard let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera) else { return false }
            let output = AVCaptureMetadataOutput()
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            guard session.canAddInput(input) else { return false }
            session.addInput(input)
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            return true
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            for object in metadataObjects {
                if let code = (object as? AVMetadataMachineReadableCodeObject)?.stringValue {
                    finish(code)
                    return
                }
            }
        }

        private func finish(_ value: String?) {
            guard visible, let completion else { return }
            self.completion = nil
            completion(value)
        }
    }
}
