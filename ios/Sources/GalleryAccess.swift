import CryptoKit
import Foundation

enum GalleryAccess {
    private static let session = URLSession(configuration: .ephemeral, delegate: GalleryRedirectPolicy(), delegateQueue: nil)
    private static let productKeys = ProductKeys()
    /// 与服务器 CARVISTA_IOS_GALLERY_KEY 保持一致（默认值）；用于挡住随手调用接口的脚本。
    private static let clientIdentifier = "carvista-ios-gallery-v1"

    static func protects(_ url: URL) -> Bool {
        let path = url.path
        return ["/v1/gallery/categories", "/v1/catalog", "/v1/media", "/v1/car-wallpaper/gallery"]
            .contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, protects(url) else { return try await URLSession.shared.data(for: request) }
        try validateOrigin(url)
        var catalogRequest = request
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            catalogRequest.setValue(version, forHTTPHeaderField: "X-CarVista-iOS-Version")
        }
        catalogRequest.cachePolicy = .reloadIgnoringLocalCacheData
        let result = try await session.data(for: catalogRequest)
        if (result.1 as? HTTPURLResponse)?.statusCode == 429 {
            throw NSError(domain: "GalleryAccess", code: 429,
                          userInfo: [NSLocalizedDescriptionKey: "图库请求过多，请稍后重试。"])
        }
        return result
    }

    static func carProduct(id: String, cadillac: Bool) async throws -> Data {
        let key = try await productKeys.installationKey()
        let publicKey = base64URL(key.publicKey.x963Representation)
        let screen = cadillac ? "cadillac" : "buick"
        let base = ServiceGate.join("v1/car-wallpaper/gallery").appendingPathComponent(id)
        let challenge = try await post(base.appendingPathComponent("product-challenge"),
                                       fields: ["screen": screen, "key": publicKey])
        let nonce = try JSONDecoder().decode(Challenge.self, from: challenge).nonce
        let message = Data(["carvista-product-v1", id, screen, nonce].joined(separator: "\n").utf8)
        let signature = try key.signature(for: message)
        return try await post(base.appendingPathComponent("product"), fields: [
            "nonce": nonce, "key": publicKey, "signature": base64URL(signature.derRepresentation)
        ])
    }

    private struct Challenge: Decodable { let nonce: String }

    private static func post(_ url: URL, fields: [String: String]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 40)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(clientIdentifier, forHTTPHeaderField: "X-CarVista-Client")
        if let authorization = await ServiceClient.shared.authorizationHeader() {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(fields)
        let (bytes, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return bytes
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func validateOrigin(_ url: URL) throws {
        let base = ServiceGate.baseURL
        guard url.scheme == "https", base.scheme == "https", url.host == base.host,
              (url.port ?? 443) == (base.port ?? 443), url.user == nil, url.password == nil else {
            throw URLError(.secureConnectionFailed)
        }
    }

    private actor ProductKeys {
        func installationKey() throws -> P256.Signing.PrivateKey {
            let account = "car_product_key:" + ServiceGate.baseURL.absoluteString
            if let stored = KeychainStore.read(account), let bytes = Data(base64Encoded: stored) {
                return try P256.Signing.PrivateKey(rawRepresentation: bytes)
            }
            let key = P256.Signing.PrivateKey()
            let encoded = key.rawRepresentation.base64EncodedString()
            KeychainStore.write(account, encoded, thisDeviceOnly: true)
            guard KeychainStore.read(account) == encoded else { throw URLError(.cannotWriteToFile) }
            return key
        }
    }
}

private final class GalleryRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
