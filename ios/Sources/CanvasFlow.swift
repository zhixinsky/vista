// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

enum CanvasTheme {
    static let accent = Color(red: 0.0, green: 0.55, blue: 0.58)
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}

struct WallpaperCollection: Identifiable {
    let id: UUID
    let entries: [SavedWallpaper]
    var first: SavedWallpaper { entries[0] }
    var title: String {
        first.customName ?? "CarVista-\(first.created.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))"
    }
    var mode: String {
        let names = Set(entries.map(\.mode))
        if names.contains("车机") { return "车机整屏与 CarPlay 右半" }
        return names.count > 1 ? "深色与浅色" : first.mode
    }
}

extension WorkshopModel {
    var collections: [WallpaperCollection] {
        Dictionary(grouping: history, by: { $0.batchID ?? $0.id }).map {
            WallpaperCollection(id: $0.key, entries: $0.value.sorted { $0.mode < $1.mode })
        }.sorted { $0.first.created > $1.first.created }
    }
}

struct GalleryPick {
    var data: Data
    var source: String
    var assetID: String? = nil
    var cadillacCrop: Bool? = nil
}

struct GalleryImport: Identifiable {
    let id = UUID()
    let data: Data
    var source: String = "gallery"
    var assetID: String? = nil
    var carPhotos: [GalleryPick]? = nil
}

struct CanvasHomeView: View {
    private enum Tab: Hashable { case wallpaper, gallery, history, settings }
    @AppStorage("CCGuideSeen") private var guideSeen = false
    @State private var guide = false
    @State private var tab = Tab.wallpaper
    @State private var gallerySource = WallpaperGalleryView.Source.stock
    @State private var gallerySeriesGroupID: String?
    @State private var galleryImport: GalleryImport?
    @State private var carHistoryRequest: UUID?

    var body: some View {
        TabView(selection: $tab) {
            CompatibleNavigation {
                ComposeWallpaperView(
                    galleryImport: $galleryImport,
                    isVisible: tab == .wallpaper,
                    showsAlignedHeader: true,
                    openGallery: { tab = .gallery },
                    openShared: {
                        gallerySource = .share
                        gallerySeriesGroupID = nil
                        tab = .gallery
                    },
                    openSeries: { parent in
                        gallerySource = parent
                        gallerySeriesGroupID = nil
                        tab = .gallery
                    },
                    openSeriesGroup: { parent, entry in
                        gallerySource = parent
                        gallerySeriesGroupID = entry.id
                        tab = .gallery
                    },
                    openCarHistory: {
                        carHistoryRequest = UUID()
                        tab = .history
                    }
                )
            }
            .tabItem { Label("壁纸", systemImage: "photo.on.rectangle") }.tag(Tab.wallpaper)

            galleryTab
                .tabItem { Label("图库", systemImage: "photo.stack") }.tag(Tab.gallery)

            CompatibleNavigation {
                CanvasHistoryView(showsPageHeader: true, isVisible: tab == .history, carHistoryRequest: carHistoryRequest)
            }
                .tabItem { Label("我的壁纸", systemImage: "photo.stack") }.tag(Tab.history)

            CompatibleNavigation { CanvasSettingsView(isVisible: tab == .settings) }
                .tabItem { Label("设置", systemImage: "gearshape") }.tag(Tab.settings)
        }
        .tint(CanvasTheme.accent)
        .task { if !guideSeen { guide = true } }
        .sheet(isPresented: $guide, onDismiss: { guideSeen = true }) { CanvasGuideView() }
    }

    @ViewBuilder
    private var galleryTab: some View {
        let page = CompatibleNavigation {
            WallpaperGalleryView(use: { pick in
                galleryImport = GalleryImport(data: pick.data, source: pick.source, assetID: pick.assetID)
                tab = .wallpaper
            }, useCarPhotos: { photos in
                guard let first = photos.first else { return }
                galleryImport = GalleryImport(data: first.data, source: first.source, carPhotos: photos)
                tab = .wallpaper
            }, source: $gallerySource, focusSeriesGroupID: $gallerySeriesGroupID, showsGalleryHeader: true)
        }
        if #available(iOS 16, *) {
            page.toolbarBackground(.hidden, for: .tabBar)
        } else {
            page
        }
    }
}

private extension View {
    @ViewBuilder
    func canvasPageHeader<Actions: View>(_ title: String, @ViewBuilder actions: @escaping () -> Actions) -> some View {
        let pageBackground = Color(uiColor: .systemGroupedBackground)
        let content = safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                actions()
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .background(pageBackground, ignoresSafeAreaEdges: .top)
        }
        .background(pageBackground)
        if #available(iOS 16, *) {
            content
                .scrollContentBackground(.hidden)
                .toolbar(.hidden, for: .navigationBar)
        } else {
            content.navigationBarHidden(true)
        }
    }
}

private enum CarWallpaperHistorySyncState: String {
    case pending = "未同步"
    case syncing = "正在同步"
    case synced = "已同步"
}

private struct CarWallpaperJobRow: View {
    let job: ServiceClient.CarWallpaperJob
    let hasCar: Bool
    let push: () -> Void
    let remove: () -> Void

    @State private var preview: UIImage?

    private var ratio: CGFloat {
        guard let first = job.images.first, first.height > 0 else { return 6.5 }
        return CGFloat(first.width) / CGFloat(first.height)
    }

    /// 别克壁纸是 6008×934，凯迪是 8960×1320；按任务图片的实际尺寸判断，别写死。
    private var brand: String {
        let width = job.images.first?.width
        if width == 6008 { return "别克车机主题" }
        if width == 8960 { return "凯迪车机主题" }
        return "车机主题"
    }

    private var statusTitle: String {
        switch job.state {
        case "queued": return "排队中"
        case "building": return "服务器正在制作"
        case "failed": return "制作失败"
        default:
            // 车机只负责取回成品，用户还要在车机「已制作」里点一下才算应用完。
            if job.delivered_at != nil { return "车机已应用" }
            if job.car != nil { return "等待车机应用" }
            return "服务端成品"
        }
    }

    private var working: Bool { job.state == "queued" || job.state == "building" }

    private var statusDetail: String? {
        switch job.state {
        case "building": return job.progress
        case "failed": return job.error
        default: return nil
        }
    }

    private var created: Date { Date(timeIntervalSince1970: job.created_at / 1000) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemFill))
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if let preview {
                        GeometryReader { geometry in
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFit()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                        }
                    } else {
                        Image(systemName: "car").foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "car.fill").font(.caption).foregroundStyle(.secondary)
                Text(brand).font(.subheadline.weight(.semibold)).lineLimit(1)
                tag(job.images.count == 2 ? "双图" : "单图")
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    if working { ProgressView().controlSize(.mini) }
                    Text(statusTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(job.state == "failed" ? Color.red : Color.secondary)
                        .lineLimit(1)
                }
            }

            if let detail = statusDetail, !detail.isEmpty {
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }

            (Text(job.theme_name ?? job.template.title) + Text(" · ")
                + Text(created, format: .dateTime.year().month().day().hour().minute()))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .contextMenu {
            if hasCar {
                Button { push() } label: { Label("推送到当前车机", systemImage: "car") }
            }
            Button(role: .destructive) { remove() } label: { Label("删除", systemImage: "trash") }
        }
        .task(id: job.id) {
            guard preview == nil else { return }
            if let data = try? await ServiceClient.shared.carWallpaperJobPreview(job.id) {
                preview = UIImage(data: data)
            }
        }
    }

    private func tag(_ label: String) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct CarWallpaperHistoryRow: View {
    let id: String
    let count: Int
    let width: Int?
    let height: Int?
    let created: Date?
    let syncState: CarWallpaperHistorySyncState
    let localPreview: URL?
    let localDarkPreview: URL?
    let previewRevision: Int
    let animate: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var darkImage: UIImage?
    @State private var showingDark = false

    private var ratio: CGFloat {
        guard let width, let height, height > 0 else { return 6.5 }
        return CGFloat(width) / CGFloat(height)
    }

    private var brand: String {
        if width == 6008 { return "别克车机主题" }
        if width == 8960 { return "凯迪车机主题" }
        return "车机主题"
    }

    private var statusColor: Color {
        switch syncState {
        case .pending: return .secondary
        case .syncing: return CanvasTheme.accent
        case .synced: return .green
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemFill))
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if let image = showingDark ? darkImage ?? image : image {
                        GeometryReader { geometry in
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .id(showingDark)
                                .transition(.opacity)
                        }
                    } else {
                        Image(systemName: "car").foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "car.fill").font(.caption).foregroundStyle(.secondary)
                Text(brand).font(.subheadline.weight(.semibold)).lineLimit(1)
                tag(count == 2 ? "双图" : "单图")
                Spacer(minLength: 8)
                Text(syncState.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }

            if let created {
                Text(created, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .task(id: "\(localPreview?.absoluteString ?? id)-\(previewRevision)") {
            if image == nil { image = await preview(localPreview, dark: false) }
            if count == 2, darkImage == nil, !Task.isCancelled {
                darkImage = await preview(localDarkPreview, dark: true)
            }
        }
        .task(id: darkImage != nil && animate && !reduceMotion) {
            guard darkImage != nil, animate, !reduceMotion else {
                showingDark = false
                return
            }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                withAnimation(.easeInOut(duration: 0.45)) { showingDark.toggle() }
            }
        }
    }

    private func preview(_ local: URL?, dark: Bool) async -> UIImage? {
        if let local {
            if let image = UIImage(contentsOfFile: local.path) { return image }
            if dark {
                let png = local.deletingLastPathComponent().appendingPathComponent("dark.png")
                if let source = CGImageSourceCreateWithURL(png as CFURL, nil),
                   let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 900
                   ] as CFDictionary) {
                    return UIImage(cgImage: thumb)
                }
            }
        }
        guard let data = try? await ServiceClient.shared.carWallpaperHistoryPreview(work: id, dark: dark),
              !Task.isCancelled else { return nil }
        return UIImage(data: data)
    }

    private func tag(_ label: String) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private enum WallpaperHistoryKind: String, CaseIterable, Identifiable {
    case carPlay = "CarPlay 壁纸", car = "车机壁纸"
    var id: String { rawValue }
}

