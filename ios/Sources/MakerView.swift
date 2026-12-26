// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import PhotosUI
import Photos

struct ComposeWallpaperView: View {
    private struct CarPlayOutput {
        let photos: [MakerPhoto]
        let entries: [SavedWallpaper]
    }

    @EnvironmentObject var model: WorkshopModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var galleryImport: GalleryImport?
    private let isVisible: Bool
    private let showsAlignedHeader: Bool
    private let openGallery: (() -> Void)?
    private let openShared: (() -> Void)?
    private let openSeries: ((GalleryCategory) -> Void)?
    private let openSeriesGroup: ((GalleryCategory, SeriesHomeEntry) -> Void)?
    private let openCarHistory: (() -> Void)?
    @State private var photos: [MakerPhoto] = []
    @State private var selection: CompatiblePhoto?
    @State private var current = 0
    @State private var loading = false
    @State private var adjusting = false
    @State private var savingPhoto = false
    @State private var savedToPhotos = false
    @State private var shareCollection: WallpaperCollection?
    @AppStorage("CarVistaSharedHistory") private var sharedHistory = ""
    @State private var cropOrientation = CropOrientationSession()
    @State private var applying = false
    @State private var carPlayOutput: CarPlayOutput?
    @StateObject private var carApplication = CarWallpaperApplication()
    @State private var showingCarApplication = false
    @State private var showingCarHistory = false
    @State private var carHistoryRequest: UUID?
    @State private var notifyCarApplicationResult = false
    @State private var carSizeWarning: String?
    @AppStorage("CarWallpaperBoundCar") private var boundWallpaperCar = ""
    @State private var showingCarBinding = false
    @State private var secondPhotoTarget: MakerPhoto?
    @State private var sharedTop = Array(SharedWallpaper.saved.prefix(10))
    @State private var sharedNote = ""
    @State private var sharedBusy: String?
    @State private var sharedDownloading = false
    @State private var sharedComments: SharedWallpaper?
    @State private var sharedRevision = 0
    @State private var seriesEntries = GalleryCategory.savedSeriesHomeEntries(includeHidden: false)
    @State private var seriesNote = ""
    @State private var seriesVisible = !GalleryCategory.savedSeriesHomeEntries(includeHidden: false).isEmpty
    @State private var problem: String?
    @State private var generated: [UUID: [SavedWallpaper]] = [:]
    @State private var preview: UIImage?
    @State private var previewPhotoID: UUID?
    @State private var previewing = false
    @State private var initialized = false
    @State private var sourcePixels: CGSize?
    @State private var sourcePixelsPhotoID: UUID?
    private var canLoadHome: Bool { isVisible && scenePhase == .active }
    private var photo: MakerPhoto? { photos.indices.contains(current) ? photos[current] : nil }
    private var carPhotos: [MakerPhoto] {
        photo?.carSyncPhotos(in: photos) ?? []
    }
    private var canAddCarPhoto: Bool {
        carPhotos.count == 1 && photos.count < MakerDraft.maximumPhotos
    }
    private var outputSize: CGSize {
        if let crop = photo?.adjustment.pixelCrop { return crop.rect.size }
        guard sourcePixelsPhotoID == photo?.id, let sourcePixels,
              sourcePixels.width > 0, sourcePixels.height > 0 else { return .zero }
        let turns = (((photo?.adjustment.turns ?? 0) % 4) + 4) % 4
        return turns % 2 == 0 ? sourcePixels : CGSize(width: sourcePixels.height, height: sourcePixels.width)
    }
    init(
        galleryImport: Binding<GalleryImport?> = .constant(nil),
        isVisible: Bool = true,
        showsAlignedHeader: Bool = false,
        openGallery: (() -> Void)? = nil,
        openShared: (() -> Void)? = nil,
        openSeries: ((GalleryCategory) -> Void)? = nil,
        openSeriesGroup: ((GalleryCategory, SeriesHomeEntry) -> Void)? = nil,
        openCarHistory: (() -> Void)? = nil
    ) {
        _galleryImport = galleryImport
        self.isVisible = isVisible
        self.showsAlignedHeader = showsAlignedHeader
        self.openGallery = openGallery
        self.openShared = openShared
        self.openSeries = openSeries
        self.openSeriesGroup = openSeriesGroup
        self.openCarHistory = openCarHistory
    }
    private var outputLabel: String {
        guard outputSize.width > 0, outputSize.height > 0 else { return "读取原图尺寸…" }
        return "\(Int(outputSize.width)) × \(Int(outputSize.height))"
    }
    private var locked: Bool { loading || savingPhoto || model.busy }
    private var renderKey: String { "\(photo?.id.uuidString ?? "empty")-\(String(describing: photo?.adjustment))-\(outputLabel)" }

