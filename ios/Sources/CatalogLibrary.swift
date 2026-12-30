// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import SwiftUI
import UIKit

enum CatalogCollection: String {
    case builtin
    case buick
}

struct RemoteAsset: Codable, Equatable {
    let id: String
    let title: String
    let width: Int
    let height: Int
    let previewURL: URL
    let originalURL: URL?
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, width, height
        case previewURL = "preview_url"
        case originalURL = "original_url"
        case updatedAt = "updated_at"
    }
}

struct CatalogItem: Identifiable, Equatable {
    let id: String
    let title: String
    let remote: RemoteAsset
}

enum ServiceGate {
    static var enabled: Bool {
        if ProcessInfo.processInfo.arguments.contains("-CarVistaOfflineCatalog") { return false }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return false }
        return true
    }

    static var baseURL: URL {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-CarVistaAPIBase"), index + 1 < args.count, let url = URL(string: args[index + 1]) {
            return url
        }
        return URL(string: "https://carplayv2.dokor.cn")!
    }

    static func join(_ path: String) -> URL {
        path.split(separator: "/").reduce(baseURL) { url, part in
            url.appendingPathComponent(String(part))
        }
    }
}

struct CatalogLoad {
    var items: [CatalogItem]
    var note: String
}

enum CatalogLibrary {
    private struct Feed: Decodable { let items: [RemoteAsset] }
    private static let thumbnailRequests = ThumbnailRequests()

    private actor ThumbnailRequests {
        private var pending: [String: Task<URL, Error>] = [:]

        func file(_ url: URL, name: String, timeout: TimeInterval) async throws -> URL {
            if let task = pending[name] { return try await task.value }
            let task = Task { try await CatalogLibrary.cachedFile(url, name: name, timeout: timeout) }
            pending[name] = task
            defer { pending[name] = nil }
            return try await task.value
        }
    }

    static func initial(_ collection: CatalogCollection) -> CatalogLoad {
        if !ServiceGate.enabled { return CatalogLoad(items: [], note: "当前无法连接后台。") }
        let saved = cached(collection)
        return CatalogLoad(items: saved, note: saved.isEmpty ? "正在从后台获取壁纸…" : "")
    }

    static func refresh(_ collection: CatalogCollection) async -> CatalogLoad {
        if !ServiceGate.enabled { return CatalogLoad(items: [], note: "当前无法连接后台。") }
        if let remote = await fetch(collection) {
            store(remote, collection)
            let note = remote.isEmpty ? "后台暂时没有已发布的壁纸。" : ""
            return CatalogLoad(items: remote, note: note)
        }
        let saved = cached(collection)
        return CatalogLoad(items: saved, note: saved.isEmpty ? "无法连接后台，请检查网络。" : "")
    }

    static func thumbnail(_ item: CatalogItem, timeout: TimeInterval = 30) async -> UIImage? {
        let asset = item.remote
        guard let file = try? await thumbnailFile(asset, timeout: timeout) else { return nil }
        return UIImage(contentsOfFile: file.path)
    }

    static func prefetchThumbnails(_ assets: [RemoteAsset]) async {
        await withTaskGroup(of: Void.self) { group in
            for offset in 0..<min(2, assets.count) {
                group.addTask(priority: .utility) {
                    for index in stride(from: offset, to: assets.count, by: 2) {
                        guard !Task.isCancelled else { break }
                        _ = try? await thumbnailFile(assets[index], timeout: 12)
                    }
                }
            }
        }
    }

    private static func thumbnailFile(_ asset: RemoteAsset, timeout: TimeInterval) async throws -> URL {
        try Task.checkCancellation()
        let url = ServiceClient.publicURL(asset.previewURL)
        return try await thumbnailRequests.file(url, name: fileName("preview", asset, "jpg"), timeout: timeout)
    }

