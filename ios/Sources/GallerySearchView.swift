// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

private struct GallerySearchResult: Identifiable {
    enum Media {
        case catalog(CatalogItem, source: String)
        case shared(SharedWallpaper)
        case bing(BingWallpaper)
        case carPair(CarWallpaperGalleryCatalog.Pair, CarWallpaperGalleryCatalog.SectionChoice)
        case commons(CommonsPhoto)
    }

    let id: String
    let title: String
    let showsTitle: Bool
    let author: String?
    let category: String
    let preview: URL?
    let media: Media
    private let fields: [String]

    init(id: String, title: String, author: String?, category: String, description: String, preview: URL?, media: Media,
         showsTitle: Bool = true) {
        self.id = id
        self.title = title
        self.showsTitle = showsTitle
        self.author = author
        self.category = category
        self.preview = preview
        self.media = media
        fields = [title, author ?? "", category, description].map(Self.normalized)
    }

    func relevance(to terms: [String]) -> Int? {
        guard terms.allSatisfy({ term in fields.contains { $0.contains(term) } }) else { return nil }
        let titlePhrase = terms.joined(separator: " ")
        if fields[0] == titlePhrase || fields[1] == titlePhrase { return 0 }
        if fields[0].contains(titlePhrase) || fields[1].contains(titlePhrase) { return 1 }
        return 2
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func commons(_ photo: CommonsPhoto, category: String) -> Self {
        Self(id: "commons:\(photo.id)", title: photo.title, author: photo.author, category: category,
             description: "", preview: photo.thumbnail, media: .commons(photo))
    }
}

private struct GallerySearchBatch {
    var items: [GallerySearchResult] = []
    var incomplete = false
    var series: [SeriesHomeEntry] = []

    mutating func append(_ other: Self) {
        items.append(contentsOf: other.items)
        incomplete = incomplete || other.incomplete
    }
}

private enum GallerySearchIndex {
    static func load(_ category: GalleryCategory, includeHidden: Bool) async -> GallerySearchBatch {
        let kind = category.id == GalleryCategory.carWallpapers.id ? GalleryCategory.carWallpapers.kind : category.kind
        switch kind {
        case "share":
            let feed = await ServiceClient.shared.fetchGalleryShares()
            let items = (feed?.items ?? SharedWallpaper.saved).map { item in
                GallerySearchResult(id: "share:\(item.id)", title: item.title, author: item.author,
                                    category: category.title, description: item.intro, preview: item.previewURL,
                                    media: .shared(item))
            }
            return GallerySearchBatch(items: items, incomplete: feed?.complete != true)
        case "bing":
            async let recent = try? BingGallery.recent()
            async let archive = try? BingGallery.archive()
            let (recentItems, archiveItems) = await (recent, archive)
            let items = ((recentItems ?? []) + (archiveItems ?? [])).map { item in
                GallerySearchResult(id: "bing:\(item.id)", title: item.name, author: nil, category: category.title,
                                    description: item.copyright ?? "", preview: item.imageURL(size: "640x360"),
                                    media: .bing(item))
            }
            return GallerySearchBatch(items: items, incomplete: archiveItems == nil)
        case "series":
            return await series(category, includeHidden: includeHidden)
        case "car_wallpapers":
            return await carWallpapers(category)
        case "commons":
            return GallerySearchBatch()
        default:
            let source = kind == "buick" ? "buick" : kind == "test" ? "test" : "catalog"
            return await assets(category.id, category: category.title, source: source)
        }
    }

    private static func assets(_ id: String, category: String, source: String,
                               author: String? = nil, hidesGeneratedTitles: Bool = false) async -> GallerySearchBatch {
        guard !Task.isCancelled else { return GallerySearchBatch() }
        let loaded = ServiceGate.enabled ? try? await GalleryCategory.assets(id) : nil
        let items = (loaded ?? GalleryCategory.savedAssets(id)).map { item in
            GallerySearchResult(id: "\(source):\(item.id)", title: item.title, author: author, category: category,
                                description: "", preview: ServiceClient.publicURL(item.remote.previewURL),
                                media: .catalog(item, source: source),
                                showsTitle: !hidesGeneratedTitles || !UploadedWallpaperTitle.isGenerated(item.title))
        }
        return GallerySearchBatch(items: items, incomplete: loaded == nil)
    }