    private var brandTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("CarVista").font(.title.bold())
                Text("v\(CanvasTheme.version)").font(.caption).foregroundStyle(.secondary)
            }
            Text("让你的 CarPlay 焕然一新").foregroundStyle(.secondary)
        }
    }

    private var brandMark: some View {
        Image("BrandMark").resizable()
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 15))
    }

    private var carBindingButton: some View {
        Button { showingCarBinding = true } label: {
            if showsAlignedHeader {
                HeaderGlassIcon(systemName: "qrcode.viewfinder", color: CanvasTheme.accent, interactive: true)
            } else {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(CanvasTheme.accent)
                    .frame(width: 32, height: 32)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("扫码绑定车机")
        .accessibilityIdentifier("maker.bindCar")
    }

    private var wallpaperHeader: some View {
        HStack(alignment: .top, spacing: 14) {
            brandMark
            brandTitle
            Spacer(minLength: 0)
            carBindingButton
        }
        .padding(.top, 8)
        .padding(.bottom, 18)
        .padding(.horizontal, 20)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground), ignoresSafeAreaEdges: .top)
    }

    private var wallpaperContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !showsAlignedHeader {
                    HStack(spacing: 14) {
                        brandMark
                        brandTitle
                    }
                }
                VStack(spacing: 14) {
                    ZoomableWallpaperPreview(image: photos.contains { $0.id == previewPhotoID } ? preview : nil,
                                             resetID: previewPhotoID, crossfades: !reduceMotion)
                        .overlay(alignment: .topLeading) {
                            if photo != nil { previewControls.padding(6) }
                        }
                        .overlay {
                            if photos.isEmpty {
                                Label("选择一张壁纸", systemImage: "photo.on.rectangle.angled")
                                    .font(.headline).frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(cardColor)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if photo != nil {
                                HStack(spacing: 6) {
                                    if previewing {
                                        ProgressView().allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                    Button(role: .destructive) { removeCurrent() } label: { previewControlIcon("xmark") }
                                    .buttonStyle(.plain)
                                    .disabled(locked)
                                    .accessibilityLabel("移除当前照片")
                                    .accessibilityIdentifier("maker.remove")
                                }
                                .padding(6)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("当前壁纸预览")
                        .accessibilityIdentifier("maker.preview")
                    if photo != nil {
                        Text("输出尺寸：\(outputSize == .zero ? "读取中…" : outputLabel)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .accessibilityIdentifier("maker.output")
                    }
                    if let photo {
                        let carPlaySaved = carPlayOutput?.photos == carPhotos || (carPhotos.count == 1 && generated[photo.id] != nil)
                        let shared = generated[photo.id]?.contains { sharedHistory.split(separator: "|").contains(Substring($0.id.uuidString)) } ?? false
                        VStack(spacing: 6) {
                            HStack(spacing: 6) {
                                CompatiblePhotoPicker(selection: $selection) {
                                    Text("更换壁纸").font(.system(size: 15, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                                }.buttonStyle(.borderedProminent).disabled(locked).accessibilityIdentifier("maker.select")
                                    .accessibilityLabel("更换壁纸")
                                Button { adjusting = true } label: {
                                    Text("裁剪调色").font(.system(size: 15, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                                }.buttonStyle(.bordered).disabled(locked)
                                    .accessibilityIdentifier("maker.adjust")
                                Button { prepareShare() } label: {
                                    Text(shared ? "已共享" : "共享").font(.system(size: 15, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                                }.buttonStyle(.bordered).disabled(locked || shared)
                                    .accessibilityIdentifier("wallpaper.share")
                                if model.photoDownloadUnlocked {
                                    Button { downloadPhoto() } label: {
                                        if savingPhoto {
                                            ProgressView().accessibilityLabel("正在保存到相册")
                                        } else {
                                            Text("下载").lineLimit(1)
                                        }
                                    }.buttonStyle(.bordered).disabled(locked)
                                        .accessibilityIdentifier("maker.download")
                                        .accessibilityLabel(savingPhoto ? "正在保存到相册" : "下载")
                                        .accessibilityHint("保存调整后的照片到相册")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            HStack(spacing: 6) {
                                Button { prepareCurrentWallpaper() } label: {
                                    Label(model.supportsCarPlaySystem ? "应用到 CarPlay" : "生成并保存壁纸",
                                          systemImage: "car.side.fill")
                                }
                                .buttonStyle(WallpaperApplyButtonStyle(color: CanvasTheme.accent))
                                .disabled(locked || (!model.supportsCarPlaySystem && carPlaySaved))
                                Button {
                                    prepareCarApplication()
                                } label: {
                                    Label("应用车机壁纸", systemImage: "car")
                                }
                                .buttonStyle(WallpaperApplyButtonStyle(color: .indigo)).disabled(locked)
                                .accessibilityIdentifier("maker.applyCarWallpaper")
                            }
                            if !model.supportsCarPlaySystem, carPlaySaved {
                                Text("已保存到「我的壁纸」").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size: 13, weight: .medium))
                        .controlSize(.small)
                    } else {
                        HStack(spacing: 6) {
                            CompatiblePhotoPicker(selection: $selection) {
                                Label("相册", systemImage: "photo.badge.plus").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).disabled(locked).accessibilityIdentifier("maker.select")
                                .accessibilityLabel("相册")
                            if let openGallery { Button("在线图库", action: openGallery).buttonStyle(.bordered) }
                        }.controlSize(.small)
                    }
                    if let problem { Text(problem).font(.subheadline).foregroundStyle(.red) }
                }.padding(16).frame(maxWidth: .infinity)
                    .background(cardColor, in: RoundedRectangle(cornerRadius: 24))
                    .allowsHitTesting(sharedBusy == nil)

                VStack(alignment: .leading, spacing: 12) {
                    Button { openShared?() } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("精选壁纸").font(.headline).fixedSize(horizontal: true, vertical: false)
                            Text("车友裁剪调色后分享").font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(openShared == nil).accessibilityIdentifier("wallpaper.shared")
                    if !sharedNote.isEmpty {
                        Text(sharedNote).font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(sharedTop) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Button { importShared(item) } label: {
                                        GalleryImage(url: item.previewURL, mode: .fill)
                                            .frame(width: 160, height: 90)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay {
                                                if sharedBusy == item.id && sharedDownloading {
                                                    ZStack {
                                                        Color.black.opacity(0.4)
                                                        VStack(spacing: 6) {
                                                            ProgressView().tint(.white)
                                                            Text("正在下载中").font(.caption.weight(.semibold)).foregroundStyle(.white)
                                                        }
                                                    }.allowsHitTesting(false)
                                                }
                                            }
                                            .contentShape(Rectangle())
                                    }.frame(width: 160, height: 90)
                                        .contentShape(Rectangle())
                                        .buttonStyle(.plain)
                                        .disabled(locked)
                                        .allowsHitTesting(sharedBusy == nil)
                                        .accessibilityLabel("导入\(item.title)")
                                    Text(item.title).font(.caption).lineLimit(1)
                                    HStack {
                                        Label("\(item.likes)", systemImage: "heart").font(.caption2)
                                        Button { sharedComments = item } label: {
                                            Label("\(item.comments ?? 0)", systemImage: "bubble.left").font(.caption2)
                                        }.buttonStyle(.plain).allowsHitTesting(sharedBusy == nil).accessibilityLabel("查看评论")
                                        Spacer(minLength: 0)
                                    }
                                }.frame(width: 160)

                            }
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardColor, in: RoundedRectangle(cornerRadius: 24))
                if seriesVisible {
                    VStack(alignment: .leading, spacing: 12) {
                        Button { openSeriesHeader() } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("系列壁纸").font(.headline).fixedSize(horizontal: true, vertical: false)
                                Text("车友按系列分享").font(.caption).foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(openSeries == nil).accessibilityIdentifier("wallpaper.series")
                        if !seriesNote.isEmpty {
                            Text(seriesNote).font(.caption).foregroundStyle(.secondary)
                        }
                        if seriesEntries.isEmpty && seriesNote.isEmpty {
                            Text("正在加载系列…").font(.caption).foregroundStyle(.secondary)
                        } else if !seriesEntries.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(seriesEntries) { item in
                                        Button { openSeriesGroup?(item.parent, item) } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                GalleryImage(url: item.cover, mode: .fill)
                                                    .frame(width: 160, height: 90)
                                                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                                    .accessibilityHidden(true)
                                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                                    Text(item.title).font(.caption).lineLimit(1)
                                                    Spacer(minLength: 4)
                                                    Text("\(item.count) 张")
                                                        .font(.caption2).foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }.frame(width: 160, alignment: .leading).contentShape(Rectangle())
                                        }.buttonStyle(.plain).disabled(locked || openSeriesGroup == nil)
                                    }
                                }
                            }
                        }
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(cardColor, in: RoundedRectangle(cornerRadius: 24))
                }
                CarPlayStatusCard()
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 20)
            .frame(maxWidth: 680).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .tint(CanvasTheme.accent)
    }

    @ViewBuilder
    private var wallpaperPage: some View {
        if showsAlignedHeader {
            let page = wallpaperContent.safeAreaInset(edge: .top, spacing: 0) { wallpaperHeader }
            if #available(iOS 16, *) {
                page.toolbar(.hidden, for: .navigationBar)
            } else {
                page.navigationBarHidden(true)
            }
        } else {
            wallpaperContent
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .compatibleNavigationBarVisible()
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) { carBindingButton }
                }
        }
    }

    var body: some View {
        wallpaperPage
            .onAppear {
                initialize()
                if canLoadHome { model.refreshHomeCarPlayStatus() }
            }
            .onCompatibleChange(of: isVisible) { _, visible in
                if visible, scenePhase == .active { model.refreshHomeCarPlayStatus() }
            }
            .task(id: canLoadHome ? sharedRevision : nil) {
                guard canLoadHome else { return }
                await loadShared()
            }
            .task(id: canLoadHome ? model.photoDownloadUnlocked : nil) {
                guard canLoadHome else { return }
                await loadSeries(includeHidden: model.photoDownloadUnlocked)
            }
            .alert("已保存到相册", isPresented: $savedToPhotos) { Button("好", role: .cancel) {} }
            .alert("无法应用车机壁纸", isPresented: Binding(
                get: { carSizeWarning != nil },
                set: { if !$0 { carSizeWarning = nil } }
            ), presenting: carSizeWarning) { _ in
                Button("返回调整", role: .cancel) {}
            } message: { warning in
                Text(warning)
            }
            .task(id: galleryImport?.id) { await importGallerySelection() }
            .task(id: selection) { await importSelection() }
            .task(id: photo?.id) { await loadSourcePixels() }
            .task(id: renderKey) { await refreshPreview() }
            .fullScreenCover(isPresented: $adjusting, onDismiss: { cropOrientation.restore() }) {
                if let photo { WallpaperAdjustmentView(photo: photo) { crop, color, cadillac in
                    guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
                    photos[index].adjustment = WallpaperAdjustment(pixelCrop: crop, color: color == .init() ? nil : color)
                    photos[index].cadillacCrop = cadillac
                    generated[photo.id] = nil
                    persist()
                }.modifier(CropLandscapeLayout(session: cropOrientation)) }
            }
            .sheet(isPresented: $applying) {
                if let output = carPlayOutput {
                    CompatibleNavigation {
                        ApplyWallpaperView(entries: output.entries, showsEachAppearance: output.photos.count == 2)
                    }
                }
            }
            .accessibilityHidden(showingCarApplication)
            .overlay {
                if showingCarApplication, let phase = carApplication.phase {
                    CarWallpaperApplyProgress(phase: phase, dismiss: {
                        notifyCarApplicationResult = phase.isWorking
                        showingCarApplication = false
                    }, viewCarHistory: showCarHistory)
                }
            }
            .compatibleDestination(isPresented: $showingCarHistory) {
                CanvasHistoryView(carHistoryRequest: carHistoryRequest)
            }
            .alert(carApplication.phase?.title ?? "应用壁纸", isPresented: Binding(
                get: { notifyCarApplicationResult && carApplication.phase?.isWorking == false },
                set: { if !$0 { notifyCarApplicationResult = false } }
            )) {
                Button("好", role: .cancel) { notifyCarApplicationResult = false }
            } message: {
                Text(carApplication.phase?.detail ?? "")
            }
            .sheet(isPresented: $showingCarBinding) { CarWallpaperBindingSheet() }
            .sheet(item: $secondPhotoTarget) { target in
                MakerSecondPhotoPicker { pick in
                    secondPhotoTarget = nil
                    Task { await addSecondWallpaper(pick, to: target.id) }
                }
            }
            .sheet(item: $shareCollection) { collection in
                ShareWallpaperForm(collection: collection)
            }
            .sheet(item: $sharedComments, onDismiss: { sharedRevision += 1 }) { item in
                ShareCommentsView(item: item)
            }
    }

    private func showCarHistory() {
        notifyCarApplicationResult = false
        showingCarApplication = false
        if let openCarHistory {
            openCarHistory()
        } else {
            carHistoryRequest = UUID()
            showingCarHistory = true
        }
    }

    private func downloadPhoto() {
        guard let photo, !locked else { return }
        savingPhoto = true
        problem = nil
        // 浅色 + 深色是一组车机壁纸，下载时两张一起保存到相册。
        let targets = carPhotos.isEmpty ? [photo] : carPhotos
        Task {
            defer { savingPhoto = false }
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else {
                problem = "无法保存到相册。请在系统设置中允许 CarVista 添加照片。"
                return
            }
            do {
                let saved = try await Task.detached {
                    try targets.map { target in
                        try autoreleasepool {
                            let image = try WallpaperRenderer.render(url: target.url, preset: .original,
                                                                     size: .zero, adjustment: target.adjustment)
                            guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
                            return data
                        }
                    }
                }.value
                try await PHPhotoLibrary.shared().performChanges {
                    for data in saved {
                        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                    }
                }
                savedToPhotos = true
            } catch {
                problem = "保存到相册失败：\(error.localizedDescription)"
            }
        }
    }
    private func prepareCarApplication() {
        if carApplication.phase?.isWorking == true {
            notifyCarApplicationResult = false
            showingCarApplication = true
            return
        }
        let selected = carPhotos
        guard !selected.isEmpty else { return }
        do {
            let size = try CarWallpaperPushSize.require(selected)
            if let car = UUID(uuidString: boundWallpaperCar),
               let screen = ServiceClient.cachedCarWallpaperScreen(car: car) {
                try CarWallpaperPushSize.require(size, on: screen)
            }
            notifyCarApplicationResult = false
            carApplication.start(photos: selected)
            showingCarApplication = true
        } catch {
            carSizeWarning = error.localizedDescription
        }
    }

    private func importGallerySelection() async {
        guard let request = galleryImport else { return }
        initialize()
        while locked {
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
        }
        loading = true
        problem = nil
        defer {
            loading = false
            if !Task.isCancelled, galleryImport?.id == request.id { galleryImport = nil }
        }
        do {
            if let incoming = request.carPhotos {
                try await importCarPhotos(incoming)
                return
            }
            let pick = GalleryPick(data: request.data, source: request.source, assetID: request.assetID)
            let incoming = try await Task.detached { try MakerDraft.importGalleryPhoto(pick) }.value
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: incoming.url)
                return
            }
            try replaceCurrent(with: incoming)
            await ServiceClient.shared.record(type: "import_source", ok: true, payload: [
                "source": request.source, "asset_id": request.assetID ?? ""
            ])
        } catch {
            if !Task.isCancelled { problem = "导入图库照片失败：\(error.localizedDescription)" }
        }
    }

    private func importCarPhotos(_ picks: [GalleryPick]) async throws {
        guard (1...2).contains(picks.count) else { return }
        let group = UUID()
        let imported = try await Task.detached(priority: .userInitiated) {
            try MakerDraft.importCarPhotos(picks, group: group, roles: picks.count == 1 ? [.single] : [.light, .dark])
        }.value
        do {
            try Task.checkCancellation()
            let previous = photo
            let removed = photos.filter { item in
                if let group = previous?.carGroup { return item.carGroup == group }
                return item.id == previous?.id
            }
            var updated = photos.filter { item in !removed.contains { $0.id == item.id } }
            let index = photos.prefix(current).filter { item in !removed.contains { $0.id == item.id } }.count
            updated.insert(contentsOf: imported, at: index)
            guard updated.count <= MakerDraft.maximumPhotos else {
                throw NSError(domain: "CarVistaMaker", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "壁纸页已满，请先移除一张草稿。"
                ])
            }
            try MakerDraft.save(updated)
            discardPhotos(except: updated)
            photos = updated
            current = index
        } catch {
            for item in imported { try? FileManager.default.removeItem(at: item.url) }
            throw error
        }
    }

    private func addSecondWallpaper(_ pick: GalleryPick, to firstID: UUID) async {
        guard !locked, photos.count < MakerDraft.maximumPhotos,
              let index = photos.firstIndex(where: { $0.id == firstID }),
              photos[index].carSyncPhotos(in: photos).count == 1 else { return }
        let group = photos[index].carGroup ?? UUID()
        loading = true
        problem = nil
        defer { loading = false }
        do {
            var incoming = try await Task.detached(priority: .userInitiated) {
                try MakerDraft.importGalleryPhoto(pick)
            }.value
            incoming.carGroup = group
            incoming.carRole = .dark
            var updated = photos
            updated[index].carGroup = group
            updated[index].carRole = .light
            updated.insert(incoming, at: index + 1)
            do { try MakerDraft.save(updated) }
            catch {
                try? FileManager.default.removeItem(at: incoming.url)
                throw error
            }
            photos = updated
            current = index + 1
        } catch { problem = "添加第二张壁纸失败：\(error.localizedDescription)" }
    }
    private func loadShared() async {
        guard ServiceGate.enabled else {
            sharedNote = "当前无法连接后台。"
            sharedTop = []
            return
        }
        guard let remote = await ServiceClient.shared.fetchShares(sort: .likes) else {
            if !Task.isCancelled { sharedNote = "加载失败，请稍后重试。" }
            return
        }
        guard !Task.isCancelled else { return }
        sharedTop = Array(remote.prefix(10))
        sharedNote = remote.isEmpty ? "还没有人精选壁纸。" : ""
    }

    private func loadSeries(includeHidden: Bool) async {
        guard ServiceGate.enabled else {
            seriesVisible = false
            seriesEntries = []
            seriesNote = ""
            return
        }
        let categories = await GalleryCategory.fetch() ?? GalleryCategory.cached
        guard !Task.isCancelled else { return }
        let parents = GalleryCategory.seriesParents(in: categories, includeHidden: includeHidden)
        let entries = await GalleryCategory.fetchSeriesHomeEntries(parents: parents, includeHidden: includeHidden)
        guard !Task.isCancelled else { return }
        seriesEntries = entries
        seriesVisible = !parents.isEmpty
        seriesNote = entries.isEmpty ? "还没有系列壁纸。" : ""
    }

    private func openSeriesHeader() {
        if let parent = seriesEntries.first?.parent {
            openSeries?(parent)
            return
        }
        if let parent = GalleryCategory.seriesParents(in: GalleryCategory.cached, includeHidden: model.photoDownloadUnlocked).first {
            openSeries?(parent)
        }
    }

    private func importShared(_ item: SharedWallpaper) {
        guard !locked, sharedBusy == nil else { return }
        sharedBusy = item.id
        sharedDownloading = CatalogLibrary.savedImage(item.originalURL) == nil
        problem = nil
        Task {
            defer { sharedBusy = nil; sharedDownloading = false }
            do {
                let data = try await CatalogLibrary.cachedOriginalData(item.originalURL)
                sharedDownloading = false
                var incoming = try await Task.detached(priority: .userInitiated) { try MakerDraft.importPhoto(data: data) }.value
                incoming.sourceName = "精选壁纸"
                incoming.remoteSource = "share"
                incoming.remoteAssetID = item.id
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: incoming.url)
                    return
                }
                try replaceCurrent(with: incoming)
            } catch {
                problem = "载入壁纸失败，请重试。"
            }
        }
    }

    private func replaceCurrent(with incoming: MakerPhoto) throws {
        var updated = photos
        var incoming = incoming
        let old = photo
        do {
            if let old, let group = old.carGroup, let role = old.carRole {
                incoming.carGroup = group
                incoming.carRole = role
            }
            if old == nil { updated.append(incoming) } else { updated[current] = incoming }
            try MakerDraft.save(updated)
        } catch {
            try? FileManager.default.removeItem(at: incoming.url)
            throw error
        }
        photos = updated
        if let old {
            generated[old.id] = nil
            try? FileManager.default.removeItem(at: old.url)
        }
    }

    private func discardPhotos(except retained: [MakerPhoto]) {
        for old in photos where !retained.contains(where: { $0.id == old.id }) {
            generated[old.id] = nil
            try? FileManager.default.removeItem(at: old.url)
        }
    }

    private func prepareShare() {
        guard let photo, !locked else { return }
        if let entries = generated[photo.id], let first = entries.first {
            shareCollection = WallpaperCollection(id: first.batchID ?? first.id, entries: entries)
            return
        }
        model.generatePhotos([photo], preset: .original, size: outputSize) { batches in
            guard let entries = batches.first, let first = entries.first else {
                problem = model.message
                return
            }
            generated[photo.id] = entries
            shareCollection = WallpaperCollection(id: first.batchID ?? first.id, entries: entries)
        }
    }

    private func prepareCurrentWallpaper() {
        let selected = carPhotos
        guard let first = selected.first, !locked else { return }
        if carPlayOutput?.photos == selected {
            applying = model.supportsCarPlaySystem
            return
        }
        if selected.count == 1, let entries = generated[first.id] {
            carPlayOutput = CarPlayOutput(photos: selected, entries: entries)
            applying = model.supportsCarPlaySystem
            return
        }
        problem = nil
        let paired = selected.count == 2
        model.generatePhotos(selected, preset: .original, size: .zero, matchCarRoles: paired) { batches in
            let entries = batches.flatMap { $0 }
            guard Set(entries.map(\.mode)) == ["浅色", "深色"] else {
                problem = model.message
                return
            }
            if !paired { generated[first.id] = entries }
            carPlayOutput = CarPlayOutput(photos: selected, entries: entries)
            applying = model.supportsCarPlaySystem
        }
    }
    private var cardColor: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    private func initialize() {
        guard !initialized else { return }; initialized = true
        photos = MakerDraft.load()
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-MakerDualWallpaperUITestFixture") {
            let size = CGSize(width: 640, height: 100)
            let colors: [UIColor] = [.systemOrange, .systemIndigo]
            let photos = colors.map { color in
                let image = UIGraphicsImageRenderer(size: size).image { context in
                    color.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                }
                return image.pngData().map { GalleryPick(data: $0, source: "car_wallpapers") }
            }.compactMap { $0 }
            if let fixtures = try? MakerDraft.importCarPhotos(photos, group: UUID(), roles: [.light, .dark]) {
                self.photos = fixtures
            }
        } else if ProcessInfo.processInfo.arguments.contains("-MakerUITestFixture"), let data = UIImage(named: "BrandMark")?.pngData(),
           let fixture = try? MakerDraft.importPhoto(data: data) {
            photos = [fixture]
        }
        #endif
    }
    private func persist() {
        do { try MakerDraft.save(photos) } catch { problem = "保存照片选择失败：\(error.localizedDescription)" }
    }
    private func removeCurrent() {
        guard photos.indices.contains(current), !locked else { return }
        var updated = photos
        let old = updated.remove(at: current)
        if let group = old.carGroup, let other = updated.firstIndex(where: { $0.carGroup == group }) {
            if updated[other].prefersCarCrop {
                updated[other].carRole = .single
            } else {
                updated[other].carGroup = nil
                updated[other].carRole = nil
            }
        }
        do {
            try MakerDraft.save(updated)
            discardPhotos(except: updated)
            photos = updated
            current = min(current, max(0, photos.count - 1))
        } catch { problem = "无法移除照片：\(error.localizedDescription)" }
    }
    private func importSelection() async {
        guard let item = selection, !locked else { return }
        loading = true
        problem = nil
        defer { loading = false; selection = nil }
        do {
            guard let data = try await item.loadData() else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            var incoming = try await Task.detached(priority: .userInitiated) { try MakerDraft.importPhoto(data: data) }.value
            incoming.sourceName = "相册照片"
            incoming.remoteSource = "photo"
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: incoming.url)
                return
            }
            try replaceCurrent(with: incoming)
        } catch {
            if !(error is CancellationError) { problem = "导入失败：\(error.localizedDescription)" }
        }
    }
    private func loadSourcePixels() async {
        guard let photo else { sourcePixels = nil; sourcePixelsPhotoID = nil; return }
        let url = photo.url
        sourcePixels = nil
        let pixels = try? await Task.detached { try WallpaperRenderer.pixelSize(url) }.value
        if !Task.isCancelled { sourcePixels = pixels; sourcePixelsPhotoID = photo.id }
    }
    private var previewControls: some View {
        let pair = carPhotos
        let otherPhotos = photos.filter { item in !pair.contains { $0.id == item.id } }
        return HStack(spacing: 4) {
            if pair.count == 2 {
                HStack(spacing: 2) {
                    ForEach(pair) { item in
                        let light = item.carRole == .light
                        let selected = item.id == photo?.id
                        Button { selectPreview(item) } label: {
                            Text(light ? "浅色" : "深色")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? Color.black : .white)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 32)
                                .background(selected ? Color.white : .clear, in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier(light ? "maker.wallpaper.light" : "maker.wallpaper.dark")
                    }
                }
                .padding(.horizontal, 3)
                .background {
                    Capsule().fill(.black.opacity(0.18)).frame(height: 38)
                }
            } else if canAddCarPhoto {
                Button { secondPhotoTarget = photo } label: { previewControlIcon("plus") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加一张壁纸")
                    .accessibilityIdentifier("maker.addCarPhoto")
            }
            if !otherPhotos.isEmpty {
                Menu {
                    ForEach(otherPhotos) { item in
                        Button(item.carRole?.title ?? item.sourceName ?? "其他壁纸") { selectPreview(item) }
                    }
                } label: { previewControlIcon("ellipsis") }
                .accessibilityLabel("其他壁纸草稿")
            }
        }
        .disabled(locked)
    }

    private func previewControlIcon(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.7))
            .frame(width: 32, height: 32)
            .background(.black.opacity(0.18), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func selectPreview(_ item: MakerPhoto) {
        if let index = photos.firstIndex(where: { $0.id == item.id }) { current = index }
    }

    private func refreshPreview() async {
        guard let photo else { preview = nil; return }
        previewing = true
        let size = outputSize
        do {
            try await Task.sleep(nanoseconds: 120_000_000)
            let result = try await Task.detached(priority: .userInitiated) {
                try autoreleasepool { try WallpaperRenderer.render(url: photo.url, preset: .original, size: size, adjustment: photo.adjustment) }
            }.value
            try Task.checkCancellation()
            preview = result
            previewPhotoID = photo.id
            previewing = false
        } catch { if !Task.isCancelled { preview = nil; previewing = false; problem = "预览失败：\(error.localizedDescription)" } }
    }
}