struct CanvasHistoryView: View {
    var showsPageHeader = false
    var isVisible = true
    let carHistoryRequest: UUID?
    @EnvironmentObject var model: WorkshopModel
    @AppStorage("CarVistaSharedHistory") private var sharedHistory = ""
    @State private var clear = false
    @State private var remove: WallpaperCollection?
    @State private var shareTarget: WallpaperCollection?
    @State private var detailTarget: WallpaperCollection?
    @State private var shareText = ""
    @State private var shareTitle = ""
    @State private var shareAuthor = ""
    @State private var sharingID: UUID?
    @State private var shareNotes: [UUID: String] = [:]
    @State private var historyKind: WallpaperHistoryKind
    @ObservedObject private var carOutbox = CarWallpaperOutbox.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("CarWallpaperBoundCar") private var wallpaperCar = ""
    @State private var carActionError: String?
    @State private var carWorkToDelete: String?
    @State private var carPushTargets: [String: UUID] = [:]
    @State private var carPreviewRevision = 0
    @State private var carWorks: [ServiceClient.CarWallpaperHistoryPage.Work] = []
    @State private var carJobs: [ServiceClient.CarWallpaperJob] = []
    @State private var jobPoll: Task<Void, Never>?
    @State private var carNextOffset: Int?
    @State private var carHistoryLoading = false
    @State private var carHistoryError: String?
    @State private var importingBitmap = false
    @State private var importResult: String?
    @State private var enteringCode = false
    @State private var shareCodeInput = ""
    @State private var codeManifest: ServiceClient.WallpaperCodeManifest?
    @State private var codeLoading = false
    @State private var codePreview: UIImage?
    @State private var codeStatusRevision = 0
    @State private var showCache = false
    @State private var sendingPackage = false

    init(showsPageHeader: Bool = false, isVisible: Bool = true, carHistoryRequest: UUID? = nil) {
        self.showsPageHeader = showsPageHeader
        self.isVisible = isVisible
        self.carHistoryRequest = carHistoryRequest
        _historyKind = State(initialValue: carHistoryRequest == nil ? .carPlay : .car)
    }
    private func hasActiveCode(_ id: UUID) -> Bool {
        _ = codeStatusRevision
        let key = "CarVistaWallpaperCode.\(id.uuidString)"
        return UserDefaults.standard.string(forKey: key) != nil &&
            UserDefaults.standard.double(forKey: key + ".expiry") > Date().timeIntervalSince1970 * 1000
    }
    private var sharedIDs: Set<String> { Set(sharedHistory.split(separator: "|").map(String.init)) }
    @State private var showingUploadedSeries = false
    @State private var showingCreator = false
    @State private var creatorJobID: String?
    private var toolsMenu: some View {
        Menu {
            Button { sendingPackage = true } label: {
                Label("推送壁纸包", systemImage: "car")
            }
            .accessibilityIdentifier("history.car.send")
            Button { creatorJobID = nil; showingCreator = true } label: {
                Label("创作者中心", systemImage: "person.crop.circle.badge.plus")
            }
            Button { showCache = true } label: { Label("壁纸缓存", systemImage: "folder") }
                .accessibilityIdentifier("wallpaper.cache")
            Button { shareCodeInput = ""; enteringCode = true } label: { Label("输入分享码", systemImage: "text.badge.plus") }
            Button { importingBitmap = true } label: { Label("导入 CPBitmap", systemImage: "square.and.arrow.down") }
                .disabled(model.busy)
            Button(role: .destructive) { clear = true } label: { Label("全部清空", systemImage: "trash") }
                .disabled(model.history.isEmpty || model.busy)
        } label: {
            if showsPageHeader {
                HeaderGlassIcon(systemName: "ellipsis", interactive: true)
            } else {
                Label("壁纸工具", systemImage: "ellipsis.circle")
            }
        }
        .accessibilityLabel("壁纸工具")
        .accessibilityIdentifier("history.tools")
    }

    @ViewBuilder
    private var historyPage: some View {
        if showsPageHeader {
            historyList.canvasPageHeader("我的壁纸") { toolsMenu }
        } else {
            historyList
                .navigationTitle("我的壁纸")
                .navigationBarTitleDisplayMode(.inline)
                .compatibleNavigationBarVisible()
                .toolbar { toolsMenu }
        }
    }

