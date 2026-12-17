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
    }

    let id: String
    let title: String
    let author: String
    let parent_id: String?
    let published: Int
    let items: [Asset]
}

struct UserSeriesView: View {
    let parentID: String?
    let preferredSeriesID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var series: [UploadedSeries] = []
    @State private var selectedID: String?
    @State private var creating = false
    @State private var editing = false
    @State private var loaded = false
    @State private var picking = false
    @State private var busy = false
    @State private var title = ""
    @State private var author = ""
    @State private var uploadKey = UUID()
    @State private var photos: [NSItemProvider] = []
    @State private var message: String?
    @State private var deletion: Deletion?

    init(parentID: String? = nil, preferredSeriesID: String? = nil) {
        self.parentID = parentID
        self.preferredSeriesID = preferredSeriesID
    }

    private struct Deletion {
        let seriesID: String
        let assetID: String?
        let label: String
    }

    private var selected: UploadedSeries? { series.first { $0.id == selectedID } }
    private var hasDetails: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationView {
            Form {
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if !loaded && busy { ProgressView("正在加载系列…") }
                if !loaded && !busy { Button("重试") { Task { await load() } } }
                if loaded { seriesList }
                if creating || editing { metadataFields }
                if !editing && !creating && selected != nil {
                    Section("上传壁纸") {
                        Button("选择照片") { picking = true }
                        if !photos.isEmpty {
                            Button("提交 \(photos.count) 张壁纸") { Task { await upload() } }
                        }
                    }
                }
                if let selected, !editing { details(selected) }
            }
            .disabled(busy)
            .navigationTitle(parentID == nil ? "我上传的系列" : "上传壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .task { await load() }
            .sheet(isPresented: $picking) {
                SeriesPhotoPicker { selection in
                    picking = false
                    if !selection.isEmpty { photos = selection }
                }
            }
            .alert("删除内容", isPresented: Binding(
                get: { deletion != nil },
                set: { if !$0 { deletion = nil } }
            ), presenting: deletion) { item in
                Button("删除", role: .destructive) {
                    Task {
                        await perform {
                            try await ServiceClient.shared.deleteSeries(item.seriesID, assetID: item.assetID)
                            if item.assetID == nil { select(nil) }
                            try await refresh()
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text(item.assetID == nil ? "将删除「\(item.label)」及其中的全部壁纸。" : "将删除「\(item.label)」。")
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(busy)
    }

    private var visibleSeries: [UploadedSeries] {
        series.filter { parentID == nil || $0.parent_id == parentID }
    }

    private var seriesList: some View {
        Section("我的系列（\(series.count) / 3）") {
            ForEach(visibleSeries) { item in
                Button { select(item.id) } label: {
                    HStack {
                        Text(item.title)
                        Spacer()
                        if item.items.isEmpty {
                            Text("待上传").font(.caption).foregroundStyle(.secondary)
                        }
                        if item.id == selectedID { Image(systemName: "checkmark") }
                    }
                }
            }
            if series.count < 3 && !creating {
                Button("新建系列") { select(nil); creating = true }
            } else if series.count >= 3 && visibleSeries.isEmpty {
                Text("已使用全部系列名额。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var metadataFields: some View {
        Section(creating ? "新建系列" : "编辑系列") {
            TextField("作者", text: $author)
            TextField("系列名称", text: $title)
            if editing, let selected {
                Button("保存并重新提交审核") {
                    Task {
                        await perform {
                            try await ServiceClient.shared.renameSeries(selected.id, title: title, author: author)
                            editing = false
                            try await refresh()
                        }
                    }
                }.disabled(!hasDetails)
                Button("取消") { editing = false }
            } else if creating {
                Button("创建系列") { Task { await create() } }.disabled(!hasDetails)
                Button("取消") { creating = false }
            }
        }
    }

    private func details(_ item: UploadedSeries) -> some View {
        Section {
            Text("作者：\(item.author)")
            if item.published == 0 { Text("系列已下架").foregroundStyle(.secondary) }
            ForEach(item.items) { asset in
                HStack {
                    UploadedSeriesThumbnail(seriesID: item.id, assetID: asset.id)
                    VStack(alignment: .leading) {
                        Text(asset.title)
                        Text(asset.published == 0 ? "未上架" : (item.published == 0 ? "随系列下架" : "已上架"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        deletion = Deletion(seriesID: item.id, assetID: asset.id, label: asset.title)
                    } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除\(asset.title)")
                }
            }
            Button("编辑系列") {
                editing = true
                title = item.title
                author = item.author
            }
            Button("删除系列", role: .destructive) {
                deletion = Deletion(seriesID: item.id, assetID: nil, label: item.title)
            }
        } header: { Text(item.title) }
    }

    private func select(_ id: String?) {
        selectedID = id
        creating = false
        editing = false
        photos = []
        title = ""
        author = ""
        uploadKey = UUID()
        message = nil
    }

    private func refresh() async throws {
        series = try await ServiceClient.shared.mySeries()
        loaded = true
    }

    private func load() async {
        guard !loaded else { return }
        await perform {
            try await refresh()
            if parentID != nil {
                selectedID = visibleSeries.first(where: { $0.id == preferredSeriesID })?.id ?? visibleSeries.first?.id
                creating = selectedID == nil && series.count < 3
            }
        }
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
            let id = try await ServiceClient.shared.createSeries(parentID: parentID, title: title, author: author, uploadKey: uploadKey)
            select(id)
            try await refresh()
            message = "系列已创建，可以现在上传，也可以稍后在「我的壁纸」补图。"
        }
    }

    private func upload() async {
        guard let selectedID else { return }
        await perform {
            var failures: [NSItemProvider] = []
            var lastError: String?
            let batch = photos
            for (index, provider) in batch.enumerated() {
                message = "正在提交第 \(index + 1) / \(batch.count) 张…"
                do {
                    let data = try await imageData(provider)
                    let filename = "wallpaper-\(UUID().uuidString.prefix(8)).jpg"
                    try await ServiceClient.shared.uploadSeriesPhoto(data, filename: filename, seriesID: selectedID)
                } catch {
                    failures.append(provider)
                    lastError = error.localizedDescription
                }
            }
            photos = failures
            try await refresh()
            let succeeded = batch.count - failures.count
            message = failures.isEmpty
                ? "已提交 \(succeeded) 张，等待上架。"
                : "已提交 \(succeeded) 张，\(failures.count) 张可重试。\(lastError ?? "")"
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

private struct UploadedSeriesThumbnail: View {
    let seriesID: String
    let assetID: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: .tertiarySystemFill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: 64, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: assetID) {
            image = nil
            if let data = try? await ServiceClient.shared.seriesPreview(seriesID, assetID: assetID),
               !Task.isCancelled {
                image = UIImage(data: data)
            }
        }
    }
}

private struct SeriesPhotoPicker: UIViewControllerRepresentable {
    let onPick: ([NSItemProvider]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 20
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
