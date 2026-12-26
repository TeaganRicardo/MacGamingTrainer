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

    // A declared editor knows its explicit native step. Keep the original
    // passive Save/legacy feedback untouched, and give pack controls its exact range.
    func declaredRejection(_ error: InputError) -> TrainerTextToken {
        switch error {
        case .outsideRange, .invalidStep: rangeRejection
        default: rejection(error)
        }
    }

    private var rangeRejection: TrainerTextToken {
        let limits = [bounds.lowerBound.description, bounds.upperBound.description]
        guard let step else { return .init(key: "host.percent.range", arguments: limits) }
        var lower = bounds.lowerBound, whole = Decimal()
        NSDecimalRound(&whole, &lower, 0, .plain)
        if step == 1 && whole == lower { return .init(key: "host.percent.wholeRange", arguments: limits) }
        let second = lower + step
        if second <= bounds.upperBound {
            return .init(key: "host.percent.steppedRange", arguments: limits + [step.description, lower.description, second.description])
        }
        return .init(key: "host.percent.rangeStep", arguments: limits + [step.description])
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
