import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 金额统一按分显示成两位小数。
private func money(_ fen: Int) -> String {
    String(format: "%.2f", Double(fen) / 100)
}

/// 创作者中心：登录、我的作品、投稿。iOS 与 H5 共用同一个作者账号。
@MainActor
struct CreatorCenterView: View {
    var jobID: String? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var author: CreatorAuthor?
    @State private var works: [CreatorWork] = []
    @State private var earnings: CreatorEarnings?
    @State private var shares: [CreatorShare] = []
    @State private var loading = false
    @State private var error: String?
    @State private var submit = false
    @State private var busyID: String?
    @State private var loggedIn = CreatorClient.loggedIn

    var body: some View {
        NavigationView {
            Group {
                if !loggedIn {
                    CreatorLoginForm { author in
                        self.author = author
                        loggedIn = true
                        refresh()
                    }
                } else {
                    worksList
                }
            }
            .navigationTitle("创作者中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                // ToolbarContentBuilder 的 if 需要 iOS 16，条件放进 ToolbarItem 的 ViewBuilder 里兼容 iOS 15。
                ToolbarItem(placement: .primaryAction) {
                    if loggedIn {
                        Button {
                            submit = true
                        } label: {
                            Label("投稿", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task {
            if loggedIn {
                await load()
                if jobID != nil { submit = true }
            }
        }
        .sheet(isPresented: $submit) {
            CreatorSubmitView(jobID: jobID) {
                submit = false
                refresh()
            }
        }
    }

    private var worksList: some View {
        List {
            if let error {
                Section {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                    Button("重试") { refresh() }
                }
            }
            if let author {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(author.nickname).font(.headline)
                            Text(author.phone).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("退出") {
                            Task {
                                await CreatorClient.logout()
                                loggedIn = false
                                // if let author 的简写会遮蔽 @State，必须写 self.author。
                                self.author = nil
                                works = []
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            if let earnings {
                Section("收益（\(earnings.from) 至 \(earnings.to)）") {
                    HStack {
                        summaryMetric("成交额", "¥\(money(earnings.summary.sales_fen))")
                        Divider()
                        summaryMetric("作者应得", "¥\(money(earnings.summary.author_fen))")
                        Divider()
                        summaryMetric("待结算", "¥\(money(earnings.summary.pending_fen))")
                        Divider()
                        summaryMetric("已结算", "¥\(money(earnings.summary.settled_fen))")
                    }
                    ForEach(earnings.settlements.prefix(3)) { item in
                        HStack {
                            Text("\(item.period_start) ~ \(item.period_end)").font(.caption)
                            Spacer()
                            Text("¥\(money(item.amount_fen))").font(.caption.monospacedDigit())
                            Text(item.status == "settled" ? "已结算" : "待打款")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text("订单只显示订单号与金额，不包含买家车机编号。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if loading && works.isEmpty {
                Section { ProgressView("正在加载作品…") }
            } else if works.isEmpty {                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("还没有投稿").font(.headline)
                        Text("上传做好的车机壁纸 ZIP，或从车机壁纸成品直接发布。审核通过后会出现在车机在线壁纸里。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("投稿第一套壁纸") { submit = true }
                    }
                    .padding(.vertical, 6)
                }
            }
            ForEach(works) { work in
                CreatorWorkRow(work: work, busy: busyID == work.id,
                               shareStatus: shareStatus(of: work),
                               unlist: { act(work, path: "unlist") },
                               relist: { act(work, path: "relist") },
                               share: { shareWork(work) })
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    private func refresh() {
        Task { await load() }
    }

    private func summaryMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.footnote.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func load() async {
        loading = true
        error = nil
        do {
            author = try await CreatorClient.me()
            works = try await CreatorClient.works()
            earnings = try? await CreatorClient.earnings()
            shares = (try? await CreatorClient.shares()) ?? []
            loggedIn = true
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "加载失败，请重试。"
            if message.contains("登录") {
                loggedIn = false
                CreatorClient.clear()
            } else {
                self.error = message
            }
        }
        loading = false
    }

    /// 只根据分享记录判断，不根据已购买/已收藏/已应用推断分享权。
    private func shareStatus(of work: CreatorWork) -> String? {
        shares.first(where: { $0.work_id == work.id && $0.status != "rejected" })?.status
    }

    private func shareWork(_ work: CreatorWork) {
        guard busyID == nil else { return }
        busyID = work.id
        Task {
            do {
                _ = try await CreatorClient.share(workId: work.id)
                await load()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "分享失败，请重试。"
            }
            busyID = nil
        }
    }

    private func act(_ work: CreatorWork, path: String) {
        guard busyID == nil else { return }
        busyID = work.id
        Task {
            do {
                if path == "unlist" { try await CreatorClient.unlist(work.id) }
                else { try await CreatorClient.relist(work.id) }
                await load()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "操作失败，请重试。"
            }
            busyID = nil
        }
    }
}

// MARK: - 登录

@MainActor
private struct CreatorLoginForm: View {
    let onLogin: (CreatorAuthor) -> Void

    @State private var phone = ""
    @State private var code = ""
    @State private var nickname = ""
    @State private var sending = false
    @State private var busy = false
    @State private var countdown = 0
    @State private var devCode: String?
    @State private var error: String?

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("手机号登录").font(.title2.weight(.semibold))
                    Text("登录后可以投稿车机壁纸、查看审核状态和下载数据。iOS 与 H5 使用同一个作者账号。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 12) {
                    TextField("手机号", text: $phone)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: phone) { value in
                            phone = String(value.filter(\.isNumber).prefix(11))
                        }
                    HStack(spacing: 8) {
                        TextField("验证码", text: $code)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: code) { value in
                                code = String(value.filter(\.isNumber).prefix(6))
                            }
                        Button(sending ? "发送中…" : countdown > 0 ? "\(countdown) 秒" : "获取验证码") {
                            sendCode()
                        }
                        .disabled(sending || countdown > 0 || phone.count != 11)
                    }
                    if let devCode {
                        Text("开发模式验证码：\(devCode)")
                            .font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    TextField("昵称（可选）", text: $nickname)
                        .textFieldStyle(.roundedBorder)
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    Button(busy ? "正在登录…" : "登录 / 注册作者账号") { login() }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                        .disabled(busy || phone.count != 11 || code.count != 6)
                }
                Text("首次登录会自动创建作者账号。免费或付费投稿都需要手机号验证，iOS 与 H5 使用同一个作者账号。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .onReceive(ticker) { _ in if countdown > 0 { countdown -= 1 } }
    }

    private func sendCode() {
        guard !sending else { return }
        sending = true
        error = nil
        Task {
            do {
                devCode = try await CreatorClient.sendCode(phone: phone)
                countdown = 60
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "验证码发送失败"
            }
            sending = false
        }
    }

    private func login() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            do {
                let author = try await CreatorClient.login(phone: phone, code: code, nickname: nickname)
                onLogin(author)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "登录失败"
            }
            busy = false
        }
    }
}

// MARK: - 投稿

@MainActor
private struct CreatorSubmitView: View {
    var jobID: String?
    let onSubmitted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var detail = ""
    @State private var screen = "buick"
    @State private var models = ""
    @State private var zipData: Data?
    @State private var zipName = ""
    @State private var cover: Data?
    @State private var access = "free"
    @State private var price = "9.90"
    @State private var declarationKind = "original"
    @State private var agreed = false
    @State private var pickingZip = false
    @State private var pickingCover = false
    @State private var busy = false
    @State private var error: String?

    private var fromJob: Bool { jobID != nil }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text(fromJob ? "把 App 里已经制作完成的成品直接发布，不用重复上传图片。" : "ZIP 需要符合车机主题结构：<32 位主题 ID>/<主题目录>/，至少包含一个 .kzb。")
                        .font(.footnote).foregroundStyle(.secondary)
                    TextField("作品标题", text: $title)
                    TextField("简介（可选）", text: $detail)
                }
                Section {
                    Picker("车系", selection: $screen) {
                        Text("别克车机").tag("buick")
                        Text("凯迪拉克车机").tag("cadillac")
                    }
                    TextField("适配车系（可选，用顿号或逗号分隔）", text: $models)
                }
                if !fromJob {
                    Section {
                        Button(zipName.isEmpty ? "选择壁纸包 ZIP" : zipName) { pickingZip = true }
                        Button(cover == nil ? "选择封面图（可选）" : "已选择封面图") { pickingCover = true }
                    }
                }
                Section {
                    Picker("声明", selection: $declarationKind) {
                        Text("原创作品").tag("original")
                        Text("已获授权").tag("licensed")
                    }
                    Toggle("我确认拥有该壁纸的版权或完整授权，可授权 CarVista 在车机在线壁纸展示与分发。", isOn: $agreed)
                        .font(.footnote)
                }
                Section {
                    Picker("发布方式", selection: $access) {
                        Text("免费分享").tag("free")
                        Text("付费出售").tag("paid")
                    }
                    if access == "paid" {
                        HStack {
                            Text("售价（元）")
                            Spacer()
                            TextField("9.90", text: $price)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Text("付费作品按套购买，车机扫码支付后永久可用，不占免费额度；分成比例按平台设置计算。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                Section {
                    Button(busy ? "正在提交…" : "提交审核") { submit() }
                        .disabled(busy || !agreed || title.trimmingCharacters(in: .whitespaces).isEmpty
                                  || (!fromJob && zipData == nil))
                }
            }
            .navigationTitle("投稿壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .fileImporter(isPresented: $pickingZip, allowedContentTypes: [.zip]) { result in
                if case .success(let url) = result { loadZip(url) }
            }
            .fileImporter(isPresented: $pickingCover, allowedContentTypes: [.jpeg, .png]) { result in
                if case .success(let url) = result { loadCover(url) }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func loadZip(_ url: URL) {
        error = nil
        guard let data = read(url), !data.isEmpty else {
            self.error = "无法读取这个 ZIP，请重新选择。"
            return
        }
        guard data.count <= 256 * 1024 * 1024 else {
            self.error = "ZIP 不能超过 256 MiB。"
            return
        }
        zipData = data
        zipName = url.lastPathComponent
    }

    private func loadCover(_ url: URL) {
        error = nil
        guard let data = read(url), !data.isEmpty else {
            self.error = "无法读取这张图片，请重新选择。"
            return
        }
        guard data.count <= 45 * 1024 * 1024 else {
            self.error = "封面图不能超过 45 MiB。"
            return
        }
        cover = data
    }

    private func read(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }

    /// 售价输入是元，最多两位小数；服务端只收 100~10000 的整数分。
    private func priceFenValue() -> Int? {
        if access != "paid" { return 0 }
        let text = price.trimmingCharacters(in: .whitespaces)
        guard let yuan = Double(text), yuan >= 1, yuan <= 100 else { return nil }
        let fen = Int((yuan * 100).rounded())
        guard abs(yuan * 100 - Double(fen)) < 0.001 else { return nil }
        return fen
    }

    private func submit() {
        guard !busy else { return }
        guard let priceFen = priceFenValue() else {
            self.error = "售价请填写 1.00 ~ 100.00 元，最多两位小数。"
            return
        }
        busy = true
        error = nil
        let modelList = models.split(whereSeparator: { ",，、;；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        Task {
            do {
                if let jobID {
                    _ = try await CreatorClient.submit(job: jobID, title: title, description: detail,
                                                       screen: screen, models: modelList,
                                                       declarationKind: declarationKind,
                                                       access: access, priceFen: priceFen)
                } else if let zipData = zipData {
                    _ = try await CreatorClient.submit(title: title, description: detail, screen: screen,
                                                       models: modelList, zip: zipData, cover: cover,
                                                       declarationKind: declarationKind,
                                                       access: access, priceFen: priceFen)
                }
                onSubmitted()
                dismiss()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "投稿失败，请重试。"
            }
            busy = false
        }
    }
}

// MARK: - 作品行

@MainActor
private struct CreatorWorkRow: View {
    let work: CreatorWork
    let busy: Bool
    let shareStatus: String?
    let unlist: () -> Void
    let relist: () -> Void
    let share: () -> Void

    @State private var cover: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else {
                        Color.secondary.opacity(0.12)
                    }
                }
                .frame(width: 84, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(work.title).font(.headline).lineLimit(2)
                    Text("\(work.screenTitle) · \(work.car_models.isEmpty ? "未填写车系" : work.car_models.joined(separator: "、"))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(work.statusTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor)
                    if work.access == "paid" {
                        Text("付费 ¥\(money(work.price_fen))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
                Spacer(minLength: 0)
            }
            if let note = work.review_note, !note.isEmpty {
                Text("审核备注：\(note)").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                metric("下载车机", work.stats.download_cars)
                metric("下载成功", work.stats.download_count)
                metric("应用成功", work.stats.apply_count)
            }
            if work.access == "paid" {
                Text("已售 \(work.stats.orders) 份 · 收益 ¥\(money(work.stats.earnings_fen)) · 有效已购 \(work.stats.purchased_cars) 台（未下载 \(work.stats.purchased_not_downloaded) 台）")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if work.status == "approved" {
                    Button("下架") { unlist() }.buttonStyle(.bordered).disabled(busy)
                    if shareStatus == "approved" {
                        Text("分享已通过").font(.caption).foregroundStyle(.secondary)
                    } else if shareStatus == "pending" {
                        Text("分享审核中").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("分享到在线壁纸") { share() }.buttonStyle(.bordered).disabled(busy)
                    }
                } else if work.status == "unlisted" {
                    Button("重新上架") { relist() }.buttonStyle(.borderedProminent).disabled(busy)
                } else if work.status == "frozen" {
                    Text("作品已被冻结，请联系管理员").font(.caption).foregroundStyle(.red)
                } else if work.status == "rejected" {
                    Text("修改后可以重新投稿").font(.caption).foregroundStyle(.secondary)
                }
                if busy { ProgressView() }
            }
        }
        .padding(.vertical, 4)
        .task(id: work.cover_url) {
            if let data = try? await CreatorClient.cover(work), let image = UIImage(data: data) {
                cover = image
            }
        }
    }

    private var statusColor: Color {
        switch work.status {
        case "approved": return .green
        case "rejected", "frozen": return .red
        default: return .secondary
        }
    }

    private func metric(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text("\(value)").font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}
