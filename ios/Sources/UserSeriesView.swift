// SPDX-License-Identifier: GPL-3.0-or-later
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct UploadedSeries: Decodable, Identifiable {
    struct Asset: Decodable, Identifiable {
        let id: String
        let title: String
        let published: Int
        let width: Int?
        let height: Int?
    }

    let id: String
    let title: String
    let author: String
    let parent_id: String?
    let published: Int
    let owner_published: Int?
    var ownerEnabled: Bool { (owner_published ?? 1) == 1 }
    var publishedCount: Int { items.filter { $0.published == 1 }.count }
    var isPublic: Bool { published == 1 && ownerEnabled && publishedCount > 0 }
    var status: String {
        if published == 0 { return "管理员已下架" }
        if !ownerEnabled { return "未上架" }
        if publishedCount == 0 { return items.isEmpty ? "待上传壁纸" : "暂无可展示壁纸" }
        return "已上架"
    }
    let items: [Asset]
}

struct UserSeriesView: View {
    private static let titleLimit = 12
    let creationParentID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.series
    @State private var series: [UploadedSeries] = []
    @State private var loaded = false
    @State private var picking = false
    @State private var busy = false
    @State private var title = ""
    @State private var author = ""
    @State private var destination: PublicationDestination
    @State private var uploadKey = UUID()
    @State private var photos: [SelectedSeriesPhoto] = []
    @State private var message: String?
    @State private var deletion: Deletion?
    @State private var preview: Preview?
    @State private var filter = AssetFilter.all

    init(creationParentID: String? = nil) {
        self.creationParentID = creationParentID
        _destination = State(initialValue: creationParentID == GalleryCategory.carWallpapers.id ? .car : .series)
    }

    private enum PublicationDestination: String, CaseIterable, Hashable {
        case series = "系列壁纸"
        case car = "车机壁纸"

        init(parentID: String?) {
            self = parentID == GalleryCategory.carWallpapers.id ? .car : .series
        }
    }

    private enum Page: Equatable {
        case series, create, detail(String), edit(String), upload(String)
    }

    private enum AssetFilter: String, CaseIterable, Identifiable, Hashable {
        case all = "全部"
        case available = "可展示"
        case unavailable = "未上架"
        var id: Self { self }

        func includes(_ asset: UploadedSeries.Asset) -> Bool {
            self == .all || (asset.published == 1) == (self == .available)
        }
    }

    private struct Deletion {
        let seriesID: String
        let assetID: String?
        let label: String
    }

    private struct Preview: Identifiable {
        let seriesID: String
        let asset: UploadedSeries.Asset
        var id: String { asset.id }
    }

    private var titleLength: Int {
        title.trimmingCharacters(in: .whitespacesAndNewlines).reduce(0) { length, character in
            length + (character.unicodeScalars.allSatisfy(\.isASCII) ? 1 : 2)
        }
    }

    private var existingTitle: String? {
        guard case .edit(let id) = page else { return nil }
        return series.first { $0.id == id }?.title
    }

    private var titleExceedsLimit: Bool {
        titleLength > Self.titleLimit && title.trimmingCharacters(in: .whitespacesAndNewlines) != existingTitle
    }

