// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct GalleryCategory: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let kind: String
    let hidden: Int
    let published: Int
    var rawValue: String { title }
    var key: String { id == "buick_gallery" ? "buick" : id }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static let stock = Self(id: "stock", title: "默认壁纸", kind: "stock", hidden: 0)
    static let share = Self(id: "share", title: "精选壁纸", kind: "share", hidden: 0)
    static let bing = Self(id: "bing", title: "必应壁纸", kind: "bing", hidden: 0)
    static let commons = Self(id: "commons", title: "主题搜图", kind: "commons", hidden: 0)
    static let buick = Self(id: "buick_gallery", title: "别克车机壁纸", kind: "buick", hidden: 0)
    static let carWallpapers = Self(id: "car_wallpapers", title: "车机壁纸", kind: "car_wallpapers", hidden: 0)
    static let test = Self(id: "test", title: "测试", kind: "test", hidden: 1, published: 1)
    static let allCases: [Self] = [.stock, .share, .bing, .commons, .buick, .test]

    init(id: String, title: String, kind: String, hidden: Int, published: Int = 1) {
        self.id = id
        self.title = title
        self.kind = kind
        self.hidden = hidden
        self.published = published
    }

    private enum CodingKeys: String, CodingKey { case id, title, kind, hidden, published }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        kind = try container.decode(String.self, forKey: .kind)
        hidden = try container.decodeIfPresent(Int.self, forKey: .hidden) ?? 0
        published = try container.decodeIfPresent(Int.self, forKey: .published) ?? 1
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(kind, forKey: .kind)
        try container.encode(hidden, forKey: .hidden)
        try container.encode(published, forKey: .published)
    }

    private struct Feed: Decodable { let items: [GalleryCategory] }
    private struct AssetFeed: Decodable { let items: [RemoteAsset] }
    static func assets(_ id: String) async throws -> [CatalogItem] {
        let url: URL
        if id == carWallpapers.id || id.hasPrefix("nas-") {
            let base = ServiceGate.join("v1/car-wallpaper/gallery")
            var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
            if id != carWallpapers.id { components?.queryItems = [URLQueryItem(name: "group", value: id)] }
            guard let endpoint = components?.url else { throw URLError(.badURL) }
            url = endpoint
        } else {
            url = ServiceGate.join("v1/catalog/\(id)")
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await GalleryAccess.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let items = try JSONDecoder().decode(AssetFeed.self, from: data).items.map {
            CatalogItem(id: $0.id, title: $0.title, remote: $0)
        }
        CatalogLibrary.rememberAssets(items, collection: id)
        return items
    }

    static func savedAssets(_ id: String) -> [CatalogItem] {
        CatalogLibrary.savedAssets(id)
    }
    static var cached: [Self] {
        guard let data = CatalogLibrary.savedData("gallery-categories"),
              let items = try? JSONDecoder().decode([Self].self, from: data) else { return allCases }
        return items
    }

    static func fetch() async -> [Self]? {
        guard ServiceGate.enabled else { return nil }
        var request = URLRequest(url: ServiceGate.join("v1/gallery/categories"), timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await GalleryAccess.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let items = try JSONDecoder().decode(Feed.self, from: data).items
            guard Set(items.map(\.id)).count == items.count else { return nil }
            CatalogLibrary.rememberData(try JSONEncoder().encode(items), name: "gallery-categories")
            return items
        } catch { return nil }
    }

    static func fetchSeriesGroups(_ parentID: String) async -> [SeriesGroup]? {
        guard ServiceGate.enabled else { return nil }
        let endpoint = parentID == carWallpapers.id ? "v1/car-wallpaper/gallery/groups" : "v1/gallery/categories/\(parentID)/groups"
        var request = URLRequest(url: ServiceGate.join(endpoint), timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await GalleryAccess.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return cachedSeriesGroups(parentID) }
            let items = try JSONDecoder().decode(SeriesGroupFeed.self, from: data).items
            CatalogLibrary.rememberData(data, name: "series-\(parentID)")
            return items
        } catch { return cachedSeriesGroups(parentID) }
    }

    private static func cachedSeriesGroups(_ parentID: String) -> [SeriesGroup]? {
        let saved = savedSeriesGroups(parentID)
        return saved.isEmpty ? nil : saved
    }

    static func savedSeriesGroups(_ parentID: String) -> [SeriesGroup] {
        guard let data = CatalogLibrary.savedData("series-\(parentID)"),
              let feed = try? JSONDecoder().decode(SeriesGroupFeed.self, from: data) else { return [] }
        return feed.items
    }

    static func seriesParents(in categories: [Self], includeHidden: Bool) -> [Self] {
        categories.filter { $0.id != carWallpapers.id && $0.published != 0 && $0.kind == "series" && ($0.hidden == 0 || includeHidden) }
    }

    static func savedSeriesHomeEntries(includeHidden: Bool) -> [SeriesHomeEntry] {
        seriesParents(in: cached, includeHidden: includeHidden).flatMap { parent in
            savedSeriesGroups(parent.id)
                .filter { $0.hidden == 0 || includeHidden }
                .map { SeriesHomeEntry(group: $0, parent: parent) }
        }
    }

    static func fetchSeriesHomeEntries(parents: [Self], includeHidden: Bool) async -> [SeriesHomeEntry] {
        var entries: [SeriesHomeEntry] = []
        for parent in parents {
            guard !Task.isCancelled else { break }
            guard let groups = await fetchSeriesGroups(parent.id) else { continue }
            for group in groups where group.hidden == 0 || includeHidden {
                entries.append(SeriesHomeEntry(group: group, parent: parent))
            }
        }
        return entries
    }
}