    private var historyList: some View {
        List {
            Button { showingUploadedSeries = true } label: {
                Label("管理上传壁纸", systemImage: "rectangle.stack")
            }
            .listRowSeparator(.hidden, edges: .bottom)
            Picker("壁纸类型", selection: $historyKind) {
                ForEach(WallpaperHistoryKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden, edges: historyKind == .carPlay ? .all : .top)
            if let importResult { Text(importResult).font(.footnote).foregroundStyle(.secondary) }
            if codeLoading { ProgressView("正在查询分享码…") }
            if historyKind == .carPlay {
                carPlayHistory
            } else {
                carHistory
            }
        }
        .task(id: isVisible && historyKind == .car && scenePhase == .active) {
            guard isVisible, historyKind == .car, scenePhase == .active else { return }
            repeat {
                await loadCarHistory()
                let car = UUID(uuidString: wallpaperCar)
                let waitingForReceipt = car != nil &&
                    (carWorks.contains { $0.sync_car == car && $0.sync_state == "pending" } ||
                     carOutbox.works.contains { $0.received != true && $0.submittedTo == car })
                let delay: UInt64 = waitingForReceipt ? 10_000_000_000 : 30_000_000_000
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
            } while !Task.isCancelled
        }
        .refreshable {
            if historyKind == .car { await loadCarHistory() }
        }
    }

    @ViewBuilder
    private var carPlayHistory: some View {
        let collections = model.collections
        if collections.isEmpty {
            CompatibleEmptyState("还没有保存的 CarPlay 壁纸", systemImage: "photo.stack",
                                 description: Text("到「壁纸」选择图片，保存后就会出现在这里。"))
                .listRowSeparator(.hidden, edges: .top)
        }
        ForEach(collections) { collection in
            let shared = collection.entries.contains { sharedIDs.contains($0.id.uuidString) } || hasActiveCode(collection.id)
            Button { detailTarget = collection } label: {
                HStack(alignment: .top, spacing: 12) {
                    SavedThumbnail(entry: collection.first).frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 15))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(collection.title).font(.headline).lineLimit(2)
                        Text(collection.first.created, format: .dateTime.year().month().day().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                        Text(collection.first.sharedAuthor.map { "\($0)分享的壁纸" } ?? "本地壁纸")
                            .font(.caption).foregroundStyle(.secondary)
                        if let note = shareNotes[collection.id] {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    if shared {
                        Text("已共享")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(CanvasTheme.accent)
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(CanvasTheme.accent.opacity(0.12), in: Capsule())
                            .fixedSize()
                    }
                }.padding(.vertical, 5)
            }
            .buttonStyle(.plain)
            .listRowSeparator(collection.id == collections.first?.id ? .hidden : .automatic, edges: .top)
            .swipeActions {
                Button("删除") { remove = collection }
                    .tint(.red)
                    .disabled(model.busy)
            }
        }
    }

    private var visibleCarWorkIDs: [String] {
        var dates = Dictionary(carWorks.map { ($0.id, $0.created_at) }, uniquingKeysWith: max)
        for work in carOutbox.works {
            dates[work.id] = work.created.timeIntervalSince1970 * 1000
        }
        return dates.keys.filter { !carOutbox.deleted.contains($0) }.sorted {
            let left = dates[$0] ?? 0
            let right = dates[$1] ?? 0
            return left == right ? $0 > $1 : left > right
        }
    }

    @ViewBuilder
    private var carHistory: some View {
        let ids = visibleCarWorkIDs
        if let carHistoryError {
            Text(carHistoryError).font(.footnote).foregroundStyle(.secondary)
            Button("重试") { Task { await loadCarHistory() } }.disabled(carHistoryLoading)
        } else if ids.isEmpty && carJobs.isEmpty {
            if carHistoryLoading {
                ProgressView("正在加载车机壁纸…")
            } else {
                CompatibleEmptyState("还没有车机壁纸", systemImage: "car",
                                     description: Text("通过「应用车机壁纸」制作的成品会出现在这里。"))
            }
        }
        ForEach(carJobs) { job in
            CarWallpaperJobRow(job: job, hasCar: UUID(uuidString: wallpaperCar) != nil,
                               push: { Task { await pushCarJob(job) } },
                               remove: { Task { await deleteCarJob(job) } })
                .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
                .listRowSeparator(.hidden)
                .contextMenu {
                    Button {
                        creatorJobID = job.id
                        showingCreator = true
                    } label: {
                        Label("发布到在线壁纸", systemImage: "square.and.arrow.up")
                    }
                    .disabled(job.state != "ready")
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button("删除") { Task { await deleteCarJob(job) } }
                        .tint(.red)
                    if job.state == "ready" && job.car == nil && UUID(uuidString: wallpaperCar) != nil {
                        Button("推送") { Task { await pushCarJob(job) } }
                            .tint(CanvasTheme.accent)
                    }
                }
        }
        ForEach(ids, id: \.self) { id in
            let local = carOutbox.works.first { $0.id == id }
            let remote = carWorks.first { $0.id == id }
            let syncState = carSyncState(local: local, remote: remote, id: id)
            let created = local?.created ?? remote.map { Date(timeIntervalSince1970: $0.created_at / 1000) }
            CarWallpaperHistoryRow(id: id, count: local?.modes.count ?? remote?.images.count ?? 1,
                                   width: local?.width ?? remote?.images.first?.width,
                                   height: local?.height ?? remote?.images.first?.height,
                                   created: created,
                                   syncState: syncState, localPreview: local?.preview, localDarkPreview: local?.darkPreview,
                                   previewRevision: carPreviewRevision, animate: isVisible && scenePhase == .active)
                .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: id == ids.last ? 18 : 5, trailing: 12))
                .listRowSeparator(.hidden)
                .contextMenu {
                    Button {
                        Task { await pushCarWork(id, remote: remote) }
                    } label: {
                        Label("推送到当前车机", systemImage: "car")
                    }
                    .disabled(syncState != .pending || carOutbox.busy.contains(id))
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button("删除") { carWorkToDelete = id }
                        .tint(.red)
                        .disabled(carOutbox.busy.contains(id) || carPushTargets[id] != nil)
                    if UUID(uuidString: wallpaperCar) != nil && syncState == .pending {
                        Button("推送") { Task { await pushCarWork(id, remote: remote) } }
                            .tint(CanvasTheme.accent)
                            .disabled(carOutbox.busy.contains(id) || carPushTargets[id] != nil)
                    }
                }
        }
        if let offset = carNextOffset, carHistoryError == nil {
            Button {
                Task { await loadCarHistory(offset: offset) }
            } label: {
                let lineColor = Color.secondary.opacity(0.35)
                HStack(spacing: 12) {
                    LinearGradient(colors: [.clear, lineColor], startPoint: .leading, endPoint: .trailing)
                        .frame(height: 1)
                    Text("上滑加载更多壁纸")
                        .font(.footnote.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                    LinearGradient(colors: [lineColor, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(height: 1)
                }
                .foregroundStyle(CanvasTheme.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(carHistoryLoading)
            .listRowSeparator(.hidden)
            .onAppear {
                Task { await loadCarHistory(offset: offset) }
            }
        }
    }

    private func carSyncState(local: CarWallpaperOutbox.Work?,
                              remote: ServiceClient.CarWallpaperHistoryPage.Work?,
                              id: String) -> CarWallpaperHistorySyncState {
        guard let car = UUID(uuidString: wallpaperCar) else { return .pending }
        if remote?.sync_car == car {
            if remote?.sync_state == "saved" { return .synced }
            if remote?.sync_state == "pending" { return .syncing }
        }
        if carPushTargets[id] == car { return .syncing }
        if remote?.sync_car != car || remote?.sync_state == nil {
            if local?.submittedTo == car { return local?.received == true ? .synced : .syncing }
        }
        if local?.targetCar == car && carOutbox.busy.contains(id) { return .syncing }
        return .pending
    }

    private func pushCarWork(_ id: String, remote: ServiceClient.CarWallpaperHistoryPage.Work?) async {
        guard carPushTargets[id] == nil, !carOutbox.deleted.contains(id), let work = UUID(uuidString: id) else { return }
        guard let car = UUID(uuidString: wallpaperCar) else {
            carActionError = "请先在「设置 → 车机」绑定车机。"
            return
        }
        carPushTargets[id] = car
        defer { carPushTargets[id] = nil }
        do {
            let local = carOutbox.works.first { $0.id == id }
            if remote == nil, let local, local.submittedTo == nil {
                try await carOutbox.sync(id, car: car, retarget: true)
            } else {
                try await ServiceClient.shared.pushCarWallpaperHistory(car: car, work: work)
            }
            await loadCarHistory()
        } catch {
            carActionError = error.localizedDescription
        }
    }

    private func deleteCarWork(_ id: String) {
        do {
            try carOutbox.delete(id)
            Task { await carOutbox.submitDeletion(id) }
        } catch {
            carActionError = error.localizedDescription
        }
    }

    /// 拉服务端任务列表；返回是否还有排队/制作中的任务。
    private func refreshCarJobs() async -> Bool {
        guard let page = try? await ServiceClient.shared.carWallpaperJobs() else { return false }
        carJobs = page.items
        return page.items.contains { $0.state == "queued" || $0.state == "building" }
    }

    /// 制作在服务器上跑，弹窗关掉也继续；这里只负责把进度同步到列表。
    private func pollCarJobs() {
        jobPoll?.cancel()
        jobPoll = Task {
            var rounds = 0
            while !Task.isCancelled && rounds < 200 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { return }
                rounds += 1
                let pending = await refreshCarJobs()
                if !pending { return }
            }
        }
    }

    private func pushCarJob(_ job: ServiceClient.CarWallpaperJob) async {
        guard let car = UUID(uuidString: wallpaperCar) else { return }
        do {
            let updated = try await ServiceClient.shared.pushCarWallpaperJob(job.id, car: car)
            if let index = carJobs.firstIndex(where: { $0.id == updated.id }) { carJobs[index] = updated }
        } catch {
            carHistoryError = error.localizedDescription
        }
    }

    private func deleteCarJob(_ job: ServiceClient.CarWallpaperJob) async {
        do {
            try await ServiceClient.shared.deleteCarWallpaperJob(job.id)
            carJobs.removeAll { $0.id == job.id }
        } catch {
            carHistoryError = error.localizedDescription
        }
    }

    private func loadCarHistory(offset: Int = 0) async {
        guard !carHistoryLoading, offset == 0 || offset == carNextOffset else { return }
        carHistoryLoading = true
        let previouslyReceived = Set(carOutbox.works.filter { $0.received == true }.map(\.id))
        defer { carHistoryLoading = false }
        do {
            var page = try await ServiceClient.shared.carWallpaperHistory(offset: offset)
            var items = page.items
            if offset == 0 {
                // Refresh the loaded pages without shrinking the list while it is being browsed.
                while let next = page.next_offset, items.count < carWorks.count {
                    page = try await ServiceClient.shared.carWallpaperHistory(offset: next)
                    items.append(contentsOf: page.items)
                }
            }
            try Task.checkCancellation()
            var seen = Set<String>()
            carWorks = ((offset == 0 ? [] : carWorks) + items).filter { seen.insert($0.id).inserted }
            if offset == 0 {
                // 服务端任务（含制作中、失败）也列在车机壁纸里；失败不影响作品历史。
                if await refreshCarJobs() { pollCarJobs() }
            }
            carNextOffset = page.next_offset
            if offset == 0 {
                carOutbox.reconcileHistory(carWorks, previouslyReceived: previouslyReceived,
                                           hasMore: page.next_offset != nil)
                carPreviewRevision += 1
            }
            carHistoryError = nil
        } catch {
            if !Task.isCancelled { carHistoryError = "暂时无法加载云端车机壁纸，请检查网络后重试。" }
        }
    }

    var body: some View {
        historyPage
            .onCompatibleChange(of: carHistoryRequest) { _, request in
                if request != nil { historyKind = .car }
            }
            .alert("车机壁纸", isPresented: Binding(
                get: { carActionError != nil },
                set: { if !$0 { carActionError = nil } }
            ), presenting: carActionError) { _ in
                Button("好", role: .cancel) {}
            } message: { Text($0) }
            .alert("删除这张车机壁纸？", isPresented: Binding(
                get: { carWorkToDelete != nil },
                set: { if !$0 { carWorkToDelete = nil } }
            ), presenting: carWorkToDelete) { id in
                Button("删除", role: .destructive) { deleteCarWork(id) }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("支持同步删除的车机会移除「已制作」中的对应成品。已应用的壁纸和恢复备份会保留。")
            }
            .compatibleDestination(isPresented: Binding(
                get: { detailTarget != nil },
                set: { if !$0 { detailTarget = nil; codeStatusRevision += 1 } }
            )) {
                if let collection = detailTarget {
                    WallpaperDetailView(collectionID: collection.id)
                }
            }
            .fileImporter(isPresented: $importingBitmap, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): model.importBitmaps(urls) { importResult = $0 }
                case .failure(let error): importResult = "导入失败：\(error.localizedDescription)"
                }
            }
            .onAppear { codeStatusRevision += 1 }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in codeStatusRevision += 1 }
            .sheet(isPresented: $showingUploadedSeries) { UserSeriesView() }
            .sheet(isPresented: $showingCreator, onDismiss: { creatorJobID = nil }) {
                CreatorCenterView(jobID: creatorJobID)
            }
            .sheet(isPresented: $sendingPackage) { CarWallpaperSendView() }
            .compatibleDestination(isPresented: $showCache) { CacheBrowserView() }
            .alert("输入分享码", isPresented: $enteringCode) {
                TextField("粘贴分享码", text: $shareCodeInput).textInputAutocapitalization(.characters).autocorrectionDisabled()
                Button("查询") { lookupCode() }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: Binding(get: { codeManifest != nil }, set: { if !$0 { codeManifest = nil } })) {
                if let manifest = codeManifest {
                    VStack(spacing: 0) {
                        HStack(alignment: .center, spacing: 12) {
                            let author = manifest.author?.trimmingCharacters(in: .whitespacesAndNewlines)
                            (Text(author?.isEmpty == false ? author! : "车友").bold() + Text("分享的壁纸"))
                                .font(.system(size: 20)).foregroundStyle(.primary)
                                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                            Button("关闭") { codeManifest = nil }
                                .buttonStyle(.plain).foregroundStyle(CanvasTheme.accent)
                                .fixedSize()
                        }
                        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 12)
                        List {
                            if let codePreview { Image(uiImage: codePreview).resizable().scaledToFit().frame(maxHeight: 180) }
                            Text(manifest.title).font(.headline)
                            Text("包含 1 张壁纸")
                            Text("有效期至：\(Date(timeIntervalSince1970: manifest.expires_at / 1000).formatted())")
                            Button("保存到我的壁纸") {
                                let code = shareCodeInput.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").uppercased()
                                codeManifest = nil
                                model.importSharedCode(code, manifest: manifest) { importResult = $0 }
                            }.disabled(model.busy)
                        }
                    }.compatibleDetents([.medium])
                }
            }
            .confirmationDialog("清空所有本地壁纸记录？已应用的车机壁纸和恢复备份会保留。", isPresented: $clear, titleVisibility: .visible) {
                Button("全部清空", role: .destructive) { model.deleteHistory(model.history) }
            }
            .alert("删除这条本地记录？", isPresented: Binding(
                get: { remove != nil },
                set: { if !$0 { remove = nil } }
            ), presenting: remove) { collection in
                Button("删除记录", role: .destructive) { model.deleteHistory(collection.entries) }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $shareTarget) { collection in
                CompatibleNavigation {
                    Form {
                        Section("作者") { TextField("作者，可以留空", text: $shareAuthor) }
                        Section("壁纸名称") { TextField("壁纸名称", text: $shareTitle) }
                        Section {
                            CompatibleMultilineField("写一段介绍，可以留空", text: $shareText, lines: 3...6)
                        } footer: {
                            Text("介绍会显示在图库的精选壁纸里。")
                        }
                    }
                    .navigationTitle("共享壁纸到图库")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { shareTarget = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("共享") {
                                let intro = shareText.trimmingCharacters(in: .whitespacesAndNewlines)
                                shareTarget = nil
                                share(collection, intro: intro)
                            }
                        }
                    }
                }
                .compatibleDetents([.medium])
            }
    }

    private func lookupCode() {
        let code = shareCodeInput.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").uppercased()
        guard code.range(of: "^(?:[A-Z2-9]{8}|CV[A-F0-9]{20})$", options: .regularExpression) != nil else { importResult = "分享码格式无效。"; return }
        codeLoading = true
        Task {
            defer { codeLoading = false }
            do {
                let manifest = try await ServiceClient.shared.wallpaperCode(code)
                let data = try await ServiceClient.shared.wallpaperCodeFile(code, index: 0)
                guard let image = CCEngine.decodeBitmap(data) else { throw URLError(.cannotDecodeContentData) }
                codePreview = image
                codeManifest = manifest
                importResult = nil
            }
            catch { importResult = "分享码不存在、已过期或网络不可用。" }
        }
    }

    private func share(_ collection: WallpaperCollection, intro: String) {
        let shown = collection.entries.first { $0.mode == "车机" } ?? collection.first
        let title = shareTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = shareAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        sharingID = collection.id
        shareNotes[collection.id] = nil
        Task {
            defer { sharingID = nil }
            let ok = await ServiceClient.shared.submitShare(shown, title: title.isEmpty ? collection.title : title, description: intro, author: author)
            shareNotes[collection.id] = ok ? "已共享到图库的「精选壁纸」。" : "共享失败，请检查网络后重试。"
        }
    }
}

