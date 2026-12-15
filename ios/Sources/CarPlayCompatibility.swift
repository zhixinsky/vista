import Foundation

/// Backend eligibility is separate from verified access to the wallpaper cache.
enum CarPlayCompatibility {
    static let supportSummary = "支持 iOS 26.0–27.2.x 及 iOS 27.3 beta 1"
    static let supportDetails = "有 App Group 时走 worse_query，否则自动尝试 Hotd0g 通道。iOS 27.3 仅支持 beta 1（24C5037i）。"

    static func supported(version: String, build: String) -> Bool {
        guard let parts = components(version) else { return false }
        let major = parts[0]
        let minor = parts.count > 1 ? parts[1] : 0
        return major == 26 || (major == 27 && (minor < 3 || (minor == 3 && build == "24C5037i")))
    }

    // Historic success records may lack the build number needed to check iOS 27.3.
    static func canDisplaySuccessRecord(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = trimmed.lowercased().hasPrefix("ios ") ? trimmed.dropFirst(4) : trimmed[...]
        guard let number = version.split(whereSeparator: \.isWhitespace).first,
              let parts = components(String(number)) else { return false }
        return parts[0] == 26 || (parts[0] == 27 && (parts.count < 2 || parts[1] <= 3))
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