    private var hasDetails: Bool {
        titleLength > 0 && !titleExceedsLimit &&
        !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var pageTitle: String {
        switch page {
        case .series: return "管理上传壁纸"
        case .create: return "新建系列"
        case .detail(let id): return series.first(where: { $0.id == id })?.title ?? "管理系列"
        case .edit: return "编辑系列"
        case .upload: return "添加壁纸"
        }
    }

    var body: some View {
        NavigationView {
            Form {
                if let message {
                    Section { Text(message).font(.footnote) }
                }
                content
            }
            .disabled(busy)
            .navigationTitle(pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if page != .series {
                        Button { goBack() } label: { Label("返回", systemImage: "chevron.left") }
                            .disabled(busy)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }.disabled(busy)
                }
            }
            .task { await load() }
            .refreshable { await perform { try await refresh() } }
            .sheet(isPresented: $picking) {
                SeriesPhotoPicker { selection in
                    picking = false
                    if !selection.isEmpty { photos = selection.map { SelectedSeriesPhoto(provider: $0) }; message = nil }
                }
            }
            .sheet(item: $preview) { item in
                SeriesAssetPreview(seriesID: item.seriesID, asset: item.asset)
            }
            .alert("删除内容", isPresented: Binding(
                get: { deletion != nil },
                set: { if !$0 { deletion = nil } }
            ), presenting: deletion) { item in
                Button("删除", role: .destructive) { Task { await remove(item) } }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text(item.assetID == nil ? "将删除「\(item.label)」及其中的全部壁纸。" : "将删除「\(item.label)」。")
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .series:
            if loaded { seriesList }
            else if busy { ProgressView("正在加载系列…") }
            else { Button("重新加载") { Task { await load() } } }
        case .create:
            metadataFields
            Section {
                Picker("发布到", selection: $destination) {
                    ForEach(PublicationDestination.allCases, id: \.self) { location in
                        Text(location.rawValue).tag(location)
                    }
                }
                .onCompatibleChange(of: destination) { _, _ in uploadKey = UUID() }
            }
            Section {
                Button("创建系列") { Task { await create() } }.disabled(!hasDetails)
            } footer: {
                Text("新系列默认未上架。你可以稍后在「管理上传壁纸」添加照片并上架。")
            }
        case .detail(let id):
            if let item = series.first(where: { $0.id == id }) { details(item) }
        case .edit(let id):
            metadataFields
            Section {
                Button("保存修改") { Task { await saveMetadata(id) } }.disabled(!hasDetails)
            }
        case .upload(let id):
            if let item = series.first(where: { $0.id == id }) { uploadForm(item) }
        }
    }

    private var seriesList: some View {
        Section {
            if series.isEmpty {
                Text("还没有创建系列").foregroundStyle(.secondary)
            }
            ForEach(series) { item in
                Button {
                    showDetails(item.id)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).foregroundStyle(.primary)
                            Text("\(PublicationDestination(parentID: item.parent_id).rawValue) · \(item.items.count) 张 · \(item.status)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if series.count < 3 {
                Button {
                    title = ""
                    author = ""
                    destination = PublicationDestination(parentID: creationParentID)
                    uploadKey = UUID()
                    show(.create)
                } label: { Label("新建系列", systemImage: "plus") }
            }
        } header: {
            Text("我的系列")
        } footer: {
            Text("已使用 \(series.count) / 3 个系列名额")
        }
    }

    private var metadataFields: some View {
        Section {
            TextField("系列名称", text: $title)
            TextField("作者署名", text: $author)
                .onCompatibleChange(of: author) { _, value in
                    if value.count > 40 { author = String(value.prefix(40)) }
                }
        } header: {
            Text("系列资料")
        } footer: {
            Text(titleLength > Self.titleLimit && !titleExceedsLimit
                 ? "原名称可以保留。改名时最多 6 个中文或 12 个英文、数字。"
                 : "名称最多 6 个中文或 12 个英文、数字（\(titleLength) / \(Self.titleLimit)）。")
                .foregroundStyle(titleExceedsLimit ? Color.red : Color.secondary)
        }
    }

    @ViewBuilder
    private func details(_ item: UploadedSeries) -> some View {
        Section {
            LabeledSeriesValue(label: "作者", value: item.author)
            LabeledSeriesValue(label: "发布到", value: PublicationDestination(parentID: item.parent_id).rawValue)
            HStack {
                Text("公开状态")
                Spacer()
                Picker("公开状态", selection: Binding(
                    get: { item.published == 1 && item.ownerEnabled },
                    set: { published in
                        Task { await changeVisibility(item.id, published: published) }
                    }
                )) {
                    Text("上架").tag(true)
                    Text("下架").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 128)
                .disabled(item.published == 0)
            }
        } footer: {
            if item.published == 0 {
                Text("管理员已下架此系列，重新公开需要管理员处理。")
            } else {
                Text("上架后可展示的壁纸会公开。下架会隐藏整个系列。")
            }
        }
        Section {
            Button { beginUpload(item.id) } label: {
                Label("添加壁纸", systemImage: "plus")
            }
            if !item.items.isEmpty {
                Picker("显示壁纸", selection: $filter) {
                    ForEach(AssetFilter.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            let shown = item.items.filter { filter.includes($0) }
            if shown.isEmpty {
                Text(item.items.isEmpty ? "还没有上传壁纸" : "没有符合条件的壁纸").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: WallpaperGridPreview.columns, spacing: 12) {
                ForEach(shown) { asset in
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            preview = Preview(seriesID: item.id, asset: asset)
                        } label: {
                            UploadedSeriesThumbnail(seriesID: item.id, asset: asset)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看\(asset.title)")
                        HStack(spacing: 4) {
                            Text(asset.published == 0 ? "未上架" : (item.isPublic ? "已公开" : "随系列上架"))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Menu {
                                Button(role: .destructive) {
                                    deletion = Deletion(seriesID: item.id, assetID: asset.id, label: asset.title)
                                } label: { Label("删除壁纸", systemImage: "trash") }
                            } label: {
                                Image(systemName: "ellipsis").padding(5)
                            }
                            .accessibilityLabel("\(asset.title)的操作")
                        }
                    }
                }
            }
        } header: {
            Text("壁纸（\(item.items.count) 张）")
        }
        Section("系列设置") {
            Button("编辑系列资料") {
                title = item.title
                author = item.author
                show(.edit(item.id))
            }
            Button("删除系列", role: .destructive) {
                deletion = Deletion(seriesID: item.id, assetID: nil, label: item.title)
            }
        }
    }

    private func uploadForm(_ item: UploadedSeries) -> some View {
        Section {
            LabeledSeriesValue(label: "上传到", value: item.title)
            Button(photos.isEmpty ? "选择照片" : "重新选择照片") { picking = true }
            if !photos.isEmpty {
                LazyVGrid(columns: WallpaperGridPreview.columns, spacing: 12) {
                    ForEach(photos) { photo in
                        SelectedSeriesThumbnail(photo: photo)
                    }
                }
                Button("提交 \(photos.count) 张壁纸") { Task { await upload(to: item.id) } }
                Button("清除选择") { photos = []; message = nil }
            }
        } footer: {
            Text("每次最多选 20 张。系列已上架时，新壁纸上传后会直接公开。")
        }
    }

    private func show(_ destination: Page) {
        page = destination
        message = nil
    }

    private func showDetails(_ id: String) {
        filter = .all
        show(.detail(id))
    }

    private func beginUpload(_ id: String) {
        photos = []
        show(.upload(id))
    }

    private func goBack() {
        switch page {
        case .upload(let id):
            photos = []
            show(.detail(id))
        case .edit(let id): show(.detail(id))
        default: show(.series)
        }
    }

    private func refresh() async throws {
        series = try await ServiceClient.shared.mySeries()
        loaded = true
    }

    private func load() async {
        guard !loaded else { return }
        await perform { try await refresh() }
    }

    private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do { try await action() }
        catch { message = error.localizedDescription }
    }

    private func create() async {
        await perform {
            let parentID: String
            if destination == .car {
                parentID = GalleryCategory.carWallpapers.id
            } else if let creationParentID, creationParentID != GalleryCategory.carWallpapers.id {
                parentID = creationParentID
            } else {
                var parents = GalleryCategory.seriesParents(in: GalleryCategory.cached, includeHidden: false)
                if parents.isEmpty, let categories = await GalleryCategory.fetch() {
                    parents = GalleryCategory.seriesParents(in: categories, includeHidden: false)
                }
                guard let parent = parents.first else {
                    message = "系列壁纸分类暂不可用，请稍后重试。"
                    return
                }
                parentID = parent.id
            }
            let id = try await ServiceClient.shared.createSeries(parentID: parentID, title: title, author: author, uploadKey: uploadKey)
            try await refresh()
            showDetails(id)
        }
    }

    private func saveMetadata(_ id: String) async {
        await perform {
            try await ServiceClient.shared.renameSeries(id, title: title, author: author)
            try await refresh()
            show(.detail(id))
        }
    }

    private func changeVisibility(_ id: String, published: Bool) async {
        await perform {
            try await ServiceClient.shared.setSeriesVisibility(id, published: published)
            try await refresh()
        }
    }

    private func remove(_ item: Deletion) async {
        await perform {
            try await ServiceClient.shared.deleteSeries(item.seriesID, assetID: item.assetID)
            try await refresh()
            if item.assetID == nil { show(.series) }
        }
    }

    private func upload(to id: String) async {
        await perform {
            var failures: [SelectedSeriesPhoto] = []
            var lastError: String?
            let batch = photos
            for (index, photo) in batch.enumerated() {
                message = "正在提交第 \(index + 1) / \(batch.count) 张…"
                do {
                    let data = try await imageData(photo.provider)
                    let filename = "wallpaper-\(UUID().uuidString.prefix(8)).jpg"
                    try await ServiceClient.shared.uploadSeriesPhoto(data, filename: filename, seriesID: id)
                } catch {
                    failures.append(photo)
                    lastError = error.localizedDescription
                }
            }
            photos = failures
            let succeeded = batch.count - failures.count
            if failures.isEmpty {
                try await refresh()
                show(.detail(id))
                message = series.first(where: { $0.id == id })?.isPublic == true
                    ? "已上传 \(succeeded) 张壁纸，现已公开。"
                    : "已上传 \(succeeded) 张壁纸。系列上架后会显示。"
            } else {
                message = "已提交 \(succeeded) 张，\(failures.count) 张可重试。\(lastError ?? "")"
            }
        }
    }

    private func imageData(_ provider: NSItemProvider) async throws -> Data {
        let raw: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile)) }
            }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let source = CGImageSourceCreateWithData(raw as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.92) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return jpeg
    }
}

