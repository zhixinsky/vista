// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

private let carWallpaperPageSize = 30

enum CarWallpaperGalleryCatalog {
    struct SectionChoice: Decodable, Hashable, Identifiable {
        let id: String
        let title: String
        let cadillac: Bool?
        let legacyGroupID: String?

        static let empty = Self(id: "", title: "", cadillac: nil, legacyGroupID: nil)

        enum CodingKeys: String, CodingKey {
            case id, title, cadillac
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
                                    if compactCategories {
                                        GalleryCategoryPill(title: item.title, selected: selected)
                                    } else {
                                        Text(item.title).font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                            .padding(.horizontal, 12)
                                            .frame(minHeight: 34)
                                            .foregroundStyle(selected ? Color.white : .primary)
                                            .background(selected ? CanvasTheme.accent : Color(uiColor: .tertiarySystemFill),
                                                        in: Capsule())
                                    }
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
            if legacyGroup == nil && !section.id.isEmpty { await reloadPairs(section) }
        }
        .task(id: reduceMotion || legacyGroup != nil) {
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
                if let note = compatibilityNote(for: pairs) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                }
                if pairs.isEmpty {
                    Text("暂无此车型的浅深壁纸")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                }
                LazyVStack(spacing: 14) {
                    ForEach(Array(pairs.prefix(visiblePairCount))) { pair in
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
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .disabled(download != nil)
                if visiblePairCount < pairs.count {
                    Button("加载更多") {
                        visiblePairCount = min(visiblePairCount + carWallpaperPageSize, pairs.count)
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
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
                    Text("作者：\(author)").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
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
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: light) {
                let item = CatalogItem(id: light.id, title: light.title, remote: light)
                let image = await CatalogLibrary.thumbnail(item)
                if !Task.isCancelled { lightImage = image }
            }
            .task(id: dark) {
                let item = CatalogItem(id: dark.id, title: dark.title, remote: dark)
                let image = await CatalogLibrary.thumbnail(item)
                if !Task.isCancelled { darkImage = image }
            }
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
    var capsuleFont: Font = .caption
    @Environment(\.scenePhase) private var phase
    @State private var online: Bool?

    var body: some View {
        let title = online.map { $0 ? "在线" : "离线" } ?? "状态未知"
        let color = online == true ? Color.green : Color.secondary
        Group {
            if showsCapsule {
                Text(title)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.12), in: Capsule())
            } else {
                Label(title, systemImage: "circle.fill")
            }
        }
            .font(showsCapsule ? capsuleFont.weight(.semibold) : .caption.weight(.medium))
            .foregroundStyle(color)
            .fixedSize()
            .task(id: phase == .active ? car : nil) {
                online = nil
                guard phase == .active else { return }
                repeat {
                    let connection = try? await ServiceClient.shared.carWallpaperConnection(car: car)
                    guard !Task.isCancelled else { return }
                    online = connection?.online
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

struct CarWallpaperApplyProgress: View {
    let photos: [MakerPhoto]
    let workID: UUID
    let dismiss: () -> Void
    @AppStorage("CarWallpaperBoundCar") private var carID = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var outbox = CarWallpaperOutbox.shared
    @State private var started = false
    @State private var made = false
    @State private var sending = false
    @State private var problem: String?
    @State private var sendProblem: String?

    private var car: UUID? { UUID(uuidString: carID) }
    private var submitted: Bool {
        outbox.works.first { $0.id == workID.uuidString.lowercased() }?.submittedTo != nil
    }
    private var isWorking: Bool {
        (!made || sending) && problem == nil && !submitted
    }

    private var title: String {
        if problem != nil { return "制作失败" }
        if !made { return "正在制作车机壁纸…" }
        if submitted { return "已推送到车机" }
        if sending { return "正在推送到车机…" }
        if car == nil { return "车机未绑定" }
        return "车机壁纸已保存"
    }

    private var detail: String? {
        if let problem { return problem }
        guard made else { return nil }
        if submitted { return "请到车机 CarVista 的「我的壁纸」查看，成品会自动同步。" }
        if let sendProblem { return sendProblem }
        if car == nil { return "壁纸已制作完成，请在「我的壁纸」中查看。" }
        return sending ? nil : "成品已保存，条件满足后会自动同步。"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            card
                .padding(24)
                .accessibilityAddTraits(.isModal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard !started else { return }
            started = true
            do {
                try await outbox.prepare(workID, photos: photos)
                made = true
                guard let car else { return }
                sending = true
                Task { @MainActor in
                    defer { sending = false }
                    do {
                        try await outbox.sync(workID.uuidString.lowercased(), car: car)
                    } catch let error as CarWallpaperPushSize.Invalid {
                        sendProblem = error.localizedDescription
                    } catch {
                        sendProblem = "成品已保存，暂时无法推送，稍后会自动重试。"
                    }
                }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 26)
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
        #else
        content.background(.regularMaterial, in: shape)
        #endif
    }

    private var content: some View {
        VStack(spacing: 13) {
            HStack(spacing: 8) {
                if let car {
                    CarWallpaperPresenceLabel(car: car, showsCapsule: true, capsuleFont: .subheadline)
                }
                Spacer(minLength: 0)
                if made || problem != nil {
                    doneButton
                }
            }
            .frame(minHeight: 36)

            VStack(spacing: 10) {
                Image(systemName: statusIcon)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(problem == nil && sendProblem == nil ? CanvasTheme.accent : Color.orange)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
                    .accessibilityHidden(true)
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                if isWorking { activityTrack }
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 24)
        .frame(idealWidth: 280, maxWidth: 320)
    }

    private var statusIcon: String {
        if problem != nil || sendProblem != nil { return "exclamationmark.circle" }
        if !made { return "photo" }
        if isWorking { return "arrow.up.circle" }
        return "checkmark"
    }

    private var activityTrack: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let segment = width * 0.34
            TimelineView(.animation(paused: reduceMotion)) { context in
                let cycle = CGFloat(context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 1.5) / 1.5)
                Capsule()
                    .fill(CanvasTheme.accent)
                    .frame(width: segment)
                    .offset(x: reduceMotion ? (width - segment) / 2 : (width + segment) * cycle - segment)
            }
        }
        .frame(width: 100, height: 4)
        .background(.primary.opacity(0.08), in: Capsule())
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var doneButton: some View {
        let button = Button("完成", action: dismiss)
            .font(.subheadline.weight(.semibold))
            .controlSize(.small)
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            button.buttonStyle(.glass(.clear))
        } else {
            button.buttonStyle(.borderless)
        }
        #else
        button.buttonStyle(.borderless)
        #endif
    }
}
