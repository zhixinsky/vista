// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ImageIO

struct MakerPhoto: Identifiable, Codable, Equatable {
    enum CarRole: String, Codable {
        case single, light, dark

        var title: String {
            switch self {
            case .single: return "车机壁纸"
            case .light: return "浅色壁纸"
            case .dark: return "深色壁纸"
            }
        }
    }

    static let carWallpaperSize = CGSize(width: 6008, height: 934)
    static let cadillacWallpaperSize = CGSize(width: 8960, height: 1320)
    let id: UUID
    var adjustment = WallpaperAdjustment()
    var sourceName: String?
    var remoteSource: String?
    var remoteAssetID: String?
    var carGroup: UUID?
    var carRole: CarRole?
    var cadillacCrop: Bool?
    var prefersCarCrop: Bool { remoteSource == "car_wallpapers" }
    var url: URL { MakerDraft.directory.appendingPathComponent("\(id).source") }

    static func carCrop(_ size: CGSize, cadillac: Bool = false) -> WallpaperPixelCrop {
        let target = cadillac ? cadillacWallpaperSize : carWallpaperSize
        let ratio = target.width / target.height
        let width = max(1, min(Int(size.width), Int((size.height * ratio).rounded())))
        let height = max(1, min(Int(size.height), Int((size.width / ratio).rounded())))
        let left = (Int(size.width) - width) / 2
        let top = (Int(size.height) - height) / 2
        return WallpaperPixelCrop(left: left, top: top, right: left + width, bottom: top + height)
    }

    func carSyncPhotos(in photos: [Self]) -> [Self] {
        guard let carGroup,
              let light = photos.first(where: { $0.carGroup == carGroup && $0.carRole == .light }),
              let dark = photos.first(where: { $0.carGroup == carGroup && $0.carRole == .dark }) else { return [self] }
        return [light, dark]
    }
}

enum MakerDraft {
    static let maximumPhotos = 6
    static var directory: URL { WallpaperStorage.library.appendingPathComponent("MakerDrafts") }
    static var manifest: URL { directory.appendingPathComponent("photos.json") }
    static func load() -> [MakerPhoto] {
        guard let data = try? Data(contentsOf: manifest), let photos = try? JSONDecoder().decode([MakerPhoto].self, from: data) else { return [] }
        return Array(photos.filter { FileManager.default.fileExists(atPath: $0.url.path) }.prefix(maximumPhotos))
    }
    static func save(_ photos: [MakerPhoto]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(photos).write(to: manifest, options: .atomic)
    }
    static func importPhoto(data: Data) throws -> MakerPhoto {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let photo = MakerPhoto(id: UUID())
        try data.write(to: photo.url, options: .atomic)
        return photo
    }

    static func importGalleryPhoto(_ pick: GalleryPick) throws -> MakerPhoto {
        var photo = try importPhoto(data: pick.data)
        photo.remoteSource = pick.source
        photo.remoteAssetID = pick.assetID
        switch pick.source {
        case "photo": photo.sourceName = "相册照片"
        case "buick": photo.sourceName = "别克大联屏"
        case "stock": photo.sourceName = "默认壁纸"
        case "share": photo.sourceName = "精选壁纸"
        case "car_wallpapers": photo.sourceName = "车机壁纸"
        default: photo.sourceName = "在线图库"
        }
        if photo.prefersCarCrop {
            do {
                let size = try WallpaperRenderer.pixelSize(photo.url)
                let cadillac = pick.cadillacCrop ?? (size == MakerPhoto.cadillacWallpaperSize)
                photo.cadillacCrop = cadillac
                photo.adjustment.pixelCrop = MakerPhoto.carCrop(size, cadillac: cadillac)
            }
            catch {
                try? FileManager.default.removeItem(at: photo.url)
                throw error
            }
        }
        return photo
    }

    static func importCarPhotos(_ picks: [GalleryPick], group: UUID, roles: [MakerPhoto.CarRole]) throws -> [MakerPhoto] {
        var imported: [MakerPhoto] = []
        do {
            for (pick, role) in zip(picks, roles) {
                var photo = try importGalleryPhoto(GalleryPick(data: pick.data, source: "car_wallpapers",
                                                              assetID: pick.assetID, cadillacCrop: pick.cadillacCrop))
                photo.carGroup = group
                photo.carRole = role
                photo.sourceName = role.title
                imported.append(photo)
            }
            return imported
        } catch {
            for photo in imported { try? FileManager.default.removeItem(at: photo.url) }
            throw error
        }
    }
}