    static func originalData(_ item: CatalogItem) async throws -> Data {
        let asset = item.remote
        guard let original = asset.originalURL else { throw URLError(.resourceUnavailable) }
        let remote = ServiceClient.publicURL(original)
        if GalleryAccess.protects(remote) { return try await protectedOriginal(remote) }
        let ext = original.pathExtension.isEmpty ? "jpg" : original.pathExtension
        let file = try await cachedFile(remote, name: fileName("original", asset, ext))
        return try Data(contentsOf: file)
    }

    static func carProduct(_ asset: RemoteAsset, cadillac: Bool? = nil) async throws -> Data {
        let isCadillac = cadillac ?? (asset.width == 8960 && asset.height == 1320)
        let data = try await GalleryAccess.carProduct(id: asset.id, cadillac: isCadillac)
        guard UIImage(data: data)?.cgImage != nil else { throw URLError(.cannotDecodeContentData) }
        return data
    }

    private static func fetch(_ collection: CatalogCollection) async -> [CatalogItem]? {
        let path = collection == .builtin ? "builtin" : "buick"
        let url = ServiceGate.join("v1/catalog/\(path)")
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await GalleryAccess.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return try JSONDecoder().decode(Feed.self, from: data).items.map {
                CatalogItem(id: $0.id, title: $0.title, remote: $0)
            }
        } catch {
            return nil
        }
    }

    static func savedAssets(_ collection: String) -> [CatalogItem] {
        guard let data = savedData("catalog-\(collection)"),
              let items = try? JSONDecoder().decode([RemoteAsset].self, from: data) else { return [] }
        return items.map { CatalogItem(id: $0.id, title: $0.title, remote: $0) }
    }

    static func rememberAssets(_ items: [CatalogItem], collection: String) {
        let assets = items.map(\.remote)
        guard let data = try? JSONEncoder().encode(assets) else { return }
        rememberData(data, name: "catalog-\(collection)")
    }

    static func savedThumbnail(_ item: CatalogItem) -> UIImage? {
        let asset = item.remote
        guard let file = try? directory().appendingPathComponent(fileName("preview", asset, "jpg")),
              imageFile(file) else { return nil }
        return UIImage(contentsOfFile: file.path)
    }

    static func savedImage(_ url: URL) -> UIImage? {
        let remote = ServiceClient.publicURL(url)
        guard let file = try? directory().appendingPathComponent(imageName(remote)), imageFile(file) else { return nil }
        return UIImage(contentsOfFile: file.path)
    }

    static func cachedOriginalData(_ url: URL) async throws -> Data {
        let remote = ServiceClient.publicURL(url)
        if GalleryAccess.protects(remote) { return try await protectedOriginal(remote) }
        let file = try await cachedFile(remote, name: imageName(remote))
        let data = try Data(contentsOf: file)
        guard UIImage(data: data)?.cgImage != nil else {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.cannotDecodeContentData)
        }
        return data
    }

    static func cachedImage(_ url: URL) async -> UIImage? {
        let remote = ServiceClient.publicURL(url)
        guard let file = try? await cachedFile(remote, name: imageName(remote)) else { return nil }
        return UIImage(contentsOfFile: file.path)
    }

    private static func protectedOriginal(_ url: URL) async throws -> Data {
        let (data, response) = try await GalleryAccess.data(for: URLRequest(url: url, timeoutInterval: 30))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              UIImage(data: data)?.cgImage != nil else { throw URLError(.cannotDecodeContentData) }
        return data
    }

    private static let cacheKeyLock = NSLock()

    private static func cacheKey(create: Bool) -> SymmetricKey? {
        cacheKeyLock.lock()
        defer { cacheKeyLock.unlock() }
        let account = "catalog_cache_key"
        if let value = KeychainStore.read(account), let bytes = Data(base64Encoded: value), bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create else { return nil }
        let key = SymmetricKey(size: .bits256)
        let encoded = key.withUnsafeBytes { Data($0).base64EncodedString() }
        KeychainStore.write(account, encoded, thisDeviceOnly: true)
        return KeychainStore.read(account) == encoded ? key : nil
    }

    static func removeLegacyLists() {
        UserDefaults.standard.removeObject(forKey: "CarVistaGalleryCategories")
        guard let folder = try? directory(),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "json" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    static func rememberData(_ data: Data, name: String) {
        guard let url = listFile(name), let key = cacheKey(create: true),
              let sealed = try? AES.GCM.seal(data, using: key, authenticating: Data(url.lastPathComponent.utf8)),
              let encrypted = sealed.combined else { return }
        try? encrypted.write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func savedData(_ name: String) -> Data? {
        guard let url = listFile(name), let key = cacheKey(create: false),
              let encrypted = try? Data(contentsOf: url),
              let sealed = try? AES.GCM.SealedBox(combined: encrypted) else { return nil }
        return try? AES.GCM.open(sealed, using: key, authenticating: Data(url.lastPathComponent.utf8))
    }

    private static func cached(_ collection: CatalogCollection) -> [CatalogItem] {
        savedAssets(collection.rawValue)
    }

    private static func store(_ items: [CatalogItem], _ collection: CatalogCollection) {
        rememberAssets(items, collection: collection.rawValue)
    }

    private static func listFile(_ name: String) -> URL? {
        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safe.isEmpty, let folder = try? directory() else { return nil }
        return folder.appendingPathComponent("\(safe).sealed")
    }

    private static func imageName(_ url: URL) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in Data(url.absoluteString.utf8) {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return "remote-\(String(hash, radix: 16)).img"
    }

    private static func cachedFile(_ remote: URL, name: String, timeout: TimeInterval = 30) async throws -> URL {
        let destination = try directory().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            if imageFile(destination) { return destination }
            try? FileManager.default.removeItem(at: destination)
        }
        let request = URLRequest(url: remote, timeoutInterval: timeout)
        if GalleryAccess.protects(remote) {
            let (data, response) = try await GalleryAccess.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  UIImage(data: data)?.cgImage != nil else { throw URLError(.badServerResponse) }
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
            return destination
        }
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), imageFile(temporary) else {
            throw URLError(.badServerResponse)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private static func imageFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let header = try? handle.read(upToCount: 8), header.count >= 3 else { return false }
        if header.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        return header.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    private static func fileName(_ prefix: String, _ asset: RemoteAsset, _ ext: String) -> String {
        let stamp = asset.updatedAt.replacingOccurrences(of: ":", with: "-")
        return "\(prefix)-\(asset.id)-\(stamp).\(ext)"
    }

    private static func directory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent("CarVistaService", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

struct CatalogThumb: View {
    let item: CatalogItem
    let gridPreview: Bool
    @State private var image: UIImage?
    @State private var failed = false

    init(item: CatalogItem, gridPreview: Bool = false) {
        self.item = item
        self.gridPreview = gridPreview
        _image = State(initialValue: CatalogLibrary.savedThumbnail(item))
    }

    var body: some View {
        Group {
            if gridPreview {
                WallpaperGridPreview(image: image, width: item.remote.width, height: item.remote.height, failed: failed)
            }
            else if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed {
                Label("图片加载失败", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: "\(item.id)-\(item.remote.updatedAt)") {
            let loaded = await CatalogLibrary.thumbnail(item)
            image = loaded
            failed = loaded == nil
        }
    }
}

@MainActor
final class CatalogStore: ObservableObject {
    let collection: CatalogCollection
    @Published private(set) var items: [CatalogItem]
    @Published private(set) var note: String

    init(collection: CatalogCollection) {
        self.collection = collection
        let load = CatalogLibrary.initial(collection)
        items = load.items
        note = load.note
    }

    func refresh() async {
        let load = await CatalogLibrary.refresh(collection)
        items = load.items
        note = load.note
    }
}