private struct SavedThumbnail: View {
    let entry: SavedWallpaper
    var body: some View {
        if let image = UIImage(contentsOfFile: entry.preview.path) { Image(uiImage: image).resizable().scaledToFill() }
        else { Image(systemName: "photo").frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary) }
    }
}

struct WallpaperDetailView: View {
    @EnvironmentObject var model: WorkshopModel
    @AppStorage("CarVistaSharedHistory") private var sharedHistory = ""
    @Environment(\.dismiss) private var dismiss
    let collectionID: UUID
    var startSharing = false
    @State private var applying = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""
    @State private var sharing = false
    @State private var shareNote: String?
    @State private var shareDraft = false
    @State private var shareText = ""
    @State private var shareTitle = ""
    @State private var shareAuthor = ""
    @State private var editingShare = false
    @State private var editingShareID: UUID?
    @State private var confirmingUnshare = false
    @State private var codeBusy = false
    @State private var codeNote: String?
    @State private var codeValue: String?
    @State private var confirmRevokeCode = false
    @State private var showShareCode = false
    private var collection: WallpaperCollection? { model.collections.first { $0.id == collectionID } }
    var body: some View {
        Group {
            if let collection {
                List {
                    Section {
                        let shown = collection.entries.first { $0.mode == "车机" } ?? collection.first
                        SavedThumbnail(entry: shown)
                            .aspectRatio(CGFloat(shown.width) / CGFloat(max(shown.height, 1)), contentMode: .fit).clipped()
                        Text(collection.title).font(.headline)
                        Text("\(shown.width) × \(shown.height)").foregroundStyle(.secondary)
                        if let preset = collection.first.outputPreset { Text("\(preset) · 生成后直接写入").font(.caption).foregroundStyle(.secondary) }
                        if collection.first.preservePixels == true { Text("原尺寸直接写入").font(.caption).foregroundStyle(.secondary) }
                    }
                    Section {
                        if model.supportsCarPlaySystem {
                            Button { applying = true } label: {
                                Label("应用到 CarPlay 壁纸", systemImage: "car.side.fill").font(.headline)
                            }.disabled(model.busy)
                        } else {
                            Text(model.accessPreparationMessage).font(.footnote).foregroundStyle(.secondary)
                        }
                        let shared = collection.entries.contains { sharedHistory.split(separator: "|").contains(Substring($0.id.uuidString)) }
                        Button {
                            prepareShare(collection, shared: shared)
                        } label: {
                            Label(sharing ? "正在处理…" : shared ? "编辑共享" : "共享到图库", systemImage: shared ? "square.and.pencil" : "square.and.arrow.up")
                        }
                        .disabled(model.busy || sharing)
                        if let shareNote { Text(shareNote).font(.footnote).foregroundStyle(.secondary) }
                        if codeValue == nil {
                            Button { generateCode(collection) } label: { Label(codeBusy ? "正在生成分享码…" : "生成分享码", systemImage: "link") }.disabled(codeBusy || model.busy)
                        }
                        if let codeValue {
                            Button { UIPasteboard.general.string = codeValue; showShareCode = true } label: { Label("查看分享码", systemImage: "doc.on.doc") }.disabled(codeBusy)
                        }
                        if let codeNote { Text(codeNote).font(.footnote).foregroundStyle(.secondary) }
                        if let dashboard = collection.entries.first(where: { $0.mode == "车机" }) {
                            CompatibleShareButton(item: dashboard.originalImage) { Label("分享车机整屏图片", systemImage: "photo") }
                        }
                        Button { name = collection.title; renaming = true } label: { Label("重命名", systemImage: "pencil") }.disabled(model.busy)
                    }
                    Section { Button("删除记录", role: .destructive) { deleting = true }.disabled(model.busy) }
                }
            } else { CompatibleEmptyState("记录已删除", systemImage: "photo") }
        }.navigationTitle("壁纸详情").navigationBarTitleDisplayMode(.inline)
            .overlay {
                if showShareCode || confirmRevokeCode {
                    ZStack {
                        Color.black.opacity(0.42).ignoresSafeArea()
                        VStack(spacing: 0) {
                            VStack(spacing: 10) {
                                Text(confirmRevokeCode ? "取消分享码？" : "分享码已复制")
                                    .font(.headline).multilineTextAlignment(.center)
                                if confirmRevokeCode {
                                    Text("取消后，其他人将无法再通过此分享码下载。")
                                        .font(.subheadline).multilineTextAlignment(.center)
                                } else {
                                    Text(codeValue ?? "")
                                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                                        .tracking(3).frame(maxWidth: .infinity)
                                        .lineLimit(1).minimumScaleFactor(0.55).textSelection(.enabled)
                                    Text("有效期 30 天，后续修改不会同步。")
                                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                }
                            }.padding(20).frame(maxWidth: .infinity)
                            Divider()
                            HStack(spacing: 0) {
                                if confirmRevokeCode {
                                    Button("返回") { confirmRevokeCode = false; showShareCode = true }
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                    Divider().frame(height: 48)
                                    Button("确认取消", role: .destructive) { confirmRevokeCode = false; revokeCode() }
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                } else {
                                    Button("取消分享", role: .destructive) { showShareCode = false; confirmRevokeCode = true }
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                    Divider().frame(height: 48)
                                    Button("完成") { showShareCode = false }
                                        .font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48)
                                }
                            }.buttonStyle(.plain)
                        }
                        .frame(maxWidth: 300)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityAddTraits(.isModal)
                }
            }
            .task {
                let expiry = UserDefaults.standard.double(forKey: codeStorageKey + ".expiry")
                if expiry > Date().timeIntervalSince1970 * 1000 { codeValue = UserDefaults.standard.string(forKey: codeStorageKey) }
                else { UserDefaults.standard.removeObject(forKey: codeStorageKey); UserDefaults.standard.removeObject(forKey: codeStorageKey + ".expiry") }
                if startSharing, let collection {
                    let shared = collection.entries.contains { sharedHistory.split(separator: "|").contains(Substring($0.id.uuidString)) }
                    prepareShare(collection, shared: shared)
                }
            }
            .sheet(isPresented: $applying) { if let collection { CompatibleNavigation { ApplyWallpaperView(entries: collection.entries) } } }
            .sheet(isPresented: $shareDraft) {
                CompatibleNavigation {
                    Form {
                        GalleryShareFields(author: $shareAuthor, title: $shareTitle, description: $shareText)
                        if editingShare {
                            Section {
                                Button(role: .destructive) { confirmingUnshare = true } label: {
                                    Text("取消共享").fontWeight(.semibold).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .disabled(sharing)
                            }
                        }
                    }
                    .confirmationDialog("取消共享后，壁纸将从公共图库移除。", isPresented: $confirmingUnshare, titleVisibility: .visible) {
                        Button("确认取消共享", role: .destructive) { removeShare() }
                        Button("返回", role: .cancel) {}
                    }
                    .navigationTitle(editingShare ? "编辑共享" : "共享壁纸到图库")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { shareDraft = false }.disabled(sharing) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(editingShare ? "保存" : "共享") {
                                if let collection { share(collection) }
                            }
                            .disabled(sharing || shareTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        if let shareNote {
                            Text(shareNote).font(.footnote).padding().frame(maxWidth: .infinity)
                                .background(.regularMaterial)
                        }
                    }
                    .interactiveDismissDisabled(sharing)
                }
                .compatibleDetents([.medium])
            }
            .alert("重命名", isPresented: $renaming) {
                TextField("壁纸名称", text: $name)
                Button("保存") { if let collection { model.renameHistory(collection.entries, name: name) } }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("只删除本地记录，车机壁纸与恢复备份会保留。", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除记录", role: .destructive) { if let collection { model.deleteHistory(collection.entries); dismiss() } }
            }
    }

    private var codeStorageKey: String { "CarVistaWallpaperCode.\(collectionID.uuidString)" }
    private func generateCode(_ collection: WallpaperCollection) {
        guard !codeBusy else { return }
        codeBusy = true
        Task {
            defer { codeBusy = false }
            do {
                let entry = collection.entries.first { $0.mode != "车机" } ?? collection.first
                let created = try await ServiceClient.shared.createWallpaperCode(entries: [entry], title: collection.title)
                codeValue = created.code
                UserDefaults.standard.set(created.code, forKey: codeStorageKey)
                UserDefaults.standard.set(created.expires_at, forKey: codeStorageKey + ".expiry")
                UIPasteboard.general.string = created.code
                showShareCode = true
                codeNote = nil
            } catch { codeNote = "生成失败，请检查网络和后台服务。" }
        }
    }
    private func revokeCode() {
        guard let codeValue else { return }
        codeBusy = true
        Task {
            defer { codeBusy = false }
            do {
                try await ServiceClient.shared.revokeWallpaperCode(codeValue)
                UserDefaults.standard.removeObject(forKey: codeStorageKey)
                UserDefaults.standard.removeObject(forKey: codeStorageKey + ".expiry")
                self.codeValue = nil
                codeNote = "分享码已取消。"
            } catch { codeNote = "取消失败，请检查网络。" }
        }
    }

    private func prepareShare(_ collection: WallpaperCollection, shared: Bool) {
        editingShare = shared
        editingShareID = nil
        shareNote = nil
        shareTitle = collection.title
        shareAuthor = ""
        shareText = ""
        if !shared { shareDraft = true; return }
        sharing = true
        Task {
            defer { sharing = false }
            let sharedIDs = Set(sharedHistory.split(separator: "|").map(String.init))
            let candidates = collection.entries.filter { sharedIDs.contains($0.id.uuidString) }
            var found: (UUID, ServiceClient.ShareMetadata)?
            for entry in candidates {
                if let metadata = await ServiceClient.shared.shareMetadata(entry.id) {
                    found = (entry.id, metadata)
                    break
                }
            }
            guard let (id, metadata) = found else {
                shareNote = "无法读取共享信息，请检查网络、登录状态或共享是否仍存在。"
                return
            }
            editingShareID = id
            shareTitle = metadata.title
            shareText = metadata.description
            shareAuthor = metadata.author ?? ""
            shareDraft = true
        }
    }

    private func removeShare() {
        guard let id = editingShareID else { return }
        sharing = true
        shareNote = nil
        Task {
            let ok = await ServiceClient.shared.removeShare(id)
            sharing = false
            if ok {
                shareDraft = false
                shareNote = "已取消共享。"
                editingShareID = nil
            } else {
                shareNote = "取消共享失败，请检查网络后重试。"
            }
        }
    }

    private func share(_ collection: WallpaperCollection) {
        let shown = collection.entries.first { $0.mode == "车机" } ?? collection.first
        sharing = true
        shareNote = nil
        let title = shareTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = shareAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        let intro = shareText.trimmingCharacters(in: .whitespacesAndNewlines)
        let editing = editingShare
        Task {
            defer { sharing = false }
            let ok: Bool
            if editing {
                if let editingShareID {
                    ok = await ServiceClient.shared.updateShare(editingShareID, title: title, description: intro, author: author)
                } else {
                    ok = false
                }
            } else {
                ok = await ServiceClient.shared.submitShare(shown, title: title, description: intro, author: author)
            }
            if ok {
                shareDraft = false
                shareNote = editing ? "共享信息已更新。" : "已共享到图库的「精选壁纸」。"
            } else {
                shareNote = "操作失败，请检查网络后重试。"
            }
        }
    }
}

private struct TargetFamily: Identifiable {
    let id: String
    let targets: [WallpaperTarget]
    var title: String {
        let names = ["Blue": "蓝色", "Purple": "紫色", "Gray": "灰色", "Green": "绿色", "Brown": "棕色", "Red": "红色", "Black": "黑色"]
        for (key, value) in names where id.localizedCaseInsensitiveContains(key) { return "\(value)壁纸" }
        return URL(fileURLWithPath: id).lastPathComponent.replacingOccurrences(of: "CARWallpaper", with: "壁纸 ")
    }
}

private func targetFamilies(_ targets: [WallpaperTarget]) -> [TargetFamily] {
    Dictionary(grouping: targets, by: {
        $0.id.replacingOccurrences(of: "-Dark", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "-Light", with: "", options: .caseInsensitive)
    }).map { TargetFamily(id: $0.key, targets: $0.value) }.sorted { $0.id < $1.id }
}

struct ApplyWallpaperView: View {
    private struct Replacement: Identifiable {
        let id = UUID()
        let name: String
        let targets: [WallpaperTarget]

        var createsCache: Bool { targets.contains(where: \.creatable) }

        /// 确认页每多一行新旧对照就多一张横图，弹窗按行数定高；
        /// 末尾多留一段空间，底部说明文字才不会贴边。
        var sheetHeight: Double { 190 + 152 * Double(max(1, targets.count)) }
    }

    @EnvironmentObject var model: WorkshopModel
    @Environment(\.dismiss) private var dismiss
    let entries: [SavedWallpaper]
    var showsEachAppearance = false
    @State private var repairTargets: [WallpaperTarget] = []
    @State private var confirmRepair = false
    @State private var confirmation: Replacement?
    @State private var confirmedReplacement: Replacement?
    @State private var showRestart = false
    @StateObject private var restartController = RespringController()
    @State private var restartMessage = ""
    @State private var failureMessage: String?
    private var modes: Set<String> { Set(entries.map(\.mode)) }
    var body: some View {
        List {
            Section {
                Text("选择要替换的车机壁纸。原壁纸会自动备份。")
                if let failureMessage {
                    Label(failureMessage, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                }
                if model.busy { ProgressView("正在处理，请保持应用在前台…") }
            }
            if !model.targets.isEmpty {
                Section {
                    Button("重新检查深浅状态") { model.scan(deep: true) }
                        .disabled(model.busy || !model.hasAccessBackend)
                }
            }
            if model.targets.filter(\.editable).isEmpty {
                Section {
                    if !model.targets.isEmpty { Text("找到缓存，但当前格式或尺寸无法替换。请重新查找，或在设置中导出诊断报告。") }
                    if !model.hasAccessBackend {
                        Text(model.accessPreparationMessage)
                    } else if failureMessage == nil {
                        Text(model.message)
                    }
                    Button("重新查找") { model.scan(deep: false) }.disabled(model.busy || !model.hasAccessBackend)
                    Button("继续查找（首次可能需要几分钟）") { model.scan(deep: true) }.disabled(model.busy || !model.hasAccessBackend)
                    if model.busy { Button("停止查找") { CCEngine.cancelScan() } }
                }
            }
            if !model.lastRepairSummary.isEmpty {
                Section("补回结果") { Text(model.lastRepairSummary).font(.footnote) }
            }
            ForEach(targetFamilies(model.targets)) { family in
                Section(family.title) {
                    familyCard(family)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }.navigationTitle("应用到 CarPlay").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() }.disabled(model.busy) }
            .alert("补回已记录的壁纸？", isPresented: $confirmRepair) {
                Button("暂不处理", role: .cancel) { }
                Button("补回 \(repairTargets.count) 个文件") { model.repairMissing(repairTargets) }
            } message: {
                Text("使用本机副本补回缺失位置。副本可能是原始壁纸，补回后可重新选择图片；已有文件不会被覆盖。")
            }
            .interactiveDismissDisabled(model.busy)
            .task {
                guard model.targets.isEmpty,
                      !model.busy, model.hasAccessBackend else { return }
                model.scan(deep: false)
            }
            .modifier(CarPlayRestartPrompt(isPresented: $showRestart, controller: restartController,
                                          message: restartMessage))
            .sheet(item: $confirmation, onDismiss: applyConfirmedReplacement) { replacement in
                CompatibleNavigation {
                    List {
                        Section(replacement.createsCache ? "将写入「\(replacement.name)」" : "将替换「\(replacement.name)」") {
                            ForEach(replacement.targets) { target in
                                let entry = entries.first(where: { $0.mode == target.mode })
                                    ?? (showsEachAppearance ? nil : entries.first)
                                HStack(alignment: .top, spacing: 10) {
                                    sidePreview("新\(target.mode)壁纸") {
                                        ApplyImagePreview(image: entry.flatMap {
                                            UIImage(contentsOfFile: $0.preview.path)
                                        }, height: 120)
                                    }
                                    sidePreview("旧\(target.mode)壁纸") {
                                        ApplyTargetPreview(target: target, height: 120)
                                    }
                                }
                                .listRowSeparator(.hidden)
                            }
                            Text(replacement.createsCache ? "尚未存在的深色或浅色缓存会按对应文件名新建。已有文件会先备份再替换。" : "应用前会自动备份原壁纸。")
                                .font(.footnote).foregroundStyle(.secondary)
                                .listRowSeparator(.hidden)
                        }
                    }.navigationTitle("确认替换").navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("取消") { confirmation = nil } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("确认替换") {
                                    confirmedReplacement = replacement
                                    confirmation = nil
                            }.disabled(model.busy)
                            }
                        }
                }
                .compatibleDetents([.height(replacement.sheetHeight)])
                .compatibleDragIndicator()
            }
    }

    private func applyConfirmedReplacement() {
        guard let replacement = confirmedReplacement else { return }
        confirmedReplacement = nil
        failureMessage = nil
        let requested = replacement.targets.count
        model.applyBatch(entries: entries, targets: replacement.targets) { count in
            guard count > 0 else {
                failureMessage = model.message
                return
            }
            let written = count == requested ? "\(count)" : "\(count)/\(requested)"
            restartMessage = "已写入 \(written) 张壁纸。请重启 CarPlay 使壁纸生效，期间可能短暂黑屏。"
            showRestart = true
        }
    }

    private func choose(_ targets: [WallpaperTarget], name: String) {
        confirmation = Replacement(name: name, targets: targets)
    }

    /// 确认页里新旧两张壁纸并排，各占一半宽度。
    @ViewBuilder
    private func sidePreview<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 4) {
            content()
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func writableTarget(_ mode: String, in family: TargetFamily) -> WallpaperTarget? {
        guard entries.count == 1 || modes.contains(mode) else { return nil }
        let candidates = family.targets.filter { $0.mode == mode }
        if candidates.count > 1 { return nil }
        if let target = candidates.first {
            if target.editable { return target }
            // A remembered slot with no file on disk uses that exact name. Do not
            // offer the old repair-copy action in place of writing the new image.
            guard target.missing else { return nil }
            var raw = target.raw
            raw["create"] = true
            return WallpaperTarget(raw: raw)
        }
        guard let sibling = family.targets.first(where: \.editable) else { return nil }
        return counterpart(of: sibling, mode: mode)
    }

    private func counterpart(of target: WallpaperTarget, mode: String) -> WallpaperTarget? {
        let from = target.mode == "深色" ? "-Dark-" : "-Light-"
        let to = mode == "深色" ? "-Dark-" : "-Light-"
        guard target.name.contains(from) else { return nil }
        let name = target.name.replacingOccurrences(of: from, with: to)
        let directory = (target.id as NSString).deletingLastPathComponent
        let path = (directory as NSString).appendingPathComponent(name)
        return WallpaperTarget(raw: [
            "path": path, "name": name, "mode": mode,
            "width": target.width, "height": target.height, "create": true
        ])
    }

    private func unavailableReason(_ mode: String, in family: TargetFamily) -> String? {
        if writableTarget(mode, in: family)?.creatable == true { return nil }
        let candidates = family.targets.filter { $0.mode == mode }
        guard candidates.count <= 1 else { return "\(mode)位置存在重复记录，请重新查找。" }
        if let target = candidates.first, !target.editable {
            return "\(mode)：\(target.status)"
        }
        guard entries.count == 1 || modes.contains(mode) else { return "当前作品没有\(mode)图片，请先保存对应图片。" }
        return nil
    }

    private func familyCard(_ family: TargetFamily) -> some View {
        let dark = writableTarget("深色", in: family)
        let light = writableTarget("浅色", in: family)
        return VStack(spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                modeCard("浅色", family: family, writable: light)
                modeCard("深色", family: family, writable: dark)
            }
            Button {
                if let dark, let light { choose([dark, light], name: family.title) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.on.square")
                    Text("同时写入浅色与深色")
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .foregroundStyle(CanvasTheme.accent)
                .background(CanvasTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy || dark == nil || light == nil)
            .opacity(model.busy || dark == nil || light == nil ? 0.45 : 1)
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
    }

    private func modeCard(_ mode: String, family: TargetFamily, writable: WallpaperTarget?) -> some View {
        let target = family.targets.first(where: { $0.mode == mode && $0.editable })
            ?? family.targets.first(where: { $0.mode == mode })
        let creating = writable?.creatable == true
        return VStack(spacing: 5) {
            if let target, !creating {
                ApplyTargetPreview(target: target)
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                    .overlay(alignment: .bottomLeading) {
                        if creating {
                            Text("等待写入")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.62), in: Capsule())
                                .padding(6)
                        }
                    }
                    .frame(height: 80)
            }
            Button {
                if let writable { choose([writable], name: family.title) }
            } label: {
                Text("写入\(mode)")
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .foregroundStyle(CanvasTheme.accent)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.busy || writable == nil)
            .opacity(model.busy || writable == nil ? 0.45 : 1)
            if let reason = unavailableReason(mode, in: family) {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let repair = family.targets.first(where: { $0.mode == mode && $0.repairable }) {
                    Button("补回\(mode)") { repairTargets = [repair]; confirmRepair = true }
                        .font(.caption)
                        .disabled(model.busy)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

}

private struct ApplyImagePreview: View {
    let image: UIImage?
    var height: CGFloat = 68

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .blur(radius: 12)
                        .scaleEffect(1.15)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    Color(uiColor: .tertiarySystemFill)
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct ApplyTargetPreview: View {
    let target: WallpaperTarget
    var height: CGFloat = 80
    @State private var image: UIImage?

    private var cacheVersion: NSDictionary {
        target.raw["version"] as? NSDictionary ?? ["path": target.id] as NSDictionary
    }

    var body: some View {
        ApplyImagePreview(image: image, height: height)
        .task(id: cacheVersion) {
            image = nil
            let path = target.id
            let preview = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let full = CCEngine.preview(path), let source = full.cgImage else { return nil }
                let scale = min(1, 640 / CGFloat(max(source.width, source.height)))
                let width = max(1, Int(CGFloat(source.width) * scale))
                let height = max(1, Int(CGFloat(source.height) * scale))
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                context.interpolationQuality = .high
                context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
                return context.makeImage().map { UIImage(cgImage: $0) }
            }.value
            if !Task.isCancelled { image = preview }
        }
    }
}

struct CacheBrowserView: View {
    @EnvironmentObject var model: WorkshopModel
    @State private var previewTarget: WallpaperTarget?
    var body: some View {
        List {
            Section {
                if model.busy { ProgressView("正在查找车机壁纸…"); Button("停止查找") { CCEngine.cancelScan() } }
                if model.targets.isEmpty {
                    Text(!model.hasAccessBackend ? model.accessPreparationMessage : model.message)
                    Button("查找车机壁纸") { model.scan(deep: false) }.disabled(model.busy || !model.hasAccessBackend)
                    Button("继续查找（首次使用）") { model.scan(deep: true) }.disabled(model.busy || !model.hasAccessBackend)
                } else { Text("记录 \(model.targets.count) 个位置 · 可替换 \(model.targets.filter(\.editable).count) 个").foregroundStyle(.secondary) }
            }
            ForEach(targetFamilies(model.targets)) { family in
                Section(family.title) {
                    HStack(alignment: .top, spacing: 12) {
                        cacheColumn(family.targets.filter { $0.mode == "浅色" })
                        cacheColumn(family.targets.filter { $0.mode == "深色" })
                    }
                    ForEach(family.targets.filter { $0.mode != "深色" && $0.mode != "浅色" }) { target in
                        cacheCard(target)
                    }
                }
            }
            Section { NavigationLink { BackupsView() } label: { Label("备份与恢复", systemImage: "arrow.uturn.backward") } }
        }.navigationTitle("CarPlay 壁纸缓存").navigationBarTitleDisplayMode(.inline).compatibleNavigationBarVisible()
            .compatibleDestination(isPresented: Binding(
                get: { previewTarget != nil },
                set: { if !$0 { previewTarget = nil } }
            )) {
                if let target = previewTarget {
                    CacheDetailView(target: target).id(target.id)
                }
            }
            .toolbar { Button("刷新") { model.scan(deep: false) }.disabled(model.busy || !model.hasAccessBackend) }
            .task {
                guard model.targets.isEmpty,
                      !model.busy, model.hasAccessBackend else { return }
                model.scan(deep: false)
            }
    }

    private func cacheColumn(_ targets: [WallpaperTarget]) -> some View {
        VStack(spacing: 12) {
            ForEach(targets) { target in cacheCard(target) }
        }
        .frame(maxWidth: .infinity)
    }

    private func cacheCard(_ target: WallpaperTarget) -> some View {
        Button {
            guard previewTarget == nil else { return }
            previewTarget = target
        } label: {
            VStack(spacing: 5) {
                ApplyTargetPreview(target: target)
                    .overlay(alignment: .topTrailing) {
                        if target.width > 0 && target.height > 0 {
                            Text("\(target.width) × \(target.height)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.72), in: Capsule())
                                .padding(5)
                        }
                    }
                Text(target.mode).font(.caption.weight(.medium))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
    }
}

private struct GalleryShareFields: View {
    @Binding var author: String
    @Binding var title: String
    @Binding var description: String

    var body: some View {
        Section("作者") { TextField("作者，可以留空", text: $author) }
        Section("壁纸名称") { TextField("壁纸名称", text: $title) }
        Section {
            CompatibleMultilineField("写一段介绍，可以留空", text: $description, lines: 3...6)
        } footer: {
            Text("介绍会显示在图库的共享分类里。")
        }
    }
}

private struct CacheDetailView: View {
    let target: WallpaperTarget
    @State private var preview: UIImage?
    @State private var loading = true
    @State private var shareID = UUID()
    @State private var showShare = false
    @State private var sharing = false
    @State private var shared = false
    @State private var shareFailed = false
    @State private var shareTitle = ""
    @State private var shareAuthor = ""
    @State private var shareDescription = ""

    private var trimmedTitle: String { shareTitle.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                if let preview { Image(uiImage: preview).resizable().scaledToFit() }
                else if loading { ProgressView("载入预览…") }
                else { CompatibleEmptyState("暂时无法预览", systemImage: "photo") }
                Text("\(target.mode) · \(target.width) × \(target.height)")
            }
            Section {
                Button {
                    if shareTitle.isEmpty { shareTitle = URL(fileURLWithPath: target.name).deletingPathExtension().lastPathComponent }
                    shareFailed = false
                    showShare = true
                } label: {
                    Label("共享到图库", systemImage: "square.and.arrow.up")
                }
                .disabled(preview == nil || sharing || shared)
                if shared {
                    Text("已共享到图库的「精选壁纸」。").font(.footnote).foregroundStyle(.secondary)
                }
                NavigationLink("从我的壁纸选择") { CanvasHistoryView() }
                NavigationLink("制作新壁纸") { ComposeWallpaperView() }
            }
            Section { DisclosureGroup("文件信息") { Text(target.name).font(.caption); Text(target.id).font(.caption).textSelection(.enabled) } }
        }.navigationTitle("缓存预览").navigationBarTitleDisplayMode(.inline)
            .task { preview = await Task.detached { CCEngine.preview(target.id) }.value; loading = false }
            .sheet(isPresented: $showShare) {
                CompatibleNavigation {
                    Form {
                        GalleryShareFields(author: $shareAuthor, title: $shareTitle, description: $shareDescription)
                            .disabled(sharing)
                        if sharing { ProgressView("正在共享…") }
                        if shareFailed {
                            Text("共享失败，请稍后重试。").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .navigationTitle("共享壁纸到图库")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showShare = false }.disabled(sharing)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("共享", action: share).disabled(sharing || trimmedTitle.isEmpty)
                        }
                    }
                    .interactiveDismissDisabled(sharing)
                }
                .compatibleDetents([.medium])
            }
    }

    private func share() {
        guard let preview, !sharing, !trimmedTitle.isEmpty else { return }
        sharing = true
        shareFailed = false
        let title = trimmedTitle
        let author = shareAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = shareDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            shared = await ServiceClient.shared.submitCacheShare(preview, id: shareID, title: title,
                                                                 description: description, author: author)
            sharing = false
            shareFailed = !shared
            if shared { showShare = false }
        }
    }
}

struct CanvasGuideView: View {
    @EnvironmentObject private var model: WorkshopModel
    @Environment(\.dismiss) private var dismiss
    private let steps = [
        ("生成车机壁纸缓存", "停车后，在车机 CarPlay 的“设置 → 壁纸”中切换几张内置图片壁纸。不同系统的排列可能不同。"),
        ("选择照片", "在“壁纸”里选相册照片，或点“精选壁纸”查看大家共享的壁纸。需要裁剪时点“裁剪”。"),
        ("选择目标并应用", "点“应用到 CarPlay”即可生成文件并选择替换目标，原文件会自动备份。我的壁纸在底部菜单，壁纸缓存在“我的壁纸”右上角菜单里。"),
        ("重启 CarPlay", "替换完成后，在弹窗中点“重启”，再连接车机确认壁纸。若仍显示旧图，请重启 iPhone。需要还原时，可打开“备份与恢复”。")]
    var body: some View {
        CompatibleNavigation {
            List {
                if !model.supportsCarPlaySystem {
                    Section("当前系统") {
                        Text(CarPlayCompatibility.olderSystemFeatures)
                        Text(CarPlayCompatibility.wallpaperSupportRequirement).foregroundStyle(.secondary)
                    }
                }
                Section(model.supportsCarPlaySystem ? "CarPlay 壁纸使用步骤" : "制作与导出") {
                    let visibleSteps = model.supportsCarPlaySystem ? steps : [
                        steps[1],
                        ("保存或导出", "完成裁剪和制作后，在“我的壁纸”查看、分享或导出。")
                    ]
                    ForEach(Array(visibleSteps.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .top, spacing: 15) {
                            Text("\(index + 1)").font(.title3.bold()).foregroundStyle(CanvasTheme.accent)
                                .frame(width: 38, height: 42).background(CanvasTheme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 8) { Text(item.0).font(.headline); Text(item.1).font(.subheadline).foregroundStyle(.secondary) }
                        }.padding(.vertical, 10)
                    }
                }
                Text("你可以随时在“设置”里重新打开此指南。").font(.footnote).foregroundStyle(.secondary)
            }.navigationTitle("使用指南").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("知道了") { dismiss() }.font(.body.weight(.semibold)).accessibilityIdentifier("guide.done") }
        }.tint(CanvasTheme.accent)
    }
}

struct CanvasSettingsView: View {
    var isVisible = true
    @EnvironmentObject var model: WorkshopModel
    @AppStorage("CarWallpaperBoundCar") private var wallpaperCar = ""
    @State private var guide = false
    @State private var logoTaps = 0
    @State private var lastLogoTap = Date.distantPast
    @State private var showingCarActions = false
    @State private var pendingCarAction: CarAction?
    @State private var showingCarBinding = false
    @State private var confirmingUnlink = false
    @State private var unlinking = false
    @State private var carProblem: String?
    @State private var carScreen: CarWallpaperScreen?
    @State private var displayedCar: UUID?

    private enum CarAction {
        case replace, unlink
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    Button(action: registerLogoTap) {
                        Image("BrandMark").resizable().frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 15))
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("settings.logo")
                        .accessibilityLabel("CarVista")
                    VStack(alignment: .leading, spacing: 5) { Text("CarVista").font(.headline); Text("v\(CanvasTheme.version)").font(.subheadline).foregroundStyle(.secondary) }
                }.padding(.vertical, 6)
            }
            Section {
                Button { guide = true } label: { Label("使用指南", systemImage: "book") }
                NavigationLink { SupportedVersionsView() } label: { Label("支持系统版本", systemImage: "iphone") }
                NavigationLink { WallpaperBackgroundRecoveryView(appVersion: model.appVersion) } label: {
                    Label("自动壁纸补回", systemImage: "arrow.clockwise.circle")
                }
                NavigationLink { BackupsView() } label: { Label("备份与恢复", systemImage: "arrow.uturn.backward") }
                NavigationLink { HelpView() } label: { Label("检查与诊断", systemImage: "stethoscope") }
            }
            Section("车机") {
                if let car = UUID(uuidString: wallpaperCar) {
                    let screen = displayedCar == car ? carScreen : ServiceClient.cachedCarWallpaperScreen(car: car)
                    Button { showingCarActions = true } label: {
                        HStack(spacing: 8) {
                            Label("当前车机", systemImage: "car")
                            CarWallpaperPresenceLabel(car: car, showsCapsule: true)
                            Spacer(minLength: 0)
                            Text(screen?.description ?? "尺寸待识别")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(unlinking)
                    .popover(isPresented: $showingCarActions) {
                        if #available(iOS 16.4, *) {
                            carActions.presentationCompactAdaptation(.popover)
                        } else {
                            carActions.compatibleDetents([.medium])
                        }
                    }
                    if unlinking {
                        ProgressView("正在解绑…")
                    }
                } else {
                    Label("未绑定车机", systemImage: "car")
                        .foregroundStyle(.secondary)
                    Button { showingCarBinding = true } label: {
                        Label("绑定车机", systemImage: "link")
                    }
                }
            }
            Section("关于") {
                NavigationLink { AppUpdateView() } label: { Label("检查 App 更新", systemImage: "arrow.down.circle") }
                NavigationLink { SupportAuthorView() } label: { Label("支持 CarVista", systemImage: "cup.and.saucer") }
                Text("基于公开研究实现。感谢 WQFiles 与 worse_query 作者。GPL-3.0-or-later。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("CarVista 错误日志及诊断信息会发送到服务端，用于改进兼容性和优化。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.canvasPageHeader("设置") { EmptyView() }
            .sheet(isPresented: $guide) { CanvasGuideView() }
            .sheet(isPresented: $showingCarBinding) { CarWallpaperBindingSheet() }
            .task(id: isVisible ? wallpaperCar : nil) {
                guard isVisible, let car = UUID(uuidString: wallpaperCar) else { return }
                displayedCar = car
                carScreen = ServiceClient.cachedCarWallpaperScreen(car: car)
                do {
                    let screen = try await ServiceClient.shared.carWallpaperScreen(car: car)
                    if !Task.isCancelled, UUID(uuidString: wallpaperCar) == car { carScreen = screen }
                } catch {
                    // Keep the last detected screen when the server cannot be reached.
                }
            }
            .confirmationDialog("解绑当前车机？", isPresented: $confirmingUnlink, titleVisibility: .visible) {
                Button("解绑车机", role: .destructive) { Task { await unlinkCar() } }
            } message: {
                Text("解绑后旧车将停止接收同步。已制作的壁纸、已替换的壁纸和原车备份会保留。")
            }
            .alert("解绑车机", isPresented: Binding(get: { carProblem != nil }, set: { if !$0 { carProblem = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(carProblem ?? "")
            }
    }

    private var carActions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                pendingCarAction = .replace
                showingCarActions = false
            } label: {
                Label("更换车机", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            Divider()
            Button(role: .destructive) {
                pendingCarAction = .unlink
                showingCarActions = false
            } label: {
                Label("解绑车机", systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                    .foregroundStyle(.red)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(idealWidth: 220)
        .onDisappear {
            guard let action = pendingCarAction else { return }
            pendingCarAction = nil
            switch action {
            case .replace: showingCarBinding = true
            case .unlink: confirmingUnlink = true
            }
        }
    }

    private func unlinkCar() async {
        guard !unlinking, let car = UUID(uuidString: wallpaperCar) else { return }
        unlinking = true
        defer { unlinking = false }
        do {
            try await ServiceClient.shared.unlinkWallpaperCar(car)
            if UUID(uuidString: wallpaperCar) == car { wallpaperCar = "" }
        } catch {
            carProblem = error.localizedDescription
        }
    }

    private func registerLogoTap() {
        let now = Date()
        if now.timeIntervalSince(lastLogoTap) > 1.5 { logoTaps = 0 }
        lastLogoTap = now
        logoTaps += 1
        guard logoTaps >= 5 else { return }
        logoTaps = 0
        model.photoDownloadUnlocked = true
    }
}

struct CompatibilityFeed: Decodable {
    let items: [CompatibleDevice]
    let versions: [String]?
}

struct CompatibleDevice: Decodable, Identifiable {
    let id: String
    let machine: String
    let name: String
    let system: String
}

private struct SupportedVersionsView: View {
    @State private var versions: [String] = []
    @State private var loading = false
    @State private var failed = false
    var body: some View {
        List {
            Section("App 安装与使用") {
                versionRow(CarPlayCompatibility.appSupportSummary, note: "CarVista")
            }
            Section {
                versionRow("iOS 15.0–17.x", note: "Hotd0g（无需载体）")
                versionRow("iOS 18.x", note: "Hotd0g（需 FileProvider 载体）")
                versionRow("iOS 26.0–27.2.x", note: "App Group（worse_query）或 Hotd0g（需载体）")
                versionRow("iOS 27.3 及以上", note: "Hotd0g（需 FileProvider 载体）")
            } header: {
                Text("CarPlay 壁纸操作")
            } footer: {
                Text(CarPlayCompatibility.supportDetails)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Section("CarPlay 壁纸应用成功记录") {
                if !versions.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(versions, id: \.self) { version in
                            Text(version)
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .padding(.horizontal, 10)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.vertical, 4)
                }
                if loading { ProgressView() }
                if failed {
                    Button("加载失败，点击重试") { Task { await reload() } }
                }
            }
        }
        .navigationTitle("支持系统版本")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func versionRow(_ version: String, note: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(version).font(.subheadline.weight(.medium))
            Spacer(minLength: 8)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let feed = try await ServiceClient.shared.compatibility()
            let reported = feed.versions ?? Array(Set(feed.items.map(\.system))).sorted(by: >)
            versions = reported.filter(CarPlayCompatibility.canDisplaySuccessRecord)
        }
        catch { failed = true }
    }
}

// 入口只写「支持」，不写打赏：愿意的人找得到，不想的人不会被打扰。
struct SupportAuthorView: View {
    @State private var saveMessage: String?
    @State private var remoteCode: UIImage?
    // 后台没配图（或网络不可用）时用内置那张兜底。
    private var code: UIImage? { remoteCode ?? UIImage(named: "SupportCode") }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("CarVista 由个人利用业余时间维护，会继续适配新的系统版本。")
                    Text("如果它帮你省下了找壁纸、改壁纸的时间，可以请作者喝杯咖啡。不请也完全不影响使用。")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .padding(.vertical, 4)
            }
            Section {
                if let code {
                    Image(uiImage: code)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 320)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                Button {
                    save()
                } label: {
                    Label("保存到相册", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Text("保存后打开微信，用「扫一扫」右下角的「相册」选择这张图片即可识别。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            } header: {
                Text("请作者喝杯咖啡")
            } footer: {
                Text("感谢每一个愿意支持的人，也感谢只是单纯喜欢这个 App 的人。")
            }
        }
        .navigationTitle("支持 CarVista")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadRemoteCode() }
        .alert("保存到相册",
               isPresented: Binding(get: { saveMessage != nil },
                                    set: { if !$0 { saveMessage = nil } })) {
            Button("好", role: .cancel) { saveMessage = nil }
        } message: {
            Text(saveMessage ?? "")
        }
    }

    @MainActor
    private func loadRemoteCode() async {
        guard remoteCode == nil,
              let path = await ServiceClient.shared.appConfig()?.supportQrUrl,
              let url = Self.codeURL(path),
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let image = UIImage(data: data) else { return }
        remoteCode = image
    }

    private static func codeURL(_ path: String) -> URL? {
        if let url = URL(string: path), url.scheme != nil { return ServiceClient.publicURL(url) }
        return ServiceGate.join(path)
    }

    private func save() {
        guard let image = code else {
            saveMessage = "找不到二维码图片。"
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized else {
                DispatchQueue.main.async { saveMessage = "请先在系统设置中允许 CarVista 添加照片，再试一次。" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, _ in
                DispatchQueue.main.async {
                    saveMessage = success
                        ? "已保存。打开微信 →「扫一扫」→ 右下角「相册」，选中这张图片即可识别。"
                        : "保存没有成功，请重试，或直接长按二维码保存。"
                }
            }
        }
    }
}
