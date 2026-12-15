import Foundation

/// Backend eligibility is separate from verified access to the wallpaper cache.
///
/// Two channels cover two generation ranges:
///  * iOS 17.0 – 18.x: only Hotd0g. worse_query does not exist there, so the
///    escape is the whole access path (and it needs iCloud Drive for its carrier).
///  * iOS 26.0 and later: worse_query first (App Group), Hotd0g as the fallback.
///    From 27.3 final the fallback is what carries the channel, and later
///    releases are decided by the runtime probe instead of a version number.
enum CarPlayCompatibility {
    static let supportSummary = "支持 iOS 17.0 及以上"
    static let supportDetails = "iOS 17.0–18.x 通过 Hotd0g 通道写入；iOS 26.0 起有 App Group 时优先 worse_query，否则回退 Hotd0g。Hotd0g 不设版本上限，是否可用以自检的运行时探测为准。"

    /// Lower bound 17.0 (the Hotd0g channel's published floor). No upper bound:
    /// every later release is decided by the runtime probe rather than by a
    /// version number. iOS 19–25 were never released and are refused.
    static func supported(version: String, build: String) -> Bool {
        guard let parts = components(version) else { return false }
        let major = parts[0]
        return major == 17 || major == 18 || major >= 26
    }

    // Historic success records no longer need the build number: the supported
    // range has no upper bound, so every supported generation is shown.
    static func canDisplaySuccessRecord(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmed.lowercased().hasPrefix("ios ") ? trimmed.dropFirst(4) : trimmed[...]
        guard let number = version.split(whereSeparator: \.isWhitespace).first,
              let parts = components(String(number)) else { return false }
        let major = parts[0]
        return major == 17 || major == 18 || major >= 26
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
