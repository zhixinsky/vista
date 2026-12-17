import Foundation

/// 后端支持范围与实际壁纸缓存访问结果分开判断。
///
/// 两条通道覆盖整个支持范围：
///  * iOS 15.0–17.x：仅 Hotd0g，使用目标普通 bookmark，无需 FileProvider 载体。
///  * iOS 18.x：仅 Hotd0g，需要 FileProvider 载体。
///  * iOS 26.0–27.2.x：优先 worse_query（需要有效 App Group）；Hotd0g 备选需要载体。
///  * iOS 27.3 及以后：worse_query 不再应答，Hotd0g 需要载体，实际可用性由运行时探测决定。
enum CarPlayCompatibility {
    static var appSupportSummary: String {
        let minimum = Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String ?? "15.0"
        return "iOS \(minimum) 及以上"
    }
    static var currentSystemSupportsWallpapers: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return supported(version: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)", build: "")
    }
    static let wallpaperSupportRequirement = "CarPlay 壁纸替换、补回和重启支持 iOS 15.0–18.x 及 iOS 26.0 及以上，实际可用性以自检为准。"
    static let olderSystemFeatures = "当前系统可浏览、制作、保存和导出壁纸。"
    static let supportDetails = "iOS 15.0–17.x 通过 Hotd0g 普通 bookmark 写入，无需 FileProvider 载体；iOS 18.x 的 Hotd0g 需要载体。iOS 26.0–27.2.x 在带 App Group 时优先 worse_query，使用 Hotd0g 备选时需要载体；27.3 及更晚版本的 Hotd0g 也需要载体。Hotd0g 不设版本上限，是否可用以自检的运行时探测为准。"

    static var currentHotd0gRequiresCarrier: Bool {
        hotd0gRequiresCarrier(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }
    static func hotd0gRequiresCarrier(majorVersion: Int) -> Bool {
        CCEngine.hotd0gCarrierRequired(forMajor: majorVersion)
    }

    /// 支持下限为 Hotd0g 公布的 iOS 15.0，不设上限；更高版本由运行时探测决定。
    /// iOS 19–25 从未发布，明确拒绝。
    static func supported(version: String, build: String) -> Bool {
        guard let parts = components(version) else { return false }
        let major = parts[0]
        return (15...18).contains(major) || major >= 26
    }

    // Historic success records no longer need the build number: the supported
    // range has no upper bound, so every supported generation is shown.
    static func canDisplaySuccessRecord(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmed.lowercased().hasPrefix("ios ") ? trimmed.dropFirst(4) : trimmed[...]
        guard let number = version.split(whereSeparator: \.isWhitespace).first,
              let parts = components(String(number)) else { return false }
        let major = parts[0]
        return (15...18).contains(major) || major >= 26
    }

    private static func components(_ version: String) -> [Int]? {
        let tokens = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(tokens.count) else { return nil }
        var values: [Int] = []
        for token in tokens {
            guard !token.isEmpty, token.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(token) else { return nil }
            values.append(value)
        }
        return values
    }
}
