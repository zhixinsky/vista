import Foundation

/// 创作者接口的错误：服务端 detail 直接展示给作者。
enum CreatorError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

struct CreatorAuthor: Decodable, Identifiable {
    let id: String
    let phone: String
    let nickname: String
    let verified: Bool
    let status: String
    let created_at: Double

    var banned: Bool { status == "banned" }
}

struct CreatorWorkStats: Decodable {
    let download_cars: Int
    let download_count: Int
    let apply_count: Int
    let purchased_cars: Int
    let purchased_not_downloaded: Int
    let orders: Int
    let sales_fen: Int
    let earnings_fen: Int
}

/// 车机作品分享的来源记录：只有作者本人作品或平台授权包才能发起。
struct CreatorShare: Decodable, Identifiable {
    let id: String
    let package_id: String
    let work_id: String?
    let title: String
    let source: String
    let status: String
    let note: String?
    let review_note: String?
    let created_at: Double
    let reviewed_at: Double?
}

/// 作者收益：账本明细与结算状态，订单里不含买家车机编号。
struct CreatorEarnings: Decodable {
    struct Summary: Decodable {
        let orders: Int
        let sales_fen: Int
        let refund_fen: Int
        let author_fen: Int
        let platform_fen: Int
        let pending_fen: Int
        let settled_fen: Int
    }
    struct Settlement: Decodable, Identifiable {
        let id: String
        let period_start: String
        let period_end: String
        let amount_fen: Int
        let status: String
        let created_at: Double
        let settled_at: Double?
    }
    let from: String
    let to: String
    let summary: Summary
    let settlements: [Settlement]
}

struct CreatorWorkPackage: Decodable {
    let bytes: Int
    let sha256: String
    let theme_id: String
    let theme_name: String
    let entries: Int
    let created_at: Double
}

struct CreatorRevision: Decodable, Identifiable {
    let id: String
    let status: String
    let bytes: Int
    let sha256: String
    let theme_id: String
    let theme_name: String
    let entries: Int
    let review_note: String?
    let created_at: Double
}

struct CreatorWork: Decodable, Identifiable {
    let id: String
    let title: String
    let description: String
    let screen: String
    let access: String
    let price_fen: Int
    let car_models: [String]
    let source: String
    let status: String
    let review_note: String?
    let created_at: Double
    let updated_at: Double
    let cover_url: String?
    let package_id: String?
    let package: CreatorWorkPackage?
    let revisions: [CreatorRevision]
    let stats: CreatorWorkStats

    var statusTitle: String {
        switch status {
        case "pending": return "审核中"
        case "approved": return "已上架"
        case "rejected": return "已驳回"
        case "unlisted": return "已下架"
        case "frozen": return "已冻结"
        default: return status
        }
    }

    var screenTitle: String { screen == "buick" ? "别克车机" : "凯迪车机" }
}

/// 作者中心接口。作者会话与车机设备会话彼此独立，作者 token 存在 Keychain，不随 App 卸载车机身份变化。
enum CreatorClient {
    private static let tokenAccount = "creator_token"
    private static let deviceTokenAccount = "device_token"

    static var token: String? {
        guard let value = KeychainStore.read(tokenAccount), !value.isEmpty else { return nil }
        return value
    }

    static var loggedIn: Bool { token != nil }

    static func save(token: String) {
        KeychainStore.write(tokenAccount, token)
    }

    static func clear() {
        KeychainStore.write(tokenAccount, "")
    }

    // MARK: - 登录

    static func login(phone: String, password: String) async throws -> CreatorAuthor {
        let data = try await send("/auth/login", method: "POST",
                                  body: try JSONSerialization.data(withJSONObject: ["phone": phone, "password": password]),
                                  contentType: "application/json")
        struct Reply: Decodable { let token: String; let author: CreatorAuthor }
        let reply = try decode(Reply.self, from: data)
        save(token: reply.token)
        return reply.author
    }

    static func register(phone: String, password: String, nickname: String) async throws -> CreatorAuthor {
        var payload: [String: Any] = ["phone": phone, "password": password]
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { payload["nickname"] = name }
        let data = try await send("/auth/register", method: "POST",
                                  body: try JSONSerialization.data(withJSONObject: payload),
                                  contentType: "application/json")
        struct Reply: Decodable { let token: String; let author: CreatorAuthor }
        let reply = try decode(Reply.self, from: data)
        save(token: reply.token)
        return reply.author
    }

    static func logout() async {
        _ = try? await send("/auth/logout", method: "POST", body: Data("{}".utf8),
                            contentType: "application/json", authenticated: true)
        clear()
    }

    static func me() async throws -> CreatorAuthor {
        try decode(CreatorAuthor.self, from: try await send("/me", authenticated: true))
    }

    static func rename(_ nickname: String) async throws -> CreatorAuthor {
        try decode(CreatorAuthor.self, from: try await send(
            "/me", method: "PATCH",
            body: try JSONSerialization.data(withJSONObject: ["nickname": nickname]),
            contentType: "application/json", authenticated: true))
    }

    // MARK: - 作品

    static func works() async throws -> [CreatorWork] {
        struct Reply: Decodable { let items: [CreatorWork] }
        return try decode(Reply.self, from: try await send("/works", authenticated: true)).items
    }