    private static func series(_ category: GalleryCategory, includeHidden: Bool) async -> GallerySearchBatch {
        let loaded = await GalleryCategory.fetchSeriesGroups(category.id)
        let groups = loaded ?? GalleryCategory.savedSeriesGroups(category.id)
        let visibleGroups = groups.filter { $0.hidden == 0 || includeHidden }
        var result = GallerySearchBatch(incomplete: loaded == nil,
                                        series: visibleGroups.map { SeriesHomeEntry(group: $0, parent: category) })
        for group in visibleGroups {
            guard !Task.isCancelled else { break }
            let name = "\(category.title) · \(group.title)"
            let isDefault = group.isDefault == true ||
                (group.author == nil && ["默认", "默认系列"].contains(group.title))
            if isDefault, group.id != category.id {
                let folders = await GalleryCategory.fetchSeriesGroups(group.id) ?? GalleryCategory.savedSeriesGroups(group.id)
                let visibleFolders = folders.filter { $0.hidden == 0 || includeHidden }
                if !visibleFolders.isEmpty {
                    for folder in visibleFolders {
                        let folderName = folder.id == group.id ? name : "\(name) · \(folder.title)"
                        result.append(await assets(folder.id, category: folderName, source: "catalog",
                                                   author: folder.author ?? group.author,
                                                   hidesGeneratedTitles: folder.isUserSeries || group.isUserSeries))
                    }
                    continue
                }
            }
            result.append(await assets(group.id, category: name, source: "catalog", author: group.author,
                                       hidesGeneratedTitles: group.isUserSeries))
        }
        return result
    }

    private static func carWallpapers(_ category: GalleryCategory) async -> GallerySearchBatch {
        async let loadedGroups = GalleryCategory.fetchSeriesGroups(category.id)
        let loadedSections = ServiceGate.enabled ? try? await CarWallpaperGalleryCatalog.sections() : nil
        let sections = loadedSections ?? CarWallpaperGalleryCatalog.savedSections() ?? []
        let groups = await loadedGroups
        var result = GallerySearchBatch(incomplete: groups == nil || loadedSections == nil)
        for group in (groups ?? GalleryCategory.savedSeriesGroups(category.id)) where group.hidden == 0 {
            result.append(await assets(group.id, category: "\(category.title) · \(group.title)",
                                       source: "car_wallpapers", author: group.author, hidesGeneratedTitles: group.isUserSeries))
        }
        for section in sections {
            guard !Task.isCancelled else { break }
            let loadedPairs = ServiceGate.enabled ? try? await CarWallpaperGalleryCatalog.pairs(section) : nil
            let items = (loadedPairs ?? CarWallpaperGalleryCatalog.savedPairs(section) ?? []).map { pair in
                GallerySearchResult(id: "car-pair:\(pair.id)", title: pair.title, author: nil,
                                    category: "\(category.title) · \(section.title)",
                                    description: "\(pair.light.title) \(pair.dark.title)",
                                    preview: ServiceClient.publicURL(pair.light.previewURL), media: .carPair(pair, section))
            }
            result.append(GallerySearchBatch(items: items, incomplete: loadedPairs == nil))
        }
        return result
    }
}

struct GallerySearchView: View {
    let categories: [GalleryCategory]
    let includeHidden: Bool
    let use: (GalleryPick) -> Void
    let useCarPhotos: ([GalleryPick]) -> Void
    let openCategory: (GalleryCategory, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: WorkshopModel
    @AppStorage("CarVistaRecentGallerySearches") private var recentSearchData = Data()
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var activeQuery = ""
    @State private var results: [GallerySearchResult] = []
    @State private var seriesByCategory: [String: [SeriesHomeEntry]] = [:]
    @State private var loading = true
    @State private var incomplete = false
    @State private var reloadID = 0
    @State private var visibleCount = 30
    @State private var commonsResults: [GallerySearchResult] = []
    @State private var commonsCursor: CommonsPhotoAPI.Cursor?
    @State private var commonsResultQuery = ""
    @State private var commonsRequestID = UUID()
    @State private var commonsLoading = false
    @State private var commonsFailed = false
    @State private var selectedCommons: CommonsPhoto?
    @State private var downloading: GallerySearchResult?
    @State private var importFailed = false

    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var commonsCategory: GalleryCategory? { categories.first { $0.kind == "commons" } }

    private var recentSearches: [String] {
        (try? JSONDecoder().decode([String].self, from: recentSearchData)) ?? []
    }

    private var seriesEntries: [SeriesHomeEntry] {
        categories.flatMap { seriesByCategory[$0.id] ?? [] }.filter { $0.count > 0 }
    }

    private var suggestedSearches: [String] {
        let sharedWallpapers = results.compactMap { result -> SharedWallpaper? in
            if case .shared(let wallpaper) = result.media { return wallpaper }
            return nil
        }
        let sharedTitles = sharedWallpapers.sorted { first, second in
            if (first.pinned == true) != (second.pinned == true) { return first.pinned == true }
            return first.likes > second.likes
        }.map(\.title)
        let wallpaperTitles = sharedTitles + results.filter(\.showsTitle).map(\.title)
        let seriesTitles = seriesEntries.map(\.title).filter { !["默认", "默认系列", "未分组"].contains($0) }
        var seen = Set<String>()
        var suggestions: [String] = []
        for title in wallpaperTitles + seriesTitles + categories.map(\.title) {
            let key = GallerySearchResult.normalized(title)
            guard key.contains(where: \.isLetter), seen.insert(key).inserted else { continue }
            suggestions.append(title)
            if suggestions.count == 6 { break }
        }
        return suggestions
    }

    private var matches: [GallerySearchResult] {
        guard activeQuery == searchText else { return [] }
        let terms = GallerySearchResult.normalized(activeQuery).split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }
        var seen = Set<String>()
        let local = results.compactMap { item -> (GallerySearchResult, Int)? in
            guard let score = item.relevance(to: terms), seen.insert(item.id).inserted else { return nil }
            return (item, score)
        }.sorted { left, right in
            if left.1 != right.1 { return left.1 < right.1 }
            let order = left.0.title.localizedStandardCompare(right.0.title)
            return order == .orderedSame ? left.0.id < right.0.id : order == .orderedAscending
        }.map { $0.0 }
        return local + (commonsResultQuery == activeQuery ? commonsResults : [])
    }