private struct LabeledSeriesValue: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SeriesAssetPreview: View {
    let seriesID: String
    let asset: UploadedSeries.Asset
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        NavigationView {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else if failed {
                    Button("重新加载预览") { Task { await load() } }
                } else {
                    ProgressView("正在加载预览…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(asset.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
            .task { await load() }
        }.navigationViewStyle(.stack)
    }

    private func load() async {
        failed = false
        if let data = try? await ServiceClient.shared.seriesPreview(seriesID, assetID: asset.id),
           let preview = UIImage(data: data) {
            image = preview
        } else {
            failed = true
        }
    }
}

private struct UploadedSeriesThumbnail: View {
    let seriesID: String
    let asset: UploadedSeries.Asset
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        WallpaperGridPreview(image: image, width: asset.width, height: asset.height, failed: failed)
            .task(id: asset.id) {
                image = nil
                failed = false
                let data = try? await ServiceClient.shared.seriesPreview(seriesID, assetID: asset.id)
                guard !Task.isCancelled else { return }
                image = data.flatMap { UIImage(data: $0) }
                failed = image == nil
            }
    }
}

private struct SelectedSeriesPhoto: Identifiable {
    let id = UUID()
    let provider: NSItemProvider

    struct Thumbnail {
        let image: UIImage
        let width: Int?
        let height: Int?
    }

