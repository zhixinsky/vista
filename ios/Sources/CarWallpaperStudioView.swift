// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

private let carWallpaperPageSize = 30
private let carWallpaperPrefetchStep = 6

enum CarWallpaperGalleryCatalog {
    struct SectionChoice: Decodable, Hashable, Identifiable {
        let id: String
        let title: String
        let cadillac: Bool?
        let legacyGroupID: String?
        let description: String?

        static let empty = Self(id: "", title: "", cadillac: nil, legacyGroupID: nil, description: nil)

        enum CodingKeys: String, CodingKey {
            case id, title, cadillac, description
            case legacyGroupID = "legacy_group_id"
        }
    }

    private struct SectionFeed: Decodable { let items: [SectionChoice] }
    struct Pair: Decodable, Identifiable {
        let id: String
        let title: String
        let light: RemoteAsset
        let dark: RemoteAsset
    }

    private struct PairFeed: Decodable { let items: [Pair] }
    private static let sectionCacheKey = "car-pair-groups"

    static func savedSections() -> [SectionChoice]? {
        guard let data = CatalogLibrary.savedData(sectionCacheKey) else { return nil }
        return (try? JSONDecoder().decode(SectionFeed.self, from: data))?.items
    }

    static func sections() async throws -> [SectionChoice] {
        var request = URLRequest(url: ServiceGate.join("v1/car-wallpaper/gallery/pair-groups"), timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await GalleryAccess.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let feed = try JSONDecoder().decode(SectionFeed.self, from: data)
        try Task.checkCancellation()
        CatalogLibrary.rememberData(data, name: sectionCacheKey)
        return feed.items
    }

    static func savedPairs(_ section: SectionChoice) -> [Pair]? {
        guard let data = CatalogLibrary.savedData("car-pairs-\(section.id)") else { return nil }
        return (try? JSONDecoder().decode(PairFeed.self, from: data))?.items
    }

    static func pairs(_ section: SectionChoice) async throws -> [Pair] {
        let url = ServiceGate.join("v1/car-wallpaper/gallery/pairs/\(section.id)")
        let (data, response) = try await GalleryAccess.data(for: URLRequest(url: url, timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let feed = try JSONDecoder().decode(PairFeed.self, from: data)
        try Task.checkCancellation()
        CatalogLibrary.rememberData(data, name: "car-pairs-\(section.id)")
        return feed.items
    }
}

struct CarWallpaperGalleryPicker: View {
    var allowsDual = true
    var compactCategories = false
    let use: ([GalleryPick]) -> Void

    private typealias SectionChoice = CarWallpaperGalleryCatalog.SectionChoice
    private typealias Pair = CarWallpaperGalleryCatalog.Pair
    private struct SectionLink: Identifiable {
        let id: String
        let title: String
    }

    private struct AppearanceChoice {
        let pair: Pair
        let section: SectionChoice
    }

    private struct Import: Identifiable {
        let id = UUID()
        let assets: [RemoteAsset]
        let section: SectionChoice
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sections: [SectionChoice] = []
    @State private var selectedSectionID: String?
    @State private var sectionProblem: String?
    @State private var catalog: [String: [Pair]] = [:]
    @State private var visiblePairCount = carWallpaperPageSize
    @State private var prefetchStart = 0
    @State private var groups = GalleryCategory.savedSeriesGroups(GalleryCategory.carWallpapers.id)
    @State private var uploading = false
    @State private var catalogRevision = 0
    @State private var showDark = false
    @State private var pendingAppearance: AppearanceChoice?
    @State private var download: Import?
    @State private var problem: String?

    private var section: SectionChoice {
        sections.first { $0.id == selectedSectionID } ?? sections.first ?? .empty
    }

    private var legacyGroups: [SeriesGroup] {
        let pairedGroupIDs = Set(sections.compactMap(\.legacyGroupID))
        let pairedTitles = Set(sections.filter { $0.legacyGroupID == nil }.map(\.title))
        return groups.filter { group in
            guard group.hidden == 0 else { return false }
            guard group.id.hasPrefix("nas-") else { return true }
            return !pairedGroupIDs.contains(group.id) && !pairedTitles.contains(group.title)
        }
    }
    private var legacyGroup: SeriesGroup? {
        if let group = legacyGroups.first(where: { $0.id == selectedSectionID }) { return group }
        return sections.isEmpty ? legacyGroups.first : nil
    }
    private var selectedContentID: String { legacyGroup?.id ?? section.id }

    private var upcomingThumbnails: [RemoteAsset] {
        guard legacyGroup == nil, let pairs = catalog[section.id] else { return [] }
        return pairs.dropFirst(prefetchStart).prefix(carWallpaperPrefetchStep * 2).map(\.light)
    }
    private var sectionLinks: [SectionLink] {
        sections.map { SectionLink(id: $0.id, title: $0.title) }
            + legacyGroups.map { SectionLink(id: $0.id, title: $0.title) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: compactCategories ? 8 : 6) {
                            ForEach(sectionLinks) { item in
                                let selected = item.id == selectedContentID
                                Button { selectedSectionID = item.id } label: {
                                    GalleryCategoryPill(title: item.title, selected: selected, compact: compactCategories)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .id(item.id)
                            }
                        }
                    }
                    .onCompatibleChange(of: selectedSectionID) { _, id in
                        if let id { reader.scrollTo(id, anchor: .center) }
                    }
                    .onAppear {
                        if compactCategories, !selectedContentID.isEmpty {
                            reader.scrollTo(selectedContentID, anchor: .center)
                        }
                    }
                }
                GalleryUploadButton { uploading = true }
                    .accessibilityIdentifier("gallery.car.upload")
            }
            .padding(.horizontal, compactCategories ? 16 : nil)
            .disabled(download != nil)
            if legacyGroup == nil, let description = section.description, !description.isEmpty {
                Text(verbatim: description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
                    .accessibilityIdentifier("gallery.car.categoryDescription")
            }
            if let problem = sectionProblem ?? problem {
                Text(problem).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            if legacyGroup != nil {
                legacyGallery
            } else {
                pairedGallery
            }
        }
        .task { await reloadSections() }
        .task { await reloadGroups() }
        .task(id: selectedContentID) {
            problem = nil
            visiblePairCount = carWallpaperPageSize
            prefetchStart = 0
            if legacyGroup == nil && !section.id.isEmpty { await reloadPairs(section) }
        }
        .task(id: upcomingThumbnails) {
            await CatalogLibrary.prefetchThumbnails(upcomingThumbnails)
        }
        .task(id: reduceMotion || legacyGroup != nil ? "" : section.id) {
            showDark = false
            guard !reduceMotion, legacyGroup == nil, !section.id.isEmpty else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                withAnimation(.easeInOut(duration: 0.65)) { showDark.toggle() }
            }
        }
        .task(id: download?.id) {
            guard let download else { return }
            await importPhotos(download)
        }
        .allowsHitTesting(pendingAppearance == nil)
        .accessibilityHidden(pendingAppearance != nil)
        .overlay {
            if let choice = pendingAppearance { appearancePicker(choice) }
        }
        .sheet(isPresented: $uploading, onDismiss: {
            Task {
                await reloadSections()
                await reloadGroups()
                catalogRevision += 1
            }
        }) {
            UserSeriesView(creationParentID: GalleryCategory.carWallpapers.id)
        }
    }

    private func appearancePicker(_ choice: AppearanceChoice) -> some View {
        ZStack {
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    Text("选择壁纸版本")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button { pendingAppearance = nil } label: {
                        Text("取消")
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                Text("这组壁纸有浅色和深色两个版本，请点选一张缩略图。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                appearanceThumbnail(choice.pair.light, title: "浅色壁纸", section: choice.section)
                appearanceThumbnail(choice.pair.dark, title: "深色壁纸", section: choice.section)
            }
            .padding(16)
            .frame(maxWidth: 380)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 20)
            .accessibilityAction(.escape) { pendingAppearance = nil }
        }
    }

    private func appearanceThumbnail(_ asset: RemoteAsset, title: String, section: SectionChoice) -> some View {
        let item = CatalogItem(id: asset.id, title: asset.title, remote: asset)
        let ratio = asset.width > 0 && asset.height > 0
            ? CGFloat(asset.width) / CGFloat(asset.height) : MakerPhoto.carWallpaperSize.width / MakerPhoto.carWallpaperSize.height
        return Button {
            download = Import(assets: [asset], section: section)
            pendingAppearance = nil
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Color(uiColor: .tertiarySystemFill)
                    .aspectRatio(ratio, contentMode: .fit)
                    .overlay { CatalogThumb(item: item) }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var pairedGallery: some View {
        ScrollView {
            if let pairs = catalog[section.id] {
                let pageEnd = visiblePairCount
                let sectionID = section.id
                let visiblePairs = Array(pairs.prefix(pageEnd))
                if let note = compatibilityNote(for: pairs) {
                    GallerySeriesNote(text: note)
                }
                if pairs.isEmpty {
                    Text("暂无此车型的浅深壁纸")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }
                LazyVStack(spacing: 14) {
                    ForEach(visiblePairs) { pair in
                        Button {
                            if allowsDual { download = Import(assets: [pair.light, pair.dark], section: section) }
                            else { pendingAppearance = AppearanceChoice(pair: pair, section: section) }
                        } label: {
                            CarWallpaperPairPreview(light: pair.light, dark: pair.dark, showDark: showDark)
                                .aspectRatio(MakerPhoto.carWallpaperSize, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(pair.title)
                        .onAppear {
                            guard section.id == sectionID else { return }
                            if let index = pairs.firstIndex(where: { $0.id == pair.id }) {
                                let batch = index / carWallpaperPrefetchStep * carWallpaperPrefetchStep
                                if batch > prefetchStart { prefetchStart = batch }
                            }
                            guard pair.id == visiblePairs.last?.id,
                                  visiblePairCount == pageEnd, pageEnd < pairs.count else { return }
                            visiblePairCount = min(pageEnd + carWallpaperPageSize, pairs.count)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .disabled(download != nil)
                if visiblePairCount < pairs.count {
                    Button {
                        visiblePairCount = min(visiblePairCount + carWallpaperPageSize, pairs.count)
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
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            } else if section.id.isEmpty {
                Text("暂无壁纸")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 30)
            } else {
                ProgressView().padding(.top, 30)
            }
        }
        .refreshable {
            let selectedID = section.id
            await reloadSections()
            await reloadGroups()
            if !selectedID.isEmpty, section.id == selectedID, legacyGroup == nil {
                await reloadPairs(section)
            }
        }
        .overlay {
            if download != nil {
                ProgressView("正在载入壁纸…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func compatibilityNote(for pairs: [Pair]) -> String? {
        guard let first = pairs.first else { return nil }
        let width = first.light.width
        let height = first.light.height
        let size = CGSize(width: width, height: height)
        let vehicle: String
        switch size {
        case MakerPhoto.carWallpaperSize: vehicle = "别克"
        case MakerPhoto.cadillacWallpaperSize: vehicle = "凯迪拉克"
        default: return nil
        }
        guard pairs.allSatisfy({ pair in
            pair.light.width == width && pair.light.height == height &&
            pair.dark.width == width && pair.dark.height == height
        }) else { return nil }
        return "壁纸分辨率为 \(width) × \(height) 像素，适用于\(vehicle)大联屏车机。"
    }

    private var legacyGallery: some View {
        VStack(spacing: 8) {
            if let group = legacyGroup {
                if let author = group.author, !author.isEmpty {
                    GallerySeriesNote(text: "作者：\(author)")
                }
                let category = GalleryCategory(id: group.id, title: group.title, kind: "catalog", hidden: group.hidden)
                ServerWallpaperGalleryView(category: category, seriesGrid: true, pageSize: carWallpaperPageSize,
                                           hidesGeneratedTitles: group.isUserSeries, usesCarProduct: true, onRefresh: {
                    await reloadSections()
                    await reloadGroups()
                }) { pick in
                    use([GalleryPick(data: pick.data, source: "car_wallpapers", assetID: pick.assetID)])
                }
                .id("\(group.id)-\(catalogRevision)")
            } else {
                ScrollView {
                    Text("暂无壁纸").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                }
                .refreshable {
                    await reloadSections()
                    await reloadGroups()
                }
            }
        }
    }

    private func reloadSections() async {
        if sections.isEmpty, let cached = CarWallpaperGalleryCatalog.savedSections() {
            applySections(cached)
        }
        guard ServiceGate.enabled else { return }
        do {
            let items = try await CarWallpaperGalleryCatalog.sections()
            try Task.checkCancellation()
            applySections(items)
            sectionProblem = nil
        } catch {
            if !Task.isCancelled && sections.isEmpty { sectionProblem = "暂时无法加载车型分类。" }
        }
    }

    private func applySections(_ items: [SectionChoice]) {
        sections = items
        if let selectedSectionID,
           items.contains(where: { $0.id == selectedSectionID }) || legacyGroups.contains(where: { $0.id == selectedSectionID }) {
            return
        }
        selectedSectionID = items.first?.id ?? legacyGroups.first?.id
    }

    private func reloadPairs(_ brand: SectionChoice) async {
        if let saved = CarWallpaperGalleryCatalog.savedPairs(brand) {
            catalog[brand.id] = saved
        }
        guard ServiceGate.enabled else {
            if catalog[brand.id] == nil { catalog[brand.id] = [] }
            return
        }
        do {
            let items = try await CarWallpaperGalleryCatalog.pairs(brand)
            try Task.checkCancellation()
            catalog[brand.id] = items
            if section == brand { problem = nil }
        } catch {
            guard !Task.isCancelled else { return }
            if catalog[brand.id] == nil { catalog[brand.id] = [] }
            if section == brand { problem = "暂时无法加载双图，请下拉重试。" }
        }
    }

    private func reloadGroups() async {
        if let items = await GalleryCategory.fetchSeriesGroups(GalleryCategory.carWallpapers.id), !Task.isCancelled {
            groups = items
            if let selectedSectionID,
               sections.contains(where: { $0.id == selectedSectionID }) || legacyGroups.contains(where: { $0.id == selectedSectionID }) {
                return
            }
            selectedSectionID = sections.first?.id ?? legacyGroups.first?.id
        }
    }

    private func importPhotos(_ request: Import) async {
        problem = nil
        defer { if download?.id == request.id { download = nil } }
        do {
            var picks: [GalleryPick] = []
            for asset in request.assets {
                let data = try await CatalogLibrary.carProduct(asset, cadillac: request.section.cadillac)
                try Task.checkCancellation()
                picks.append(GalleryPick(data: data, source: "car_wallpapers", assetID: asset.id,
                                         cadillacCrop: request.section.cadillac))
            }
            use(picks)
        } catch {
            if !Task.isCancelled { problem = "载入壁纸失败，请重试。" }
        }
    }
}

private struct CarWallpaperPairPreview: View {
    let light: RemoteAsset
    let dark: RemoteAsset
    let showDark: Bool
    @State private var lightImage: UIImage?
    @State private var darkImage: UIImage?
    @State private var lightFailed = false
    @State private var darkFailed = false
    @State private var requestedDark = false

    private var darkPreviewAsset: RemoteAsset? {
        lightFailed || (requestedDark && lightImage != nil) ? dark : nil
    }

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                GeometryReader { geometry in
                    ZStack {
                        if let image = lightImage ?? darkImage {
                            frame(image, size: geometry.size)
                        }
                        if lightImage != nil, let darkImage {
                            frame(darkImage, size: geometry.size)
                                .opacity(showDark ? 1 : 0)
                        }
                        if lightFailed && darkFailed {
                            Text("缩略图暂时无法加载")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .onAppear { if showDark { requestedDark = true } }
            .onChange(of: showDark) { if $0 { requestedDark = true } }
            .task(id: light) {
                lightFailed = false
                let image = await preview(light)
                if !Task.isCancelled {
                    lightImage = image
                    lightFailed = image == nil
                }
            }
            .task(id: darkPreviewAsset) {
                guard let asset = darkPreviewAsset else { return }
                darkFailed = false
                let image = await preview(asset)
                if !Task.isCancelled {
                    darkImage = image
                    darkFailed = image == nil
                }
            }
    }

    private func preview(_ asset: RemoteAsset) async -> UIImage? {
        let item = CatalogItem(id: asset.id, title: asset.title, remote: asset)
        if let image = await CatalogLibrary.thumbnail(item, timeout: 12) { return image }
        do { try await Task.sleep(nanoseconds: 450_000_000) } catch { return nil }
        return await CatalogLibrary.thumbnail(item, timeout: 12)
    }

    private func frame(_ image: UIImage, size: CGSize) -> some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
    }
}

private struct CarWallpaperBindingFields: View {
    let bind: (String) -> Void
    @State private var code = ""
    @State private var scanning = true
    @State private var showManual = false
    @State private var scanProblem: String?

    private var normalizedCode: String {
        code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    var body: some View {
        Section {
            Text("在车机 CarVista 的「我的壁纸」打开「绑定手机」，扫描车机显示的绑定二维码。")
            if scanning {
                CarWallpaperBindingScanner(completion: scan)
                    .frame(height: 220)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                            .frame(width: 154, height: 154)
                            .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("车机绑定二维码相机")
                    .accessibilityIdentifier("carWallpaper.bindingCamera")
            } else {
                Button {
                    scanProblem = nil
                    scanning = true
                } label: { Label("重新扫码", systemImage: "qrcode.viewfinder") }
            }
            if let scanProblem { Text(scanProblem).foregroundStyle(.secondary) }
            DisclosureGroup("手动输入绑定码", isExpanded: $showManual) {
                TextField("8 位绑定码", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                Button("确认绑定") { submit(normalizedCode) }
                    .disabled(normalizedCode.count != 8)
            }
        }
    }

    private func scan(_ value: String?) {
        guard scanning else { return }
        guard let value else {
            scanning = false
            scanProblem = "相机暂不可用。请检查相机权限，或手动输入绑定码。"
            showManual = true
            return
        }
        guard let match = CarWallpaperBindingQR.code(from: value) else {
            scanning = false
            scanProblem = "请扫描车机「绑定手机」的二维码。"
            return
        }
        code = match
        submit(match)
    }

    private func submit(_ code: String) {
        scanning = false
        scanProblem = nil
        bind(code)
    }
}

private struct CarWallpaperCompatibilityNotice: View {
    var body: some View {
        Section("适配说明") {
            Text("车机壁纸目前仅适配别克和凯迪拉克大联屏车型的 KZB 壁纸格式。请先在车机上自行安装 CarVista 车机版，再同步并应用壁纸。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct CarWallpaperBindingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("CarWallpaperBoundCar") private var carID = ""
    @State private var replacing = UUID(uuidString: UserDefaults.standard.string(forKey: "CarWallpaperBoundCar") ?? "") != nil
    @State private var bindingComplete = false
    @State private var screen: CarWallpaperScreen?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        CompatibleNavigation {
            Form {
                if bindingComplete {
                    Section {
                        Label("已绑定车机", systemImage: "checkmark.circle")
                    }
                } else {
                    CarWallpaperCompatibilityNotice()
                    CarWallpaperBindingFields(bind: bind)
                }
                if let car = UUID(uuidString: carID) {
                    HStack {
                        Text(screen?.description ?? "车机尚未上报屏幕尺寸")
                            .foregroundStyle(.secondary)
                        Spacer()
                        CarWallpaperPresenceLabel(car: car, showsCapsule: true)
                    }
                }
                if busy { ProgressView("正在绑定…") }
                if let problem { Text(problem).foregroundStyle(.secondary) }
                Section {
                    Link(destination: ServiceGate.join("api/app/car-apk/download")) {
                        Label("下载车机版 CarVista", systemImage: "arrow.down.circle")
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(replacing ? "更换车机" : "绑定车机").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
            .task(id: carID) {
                screen = nil
                guard let car = UUID(uuidString: carID) else { return }
                let detected = try? await ServiceClient.shared.carWallpaperScreen(car: car)
                if !Task.isCancelled, UUID(uuidString: carID) == car { screen = detected }
            }
        }
    }

    private func bind(_ code: String) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                carID = try await ServiceClient.shared.bindWallpaperCar(code: code)
                bindingComplete = true
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

struct CarWallpaperPresenceLabel: View {
    let car: UUID
    var showsCapsule = false
    var showsConnectionTitle = false
    var onPresenceChange: ((Bool?) -> Void)? = nil
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @State private var online: Bool?

    var body: some View {
        let title = online.map {
            if showsConnectionTitle { return $0 ? "车机已连接" : "未连接" }
            return $0 ? "在线" : "离线"
        } ?? "状态未知"
        let color = online == true ? Color.green : showsConnectionTitle && online == false ? Color.orange : Color.secondary
        let textColor = showsConnectionTitle && online == true && colorScheme == .light
            ? Color(red: 0.04, green: 0.40, blue: 0.25)
            : color
        Group {
            if showsCapsule {
                HStack(spacing: 5) {
                    if showsConnectionTitle {
                        Circle().fill(color).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                }
                .padding(.horizontal, showsConnectionTitle ? 9 : 7)
                .padding(.vertical, showsConnectionTitle ? 4 : 2)
                .background(color.opacity(0.12), in: Capsule())
            } else {
                Label(title, systemImage: "circle.fill")
            }
        }
            .font(.caption.weight(showsCapsule ? .semibold : .medium))
            .foregroundStyle(textColor)
            .fixedSize()
            .task(id: phase == .active ? car : nil) {
                online = nil
                onPresenceChange?(nil)
                guard phase == .active else { return }
                repeat {
                    let connection = try? await ServiceClient.shared.carWallpaperConnection(car: car)
                    guard !Task.isCancelled else { return }
                    online = connection?.online
                    onPresenceChange?(online)
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                } while !Task.isCancelled
            }
    }
}

struct CarWallpaperDiagnosticsView: View {
    let car: UUID
    @State private var latest: ServiceClient.CarWallpaperDiagnostics?
    @State private var loading = false
    @State private var problem: String?
    @State private var exporting = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if loading { ProgressView("正在读取…") }
                if let problem { Text(problem).foregroundStyle(.secondary) }
                if let latest {
                    Text("上传时间 " + Date(timeIntervalSince1970: latest.uploadedAt / 1000).formatted())
                        .font(.footnote).foregroundStyle(.secondary)
                    Text(verbatim: latest.log)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                } else if !loading && problem == nil {
                    Text("暂无日志。请先在车机 CarVista 的「管理 → 壁纸诊断日志」点「上传到手机」。")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("车机诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { Task { await load() } }.disabled(loading)
            Button("导出") { exporting = true }.disabled(latest == nil || loading)
        }
        .task { await load() }
        .fileExporter(isPresented: $exporting, document: latest.map { CarWallpaperLogDocument(text: $0.log) },
                      contentType: .plainText, defaultFilename: "CarVista-车机壁纸诊断") { result in
            if case .failure(let error) = result { problem = error.localizedDescription }
        }
    }

    @MainActor private func load() async {
        guard !loading else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            latest = try await ServiceClient.shared.carWallpaperDiagnostics(car: car)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct CarWallpaperLogDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

enum CarWallpaperScreen: String, Decodable {
    case buick, cadillac

    var size: CGSize {
        self == .buick ? MakerPhoto.carWallpaperSize : MakerPhoto.cadillacWallpaperSize
    }

    var description: String {
        self == .buick ? "别克 · 6008 × 934" : "凯迪拉克 · 8960 × 1320"
    }
}

enum CarWallpaperPushSize {
    static func require(_ size: CGSize, on screen: CarWallpaperScreen?) throws {
        guard let screen else {
            throw Invalid(message: "已绑定车机尚未识别屏幕尺寸。请打开新版车机 CarVista 并授权原车壁纸目录，然后重试。")
        }
        guard size == screen.size else {
            throw Invalid(message: "当前壁纸为 \(dimensions(size))，已绑定车机需要 \(screen.description)。请按这个尺寸调整壁纸后重试。")
        }
    }

    struct Invalid: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func label(at index: Int, count: Int) -> String {
        guard count == 2 else { return "当前壁纸" }
        return index == 0 ? "浅色壁纸" : "深色壁纸"
    }

    static func require(_ photos: [MakerPhoto]) throws -> CGSize {
        let sizes = try photos.enumerated().map { index, photo in
            let title = label(at: index, count: photos.count)
            do {
                let source = try WallpaperRenderer.pixelSize(photo.url)
                if let crop = photo.adjustment.pixelCrop {
                    guard crop.fits(source) else { throw CocoaError(.fileReadCorruptFile) }
                    return crop.rect.size
                }
                return photo.adjustment.turns.isMultiple(of: 2)
                    ? source : CGSize(width: source.height, height: source.width)
            } catch {
                throw Invalid(message: "无法读取\(title)的尺寸，请重新选择或调整该图片。")
            }
        }
        return try require(sizes: sizes)
    }

    static func require(sizes: [CGSize]) throws -> CGSize {
        guard (1...2).contains(sizes.count), let first = sizes.first else {
            throw Invalid(message: "请选择一张壁纸，或一组浅色和深色壁纸。")
        }
        let supported = [MakerPhoto.carWallpaperSize, MakerPhoto.cadillacWallpaperSize]
        let invalid = sizes.indices.filter { !supported.contains(sizes[$0]) }
        if !invalid.isEmpty {
            let details = invalid.map { "\(label(at: $0, count: sizes.count))为 \(dimensions(sizes[$0]))。" }
            let target = sizes.first(where: { supported.contains($0) }).map { "统一为 \(dimensions($0))" }
                ?? "调整为别克 6008 × 934 或凯迪拉克 8960 × 1320"
            throw Invalid(message: (details + ["请将上述壁纸\(target)后重试。"]).joined(separator: "\n"))
        }
        if let second = sizes.dropFirst().first, first != second {
            throw Invalid(message: "浅色壁纸为 \(dimensions(first))，深色壁纸为 \(dimensions(second))。请调整深色壁纸以匹配浅色，或把浅色调整为深色的尺寸。")
        }
        return first
    }

    private static func dimensions(_ size: CGSize) -> String {
        "\(Int(size.width)) × \(Int(size.height))"
    }
}

@MainActor
final class CarWallpaperApplication: ObservableObject {
    enum Phase: Hashable {
        case preparing
        case building
        case delivering
        case success(received: Bool)
        case saved(bound: Bool)
        case failed(title: String, detail: String)

        var isWorking: Bool {
            self == .preparing || self == .building || self == .delivering
        }

        var title: String {
            switch self {
            case .preparing: return "正在上传图片"
            case .building: return "服务器正在制作壁纸"
            case .delivering: return "正在推送到车机"
            case .success(let received): return received ? "壁纸应用成功" : "壁纸已提交"
            case .saved(let bound): return bound ? "车机壁纸已保存" : "车机未绑定"
            case .failed(let title, _): return title
            }
        }

        var detail: String {
            switch self {
            case .preparing: return "正在把处理好的壁纸发送到服务器…"
            case .building: return "成品包生成后会自动推送到车机。"
            case .delivering: return "服务器已生成成品，正在等待车机接收同步。"
            case .success(let received):
                return received ? "壁纸已成功推送到车机。" : "壁纸已成功提交，车机将自动同步。"
            case .saved(let bound):
                return bound ? "成品已保存，可在「我的壁纸」查看或推送。" : "成品已在服务器制作完成，绑定车机后车机会自动同步。"
            case .failed(_, let detail): return detail
            }
        }
    }

    @Published private(set) var phase: Phase?

    func start(photos: [MakerPhoto]) {
        guard phase?.isWorking != true else { return }
        let targetCar = UUID(uuidString: UserDefaults.standard.string(forKey: "CarWallpaperBoundCar") ?? "")
        phase = .preparing
        Task {
            do {
                let images = try await Task.detached(priority: .userInitiated) {
                    try CarWallpaperPushSize.require(photos)
                    let modes = photos.count == 2 ? ["light", "dark"] : ["single"]
                    return try photos.enumerated().map { index, photo in
                        let image = try WallpaperRenderer.render(url: photo.url, preset: .original,
                                                                 size: .zero, adjustment: photo.adjustment)
                        guard let data = image.jpegData(compressionQuality: 0.95) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        return (modes[index], data)
                    }
                }.value
                phase = .building
                var job = try await ServiceClient.shared.createCarWallpaperJob(
                    name: nil, car: targetCar, images: images)
                // 出包在服务器上跑，轮询到完成为止；带上车机时任务一完成车机就会取走。
                var checks = 0
                while (job.state == "queued" || job.state == "building") && checks < 120 {
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    job = try await ServiceClient.shared.carWallpaperJob(job.id)
                    checks += 1
                }
                if job.state == "ready" {
                    // 车机每 15 秒取一次包：短暂等待回执，超时后按已提交处理，避免进度窗长时间停在“推送到车机”。
                    phase = .delivering
                    var waits = 0
                    while targetCar != nil, job.delivered_at == nil, waits < 10 {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        guard !Task.isCancelled else { break }
                        if let latest = try? await ServiceClient.shared.carWallpaperJob(job.id) { job = latest }
                        waits += 1
                    }
                    if targetCar != nil && job.car == nil {
                        // 车机 ID 没落进任务，车机永远不会来取包，不能报「已提交」。
                        phase = .failed(title: "没有挂到车机", detail: "服务端没收到绑定车机信息，请重新绑定车机后再试。")
                    } else {
                        phase = targetCar == nil ? .saved(bound: false) : .success(received: job.delivered_at != nil)
                    }
                } else if job.state == "failed" {
                    phase = .failed(title: "制作失败", detail: job.error ?? "服务器制作失败，请稍后重试。")
                } else {
                    phase = .failed(title: "制作超时", detail: "服务器还在制作，车机下次联网时会自动同步。")
                }
            } catch {
                phase = .failed(title: "制作失败", detail: error.localizedDescription)
            }
        }
    }
}

struct CarWallpaperApplyProgress: View {
    let phase: CarWallpaperApplication.Phase
    let dismiss: () -> Void
    let viewCarHistory: () -> Void
    @AppStorage("CarWallpaperBoundCar") private var carID = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var presence: (car: UUID, online: Bool)?

    private let accent = Color(red: 0.04, green: 0.60, blue: 0.58)
    private let success = Color(red: 0.10, green: 0.68, blue: 0.38)
    private let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

    private var car: UUID? { UUID(uuidString: carID) }
    private var online: Bool? {
        guard let presence, presence.car == car else { return nil }
        return presence.online
    }

    private var showsConnectionResult: Bool {
        switch phase {
        case .saved, .success(received: false): return car == nil || online == false
        default: return false
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                card
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background {
            Color.black.opacity(0.15)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Group {
                if phase.isWorking {
                    workingContent
                } else if showsConnectionResult {
                    connectionResult
                } else {
                    resultContent
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
        .padding(18)
        .frame(maxWidth: 420)
        .background {
            shape.fill(.regularMaterial)
                .overlay {
                    shape.fill(LinearGradient(
                        colors: [accent.opacity(0.08), Color.indigo.opacity(0.045), Color.clear],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                }
        }
        .overlay { shape.strokeBorder(.white.opacity(0.23), lineWidth: 1) }
        .shadow(color: .black.opacity(0.16), radius: 18, x: 0, y: 8)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: phase)
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 5) {
                    headerTitle
                    connection
                }
            } else {
                HStack(spacing: 9) {
                    headerTitle
                    connection
                }
                .frame(minHeight: 44)
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 32, height: 32)
                    .background(.thinMaterial, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
    }

    private var headerTitle: some View {
        Text("应用壁纸").font(.headline.weight(.bold)).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var connection: some View {
        if let car {
            CarWallpaperPresenceLabel(car: car, showsCapsule: true, showsConnectionTitle: true) { status in
                guard car == self.car else { return }
                presence = status.map { (car, $0) }
            }
        } else {
            HStack(spacing: 5) {
                Circle().fill(Color.secondary).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text("车机未绑定").lineLimit(1)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.secondary.opacity(0.12), in: Capsule())
            .fixedSize()
        }
    }

    private var connectionResult: some View {
        let unbound = car == nil
        return VStack(spacing: 10) {
            Image(systemName: "car")
                .font(.system(size: 29, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 66, height: 66)
                .background(.orange.opacity(0.13), in: Circle())
                .accessibilityHidden(true)

            Text(unbound ? "车机未绑定" : "车机暂未连接")
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(unbound ? "请在「设置>车机」绑定车机。"
                         : "壁纸文件已制作完成，连接车机后即可推送。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                connectionStep("壁纸文件已制作完成", icon: "checkmark.circle.fill", color: success)
                Divider().padding(.leading, 38)
                connectionStep(unbound ? "绑定后可在「我的壁纸」推送" : "等待连接车机并推送",
                               icon: "clock", color: .orange)
            }
            .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
            .padding(.vertical, 4)

            Button(action: viewCarHistory) {
                Text("查看我的壁纸")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .padding(.vertical, 2)
                    .background(accent, in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
        }
        .multilineTextAlignment(.center)
    }

    private func connectionStep(_ title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.headline)
                .foregroundStyle(color)
                .frame(width: 21)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var workingContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 13) {
                Image(systemName: phase == .preparing ? "doc.text"
                      : phase == .delivering ? "car" : "icloud.and.arrow.up")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 58, height: 58)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 17))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(phase.title).font(.headline.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(phase.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .id(phase)
                .transition(.opacity)
            }

            VStack(alignment: .leading, spacing: 12) {
                let preparing = phase == .preparing
                let making = phase == .preparing || phase == .building
                step(title: "上传并制作壁纸", state: making ? .active : .completed)
                    .overlay(alignment: .topLeading) {
                        GeometryReader { geometry in
                            Path { path in
                                path.move(to: CGPoint(x: 11, y: 27))
                                path.addLine(to: CGPoint(x: 11, y: geometry.size.height + 8))
                            }
                            .stroke(preparing ? Color.secondary.opacity(0.34) : accent.opacity(0.48),
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 4]))
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                step(title: "推送到车机", state: making ? .waiting : .active)
            }
            .padding(.top, 2)

            Text("关闭弹窗不影响壁纸制作和推送。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }

    private enum StepState {
        case active, waiting, completed

        var label: String {
            switch self {
            case .active: return "进行中"
            case .waiting: return "等待中"
            case .completed: return "已完成"
            }
        }

        var detail: String {
            switch self {
            case .active: return "正在执行…"
            case .waiting: return "等待上一步完成"
            case .completed: return "已完成"
            }
        }
    }

    private func step(title: String, state: StepState) -> some View {
        let color = state == .active ? accent : state == .completed ? success : .secondary
        return HStack(alignment: .top, spacing: 10) {
            Group {
                switch state {
                case .active:
                    TimelineView(.animation(paused: reduceMotion)) { context in
                        let seconds = context.date.timeIntervalSinceReferenceDate
                        Circle().trim(from: 0.04, to: 0.89)
                            .stroke(accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, dash: [9, 4]))
                            .padding(1.5)
                            .rotationEffect(.degrees(reduceMotion ? 0 : seconds.truncatingRemainder(dividingBy: 1) * 360))
                    }
                case .waiting:
                    Circle().strokeBorder(.secondary.opacity(0.34), lineWidth: 2)
                case .completed:
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(success, in: Circle())
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(state.detail).font(.caption).foregroundStyle(.secondary)
                if typeSize.isAccessibilitySize { stepBadge(state, color: color) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize { stepBadge(state, color: color).padding(.top, 2) }
        }
        .accessibilityElement(children: .combine)
    }

    private func stepBadge(_ state: StepState, color: Color) -> some View {
        Text(state.label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(state == .waiting ? Color.secondary : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.16), in: Capsule())
            .fixedSize()
            .accessibilityHidden(state == .completed)
    }

    private var resultContent: some View {
        let result: (icon: String, color: Color)
        switch phase {
        case .success: result = ("checkmark", success)
        case .failed: result = ("exclamationmark", .orange)
        default: result = ("tray", accent)
        }
        return VStack(spacing: 8) {
            Image(systemName: result.icon)
                .font(.system(size: 25, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(
                    LinearGradient(colors: [result.color.opacity(0.76), result.color],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: Circle()
                )
                .shadow(color: result.color.opacity(0.23), radius: 8, y: 3)
                .accessibilityHidden(true)

            Text(phase.title).font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 2)
            Text(phase.detail).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Text("完成")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .padding(.vertical, 2)
                    .background(accent, in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .padding(.top, 9)
        }
        .multilineTextAlignment(.center)
    }
}