    var body: some View {
        CompatibleNavigation {
            VStack(spacing: 0) {
                searchBar
                if searchText.isEmpty {
                    discovery
                } else {
                    List { searchResults }
                        .modifier(GallerySearchKeyboardDismissal())
                }
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("搜索壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .tint(CanvasTheme.accent)
        .modifier(GallerySearchSheetHeight(searchFocused: searchFocused))
        .task(id: reloadID) { await loadIndex() }
        .task(id: searchText) { await search(searchText) }
        .task(id: downloading?.id) {
            if let downloading { await importWallpaper(downloading) }
        }
        .sheet(item: $selectedCommons) { photo in
            CommonsPhotoDetail(photo: photo) { pick in
                selectedCommons = nil
                use(pick)
            }
        }
        .alert("无法下载这张壁纸", isPresented: $importFailed) {
            Button("好", role: .cancel) {}
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("壁纸名称、作者或系列", text: $query)
                    .focused($searchFocused)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit {
                        rememberSearch(searchText)
                        searchFocused = false
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空关键词")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, query.isEmpty ? 14 : 4)
            .frame(minHeight: 44)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            if searchFocused {
                Button("取消") {
                    query = ""
                    searchFocused = false
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var discovery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !recentSearches.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近搜索").font(.headline)
                            Spacer()
                            Button("清空") { recentSearchData = Data() }.font(.subheadline)
                        }
                        keywordRow(recentSearches, recent: true)
                    }
                }
                if !suggestedSearches.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("热门搜索").font(.headline)
                        keywordRow(suggestedSearches)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("探索壁纸").font(.headline)
                        Text("发现更多精彩").font(.subheadline).foregroundStyle(.secondary)
                    }
                    explorationGrid
                }
            }
            .padding(16)
        }
        .modifier(GallerySearchKeyboardDismissal())
    }

    @ViewBuilder
    private func keywordRow(_ keywords: [String], recent: Bool = false) -> some View {
        if #available(iOS 16, *) {
            GalleryKeywordLayout {
                keywordButtons(keywords, recent: recent)
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { keywordButtons(keywords, recent: recent) }
            }
        }
    }

