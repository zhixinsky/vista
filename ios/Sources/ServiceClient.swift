// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security
import UIKit
import Darwin

actor ServiceClient {
    static let shared = ServiceClient()
    private var token: String?
    private var queue: [[String: Any]] = []
    private var flushing = false

    static var machine: String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static var systemBuild: String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        let result = buffer.withUnsafeMutableBufferPointer { pointer in
            sysctlbyname("kern.osversion", pointer.baseAddress, &size, nil, 0)
        }
        return result == 0 ? String(cString: buffer) : ""
    }

    static var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(version)（\(build)）"
    }

    func startup() async {
        guard ServiceGate.enabled else { return }
        loadQueue()
        await register()
        await record(type: "launch", ok: nil, payload: ["device_machine": Self.machine])
    }

    func record(type: String, ok: Bool?, payload: [String: Any]) async {
        guard ServiceGate.enabled else { return }
        loadQueue()
        var body = payload
        body["device_machine"] = Self.machine
        body["ios_build"] = Self.systemBuild
        body["app_build"] = Self.appBuild
        let facts = await deviceFacts()
        var event: [String: Any] = [
            "id": UUID().uuidString,
            "type": type,
            "at": Self.stamp(Date()),
            "app_version": Self.appVersion,
            "ios_version": facts.ios,
            "ios_build": Self.systemBuild,
            "app_build": Self.appBuild,
            "api_version": 2,
            "payload": body
        ]
        event["ok"] = ok.map { $0 as Any } ?? NSNull()
        queue.append(event)
        if queue.count > 200 { queue.removeFirst(queue.count - 200) }
        saveQueue()
        await flush()
    }

    func submitSaved(_ entry: SavedWallpaper, source: String, assetID: String?) async {
        guard ServiceGate.enabled else { return }
        guard let preview = try? Data(contentsOf: entry.preview), !preview.isEmpty else { return }
        guard let token = await ensureToken() else { return }
        let boundary = "CarVista\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("id", entry.id.uuidString)
        field("source", source)
        field("source_asset_id", assetID ?? "")
        field("width", String(entry.width))
        field("height", String(entry.height))
        field("mode", entry.mode)
        field("created_at", Self.stamp(entry.created))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"preview\"; filename=\"preview.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(preview)
        if let original = try? Data(contentsOf: entry.originalImage), !original.isEmpty {
            body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"original\"; filename=\"original.png\"\r\nContent-Type: image/png\r\n\r\n".utf8))
            body.append(original)
        }
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: Self.endpoint("v1/works"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        _ = try? await URLSession.shared.data(for: request)
    }

    func submitShare(_ entry: SavedWallpaper, title: String, description: String, author: String = "") async -> Bool {
        guard ServiceGate.enabled else { return false }
        guard let preview = try? Data(contentsOf: entry.preview), !preview.isEmpty,
              let original = try? Data(contentsOf: entry.originalImage), !original.isEmpty else { return false }
        guard await uploadShare(id: entry.id, width: entry.width, height: entry.height,
                                preview: preview, original: original, title: title,
                                description: description, author: author) else { return false }
        var sharedIDs = Set(UserDefaults.standard.string(forKey: "CarVistaSharedHistory")?.split(separator: "|").map(String.init) ?? [])
        sharedIDs.insert(entry.id.uuidString)
        UserDefaults.standard.set(sharedIDs.sorted().joined(separator: "|"), forKey: "CarVistaSharedHistory")
        return true
    }

    func submitCacheShare(_ image: UIImage, id: UUID, title: String, description: String, author: String) async -> Bool {
        guard ServiceGate.enabled, let pixels = image.cgImage else { return false }
        let ratio = min(1, 512 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, image.size.width * ratio), height: max(1, image.size.height * ratio))
        let thumbnail = UIGraphicsImageRenderer(size: size, format: WallpaperRenderer.format()).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let preview = thumbnail.jpegData(compressionQuality: 0.88),
              let original = image.pngData() else { return false }
        return await uploadShare(id: id, width: pixels.width, height: pixels.height, preview: preview,
                                 original: original, title: title, description: description, author: author)
    }

    private func uploadShare(id: UUID, width: Int, height: Int, preview: Data, original: Data,
                             title: String, description: String, author: String) async -> Bool {
        guard let token = await ensureToken() else { return false }
        let boundary = "CarVista\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("id", id.uuidString)
        field("title", title)
        field("description", String(description.prefix(200)))
        field("author", String(author.prefix(60)))
        field("width", String(width))
        field("height", String(height))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"preview\"; filename=\"preview.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(preview)
        body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"original\"; filename=\"original.png\"\r\nContent-Type: image/png\r\n\r\n".utf8))
        body.append(original)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: Self.endpoint("v1/shares"), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            return true
        } catch { return false }
    }

    struct ShareMetadata: Decodable {
        let title: String
        let description: String
        let author: String?
    }

    func shareMetadata(_ id: UUID) async -> ShareMetadata? {
        guard let token = await ensureToken() else { return nil }
        var request = URLRequest(url: Self.endpoint("v1/shares/\(id.uuidString.lowercased())/metadata"), timeoutInterval: 20)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            return try JSONDecoder().decode(ShareMetadata.self, from: data)
        } catch { return nil }
    }

    struct WallpaperCodeManifest: Decodable {
        let author: String?
        struct Entry: Decodable { let mode: String; let bytes: Int; let sha256: String }
        let title: String
        let expires_at: Double
        let entries: [Entry]
    }
    func mySeries() async throws -> [UploadedSeries] {
        struct Feed: Decodable { let items: [UploadedSeries] }
        let data = try await seriesRequest("", method: "GET")
        return try JSONDecoder().decode(Feed.self, from: data).items
    }

    func createSeries(parentID: String?, title: String, author: String, uploadKey: UUID,
                      carScreen: CarWallpaperUploadScreen? = nil) async throws -> String {
        struct Result: Decodable { let id: String }
        var fields = ["title": title, "author": author, "upload_key": uploadKey.uuidString.lowercased()]
        if let parentID { fields["parent_id"] = parentID }
        if let carScreen { fields["car_screen"] = carScreen.rawValue }
        let body = try JSONEncoder().encode(fields)
        let data = try await seriesRequest("", method: "POST", body: body, contentType: "application/json")
        return try JSONDecoder().decode(Result.self, from: data).id
    }

    func uploadSeriesPhoto(_ photo: Data, filename: String, seriesID: String,
                           carScreen: CarWallpaperUploadScreen? = nil) async throws {
        let boundary = "CarVista-\(UUID().uuidString)"
        var body = Data()
        var fields = ["series_id": seriesID]
        if let carScreen { fields["car_screen"] = carScreen.rawValue }
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n\r\n".utf8))
        body.append(photo)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        _ = try await seriesRequest("/upload", method: "POST", body: body,
                                    contentType: "multipart/form-data; boundary=\(boundary)")
    }

    func claimCarWallpaper(code: String, qr: String, session: String) async throws {
        guard let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: Self.endpoint("v1/car-wallpaper/\(code)/claim/ios"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(qr, forHTTPHeaderField: "X-Wallpaper-QR")
        request.setValue(session, forHTTPHeaderField: "X-Wallpaper-Session")
        let (data, response) = try await URLSession.shared.data(for: request)
        try checkCarWallpaper(data, response, fallback: "配对失败，请重新扫描车机二维码。")
    }

    func sendCarWallpaper(code: String, session: String, images: [(String, Data)]) async throws {
        guard code.range(of: "^[A-HJ-NP-Z2-9]{8}$", options: .regularExpression) != nil,
              let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        let (boundary, body) = carWallpaperMultipart(images)
        var request = URLRequest(url: Self.endpoint("v1/car-wallpaper/\(code)/upload/ios"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(session, forHTTPHeaderField: "X-Wallpaper-Session")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        try checkCarWallpaper(data, response, fallback: "上传失败，请重试。")
    }

    func sendCarWallpaperZIP(code: String, session: String, file: URL) async throws {
        guard code.range(of: "^[A-HJ-NP-Z2-9]{8}$", options: .regularExpression) != nil,
              let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        let body = try await Task.detached {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            let limit = 48 * 1024 * 1024
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let archive = try handle.read(upToCount: limit + 1) ?? Data()
            guard !archive.isEmpty, archive.count <= limit else {
                throw NSError(domain: "CarVistaCarWallpaper", code: 413,
                              userInfo: [NSLocalizedDescriptionKey: "请选择不超过 48 MB 的 ZIP 壁纸包。"])
            }
            return Self.carWallpaperZIPMultipart(archive, filename: file.lastPathComponent)
        }.value
        var request = URLRequest(url: Self.endpoint("v1/car-wallpaper/\(code)/upload/ios"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(session, forHTTPHeaderField: "X-Wallpaper-Session")
        request.setValue("zip", forHTTPHeaderField: "X-Wallpaper-Kind")
        request.setValue("multipart/form-data; boundary=\(body.0)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body.1)
        try checkCarWallpaper(data, response, fallback: "ZIP 上传失败，请重试。")
    }

    nonisolated private static func carWallpaperZIPMultipart(_ archive: Data, filename: String) -> (String, Data) {
        let boundary = "CarVista-\(UUID().uuidString)"
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"\\/"))
        let stem = String(filename.dropLast(4).prefix(90)).components(separatedBy: unsafe).joined(separator: "_")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"zip\"; filename=\"\(stem).zip\"\r\nContent-Type: application/zip\r\n\r\n".utf8)
        body.append(archive)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return (boundary, body)
    }

    func bindWallpaperCar(code: String) async throws -> String {
        guard code.range(of: "^[A-HJ-NP-Z2-9]{8}$", options: .regularExpression) != nil else {
            throw NSError(domain: "CarVistaCarWallpaper", code: 400,
                          userInfo: [NSLocalizedDescriptionKey: "请输入车机显示的 8 位绑定码。"])
        }
        struct Car: Decodable { let id: String }
        let data = try await wallpaperSyncRequest("binding/\(code)", method: "POST")
        return try JSONDecoder().decode(Car.self, from: data).id
    }

    func currentWallpaperCar(previous: UUID?) async throws -> String? {
        struct Current: Decodable { let id: String? }
        let body = try JSONEncoder().encode(["car": previous?.uuidString.lowercased()])
        let data = try await wallpaperSyncRequest("binding/current", method: "POST", body: body, contentType: "application/json")
        return try JSONDecoder().decode(Current.self, from: data).id
    }

    func unlinkWallpaperCar(_ car: UUID) async throws {
        _ = try await wallpaperSyncRequest("binding/\(car.uuidString.lowercased())", method: "DELETE")
        UserDefaults.standard.removeObject(forKey: Self.carWallpaperScreenKey(car))
    }

    struct CarWallpaperHistoryPage: Decodable {
        struct Work: Decodable, Identifiable {
            struct Image: Decodable {
                let width: Int
                let height: Int
            }
            let id: String
            let created_at: Double
            let images: [Image]
            let synced: Bool
            let sync_car: UUID?
            let sync_state: String?
        }
        let items: [Work]
        let next_offset: Int?
    }

    func carWallpaperHistory(offset: Int = 0) async throws -> CarWallpaperHistoryPage {
        let url = Self.endpoint("v1/car-wallpaper/sync/history")
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "offset", value: String(offset))]
        guard let requestURL = components?.url else { throw URLError(.badURL) }
        let data = try await wallpaperSyncRequest(requestURL, method: "GET")
        return try JSONDecoder().decode(CarWallpaperHistoryPage.self, from: data)
    }

    func carWallpaperHistoryPreview(work: String, dark: Bool = false) async throws -> Data {
        let path = "v1/car-wallpaper/sync/history/\(work)/preview"
        guard dark else { return try await wallpaperSyncRequest("history/\(work)/preview", method: "GET") }
        var components = URLComponents(url: Self.endpoint(path), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "mode", value: "dark")]
        guard let url = components?.url else { throw URLError(.badURL) }
        return try await wallpaperSyncRequest(url, method: "GET")
    }

    func deleteCarWallpaperHistory(work: String) async throws {
        _ = try await wallpaperSyncRequest("history/\(work)", method: "DELETE")
    }

    func carWallpaperScreen(car: UUID) async throws -> CarWallpaperScreen? {
        try await carWallpaperConnection(car: car).screen
    }

    struct CarWallpaperConnection: Decodable {
        let screen: CarWallpaperScreen?
        let online: Bool?
    }

    func carWallpaperConnection(car: UUID) async throws -> CarWallpaperConnection {
        let data = try await wallpaperSyncRequest("cars/\(car.uuidString.lowercased())/screen", method: "GET")
        let connection = try JSONDecoder().decode(CarWallpaperConnection.self, from: data)
        UserDefaults.standard.set(connection.screen?.rawValue, forKey: Self.carWallpaperScreenKey(car))
        return connection
    }

    nonisolated static func cachedCarWallpaperScreen(car: UUID) -> CarWallpaperScreen? {
        UserDefaults.standard.string(forKey: carWallpaperScreenKey(car)).flatMap(CarWallpaperScreen.init(rawValue:))
    }

    private nonisolated static func carWallpaperScreenKey(_ car: UUID) -> String {
        "CarWallpaperScreen.\(car.uuidString)"
    }

    func publishCarWallpaper(car: UUID, work: UUID, images: [(String, Data)]) async throws -> String {
        let (boundary, body) = carWallpaperMultipart(images)
        let data = try await wallpaperSyncRequest(
            "cars/\(car.uuidString.lowercased())/works/\(work.uuidString.lowercased())", method: "POST",
            body: body, contentType: "multipart/form-data; boundary=\(boundary)"
        )
        return try JSONDecoder().decode(CarWallpaperSyncStatus.self, from: data).state
    }

    func carWallpaperStatus(car: UUID, work: UUID) async throws -> String {
        let data = try await wallpaperSyncRequest(
            "cars/\(car.uuidString.lowercased())/works/\(work.uuidString.lowercased())/status", method: "GET"
        )
        return try JSONDecoder().decode(CarWallpaperSyncStatus.self, from: data).state
    }

    func pushCarWallpaperHistory(car: UUID, work: UUID) async throws {
        _ = try await wallpaperSyncRequest(
            "cars/\(car.uuidString.lowercased())/works/\(work.uuidString.lowercased())/push", method: "POST"
        )
    }

    // MARK: - 服务端制作车机主题（成品包）

    struct CarWallpaperJob: Decodable, Identifiable {
        struct Template: Decodable { let id: String; let title: String }
        struct Image: Decodable { let mode: String; let width: Int; let height: Int }
        struct Package: Decodable { let bytes: Int; let sha256: String; let entries: Int; let textures: Int }
        let id: String
        let state: String
        let template: Template
        let theme_id: String?
        let theme_name: String?
        let images: [Image]
        let package: Package?
        let progress: String?
        let car: String?
        let delivered_at: Double?
        let error: String?
        let created_at: Double
        let updated_at: Double
    }

    func createCarWallpaperJob(name: String?, car: UUID?,
                               images: [(String, Data)]) async throws -> CarWallpaperJob {
        var fields: [String: String] = [:]
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { fields["name"] = name }
        if let car { fields["car"] = car.uuidString.lowercased() }
        let (boundary, body) = carWallpaperJobMultipart(fields: fields, images: images)
        let data = try await carJobRequest("", method: "POST", body: body,
                                           contentType: "multipart/form-data; boundary=\(boundary)", timeout: 180)
        return try JSONDecoder().decode(CarWallpaperJob.self, from: data)
    }

    func carWallpaperJob(_ id: String) async throws -> CarWallpaperJob {
        try JSONDecoder().decode(CarWallpaperJob.self, from: try await carJobRequest(id, method: "GET"))
    }

    func carWallpaperJobs(offset: Int = 0) async throws -> (items: [CarWallpaperJob], next: Int?) {
        struct Page: Decodable { let items: [CarWallpaperJob]; let next_offset: Int? }
        let data = try await carJobRequest("", method: "GET",
                                           query: [URLQueryItem(name: "offset", value: String(offset))])
        let page = try JSONDecoder().decode(Page.self, from: data)
        return (page.items, page.next_offset)
    }

    func carWallpaperJobPreview(_ id: String, mode: String? = nil) async throws -> Data {
        let query = mode.map { [URLQueryItem(name: "mode", value: $0)] } ?? []
        return try await carJobRequest("\(id)/preview", method: "GET", query: query)
    }

    func pushCarWallpaperJob(_ id: String, car: UUID) async throws -> CarWallpaperJob {
        let body = try JSONEncoder().encode(["car": car.uuidString.lowercased()])
        let data = try await carJobRequest("\(id)/push", method: "POST", body: body,
                                           contentType: "application/json")
        return try JSONDecoder().decode(CarWallpaperJob.self, from: data)
    }

    func deleteCarWallpaperJob(_ id: String) async throws {
        _ = try await carJobRequest(id, method: "DELETE")
    }

    private func carJobRequest(_ path: String, method: String, query: [URLQueryItem] = [], body: Data? = nil,
                               contentType: String? = nil, timeout: TimeInterval = 60) async throws -> Data {
        let base = Self.endpoint("v1/car-wallpaper/jobs")
        var url = path.isEmpty ? base : base.appendingPathComponent(path)
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            if let built = components.url { url = built }
        }
        guard let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let result: (Data, URLResponse)
        if let body { result = try await URLSession.shared.upload(for: request, from: body) }
        else { result = try await URLSession.shared.data(for: request) }
        try checkCarWallpaper(result.0, result.1, fallback: "无法连接车机主题服务，请重试。")
        return result.0
    }

    private func carWallpaperJobMultipart(fields: [String: String],
                                          images: [(String, Data)]) -> (String, Data) {
        let boundary = "CarVista-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        for (mode, data) in images {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(mode)\"; filename=\"photo\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return (boundary, body)
    }

    struct CarWallpaperDiagnostics: Decodable {
        let log: String
        let uploadedAt: Double
    }

    func carWallpaperDiagnostics(car: UUID) async throws -> CarWallpaperDiagnostics? {
        struct Response: Decodable { let latest: CarWallpaperDiagnostics? }
        let data = try await wallpaperSyncRequest(
            "cars/\(car.uuidString.lowercased())/diagnostics", method: "GET"
        )
        return try JSONDecoder().decode(Response.self, from: data).latest
    }

    private struct CarWallpaperSyncStatus: Decodable { let state: String }

    private func wallpaperSyncRequest(_ path: String, method: String, body: Data? = nil,
                                      contentType: String? = nil) async throws -> Data {
        try await wallpaperSyncRequest(Self.endpoint("v1/car-wallpaper/sync/\(path)"), method: method,
                                       body: body, contentType: contentType)
    }

    private func wallpaperSyncRequest(_ url: URL, method: String, body: Data? = nil,
                                      contentType: String? = nil) async throws -> Data {
        guard let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: url, timeoutInterval: contentType?.hasPrefix("multipart/form-data") == true ? 120 : 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let result: (Data, URLResponse)
        if let body { result = try await URLSession.shared.upload(for: request, from: body) }
        else { result = try await URLSession.shared.data(for: request) }
        try checkCarWallpaper(result.0, result.1, fallback: "无法连接车机壁纸服务，请重试。")
        return result.0
    }

    private func carWallpaperMultipart(_ images: [(String, Data)]) -> (String, Data) {
        let boundary = "CarVista-\(UUID().uuidString)"
        var body = Data()
        for (mode, data) in images {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(mode)\"; filename=\"photo\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return (boundary, body)
    }

    private func checkCarWallpaper(_ data: Data, _ response: URLResponse, fallback: String) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if !(200..<300).contains(http.statusCode) {
            struct Failure: Decodable { let detail: String?; let message: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw NSError(domain: "CarVistaCarWallpaper", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: failure?.detail ?? failure?.message ?? fallback
            ])
        }
    }

    func renameSeries(_ id: String, title: String, author: String) async throws {
        let body = try JSONEncoder().encode(["title": title, "author": author])
        _ = try await seriesRequest("/\(id)", method: "PATCH", body: body, contentType: "application/json")
    }

    func setSeriesVisibility(_ id: String, published: Bool) async throws {
        let body = try JSONEncoder().encode(["published": published])
        _ = try await seriesRequest("/\(id)/visibility", method: "PATCH", body: body, contentType: "application/json")
    }

    func deleteSeries(_ id: String, assetID: String? = nil) async throws {
        let suffix = assetID.map { "/assets/\($0)" } ?? ""
        _ = try await seriesRequest("/\(id)\(suffix)", method: "DELETE")
    }

    func seriesPreview(_ id: String, assetID: String) async throws -> Data {
        try await seriesRequest("/\(id)/assets/\(assetID)/preview", method: "GET")
    }

    private func seriesRequest(_ suffix: String, method: String, body: Data? = nil, contentType: String? = nil) async throws -> Data {
        struct Failure: Decodable { let message: String?; let detail: String? }
        guard let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: Self.endpoint("v1/my-series" + suffix), timeoutInterval: 90)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw NSError(domain: "CarVistaSeries", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: failure?.message ?? failure?.detail ?? "操作失败（\(http.statusCode)），请重试。"
            ])
        }
        return data
    }

    struct WallpaperCodeCreated: Decodable { let code: String; let expires_at: Double }

    func createWallpaperCode(entries: [SavedWallpaper], title: String) async throws -> WallpaperCodeCreated {
        guard let token = await ensureToken(), entries.count == 1 else { throw URLError(.userAuthenticationRequired) }
        let boundary = "CarVista\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data()
        func field(_ key: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("title", title)
        field("source_id", entries[0].id.uuidString.lowercased())
        field("modes", String(data: try JSONEncoder().encode(entries.map(\.mode)), encoding: .utf8)!)
        for (index, entry) in entries.enumerated() {
            let data = try Data(contentsOf: entry.bitmap)
            guard !data.isEmpty, data.count <= 45 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\(index)\"; filename=\"wallpaper.cpbitmap\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            body.append(data); body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: Self.endpoint("v1/wallpaper-codes"), timeoutInterval: 120)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(WallpaperCodeCreated.self, from: data)
    }
    func wallpaperCode(_ code: String) async throws -> WallpaperCodeManifest {
        let (data, response) = try await URLSession.shared.data(from: Self.endpoint("v1/wallpaper-codes/\(code)"))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(WallpaperCodeManifest.self, from: data)
    }
    func wallpaperCodeFile(_ code: String, index: Int) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: Self.endpoint("v1/wallpaper-codes/\(code)/files/\(index)"))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 45 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        return data
    }
    func revokeWallpaperCode(_ code: String) async throws {
        guard let token = await ensureToken() else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: Self.endpoint("v1/wallpaper-codes/\(code)"))
        request.httpMethod = "DELETE"; request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
    }

    func removeShare(_ id: UUID) async -> Bool {
        guard let token = await ensureToken() else { return false }
        var request = URLRequest(url: Self.endpoint("v1/shares/\(id.uuidString.lowercased())"), timeoutInterval: 20)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return false }
            var ids = Set(UserDefaults.standard.string(forKey: "CarVistaSharedHistory")?.split(separator: "|").map(String.init) ?? [])
            ids.remove(id.uuidString)
            UserDefaults.standard.set(ids.sorted().joined(separator: "|"), forKey: "CarVistaSharedHistory")
            return true
        } catch { return false }
    }

    func updateShare(_ id: UUID, title: String, description: String, author: String = "") async -> Bool {
        guard let token = await ensureToken() else { return false }
        var request = URLRequest(url: Self.endpoint("v1/shares/\(id.uuidString.lowercased())/metadata"), timeoutInterval: 20)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "title", value: title),
                           URLQueryItem(name: "description", value: String(description.prefix(200))),
                           URLQueryItem(name: "author", value: String(author.prefix(60)))]
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode)
        } catch { return false }
    }

    func compatibility() async throws -> CompatibilityFeed {
        let request = URLRequest(url: Self.endpoint("v1/compatibility"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(CompatibilityFeed.self, from: data)
    }

    struct AppConfig: Decodable {
        let supportQrUrl: String?
    }

    /// 后台可替换的赞赏码地址。取不到时返回 nil，界面继续用内置图片。
    func appConfig() async -> AppConfig? {
        guard ServiceGate.enabled else { return nil }
        let request = URLRequest(url: Self.endpoint("v1/app-config"),
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 15)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return try? JSONDecoder().decode(AppConfig.self, from: data)
    }

    func fetchShares(sort: ShareSort = .likes) async -> [SharedWallpaper]? {
        await fetchShareFeed(sort: sort, entireGallery: false)?.items.map(SharedWallpaper.init)
    }

    func fetchGalleryShares() async -> (items: [SharedWallpaper], complete: Bool)? {
        guard let feed = await fetchShareFeed(sort: .latest, entireGallery: true) else { return nil }
        return (feed.items.map(SharedWallpaper.init), feed.complete == true || feed.items.count < 100)
    }

    private func fetchShareFeed(sort: ShareSort, entireGallery: Bool) async -> ShareFeed? {
        guard ServiceGate.enabled else { return nil }
        var url = URLComponents(url: Self.endpoint("v1/shares"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "sort", value: sort.rawValue)]
        if entireGallery { url.queryItems?.append(URLQueryItem(name: "scope", value: "all")) }
        var request = URLRequest(url: url.url!, timeoutInterval: 20)
        if let token = await ensureToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            let feed = try JSONDecoder().decode(ShareFeed.self, from: data)
            if !entireGallery && sort == .likes { CatalogLibrary.rememberData(data, name: "shares") }
            return feed
        } catch { return nil }
    }

    func comments(_ id: String, offset: Int = 0) async throws -> ShareCommentPage {
        var url = URLComponents(url: Self.endpoint("v1/shares/\(id)/comments"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "offset", value: String(offset))]
        var request = URLRequest(url: url.url!, timeoutInterval: 20)
        if let token = await ensureToken() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "CarVista", code: 1, userInfo: [NSLocalizedDescriptionKey: "评论暂时无法加载，请稍后重试。"])
        }
        return try JSONDecoder().decode(ShareCommentPage.self, from: data)
    }

    func setCommentLike(_ shareID: String, commentID: String, liked: Bool) async throws -> CommentLikeResult {
        guard ServiceGate.enabled, let token = await ensureToken() else { throw URLError(.notConnectedToInternet) }
        var request = URLRequest(url: Self.endpoint("v1/shares/\(shareID)/comments/\(commentID)/like"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["liked": liked])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(CommentLikeResult.self, from: data)
    }

    func postComment(_ shareID: String, id: UUID, body: String) async throws {
        guard ServiceGate.enabled, let token = await ensureToken() else {
            throw NSError(domain: "CarVista", code: 1, userInfo: [NSLocalizedDescriptionKey: "暂时无法连接，请稍后再发送。"])
        }
        var request = URLRequest(url: Self.endpoint("v1/shares/\(shareID)/comments"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id.uuidString, "body": body])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw NSError(domain: "CarVista", code: 1, userInfo: [NSLocalizedDescriptionKey: object?["detail"] as? String ?? object?["message"] as? String ?? "发送失败，评论内容已保留，请重试。"])
        }
    }

    func toggleLike(_ id: String) async -> (likes: Int, liked: Bool)? {
        guard ServiceGate.enabled, let token = await ensureToken() else { return nil }
        var request = URLRequest(url: Self.endpoint("v1/shares/\(id)/like"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let likes = object["likes"] as? Int, let liked = object["liked"] as? Bool else { return nil }
            return (likes, liked)
        } catch { return nil }
    }

    private func flush() async {
        guard !flushing, !queue.isEmpty else { return }
        guard let token = await ensureToken() else { return }
        flushing = true
        defer { flushing = false }
        var request = URLRequest(url: Self.endpoint("v1/events"), timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let httpBody = try? JSONSerialization.data(withJSONObject: ["events": queue]) else { return }
        request.httpBody = httpBody
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 401 {
                self.token = nil
                KeychainStore.write("device_token", "")
                await register()
                return
            }
            guard (200..<300).contains(http.statusCode),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let done = Set((object["accepted"] as? [String] ?? []) + (object["rejected"] as? [String] ?? []))
            queue.removeAll { event in
                guard let id = event["id"] as? String else { return false }
                return done.contains(id)
            }
            saveQueue()
        } catch { }
    }

    /// 车机图库等需要登记身份的接口使用同一份设备 token。
    func authorizationHeader() async -> String? {
        guard let token = await ensureToken() else { return nil }
        return "Bearer \(token)"
    }

    private func ensureToken() async -> String? {
        if let token, !token.isEmpty { return token }
        if let stored = KeychainStore.read("device_token"), !stored.isEmpty {
            token = stored
            return stored
        }
        await register()
        return token
    }

    private func register() async {
        let installID = KeychainStore.installID()
        let facts = await deviceFacts()
        let payload: [String: Any] = [
            "install_id": installID,
            "app_version": Self.appVersion,
            "ios_version": facts.ios,
            "ios_build": Self.systemBuild,
            "app_build": Self.appBuild,
            "api_version": 2,
            "device_model": facts.model,
            "device_machine": Self.machine
        ]
        var request = URLRequest(url: Self.endpoint("v1/devices"), timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let issued = object["device_token"] as? String, !issued.isEmpty else { return }
        token = issued
        KeychainStore.write("device_token", issued)
    }

    private func loadQueue() {
        guard queue.isEmpty, let url = try? Self.queueURL(), let data = try? Data(contentsOf: url),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        queue = saved
    }

    private func saveQueue() {
        guard let url = try? Self.queueURL(), let data = try? JSONSerialization.data(withJSONObject: queue) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func deviceFacts() async -> (ios: String, model: String) {
        await MainActor.run { (UIDevice.current.systemVersion, UIDevice.current.model) }
    }

    private static func endpoint(_ path: String) -> URL {
        ServiceGate.join(path)
    }

    static func publicURL(_ url: URL) -> URL {
        guard let host = url.host?.lowercased() else { return url }
        let local = ["127.0.0.1", "localhost", "::1"].contains(host)
        let apiHost = ServiceGate.baseURL.host?.lowercased()
        let insecureAPI = url.scheme?.lowercased() == "http" && (host == apiHost || host == "carplayv2.dokor.cn")
        guard local || insecureAPI else { return url }
        let path = url.path.split(separator: "/").joined(separator: "/")
        guard !path.isEmpty else { return ServiceGate.baseURL }
        return ServiceGate.join(path)
    }

    private static func queueURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent("CarVistaService", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("events.json")
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return formatter.string(from: date)
    }
}

enum KeychainStore {
    private static let service = "local.carvista.service"

    static func installID() -> String {
        if let existing = read("install_id"), !existing.isEmpty { return existing }
        let created = UUID().uuidString
        write("install_id", created)
        return created
    }

    static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
        return value
    }

    static func write(_ account: String, _ value: String, thisDeviceOnly: Bool = false) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let data = Data(value.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            if thisDeviceOnly {
                insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            SecItemAdd(insert as CFDictionary, nil)
        }
    }
}
