import Foundation

public enum TrainerPresentationLanguage: String, CaseIterable, Identifiable {
    case zhCN = "zh-CN"
    case en = "en"

    public var id: String { rawValue }

    /// The first language in the user's macOS order that the App ships, or English
    /// when it ships none of them. Every Chinese variant reads Simplified Chinese:
    /// Bundle matching would send Traditional Chinese readers to English instead.
    package static func preferred(from identifiers: [String]) -> Self {
        for identifier in identifiers {
            switch Locale.Language(identifier: identifier).languageCode {
            case .chinese, .cantonese: return .zhCN
            case .english: return .en
            default: continue
            }
        }
        return .en
    }
}