private struct MakerSecondPhotoPicker: View {
    let use: (GalleryPick) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = WallpaperGalleryView.Source.stock
    @State private var selection: CompatiblePhoto?
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        CompatibleNavigation {
            VStack(spacing: 0) {
                if loading { ProgressView("正在读取相册照片…").padding(8) }
                if let problem { Text(problem).font(.footnote).padding(8) }
                WallpaperGalleryView(use: use, useCarPhotos: { picks in
                    if let first = picks.first { use(first) }
                }, source: $source, allowsCarDual: false, usesUpdatedCategories: true)
                .disabled(loading)
            }
            .navigationTitle("添加壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    CompatiblePhotoPicker(selection: $selection) { Text("相册") }
                        .disabled(loading)
                }
            }
            .task(id: selection) {
                guard let selection else { return }
                loading = true
                problem = nil
                defer { loading = false; self.selection = nil }
                do {
                    guard let data = try await selection.loadData() else { throw CocoaError(.fileReadCorruptFile) }
                    try Task.checkCancellation()
                    use(GalleryPick(data: data, source: "photo"))
                } catch {
                    if !Task.isCancelled { problem = "无法读取相册照片，请重试。" }
                }
            }
        }
    }
}

private struct WallpaperApplyButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .foregroundStyle(.white)
            .background(color, in: Capsule())
            .contentShape(Capsule())
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.8 : 1)
    }
}
