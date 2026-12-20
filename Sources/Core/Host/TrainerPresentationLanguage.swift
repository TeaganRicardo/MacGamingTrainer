public enum TrainerPresentationLanguage: String, CaseIterable, Identifiable {
    case zhCN = "zh-CN"
    case en = "en"

    public var id: String { rawValue }
}
