// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum BuickWallpaperPairs {
    struct Pair: Decodable, Identifiable, Equatable {
        let id: String
        let title: String
        let light: RemoteAsset?
        let dark: RemoteAsset?
    }

    private struct Feed: Decodable { let items: [Pair] }

    static func saved(_ categoryID: String) -> [Pair]? {
        guard let data = CatalogLibrary.savedData("buick-pairs-\(categoryID)") else { return nil }
        return (try? JSONDecoder().decode(Feed.self, from: data))?.items
    }

    static func fetch(_ categoryID: String) async throws -> [Pair] {
        let url = ServiceGate.join("v1/gallery/categories/\(categoryID)/pairs")
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await GalleryAccess.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let feed = try JSONDecoder().decode(Feed.self, from: data)
        try Task.checkCancellation()
        CatalogLibrary.rememberData(data, name: "buick-pairs-\(categoryID)")
        return feed.items
    }
}

struct BuickWallpaperGalleryView: View {
    @EnvironmentObject private var model: WorkshopModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var compactCategories = false
    let use: ([GalleryPick]) -> Void

    @State private var groups: [SeriesGroup] = GalleryCategory.savedSeriesGroups(GalleryCategory.buick.id)
    @State private var selectedID: String?
    @State private var pairs: [BuickWallpaperPairs.Pair] = []
    @State private var loading = false
    @State private var problem: String?
    @State private var downloading: String?
    @State private var showDark = false

    private var categoryID: String { selectedID ?? visibleGroups.first?.id ?? GalleryCategory.buick.id }

    private var visibleGroups: [SeriesGroup] {
        groups.filter {
            ($0.hidden == 0 || model.photoDownloadUnlocked) && $0.title != "未分组"
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            if visibleGroups.count > 0 {
                seriesBar
            }
            ScrollView {
                GallerySeriesNote(text: "每组壁纸包含浅色与深色两个版本，点击后两张一起导入。")
                VStack(alignment: .leading, spacing: 12) {
                    if let problem {
                        Text(problem).font(.footnote).foregroundStyle(.secondary)
                    }
                    if loading && pairs.isEmpty {
                        ProgressView("正在加载…").frame(maxWidth: .infinity).padding(.top, 24)
                    } else if pairs.isEmpty {
                        CompatibleEmptyState("暂无壁纸", systemImage: "photo")
                    } else {
                        LazyVStack(spacing: 14) {
                            ForEach(pairs) { pair in
                                pairButton(pair)
                            }
                        }
                    }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await reloadGroups()
                await reloadPairs()
            }
        }
        .task { await reloadGroups() }
        .task(id: categoryID) { await reloadPairs() }
        .task(id: reduceMotion || pairs.isEmpty) {
            showDark = false
            guard !reduceMotion, !pairs.isEmpty else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                withAnimation(.easeInOut(duration: 0.65)) { showDark.toggle() }
            }
        }
    }

    private var seriesBar: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: compactCategories ? 8 : 6) {
                    ForEach(visibleGroups) { group in
                        Button { selectedID = group.id } label: {
                            GalleryCategoryPill(title: group.title, selected: categoryID == group.id,
                                                compact: compactCategories)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(categoryID == group.id ? .isSelected : [])
                        .id(group.id)
                    }
                }
            }
            .onAppear { reader.scrollTo(categoryID, anchor: .center) }
            .onCompatibleChange(of: categoryID) { _, id in
                withAnimation { reader.scrollTo(id, anchor: .center) }
            }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, compactCategories ? 16 : nil)
    }

    private func pairButton(_ pair: BuickWallpaperPairs.Pair) -> some View {
        Button { apply(pair) } label: {
            VStack(alignment: .leading, spacing: 6) {
                BuickPairPreview(light: pair.light, dark: pair.dark, showDark: showDark)
                    .aspectRatio(pairRatio(pair), contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        if downloading == pair.id { WallpaperDownloadCover(compact: true) }
                    }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(pair.title).font(.subheadline).lineLimit(1)
                    Spacer(minLength: 4)
                    if let size = pairSize(pair) {
                        Text(size).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(downloading != nil || model.busy)
        .accessibilityLabel(pair.title)
    }

    private func pairRatio(_ pair: BuickWallpaperPairs.Pair) -> CGFloat {
        guard let asset = pair.light ?? pair.dark, asset.width > 0, asset.height > 0 else { return 16 / 9 }
        return CGFloat(asset.width) / CGFloat(asset.height)
    }

    private func pairSize(_ pair: BuickWallpaperPairs.Pair) -> String? {
        guard let asset = pair.light ?? pair.dark, asset.width > 0, asset.height > 0 else { return nil }
        return "\(asset.width) × \(asset.height)"
    }

    private func apply(_ pair: BuickWallpaperPairs.Pair) {
        guard downloading == nil, !model.busy else { return }
        let assets = [pair.light, pair.dark].compactMap { $0 }
        guard !assets.isEmpty else { return }
        downloading = pair.id
        problem = nil
        Task {
            defer { downloading = nil }
            do {
                var picks: [GalleryPick] = []
                for asset in assets {
                    let item = CatalogItem(id: asset.id, title: asset.title, remote: asset)
                    let data = try await CatalogLibrary.originalData(item)
                    try Task.checkCancellation()
                    picks.append(GalleryPick(data: data, source: "buick", assetID: asset.id))
                }
                use(picks)
            } catch {
                if !Task.isCancelled { problem = "载入壁纸失败，请重试。" }
            }
        }
    }

    private func reloadGroups() async {
        guard let items = await GalleryCategory.fetchSeriesGroups(GalleryCategory.buick.id) else { return }
        groups = items
        if let selectedID, visibleGroups.contains(where: { $0.id == selectedID }) { return }
        selectedID = visibleGroups.first?.id
    }

    private func reloadPairs() async {
        let categoryID = categoryID
        if let saved = BuickWallpaperPairs.saved(categoryID) { pairs = saved }
        loading = true
        problem = nil
        defer { loading = false }
        do {
            let items = try await BuickWallpaperPairs.fetch(categoryID)
            guard categoryID == self.categoryID else { return }
            pairs = items
        } catch {
            guard !Task.isCancelled, categoryID == self.categoryID else { return }
            if pairs.isEmpty { problem = "无法加载壁纸，请下拉重试。" }
        }
    }
}

private struct BuickPairPreview: View {
    let light: RemoteAsset?
    let dark: RemoteAsset?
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
                guard let light = light else { lightImage = nil; return }
                let item = CatalogItem(id: light.id, title: light.title, remote: light)
                let image = await CatalogLibrary.thumbnail(item)
                if !Task.isCancelled { lightImage = image }
            }
            .task(id: dark) {
                guard let dark = dark else { darkImage = nil; return }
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
