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
        use(images)
    }
}

private struct CarWallpaperBindingFields: View {
    let bind: (String) -> Void
    @State private var code = ""
    @State private var scanning = false
    @State private var showManual = false
    @State private var scannedCode: String?
    @State private var scanProblem: String?

    private var normalizedCode: String {
        code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    var body: some View {
        Section {
            Text("在车机 CarVista 的「我的壁纸」打开「绑定手机」，扫描车机显示的绑定二维码。")
            Button { scanning = true } label: { Label("扫码绑定", systemImage: "qrcode.viewfinder") }
                .accessibilityIdentifier("carWallpaper.scanBinding")
            DisclosureGroup("手动输入绑定码", isExpanded: $showManual) {
                TextField("8 位绑定码", text: $code)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                Button("确认绑定") { bind(normalizedCode) }
                    .disabled(normalizedCode.count != 8)
            }
            if let scanProblem { Text(scanProblem).foregroundStyle(.secondary) }
        }
        .sheet(isPresented: $scanning, onDismiss: {
            guard let scannedCode else { return }
            self.scannedCode = nil
            bind(scannedCode)
        }) {
            CompatibleNavigation {
                CarWallpaperBindingScanner { value in
                    if let value {
                        scannedCode = CarWallpaperBindingQR.code(from: value)
                        scanProblem = scannedCode == nil ? "请扫描车机「绑定手机」的二维码。" : nil
                        if let scannedCode { code = scannedCode }
                    } else {
                        scanProblem = "相机暂不可用。请检查相机权限，或手动输入绑定码。"
                        showManual = true
                    }
                    scanning = false
                }
                .navigationTitle("扫描车机二维码").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { scanning = false } }
            }
        }
    }
}

struct CarWallpaperBindingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("CarWallpaperBoundCar") private var carID = ""
    @State private var rebinding = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        CompatibleNavigation {
            Form {
                if UUID(uuidString: carID) == nil || rebinding {
                    CarWallpaperBindingFields(bind: bind)
                } else {
                    Section {
                        Label("已绑定车机", systemImage: "checkmark.circle")
                        Button("重新绑定车机") { rebinding = true }
                    }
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
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                carID = try await ServiceClient.shared.bindWallpaperCar(code: code)
                rebinding = false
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
            try selected.enumerated().map { index, photo in
                try autoreleasepool {
                    let image = try WallpaperRenderer.render(url: photo.url, preset: .original, size: .zero, adjustment: photo.adjustment)
                    let output = try WallpaperRenderer.render(image: image, preset: .custom, size: MakerPhoto.carWallpaperSize)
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
