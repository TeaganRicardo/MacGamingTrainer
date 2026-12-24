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

// Both numeric editor types map their portable validation result to Host feedback.
extension TrainerCountField {
    package static func rejection(_ bounds: ClosedRange<Int>) -> TrainerTextToken {
        let feedback = rangeFeedback(bounds)
        return .init(key: feedback.key, arguments: feedback.arguments)
    }

    package static func rejection(_ bounds: ClosedRange<Double>, whole: Bool) -> TrainerTextToken {
        let feedback = rangeFeedback(bounds, whole: whole)
        return .init(key: feedback.key, arguments: feedback.arguments)
    }

    package static func secondsRejection(maximum: Int) -> TrainerTextToken {
        let feedback = secondsFeedback(maximum: maximum)
        return .init(key: feedback.key, arguments: feedback.arguments)
    }
}