    private func keywordButtons(_ keywords: [String], recent: Bool) -> some View {
        ForEach(keywords, id: \.self) { keyword in
            let featured = !recent && keyword == keywords.first
            Button {
                query = keyword
                searchFocused = false
                rememberSearch(keyword)
            } label: {
                Text(keyword)
                    .font(.subheadline.weight(featured ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(featured ? CanvasTheme.accent : Color.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(featured ? CanvasTheme.accent.opacity(0.12) : Color(uiColor: .tertiarySystemFill),
                                in: Capsule())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if recent {
                    Button(role: .destructive) { removeRecentSearch(keyword) } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
    }

    private var explorationGrid: some View {
        let entries = Array(seriesEntries.filter { $0.cover != nil }.prefix(4))
        let coveredCategories = Set(entries.map { $0.parent.id })
        let fallbackCount = max(0, 4 - entries.count)
        let fallback = categories.filter { !coveredCategories.contains($0.id) }.compactMap { category in
            results.first { item in
                item.preview != nil && (item.category == category.title || item.category.hasPrefix(category.title + " · "))
            }.map { (category, $0.preview) }
        }
        return LazyVGrid(columns: WallpaperGridPreview.columns, spacing: 12) {
            ForEach(entries, id: \.self) { entry in
                explorationCard(entry.title, cover: entry.cover, count: entry.count) {
                    openCategory(entry.parent, entry.id)
                }
            }
            ForEach(Array(fallback.prefix(fallbackCount).map { $0.0 })) { category in
                explorationCard(category.title, cover: fallback.first { $0.0.id == category.id }?.1) {
                    openCategory(category, nil)
                }
            }
            if entries.isEmpty && fallback.isEmpty {
                if loading {
                    ProgressView("正在加载分类…").font(.footnote)
                } else {
                    Text("暂无可探索的系列").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func explorationCard(_ title: String, cover: URL?, count: Int? = nil,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                GalleryImage(url: cover, mode: .fill)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let count {
                    Text("\(count) 张").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func rememberSearch(_ keyword: String) {
        let value = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = GallerySearchResult.normalized(value)
        guard !key.isEmpty else { return }
        let updated = [value] + recentSearches.filter { GallerySearchResult.normalized($0) != key }
        if let data = try? JSONEncoder().encode(Array(updated.prefix(6))) { recentSearchData = data }
    }

    private func removeRecentSearch(_ keyword: String) {
        if let data = try? JSONEncoder().encode(recentSearches.filter { $0 != keyword }) { recentSearchData = data }
    }

    @ViewBuilder
    private var searchResults: some View {
        let hits = matches
        ForEach(Array(hits.prefix(visibleCount))) { item in
            Button {
                switch item.media {
                case .commons(let photo): selectedCommons = photo
                default: downloading = item
                }
            } label: {
                HStack(spacing: 12) {
                    GalleryImage(url: item.preview, mode: .fill)
                        .frame(width: 88, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        if item.showsTitle {
                            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                        }
                        Text([item.author, item.category].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if downloading?.id == item.id { ProgressView() }
                }
                .foregroundStyle(Color.primary)
            }
            .buttonStyle(.plain)
            .disabled(downloading != nil || model.busy)
        }
        if visibleCount < hits.count {
            Button("显示更多") { visibleCount += 30 }
        } else if let cursor = commonsCursor, commonsResultQuery == searchText, !commonsLoading, !commonsFailed {
            Button("加载更多 Commons 壁纸") {
                let requested = searchText
                let requestID = commonsRequestID
                Task { await loadCommons(requested, cursor: cursor, requestID: requestID) }
            }
        }
        if loading || commonsLoading || activeQuery != searchText {
            ProgressView("正在搜索…")
        } else if hits.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "photo.badge.magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("没有找到相关壁纸").font(.headline)
                Text("试试其他关键词，或者探索其他系列。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("清除关键词") {
                    query = ""
                    searchFocused = false
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 8)
        }
        if incomplete && !loading {
            Text("部分图库暂未能完整加载").font(.footnote).foregroundStyle(.secondary)
            Button("重新加载图库") { reloadID += 1 }
        }
        if commonsFailed {
            Text("Commons 搜索暂时不可用").font(.footnote).foregroundStyle(.secondary)
            Button("重试 Commons 搜索") {
                let requested = searchText
                let requestID = commonsRequestID
                let cursor = commonsCursor
                Task { await loadCommons(requested, cursor: cursor, requestID: requestID) }
            }
        }
    }

    private func loadIndex() async {
        loading = true
        incomplete = false
        results = []
        for category in categories where category.kind == "series" {
            seriesByCategory[category.id] = GalleryCategory.savedSeriesGroups(category.id)
                .filter { $0.hidden == 0 || includeHidden }
                .map { SeriesHomeEntry(group: $0, parent: category) }
        }
        await withTaskGroup(of: (GalleryCategory, GallerySearchBatch).self) { group in
            for category in categories where category.kind != "commons" {
                group.addTask { (category, await GallerySearchIndex.load(category, includeHidden: includeHidden)) }
            }
            for await (category, batch) in group {
                guard !Task.isCancelled else { return }
                results.append(contentsOf: batch.items)
                incomplete = incomplete || batch.incomplete
                if category.kind == "series" { seriesByCategory[category.id] = batch.series }
            }
        }
        if !Task.isCancelled { loading = false }
    }

    private func search(_ requested: String) async {
        guard !Task.isCancelled, requested == searchText else { return }
        let requestID = UUID()
        commonsRequestID = requestID
        activeQuery = ""
        visibleCount = 30
        commonsResults = []
        commonsCursor = nil
        commonsResultQuery = requested
        commonsLoading = false
        commonsFailed = false
        guard !requested.isEmpty else { return }
        do {
            try await Task.sleep(nanoseconds: 300_000_000)
            guard requested == searchText, requestID == commonsRequestID else { return }
            activeQuery = requested
            rememberSearch(requested)
            if commonsCategory != nil { await loadCommons(requested, cursor: nil, requestID: requestID) }
        } catch {
            return
        }
    }

    private func loadCommons(_ requested: String, cursor: CommonsPhotoAPI.Cursor?, requestID: UUID) async {
        guard !Task.isCancelled, requested == searchText, requestID == commonsRequestID,
              !commonsLoading, let commonsCategory else { return }
        commonsLoading = true
        commonsFailed = false
        defer {
            if requestID == commonsRequestID { commonsLoading = false }
        }
        do {
            let (photos, next) = try await CommonsPhotoAPI.search(requested, cursor: cursor)
            guard !Task.isCancelled, requested == searchText, requestID == commonsRequestID else { return }
            var seen = Set(commonsResults.map(\.id))
            let items = photos.map { GallerySearchResult.commons($0, category: commonsCategory.title) }
            commonsResults.append(contentsOf: items.filter { seen.insert($0.id).inserted })
            commonsCursor = next
        } catch {
            if !Task.isCancelled, requested == searchText, requestID == commonsRequestID { commonsFailed = true }
        }
    }

    private func importWallpaper(_ item: GallerySearchResult) async {
        defer { downloading = nil }
        do {
            switch item.media {
            case .catalog(let asset, let source):
                let data: Data
                if source == "car_wallpapers" { data = try await CatalogLibrary.carProduct(asset.remote) }
                else { data = try await CatalogLibrary.originalData(asset) }
                try Task.checkCancellation()
                let pick = GalleryPick(data: data, source: source, assetID: asset.id)
                if source == "car_wallpapers" { useCarPhotos([pick]) } else { use(pick) }
            case .shared(let asset):
                let data = try await CatalogLibrary.cachedOriginalData(asset.originalURL)
                try Task.checkCancellation()
                use(GalleryPick(data: data, source: "share", assetID: asset.id))
            case .bing(let asset):
                let data = try await BingGallery.download(asset)
                try Task.checkCancellation()
                use(GalleryPick(data: data, source: "bing"))
            case .carPair(let pair, let section):
                var picks: [GalleryPick] = []
                for asset in [pair.light, pair.dark] {
                    let data = try await CatalogLibrary.carProduct(asset, cadillac: section.cadillac)
                    try Task.checkCancellation()
                    picks.append(GalleryPick(data: data, source: "car_wallpapers", assetID: asset.id,
                                             cadillacCrop: section.cadillac))
                }
                useCarPhotos(picks)
            case .commons:
                break
            }
        } catch {
            if !Task.isCancelled { importFailed = true }
        }
    }
}

@available(iOS 16, *)
private struct GalleryKeywordLayout: Layout {
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(subviews, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let idealSize = subview.sizeThatFits(.unspecified)
            let size = idealSize.width <= width ? idealSize :
                subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return (frames, CGSize(width: usedWidth, height: y + rowHeight))
    }
}

private struct GallerySearchKeyboardDismissal: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.scrollDismissesKeyboard(.interactively)
        } else {
            content
        }
    }
}

private struct GallerySearchSheetHeight: ViewModifier {
    let searchFocused: Bool

    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.modifier(GallerySearchDetents(searchFocused: searchFocused))
        } else {
            content
        }
    }
}

@available(iOS 16, *)
private struct GallerySearchDetents: ViewModifier {
    let searchFocused: Bool
    private static let initialHeight: PresentationDetent = .fraction(0.65)
    @State private var selection = GallerySearchDetents.initialHeight
    @State private var previousHeight: PresentationDetent?

    func body(content: Content) -> some View {
        content
            .presentationDetents([Self.initialHeight, .large], selection: $selection)
            .presentationDragIndicator(.visible)
            .onCompatibleChange(of: searchFocused) { _, focused in
                if focused {
                    previousHeight = selection
                    selection = .large
                } else if let previousHeight {
                    selection = previousHeight
                    self.previousHeight = nil
                }
            }
    }
}