    static func submit(title: String, description: String, screen: String, models: [String],
                       zip: Data, cover: Data?, declarationKind: String,
                       access: String = "free", priceFen: Int = 0) async throws -> CreatorWork {
        let boundary = "CarVista-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("title", title)
        field("description", description)
        field("screen", screen)
        field("access", access)
        field("price_fen", String(priceFen))
        field("car_models", (try? JSONEncoder().encode(models)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]")
        field("declaration_kind", declarationKind)
        field("source", "ios_zip")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"zip\"; filename=\"wallpaper.zip\"\r\nContent-Type: application/zip\r\n\r\n".utf8))
        body.append(zip)
        body.append(Data("\r\n".utf8))
        if let cover, !cover.isEmpty {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"cover\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(cover)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        let data = try await send("/works", method: "POST", body: body,
                                  contentType: "multipart/form-data; boundary=\(boundary)",
                                  timeout: 600, authenticated: true)
        return try decode(CreatorWork.self, from: data)
    }

    /// iOS 自制壁纸：服务端直接读取制作任务成品，不重复上传图片。
    static func submit(job: String, title: String, description: String, screen: String?,
                       models: [String], declarationKind: String,
                       access: String = "free", priceFen: Int = 0) async throws -> CreatorWork {
        var payload: [String: Any] = [
            "job_id": job,
            "title": title,
            "description": description,
            "access": access,
            "price_fen": priceFen,
            "car_models": models,
            "declaration_kind": declarationKind,
        ]
        if let screen { payload["screen"] = screen }
        let data = try await send("/works/from-job", method: "POST",
                                  body: try JSONSerialization.data(withJSONObject: payload),
                                  contentType: "application/json", timeout: 120, authenticated: true)
        return try decode(CreatorWork.self, from: data)
    }

    /// 改价立即生效，只影响之后的新订单；access 切到 paid 时 priceFen 必填。
    static func updatePrice(_ id: String, access: String, priceFen: Int) async throws -> CreatorWork {
        let data = try await send("/works/\(id)", method: "PATCH",
                                  body: try JSONSerialization.data(withJSONObject: [
                                    "access": access, "price_fen": priceFen,
                                  ]),
                                  contentType: "application/json", authenticated: true)
        return try decode(CreatorWork.self, from: data)
    }

    static func earnings() async throws -> CreatorEarnings {
        try decode(CreatorEarnings.self, from: try await send("/earnings", authenticated: true))
    }

    static func shares() async throws -> [CreatorShare] {
        struct Response: Decodable { let items: [CreatorShare] }
        return try decode(Response.self, from: try await send("/shares", authenticated: true)).items
    }

    /// 服务端会校验来源：只有自己投稿并通过的作品，或后台已授权分享的平台包。
    static func share(workId: String) async throws -> CreatorShare {
        let body = try JSONSerialization.data(withJSONObject: ["work_id": workId])
        return try decode(CreatorShare.self,
                          from: try await send("/shares", method: "POST", body: body,
                                               contentType: "application/json", authenticated: true))
    }

    static func unlist(_ id: String) async throws {        _ = try await send("/works/\(id)/unlist", method: "POST", body: Data("{}".utf8),
                           contentType: "application/json", authenticated: true)
    }

    /// 付费作品设为免费：已审核上架的直接转为普通免费包并退出车机创作者中心，不重新审核。
    static func setFree(_ id: String) async throws {
        _ = try await send("/works/\(id)/set-free", method: "POST", body: Data("{}".utf8),
                           contentType: "application/json", authenticated: true)
    }

    static func relist(_ id: String) async throws {
        _ = try await send("/works/\(id)/relist", method: "POST", body: Data("{}".utf8),
                           contentType: "application/json", authenticated: true)
    }

    static func cover(_ work: CreatorWork) async throws -> Data? {
        guard let coverURL = work.cover_url, let url = URL(string: coverURL) else { return nil }
        let target = url.scheme == nil
            ? ServiceGate.join(url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            : url
        var request = URLRequest(url: target, timeoutInterval: 30)
        if let token { request.setValue(token, forHTTPHeaderField: "X-Creator-Token") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { return nil }
        return data
    }

    // MARK: - 请求

    private static func send(_ path: String, method: String = "GET", body: Data? = nil,
                             contentType: String? = nil, timeout: TimeInterval = 30,
                             authenticated: Bool = false) async throws -> Data {
        guard ServiceGate.enabled else { throw CreatorError.message("当前无法连接服务端，请稍后重试。") }
        var request = URLRequest(url: ServiceGate.join("v1/creator\(path)"), timeoutInterval: timeout)
        request.httpMethod = method
        if authenticated {
            guard let token else { throw CreatorError.message("请先登录创作者账号") }
            request.setValue(token, forHTTPHeaderField: "X-Creator-Token")
        }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        // 从成品任务投稿时服务端还会校验车机设备身份。
        if path == "/works/from-job", let device = KeychainStore.read(deviceTokenAccount), !device.isEmpty {
            request.setValue("Bearer \(device)", forHTTPHeaderField: "Authorization")
        }
        let result: (Data, URLResponse)
        if let body { result = try await URLSession.shared.upload(for: request, from: body) }
        else { result = try await URLSession.shared.data(for: request) }
        guard let http = result.1 as? HTTPURLResponse else { throw CreatorError.message("服务暂不可用，请稍后重试。") }
        if (200..<300).contains(http.statusCode) { return result.0 }
        struct Failure: Decodable { let detail: String?; let message: String? }
        let failure = try? JSONDecoder().decode(Failure.self, from: result.0)
        if http.statusCode == 401 { throw CreatorError.message(failure?.detail ?? "登录已过期，请重新登录") }
        if http.statusCode == 413 { throw CreatorError.message(failure?.detail ?? "上传内容过大，请检查文件大小") }
        throw CreatorError.message(failure?.detail ?? failure?.message ?? "请求失败（\(http.statusCode)），请稍后重试。")
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CreatorError.message("服务返回的数据无法解析，请稍后重试。") }
    }
}
