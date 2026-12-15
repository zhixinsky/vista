import Foundation

/// Backend eligibility is separate from verified access to the wallpaper cache.
enum CarPlayCompatibility {
    static let supportSummary = "支持 iOS 26.0 及以上"
    static let supportDetails = "有 App Group 时走 worse_query，否则自动尝试 Hotd0g 通道。Hotd0g 不设版本上限（27.3 正式版及之后的更新仍在用），这条通道是否可用以自检的运行时探测为准。"

    /// No upper bound: the published chain runs from iOS 17.0 and still resolved
    /// on 27.3 final, and every later release is decided by the runtime probe
    /// rather than by a version number. Only the app's own floor (26.0) and a
    /// well-formed version string are checked here.
    static func supported(version: String, build: String) -> Bool {
        guard let parts = components(version) else { return false }
        return parts[0] >= 26
    }

    // Historic success records no longer need the build number: the supported
    // range has no upper bound, so any record at or above the floor is shown.
    static func canDisplaySuccessRecord(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmed.lowercased().hasPrefix("ios ") ? trimmed.dropFirst(4) : trimmed[...]
        guard let number = version.split(whereSeparator: \.isWhitespace).first,
              let parts = components(String(number)) else { return false }
        return parts[0] >= 26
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
