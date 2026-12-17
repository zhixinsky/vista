// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import WebKit

struct WallpaperRefreshButton: View {
    @EnvironmentObject private var model: WorkshopModel
    @StateObject private var controller = RespringController()
    @State private var showing = false
    var compact = false

    var body: some View {
        Button { showing = true } label: {
            Label(compact ? "重启" : "重启 CarPlay", systemImage: "arrow.clockwise")
                .fixedSize(horizontal: true, vertical: false)
        }
        .disabled(!model.supportsCarPlaySystem || model.busy || controller.active)
        .accessibilityLabel("重启 CarPlay")
        .accessibilityIdentifier("wallpaper.refresh")
        .modifier(CarPlayRestartPrompt(isPresented: $showing, controller: controller))
    }
}

struct CarPlayRestartPrompt: ViewModifier {
    @EnvironmentObject private var model: WorkshopModel
    @Environment(\.scenePhase) private var phase
    @Binding var isPresented: Bool
    @ObservedObject var controller: RespringController
    var message = "应用新壁纸后，请重启 CarPlay 使其生效。重启时可能短暂黑屏。"
    var canRestart: () -> Bool = { true }

    func body(content: Content) -> some View {
        content.alert("重启 CarPlay", isPresented: $isPresented) {
            Button("取消", role: .cancel) {}
            Button("重启") {
                guard model.supportsCarPlaySystem, !model.busy, canRestart() else { return }
                controller.start()
            }
        } message: {
            Text(message)
        }
        .background {
            if controller.active, let webView = controller.webView {
                RespringSurface(webView: webView)
                    .frame(width: 280, height: 180)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onCompatibleChange(of: phase) { _, value in
            if value != .active, controller.active { controller.stop() }
        }
        .onDisappear {
            if controller.active { controller.stop() }
        }
    }
}

@MainActor
final class RespringController: ObservableObject {
    @Published private(set) var active = false
    private var timer: Task<Void, Never>?
    private(set) var webView: WKWebView?

    func start() {
        guard !active else { return }
        #if !targetEnvironment(simulator)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let preferences = WKWebpagePreferences()
        preferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences = preferences
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = true
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        webView = view
        active = true
        PendingCarPlayRecoveryRestart.restartRequested()
        view.loadHTMLString(RespringDocument.document, baseURL: nil)
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
            self?.stop()
        }
        #endif
    }

    func stop() {
        timer?.cancel(); timer = nil
        webView?.stopLoading()
        webView?.loadHTMLString("<html><body></body></html>", baseURL: nil)
        webView?.removeFromSuperview()
        webView = nil
        active = false
    }
}

private struct RespringSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        uiView.stopLoading()
        uiView.loadHTMLString("<html><body></body></html>", baseURL: nil)
    }
}