    func thumbnail() async -> Thumbnail? {
        let type = provider.registeredTypeIdentifiers.first { identifier in
            UTType(identifier)?.conforms(to: .image) == true
        } ?? UTType.image.identifier
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    continuation.resume(returning: nil)
                    return
                }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 480,
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let width = properties?[kCGImagePropertyPixelWidth] as? Int
                let height = properties?[kCGImagePropertyPixelHeight] as? Int
                let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
                let rotated = (5...8).contains(orientation)
                continuation.resume(returning: Thumbnail(
                    image: UIImage(cgImage: image),
                    width: rotated ? height : width,
                    height: rotated ? width : height
                ))
            }
        }
    }
}

private struct SelectedSeriesThumbnail: View {
    let photo: SelectedSeriesPhoto
    @State private var thumbnail: SelectedSeriesPhoto.Thumbnail?
    @State private var failed = false

    var body: some View {
        WallpaperGridPreview(image: thumbnail?.image, width: thumbnail?.width, height: thumbnail?.height, failed: failed)
            .task(id: photo.id) {
                if thumbnail == nil {
                    let loaded = await photo.thumbnail()
                    guard !Task.isCancelled else { return }
                    thumbnail = loaded
                    failed = loaded == nil
                }
            }
    }
}

struct SeriesPhotoPicker: UIViewControllerRepresentable {
    var selectionLimit = 20
    let onPick: ([NSItemProvider]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = selectionLimit
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        var onPick: ([NSItemProvider]) -> Void

        init(_ onPick: @escaping ([NSItemProvider]) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onPick(results.map(\.itemProvider))
        }
    }
}