struct SeriesHomeEntry: Identifiable, Hashable {
    let id: String
    let title: String
    let cover: URL?
    let count: Int
    let parent: GalleryCategory

    init(group: SeriesGroup, parent: GalleryCategory) {
        id = group.id
        title = group.title
        cover = group.cover
        count = group.count
        self.parent = parent
    }
}

enum UploadedWallpaperTitle {
    static func isGenerated(_ title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^(壁纸|wallpaper)-[0-9a-fA-F]{8}$"#, options: .regularExpression) != nil
    }
}

struct ServerWallpaperGalleryView: View {
    let category: GalleryCategory
    let seriesGrid: Bool
    let pageSize: Int?
    let hidesGeneratedTitles: Bool
    let usesCarProduct: Bool
    let use: (GalleryPick) -> Void
    let onRefresh: (() async -> Void)?
    @EnvironmentObject private var model: WorkshopModel
    @State private var items: [CatalogItem]
    @State private var visibleCount: Int
    @State private var loading = false
    @State private var importingID: String?
    @State private var problem: String?

    init(category: GalleryCategory, seriesGrid: Bool = false, pageSize: Int? = nil, hidesGeneratedTitles: Bool = false,
         usesCarProduct: Bool = false, onRefresh: (() async -> Void)? = nil, use: @escaping (GalleryPick) -> Void) {
        self.category = category
        self.seriesGrid = seriesGrid
        self.pageSize = pageSize
        self.hidesGeneratedTitles = hidesGeneratedTitles
        self.usesCarProduct = usesCarProduct
        self.use = use
        self.onRefresh = onRefresh
        _items = State(initialValue: GalleryCategory.savedAssets(category.id))
        _visibleCount = State(initialValue: pageSize ?? 0)
    }

    private var visibleItems: [CatalogItem] {
        guard pageSize != nil else { return items }
        return Array(items.prefix(visibleCount))
    }
    private var hasMore: Bool { pageSize != nil && visibleCount < items.count }

