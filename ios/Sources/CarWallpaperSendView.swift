// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision
import VisionKit

struct CarWallpaperSendView: View {
    private enum Slot: String, Identifiable {
        case single, light, dark
        var id: String { rawValue }
        var label: String {
            switch self {
            case .single: return "壁纸图片"
            case .light: return "浅色图片"
            case .dark: return "深色图片"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var session = ""
    @State private var dual = false
    @State private var scanning = false
    @State private var picker: Slot?
    @State private var selected: [Slot: NSItemProvider] = [:]
    @State private var busy = false
    @State private var sent = false
    @State private var sendingZIP = false
    @State private var filePicker = false
    @State private var zipFile: URL?
    @State private var message: String?
    private var slots: [Slot] { dual ? [.light, .dark] : [.single] }
    private var valid: Bool { !session.isEmpty && slots.allSatisfy { selected[$0] != nil } }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Button { openScanner() } label: { Label("扫描车机二维码", systemImage: "qrcode.viewfinder") }
                    if !session.isEmpty { Text("已连接车机 · \(code)") }
                } footer: {
                    Text("在车机「导入壁纸 → 从手机接收或制作」打开二维码。")
                }
                if !session.isEmpty {
                    Picker("发送方式", selection: $sendingZIP) {
                        Text("选图制作").tag(false)
                        Text("上传 ZIP").tag(true)
                    }.pickerStyle(.segmented)
                    if sent {
                        Text(sendingZIP ? "ZIP 已发送。请在车机预览并确认应用。"
                             : "已发送。回到车机查看预览并制作壁纸。")
                    } else if sendingZIP {
                        Button { filePicker = true } label: {
                            Label(zipFile?.lastPathComponent ?? "从文件选择 ZIP", systemImage: "doc.zipper")
                        }
                        Button(busy ? "正在上传…" : "发送 ZIP 到车机") { Task { await sendZIP() } }
                            .disabled(zipFile == nil || busy)
                    } else {
                    Picker("模式", selection: $dual) {
                        Text("单图").tag(false)
                        Text("浅色＋深色").tag(true)
                    }.pickerStyle(.segmented)
                    ForEach(slots) { slot in
                        Button { picker = slot } label: {
                            HStack {
                                Label(slot.label, systemImage: "photo")
                                Spacer()
                                Text(selected[slot] == nil ? "选择" : "已选择 · 更换").foregroundStyle(.secondary)
                            }
                        }
                    }
                        Button(busy ? "正在发送…" : "发送到车机") { Task { await send() } }
                            .disabled(!valid || busy)
                    }
                }
                if let message { Text(message).font(.footnote) }
            }
            .disabled(busy || sent)
            .navigationTitle("上传车机壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .fileImporter(isPresented: $filePicker, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let file): zipFile = file; message = nil
                case .failure(let error): message = error.localizedDescription
                }
            }
            .sheet(item: $picker) { slot in
                SeriesPhotoPicker(selectionLimit: 1) { items in
                    if let item = items.first { selected[slot] = item }
                    picker = nil
                }
            }
            .sheet(isPresented: $scanning) {
                if #available(iOS 16.0, *) {
                    CarWallpaperScanner { result in
                        scanning = false
                        if let result { handleQR(result) }
                        else { message = "相机暂不可用，或用手机相机打开上传网页。" }
                    }
                    .overlay(alignment: .topTrailing) {
                        Button("关闭") { scanning = false }
                            .padding().background(.regularMaterial, in: Capsule()).padding()
                    }
                }
            }
        }.navigationViewStyle(.stack)
    }

    private func openScanner() {
        if #available(iOS 16.0, *), DataScannerViewController.isSupported {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted && DataScannerViewController.isAvailable { scanning = true }
                    else { message = "相机暂不可用，或用手机相机打开上传网页。" }
                }
            }
        } else { message = "此设备请用手机相机扫二维码打开上传网页。" }
    }

    private func handleQR(_ value: String) {
        guard let url = URL(string: value), url.scheme == "https",
              url.host == ServiceGate.baseURL.host,
              url.path == "/car-wallpaper/upload" || url.path == "/car-wallpaper/upload/",
              let fragment = url.fragment,
              let args = URLComponents(string: "?" + fragment),
              let match = args.queryItems?.first(where: { $0.name == "code" })?.value,
              match.range(of: "^[A-HJ-NP-Z2-9]{8}$", options: .regularExpression) != nil,
              let qr = args.queryItems?.first(where: { $0.name == "upload" })?.value,
              qr.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
            message = "这不是 CarVista 的车机配对二维码。"
            return
        }
        Task { await claim(code: match, qr: qr) }
    }

    @MainActor private func claim(code: String, qr: String) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        let key = "car_wallpaper_session"
        let prefix = code + ":"
        let stored = KeychainStore.read(key) ?? ""
        let candidate: String
        if stored.hasPrefix(prefix) {
            candidate = String(stored.dropFirst(prefix.count))
        } else {
            candidate = (0..<32).map { _ in String(format: "%02x", Int(UInt8.random(in: .min ... .max))) }.joined()
            KeychainStore.write(key, prefix + candidate)
        }
        do {
            try await ServiceClient.shared.claimCarWallpaper(code: code, qr: qr, session: candidate)
            if self.code != code { selected = [:]; zipFile = nil }
            self.code = code
            session = candidate
        } catch { message = error.localizedDescription }
    }

    @MainActor private func sendZIP() async {
        guard let zipFile, !busy, !session.isEmpty else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await ServiceClient.shared.sendCarWallpaperZIP(code: code, session: session, file: zipFile)
            sent = true
        } catch { message = error.localizedDescription }
    }

    @MainActor private func send() async {
        guard valid && !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            var images: [(String, Data)] = []
            for slot in slots {
                guard let provider = selected[slot] else { throw CocoaError(.fileReadCorruptFile) }
                images.append((slot.rawValue, try await imageData(provider)))
            }
            try await ServiceClient.shared.sendCarWallpaper(code: code, session: session, images: images)
            sent = true
        } catch { message = error.localizedDescription }
    }

    private func imageData(_ provider: NSItemProvider) async throws -> Data {
        let raw: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile)) }
            }
        }
        guard let imageSource = CGImageSourceCreateWithData(raw as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let type = CGImageSourceGetType(imageSource) as String?
        if raw.count <= 20 * 1024 * 1024 && (type == UTType.png.identifier || type == UTType.jpeg.identifier) { return raw }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 6200,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.94) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return jpeg
    }
}

@available(iOS 16.0, *)
private struct CarWallpaperScanner: UIViewControllerRepresentable {
    let completion: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> Host {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, recognizesMultipleItems: false)
        scanner.delegate = context.coordinator
        return Host(scanner: scanner, failed: { context.coordinator.finish(nil) })
    }

    func updateUIViewController(_ host: Host, context: Context) {}

    final class Host: UIViewController {
        let scanner: DataScannerViewController
        let failed: () -> Void
        init(scanner: DataScannerViewController, failed: @escaping () -> Void) {
            self.scanner = scanner
            self.failed = failed
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { return nil }
        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            do { try scanner.startScanning() }
            catch { failed() }
        }
        override func viewWillDisappear(_ animated: Bool) {
            scanner.stopScanning()
            super.viewWillDisappear(animated)
        }
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private var completion: ((String?) -> Void)?
        init(_ completion: @escaping (String?) -> Void) { self.completion = completion }
        func finish(_ value: String?) {
            let callback = completion
            completion = nil
            callback?(value)
        }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let url = barcode.payloadStringValue {
                    scanner.stopScanning()
                    finish(url)
                    return
                }
            }
        }
    }
}
