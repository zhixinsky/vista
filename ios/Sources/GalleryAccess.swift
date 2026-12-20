import Foundation
import SwiftUI

enum GalleryAccess {
    static let activated = Notification.Name("GalleryActivated")
    static let activationRequired = Notification.Name("GalleryActivationRequired")
    private static var account: String { "gallery_token:" + ServiceGate.baseURL.absoluteString }
    private static let session = URLSession(configuration: .ephemeral, delegate: GalleryRedirectPolicy(), delegateQueue: nil)

    static func protects(_ url: URL) -> Bool {
        let path = url.path
        return ["/v1/gallery/categories", "/v1/catalog", "/v1/media", "/v1/car-wallpaper/gallery"]
            .contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    static func data(for request: URLRequest, prompt: Bool = true) async throws -> (Data, URLResponse) {
        guard let url = request.url, protects(url) else {
            return try await URLSession.shared.data(for: request)
        }
        try validateOrigin(url)
        guard let token = KeychainStore.read(account) else {
            if !prompt { return try await session.data(for: request) }
            await notify()
            throw URLError(.userAuthenticationRequired)
        }
        var authorized = request
        authorized.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        authorized.cachePolicy = .reloadIgnoringLocalCacheData
        let result = try await session.data(for: authorized)
        if (result.1 as? HTTPURLResponse)?.statusCode == 401 {
            if KeychainStore.read(account) == token { KeychainStore.write(account, "") }
            if prompt { await notify() }
            else { return result }
            throw URLError(.userAuthenticationRequired)
        }
        if (result.1 as? HTTPURLResponse)?.statusCode == 429 {
            throw NSError(domain: "GalleryAccess", code: 429,
                          userInfo: [NSLocalizedDescriptionKey: "图库请求过多，请稍后重试。"])
        }
        return result
    }

    static func activate(_ code: String) async throws {
        let url = ServiceGate.join("v1/gallery/access")
        try validateOrigin(url)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": code.trimmingCharacters(in: .whitespacesAndNewlines)])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let issued = try? JSONDecoder().decode(ActivationResponse.self, from: data)
        else { throw URLError(.userAuthenticationRequired) }
        KeychainStore.write(account, issued.token, thisDeviceOnly: true)
        guard KeychainStore.read(account) == issued.token else { throw URLError(.cannotWriteToFile) }
    }

    private struct ActivationResponse: Decodable { let token: String }

    private static func validateOrigin(_ url: URL) throws {
        let base = ServiceGate.baseURL
        guard url.scheme == "https", base.scheme == "https", url.host == base.host,
              (url.port ?? 443) == (base.port ?? 443), url.user == nil, url.password == nil else {
            throw URLError(.secureConnectionFailed)
        }
    }

    @MainActor private static func notify() {
        NotificationCenter.default.post(name: activationRequired, object: nil)
    }
}

private final class GalleryRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GalleryActivationView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        CompatibleNavigation {
            Form {
                SecureField("图库激活码", text: $code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(busy ? "正在激活…" : "激活") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await GalleryAccess.activate(code)
                            dismiss()
                            NotificationCenter.default.post(name: GalleryAccess.activated, object: nil)
                        } catch {
                            self.error = "激活失败，请检查激活码和网络。"
                        }
                    }
                }
                .disabled(busy || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("图库授权")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