    var body: some View {
        let pageItems = visibleItems
        let pageEnd = visibleCount
        ZStack {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
                if loading && items.isEmpty { ProgressView("正在加载…") }
                if !loading && items.isEmpty && problem == nil {
                    CompatibleEmptyState("暂无壁纸", systemImage: "photo")
                }
                if seriesGrid || category.kind == "stock" {
                    LazyVGrid(columns: WallpaperGridPreview.columns, spacing: 16) {
                        ForEach(pageItems) { item in
                            wallpaperButton(item).onAppear {
                                advanceIfLast(item, last: pageItems.last, pageEnd: pageEnd)
                            }
                        }
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(pageItems) { item in
                            wallpaperButton(item).onAppear {
                                advanceIfLast(item, last: pageItems.last, pageEnd: pageEnd)
                            }
                        }
                    }
                }
                if hasMore {
                    Button("加载更多") { showNextPage() }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }
            }.padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
        .task(id: category.id) { await reload() }
        .refreshable {
            await onRefresh?()
            await reload()
        }
        if importingID != nil { WallpaperDownloadBanner() }
        }
    }

    private func thumbRatio(_ item: CatalogItem) -> CGFloat? {
        let remote = item.remote
        guard remote.width > 0, remote.height > 0 else { return nil }
        return CGFloat(remote.width) / CGFloat(remote.height)
    }

    private func wallpaperButton(_ item: CatalogItem) -> some View {
        let showsTitle = !hidesGeneratedTitles || !UploadedWallpaperTitle.isGenerated(item.title)
        return Button { select(item) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if seriesGrid {
                        CatalogThumb(item: item, gridPreview: true)
                    } else {
                        CatalogThumb(item: item)
                            .aspectRatio(thumbRatio(item), contentMode: .fit)
                    }
                }
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .allowsHitTesting(false)
                    .overlay {
                        if importingID == item.id { WallpaperDownloadCover(compact: true) }
                    }
                let remote = item.remote
                if showsTitle || (!seriesGrid && remote.width > 0 && remote.height > 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if showsTitle { Text(item.title).font(.subheadline).lineLimit(1) }
                        Spacer(minLength: 4)
                        if !seriesGrid, remote.width > 0, remote.height > 0 {
                            Text("\(remote.width) × \(remote.height)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(showsTitle ? item.title : "使用壁纸"))
        .disabled(importingID != nil || model.busy)
    }

    private func showNextPage() {
        guard let pageSize else { return }
        visibleCount = min(visibleCount + pageSize, items.count)
    }

    private func advanceIfLast(_ item: CatalogItem, last: CatalogItem?, pageEnd: Int) {
        guard hasMore, visibleCount == pageEnd, item.id == last?.id else { return }
        showNextPage()
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        if let pageSize { visibleCount = pageSize }
        defer { loading = false }
        do {
            items = try await GalleryCategory.assets(category.id)
            problem = nil
        } catch {
            if items.isEmpty { problem = "无法加载壁纸，请下拉重试。" }
        }
    }

    private func select(_ item: CatalogItem) {
        guard importingID == nil, !model.busy else { return }
        importingID = item.id
        Task {
            defer { importingID = nil }
            do {
                let data: Data
                if usesCarProduct { data = try await CatalogLibrary.carProduct(item.remote) }
                else { data = try await CatalogLibrary.originalData(item) }
                use(GalleryPick(data: data, source: category.id == "test" ? "test" : "catalog", assetID: item.id))
            } catch {
                problem = "无法导入壁纸，请重试。"
            }
        }
    }
}

struct SeriesGroup: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let hidden: Int
    let count: Int
    let author: String?
    let isDefault: Bool?
    let previewURL: String
    var isUserSeries: Bool { author != nil || id.hasPrefix("user-series-") }

    enum CodingKeys: String, CodingKey {
        case id, title, hidden, count, author
        case previewURL = "preview_url"
        case isDefault = "is_default"
    }

    var cover: URL? {
        guard !previewURL.isEmpty, let url = URL(string: previewURL) else { return nil }
        return ServiceClient.publicURL(url)
    }
}

struct SeriesGalleryView: View {
    let category: GalleryCategory
    let use: (GalleryPick) -> Void
    let compactCategories: Bool
    @Binding var focusGroupID: String?
    @EnvironmentObject private var model: WorkshopModel
    @State private var groups: [SeriesGroup]
    @State private var selectedID: String?
    @State private var loading = false
    @State private var problem: String?
    @State private var showingUpload = false

    init(category: GalleryCategory, use: @escaping (GalleryPick) -> Void,
         focusGroupID: Binding<String?> = .constant(nil), compactCategories: Bool = false) {
        self.category = category
        self.use = use
        self.compactCategories = compactCategories
        _focusGroupID = focusGroupID
        _groups = State(initialValue: GalleryCategory.savedSeriesGroups(category.id))
    }

    private var visibleGroups: [SeriesGroup] {
        groups.filter { $0.hidden == 0 || model.photoDownloadUnlocked }
    }

    private var selected: SeriesGroup? {
        visibleGroups.first { $0.id == selectedID } ?? visibleGroups.first
    }

    var body: some View {
        VStack(spacing: 8) {
            seriesBar
            if let selected {
                if selected.isDefault == true || (selected.author == nil && ["默认", "默认系列"].contains(selected.title)) {
                    DefaultSeriesContents(group: selected, use: use).id(selected.id)
                } else {
                    VStack(spacing: 8) {
                        authorLine(selected)
                        ServerWallpaperGalleryView(category: selected.catalogCategory, seriesGrid: true,
                                                   hidesGeneratedTitles: selected.isUserSeries, use: use)
                    }.id(selected.id)
                }
            } else if loading {
                ProgressView("正在加载…").frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Text(problem ?? "暂无已上架的系列壁纸").foregroundStyle(.secondary)
                    if problem != nil { Button("重试") { Task { await reload() } } }
                }.frame(maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $showingUpload, onDismiss: { Task { await reload() } }) {
            UserSeriesView(creationParentID: category.id)
        }
        .task(id: category.id) { await reload() }
        .onCompatibleChange(of: focusGroupID) { _, _ in applyFocus() }
    }

    @ViewBuilder
    private func authorLine(_ group: SeriesGroup) -> some View {
        let name = group.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty {
            GallerySeriesNote(text: "该系列图片由 作者：\(name) 上传")
        }
    }

    private var seriesBar: some View {
        GallerySeriesBar(groups: visibleGroups, selectedID: selected?.id,
                         select: { selectedID = $0 }, upload: { showingUpload = true },
                         compactCategories: compactCategories)
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        guard let items = await GalleryCategory.fetchSeriesGroups(category.id) else {
            problem = "无法加载系列，请重试。"
            return
        }
        groups = items
        problem = nil
        applyFocus()
    }

    private func applyFocus() {
        guard let id = focusGroupID, visibleGroups.contains(where: { $0.id == id }) else { return }
        selectedID = id
        focusGroupID = nil
    }
}

struct GalleryCategoryPill: View {
    let title: String
    let selected: Bool
    var compact = true

    @ViewBuilder
    var body: some View {
        if compact {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? CanvasTheme.accent : Color(uiColor: .secondaryLabel))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background(selected ? CanvasTheme.accent.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                            in: Capsule())
        } else {
            Text(title).font(.subheadline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .foregroundStyle(selected ? Color.white : .primary)
                .background(selected ? CanvasTheme.accent : Color(uiColor: .tertiarySystemFill),
                            in: Capsule())
        }
    }
}

struct GallerySeriesNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
    }
}

