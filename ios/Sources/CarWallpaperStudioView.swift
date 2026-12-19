// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct CarWallpaperGalleryPicker: View {
    let category: GalleryCategory
    var allowsDual = true
    let use: ([GalleryPick]) -> Void
    @State private var groups = GalleryCategory.savedSeriesGroups(GalleryCategory.carWallpapers.id)
    @State private var selectedGroupID: String?
    @State private var uploading = false
    @State private var catalogRevision = 0
    @State private var dual = false
    @State private var picks: [Int: GalleryPick] = [:]
    @State private var slot = 0

    private var visibleGroups: [SeriesGroup] { groups.filter { $0.hidden == 0 } }
    private var selectedGroup: SeriesGroup? {
        visibleGroups.first { $0.id == selectedGroupID } ?? visibleGroups.first
    }
    private var displayedCategory: GalleryCategory {
        guard let group = selectedGroup else { return category }
        return GalleryCategory(id: group.id, title: group.title, kind: "catalog", hidden: group.hidden)
    }

    var body: some View {
        let activeSlot = slot
        let dualMode = dual
        VStack(spacing: 8) {
            GallerySeriesBar(groups: visibleGroups, selectedID: selectedGroup?.id, select: { selectedGroupID = $0 }) {
                uploading = true
            }
            Divider()
            if let author = selectedGroup?.author, !author.isEmpty {
                Text("作者：\(author)").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            }
            if allowsDual {
                Picker("壁纸模式", selection: $dual) {
                    Text("单图").tag(false)
                    Text("浅色＋深色").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .onCompatibleChange(of: dual) { _, _ in picks = [:]; slot = 0 }
            }

            if dual {
                HStack {
                    ForEach(0..<2) { index in
                        let title = index == 0 ? "浅色" : "深色"
                        Button(picks[index] == nil ? "选择\(title)" : "已选\(title)") { slot = index }
                            .buttonStyle(.bordered)
                            .tint(slot == index ? CanvasTheme.accent : .secondary)
                            .accessibilityAddTraits(slot == index ? .isSelected : [])
                    }
                    if let light = picks[0], let dark = picks[1] {
                        Spacer()
                        Button("前往壁纸页") { finish([light, dark]) }.buttonStyle(.borderedProminent)
                    }
                }.padding(.horizontal)
            }

            ServerWallpaperGalleryView(category: displayedCategory, seriesGrid: true, onRefresh: reloadGroups) { pick in
                guard dualMode == dual else { return }
                if dualMode {
                    picks[activeSlot] = pick
                    if slot == activeSlot && picks[1 - activeSlot] == nil { slot = 1 - activeSlot }
                } else {
                    finish([pick])
                }
            }
            .id("\(displayedCategory.id)-\(catalogRevision)")
        }
        .task { await reloadGroups() }
        .sheet(isPresented: $uploading, onDismiss: {
            Task {
                await reloadGroups()
                catalogRevision += 1
            }
        }) {
            UserSeriesView(creationParentID: GalleryCategory.carWallpapers.id)
        }
    }

    private func reloadGroups() async {
        if let items = await GalleryCategory.fetchSeriesGroups(GalleryCategory.carWallpapers.id), !Task.isCancelled {
            groups = items
        }
    }

    private func finish(_ images: [GalleryPick]) {
        picks = [:]
        slot = 0
        use(images.map { GalleryPick(data: $0.data, source: "car_wallpapers", assetID: $0.assetID) })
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

struct CarWallpaperBindingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("CarWallpaperBoundCar") private var carID = ""
    @State private var bindingComplete = false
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
                    if UUID(uuidString: carID) != nil {
                        Text("当前已绑定车机，扫描新二维码可重新绑定。").foregroundStyle(.secondary)
                    }
                    CarWallpaperBindingFields(bind: bind)
                }
                if busy { ProgressView("正在绑定…") }
                if let problem { Text(problem).foregroundStyle(.secondary) }
            }
            .disabled(busy)
            .navigationTitle("绑定车机").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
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

struct CarWallpaperApplySheet: View {
    let photos: [MakerPhoto]
    let workID: UUID
    @Environment(\.dismiss) private var dismiss
    @AppStorage("CarWallpaperBoundCar") private var carID = ""
    @State private var rebinding = false
    @State private var busy = false
    @State private var state: String?
    @State private var problem: String?

    var body: some View {
        CompatibleNavigation {
            Form {
                if UUID(uuidString: carID) == nil || rebinding {
                    CarWallpaperBindingFields { code in
                        run {
                            carID = try await ServiceClient.shared.bindWallpaperCar(code: code)
                            rebinding = false
                            try await publish()
                        }
                    }
                } else if let state {
                    Section {
                        Text(state == "saved" ? "已同步到车机「我的壁纸」。请在车机 CarVista 中打开并确认替换。"
                             : "成品已提交。请打开车机 CarVista 的「我的壁纸」同步，然后在车机确认替换。")
                        if state != "saved" {
                            Button("查看同步状态") {
                                run {
                                    guard let car = UUID(uuidString: carID) else { return }
                                    self.state = try await ServiceClient.shared.carWallpaperStatus(car: car, work: workID)
                                }
                            }
                        }
                    }
                } else {
                    Section {
                        Text(photos.count == 2 ? "同步浅色与深色两张成品。" : "同步当前壁纸成品。")
                        Button("制作并同步") { run { try await publish() } }
                        Button("重新绑定车机") { rebinding = true }
                    }
                }
                if busy { ProgressView("正在处理…") }
                if let problem { Text(problem).foregroundStyle(.secondary) }
            }
            .disabled(busy)
            .navigationTitle("应用车机壁纸").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
            .task {
                guard UUID(uuidString: carID) != nil, state == nil else { return }
                run { try await publish() }
            }
        }
    }

    private func publish() async throws {
        guard let car = UUID(uuidString: carID) else { throw URLError(.userAuthenticationRequired) }
        let selected = photos
        let images = try await Task.detached(priority: .userInitiated) {
            let cadillac = try selected.contains { photo in
                if let selectedPreset = photo.cadillacCrop { return selectedPreset }
                let pixels = try photo.adjustment.pixelCrop?.rect.size ?? WallpaperRenderer.pixelSize(photo.url)
                return pixels == MakerPhoto.cadillacWallpaperSize
            }
            let targetSize = cadillac ? MakerPhoto.cadillacWallpaperSize : MakerPhoto.carWallpaperSize
            return try selected.enumerated().map { index, photo in
                try autoreleasepool {
                    let image = try WallpaperRenderer.render(url: photo.url, preset: .original, size: .zero, adjustment: photo.adjustment)
                    let output = image.size == targetSize ? image
                        : try WallpaperRenderer.render(image: image, preset: .custom, size: targetSize)
                    guard let data = output.jpegData(compressionQuality: 0.94) else { throw CocoaError(.fileWriteUnknown) }
                    let mode = selected.count == 1 ? "single" : index == 0 ? "light" : "dark"
                    return (mode, data)
                }
            }
        }.value
        state = try await ServiceClient.shared.publishCarWallpaper(car: car, work: workID, images: images)
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { problem = error.localizedDescription }
        }
    }
}
