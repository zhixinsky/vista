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
    let id: UUID
    var adjustment = WallpaperAdjustment()
    var sourceName: String?
    var remoteSource: String?
    var remoteAssetID: String?
    var carGroup: UUID?
    var carRole: CarRole?
    var url: URL { MakerDraft.directory.appendingPathComponent("\(id).source") }

    static func carCrop(_ size: CGSize) -> WallpaperPixelCrop {
        let ratio = carWallpaperSize.width / carWallpaperSize.height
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

    static func importCarPhotos(_ picks: [GalleryPick], group: UUID, roles: [MakerPhoto.CarRole]) throws -> [MakerPhoto] {
        var imported: [MakerPhoto] = []
        do {
            for (pick, role) in zip(picks, roles) {
                var photo = try importPhoto(data: pick.data)
                imported.append(photo)
                photo.carGroup = group
                photo.carRole = role
                photo.sourceName = role.title
                photo.remoteSource = "car_wallpapers"
                photo.remoteAssetID = pick.assetID
                photo.adjustment.pixelCrop = MakerPhoto.carCrop(try WallpaperRenderer.pixelSize(photo.url))
                imported[imported.count - 1] = photo
            }
            return imported
        } catch {
            for photo in imported { try? FileManager.default.removeItem(at: photo.url) }
            throw error
        }
    }
}