struct GallerySeriesBar: View {
    let groups: [SeriesGroup]
    let selectedID: String?
    let select: (String) -> Void
    var upload: (() -> Void)? = nil
    var compactCategories = false

    var body: some View {
        HStack {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: compactCategories ? 8 : 6) {
                        ForEach(groups) { group in
                            let isSelected = selectedID == group.id
                            Button { select(group.id) } label: {
                                GalleryCategoryPill(title: group.title, selected: isSelected, compact: compactCategories)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .id(group.id)
                        }
                    }
                }
                .onCompatibleChange(of: selectedID) { _, id in
                    if let id { reader.scrollTo(id, anchor: .center) }
                }
                .onAppear {
                    if compactCategories, let selectedID { reader.scrollTo(selectedID, anchor: .center) }
                }
            }
            if let upload {
                GalleryUploadButton(action: upload)
                    .accessibilityIdentifier("gallery.series.upload")
            }
        }
        .padding(.horizontal, compactCategories ? 16 : nil)
    }
}

struct GalleryUploadButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("上传壁纸")
                .font(.caption.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
    }
}

private extension SeriesGroup {
    var catalogCategory: GalleryCategory {
        GalleryCategory(id: id, title: title, kind: "catalog", hidden: hidden)
    }
}

private struct DefaultSeriesContents: View {
    let group: SeriesGroup
    let use: (GalleryPick) -> Void
    @EnvironmentObject private var model: WorkshopModel
    @State private var folders: [SeriesGroup]?
    @State private var selectedFolder: SeriesGroup?

    private var visibleFolders: [SeriesGroup] {
        (folders ?? []).filter { $0.hidden == 0 || model.photoDownloadUnlocked }
    }

    var body: some View {
        Group {
            if let selectedFolder {
                VStack(spacing: 0) {
                    HStack {
                        Button { self.selectedFolder = nil } label: {
                            Label("默认系列", systemImage: "chevron.left").font(.subheadline)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Text(selectedFolder.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    }.padding(.horizontal, 16).padding(.vertical, 10)
                    ServerWallpaperGalleryView(category: selectedFolder.catalogCategory, seriesGrid: true,
                                               hidesGeneratedTitles: selectedFolder.isUserSeries, use: use)
                }
            } else if folders == nil {
                ProgressView("正在加载…").frame(maxHeight: .infinity)
            } else if visibleFolders.isEmpty || (visibleFolders.count == 1 && visibleFolders.first?.id == group.id) {
                ServerWallpaperGalleryView(category: group.catalogCategory, seriesGrid: true,
                                           hidesGeneratedTitles: group.isUserSeries, use: use)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 14) {
                        ForEach(visibleFolders) { folder in
                            Button { selectedFolder = folder } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    GalleryImage(url: folder.cover, mode: .fill)
                                        .aspectRatio(16 / 9, contentMode: .fit)
                                        .frame(maxWidth: .infinity)
                                        .background(Color(uiColor: .tertiarySystemFill))
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    Text(folder.id == group.id ? "默认壁纸" : folder.title).font(.subheadline).lineLimit(1)
                                    Text("\(folder.count) 张").font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                        }
                    }.padding(16)
                }
            }
        }
        .task(id: group.id) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        folders = await GalleryCategory.fetchSeriesGroups(group.id) ?? []
    }
}

struct WallpaperDownloadBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(.white)
            Text("正在下载原图，请稍候").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.82), in: Capsule())
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }
}

struct WallpaperDownloadCover: View {
    var compact = false
    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
            VStack(spacing: compact ? 6 : 8) {
                ProgressView().tint(.white)
                Text(compact ? "下载中" : "正在下载原图…")
                    .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct SeriesGroupFeed: Decodable { let items: [SeriesGroup] }
