// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ImageIO

@MainActor
final class CarWallpaperOutbox: ObservableObject {
    static let shared = CarWallpaperOutbox()

    struct Work: Codable, Identifiable {
        let id: String
        let created: Date
        let width: Int
        let height: Int
        let modes: [String]
        var targetCar: UUID?
        var submittedTo: UUID?
        var received: Bool?
        var serverCreatedAt: Double?

        var directory: URL { CarWallpaperOutbox.directory(for: id) }
        var preview: URL { directory.appendingPathComponent("preview.jpg") }
        var darkPreview: URL { directory.appendingPathComponent("preview-dark.jpg") }
        var size: CGSize { CGSize(width: width, height: height) }
    }

    @Published private(set) var works: [Work] = []
    @Published private(set) var deleted: Set<String> = []
    @Published private(set) var busy: Set<String> = []
    private var pendingDeletes: Set<String> = []

    private nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CarWallpaperOutbox", isDirectory: true)
    }

    private nonisolated static func directory(for id: String) -> URL {
        root.appendingPathComponent(id, isDirectory: true)
    }

    private init() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let id = folder.lastPathComponent
            if id.hasPrefix("."), UUID(uuidString: String(id.dropFirst())) != nil {
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            guard UUID(uuidString: id) != nil else { continue }
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("delete").path) {
                deleted.insert(id)
                pendingDeletes.insert(id)
            } else if let work = try? Self.read(folder), work.id == id {
                works.append(work)
            }
        }
    }

    func prepare(_ id: UUID, photos: [MakerPhoto], targetCar: UUID?) async throws {
        let key = id.uuidString.lowercased()
        if works.contains(where: { $0.id == key }) { return }
        guard !deleted.contains(key), busy.insert(key).inserted else { throw CocoaError(.fileWriteUnknown) }
        defer { busy.remove(key) }
        let work = try await Task.detached(priority: .userInitiated) {
            let size = try CarWallpaperPushSize.require(photos)
            let modes = photos.count == 2 ? ["light", "dark"] : ["single"]
            let work = Work(id: key, created: Date(), width: Int(size.width), height: Int(size.height),
                            modes: modes, targetCar: targetCar)
            let fm = FileManager.default
            let staging = Self.root.appendingPathComponent(".\(key)", isDirectory: true)
            if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            for (index, photo) in photos.enumerated() {
                try autoreleasepool {
                    let image = try WallpaperRenderer.render(url: photo.url, preset: .original, size: .zero, adjustment: photo.adjustment)
                    guard image.size == size else {
                        let title = CarWallpaperPushSize.label(at: index, count: photos.count)
                        throw CarWallpaperPushSize.Invalid(message: "\(title)处理后的尺寸有变化，请返回调整后重试。")
                    }
                    guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: staging.appendingPathComponent("\(modes[index]).png"))
                    if let source = CGImageSourceCreateWithData(data as CFData, nil),
                       let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                           kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceThumbnailMaxPixelSize: 900
                       ] as CFDictionary),
                       let jpeg = UIImage(cgImage: preview).jpegData(compressionQuality: 0.85) {
                        let name = index == 0 ? "preview.jpg" : "preview-dark.jpg"
                        try jpeg.write(to: staging.appendingPathComponent(name))
                    }
                }
            }
            try JSONEncoder().encode(work).write(to: staging.appendingPathComponent("work.json"), options: .atomic)
            try fm.moveItem(at: staging, to: work.directory)
            return work
        }.value
        works.append(work)
    }

    private nonisolated static func read(_ folder: URL) throws -> Work {
        try JSONDecoder().decode(Work.self, from: Data(contentsOf: folder.appendingPathComponent("work.json")))
    }

    @discardableResult
    func sync(_ id: String, car: UUID?, retarget: Bool = false) async throws -> Bool {
        guard let work = works.first(where: { $0.id == id }), !deleted.contains(id),
              let workID = UUID(uuidString: id), let car,
              retarget || (work.submittedTo ?? work.targetCar) == car,
              busy.insert(id).inserted else { return false }
        defer { busy.remove(id) }
        if work.submittedTo != nil { return try await check(work, car: car) }

        let screen = try await ServiceClient.shared.carWallpaperScreen(car: car)
        if retarget && screen == nil {
            throw CarWallpaperPushSize.Invalid(message: "请先打开车机上的 CarVista，让车机上报屏幕尺寸。")
        }
        try CarWallpaperPushSize.require(work.size, on: screen)
        try Task.checkCancellation()
        guard UUID(uuidString: UserDefaults.standard.string(forKey: "CarWallpaperBoundCar") ?? "") == car else { return false }
        if retarget {
            var updated = work
            updated.targetCar = car
            try save(updated)
        }
        let images = try await Task.detached {
            try work.modes.map { mode in
                (mode, try Data(contentsOf: work.directory.appendingPathComponent("\(mode).png")))
            }
        }.value
        try Task.checkCancellation()
        guard UUID(uuidString: UserDefaults.standard.string(forKey: "CarWallpaperBoundCar") ?? "") == car else { return false }
        let state: String
        do {
            state = try await ServiceClient.shared.publishCarWallpaper(car: car, work: workID, images: images)
        } catch let error as NSError where error.domain == "CarVistaCarWallpaper" && error.code == 404 {
            // A work deleted on the server must not remain queued for upload.
            try removeLocal(work)
            throw error
        }
        guard state != "unassigned" else { return false }
        try markSubmitted(work, car: car, received: state == "saved")
        return state == "saved"
    }

    private func check(_ work: Work, car: UUID) async throws -> Bool {
        guard let id = UUID(uuidString: work.id) else { return false }
        do {
            let state = try await ServiceClient.shared.carWallpaperStatus(car: car, work: id)
            guard state == "saved" else { return false }
            if work.received != true { try markSubmitted(work, car: car, received: true) }
            return true
        } catch let error as NSError where error.domain == "CarVistaCarWallpaper" && error.code == 404 {
            try removeLocal(work)
            return false
        }
    }

    private func markSubmitted(_ work: Work, car: UUID, received: Bool) throws {
        var updated = work
        updated.targetCar = car
        updated.submittedTo = car
        updated.received = received
        try save(updated)
        // The server now has the PNGs. Keep the preview for the local history.
        for mode in work.modes { try? FileManager.default.removeItem(at: work.directory.appendingPathComponent("\(mode).png")) }
    }

    private func save(_ work: Work) throws {
        try JSONEncoder().encode(work).write(to: work.directory.appendingPathComponent("work.json"), options: .atomic)
        if let index = works.firstIndex(where: { $0.id == work.id }) { works[index] = work }
    }

    func reconcileHistory(_ remote: [ServiceClient.CarWallpaperHistoryPage.Work],
                          previouslyReceived: Set<String>, hasMore: Bool) {
        let dates = Dictionary(remote.map { ($0.id, $0.created_at) }, uniquingKeysWith: max)
        let oldest = remote.last?.created_at
        for work in works where previouslyReceived.contains(work.id) && !busy.contains(work.id) {
            if let date = dates[work.id] {
                guard work.serverCreatedAt != date else { continue }
                var updated = work
                updated.serverCreatedAt = date
                try? save(updated)
            } else if !hasMore || (work.serverCreatedAt ?? -Double.infinity) > (oldest ?? Double.infinity) {
                // A complete result, or a page covering this server timestamp, can confirm the deletion.
                try? removeLocal(work)
            }
        }
    }

    private func removeLocal(_ work: Work) throws {
        try FileManager.default.removeItem(at: work.directory)
        works.removeAll { $0.id == work.id }
    }

    func delete(_ id: String) throws {
        guard UUID(uuidString: id) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        guard !busy.contains(id) else {
            throw CarWallpaperPushSize.Invalid(message: "正在检查同步状态，请稍后再删除。")
        }
        let directory = Self.directory(for: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appendingPathComponent("delete"), options: .atomic)
        deleted.insert(id)
        pendingDeletes.insert(id)
        works.removeAll { $0.id == id }
    }

    func flush(car: UUID?) async {
        for id in pendingDeletes {
            guard !Task.isCancelled else { return }
            await submitDeletion(id)
        }
        for work in works.filter({ $0.received != true }).sorted(by: { $0.created < $1.created }) {
            guard !Task.isCancelled else { return }
            do {
                try await sync(work.id, car: car)
            } catch let error as NSError where error.domain == "CarVistaCarWallpaper" && error.code == 429 {
                return
            } catch is URLError {
                return
            } catch {
                continue
            }
        }
    }

    func submitDeletion(_ id: String) async {
        guard pendingDeletes.contains(id), busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        do {
            try await ServiceClient.shared.deleteCarWallpaperHistory(work: id)
            // Keep the marker until pending PNGs are gone, so an interrupted cleanup cannot revive the work.
            let directory = Self.directory(for: id)
            let fm = FileManager.default
            for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.lastPathComponent != "delete" {
                try fm.removeItem(at: file)
            }
            try fm.removeItem(at: directory)
            pendingDeletes.remove(id)
        } catch {
            // Keep the marker and retry on the next foreground pass.
        }
    }
}
