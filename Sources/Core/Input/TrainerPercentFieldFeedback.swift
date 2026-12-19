import Foundation

extension TrainerPercentField {
    package func rejection(_ error: InputError) -> TrainerTextToken {
        switch error {
        case let .legacyFactor(percent):
            .init(key: "host.percent.legacyFactor", arguments: [percent])
        case .invalid, .invalidStep:
            .init(key: "host.percent.invalid")
        case .outsideRange:
            .init(key: "host.percent.range", arguments: [
                bounds.lowerBound.description, bounds.upperBound.description,
            ])
        }
    }
}
