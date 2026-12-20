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
    let author: String?
    let category: String
    let preview: URL?
    let media: Media
    private let fields: [String]

    init(id: String, title: String, author: String?, category: String, description: String, preview: URL?, media: Media) {
        self.id = id
        self.title = title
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
                               author: String? = nil) async -> GallerySearchBatch {
        guard !Task.isCancelled else { return GallerySearchBatch() }
        let loaded = ServiceGate.enabled ? try? await GalleryCategory.assets(id) : nil
        let items = (loaded ?? GalleryCategory.savedAssets(id)).map { item in
            GallerySearchResult(id: "\(source):\(item.id)", title: item.title, author: author, category: category,
                                description: "", preview: ServiceClient.publicURL(item.remote.previewURL),
                                media: .catalog(item, source: source))
        }
        return GallerySearchBatch(items: items, incomplete: loaded == nil)
    }

    private static func series(_ category: GalleryCategory, includeHidden: Bool) async -> GallerySearchBatch {
        let loaded = await GalleryCategory.fetchSeriesGroups(category.id)
        let groups = loaded ?? GalleryCategory.savedSeriesGroups(category.id)
        var result = GallerySearchBatch(incomplete: loaded == nil)
        for group in groups where group.hidden == 0 || includeHidden {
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
                                                   author: folder.author ?? group.author))
                    }
                    continue
                }
            }
            result.append(await assets(group.id, category: name, source: "catalog", author: group.author))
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
                                       source: "car_wallpapers", author: group.author))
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
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: WorkshopModel
    @State private var query = ""
    @State private var results: [GallerySearchResult] = []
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

    private var matches: [GallerySearchResult] {
        let terms = GallerySearchResult.normalized(searchText).split(separator: " ").map(String.init)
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
        return local + (commonsResultQuery == searchText ? commonsResults : [])
    }

    var body: some View {
        CompatibleNavigation {
            List {
                if searchText.isEmpty {
                    Text("输入壁纸名称、作者或系列名").foregroundStyle(.secondary)
                } else {
                    searchResults
                }
            }
            .navigationTitle("搜索壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "壁纸名称、作者或系列")
            .toolbar { Button("关闭") { dismiss() } }
        }
        .task(id: reloadID) { await loadIndex() }
        .task(id: searchText) { await searchCommons(searchText) }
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
                        Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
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
        if loading || commonsLoading {
            ProgressView("正在搜索…")
        } else if hits.isEmpty && !incomplete && !commonsFailed {
            Text("没有找到匹配的壁纸").foregroundStyle(.secondary)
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
        await withTaskGroup(of: GallerySearchBatch.self) { group in
            for category in categories where category.kind != "commons" {
                group.addTask { await GallerySearchIndex.load(category, includeHidden: includeHidden) }
            }
            for await batch in group {
                guard !Task.isCancelled else { return }
                results.append(contentsOf: batch.items)
                incomplete = incomplete || batch.incomplete
            }
        }
        if !Task.isCancelled { loading = false }
    }

    private func searchCommons(_ requested: String) async {
        let requestID = UUID()
        commonsRequestID = requestID
        visibleCount = 30
        commonsResults = []
        commonsCursor = nil
        commonsResultQuery = requested
        commonsLoading = false
        commonsFailed = false
        guard !requested.isEmpty, commonsCategory != nil else { return }
        do {
            try await Task.sleep(nanoseconds: 450_000_000)
            await loadCommons(requested, cursor: nil, requestID: requestID)
        } catch {}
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
                let data = try await CatalogLibrary.originalData(asset)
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
                    let data = try await CatalogLibrary.originalData(CatalogItem(id: asset.id, title: asset.title, remote: asset))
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
