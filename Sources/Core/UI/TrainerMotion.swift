import SwiftUI

/// Motion belongs to the interaction that changes presentation. Callers choose
/// a role at that boundary; live observations and backend work never inherit a
/// blanket animation. Native controls keep their own press/focus behavior.
package enum TrainerMotion {
    static let pageEntryOpacity: Float = 0.7

    package enum Role {
        case directManipulation
        case selection
        case disclosure
        case transientFeedback
    }

    /// AppKit presentation uses the same role timing as SwiftUI without
    /// animating native editing, focus, or popup tracking themselves.
    static func duration(_ role: Role) -> TimeInterval {
        switch role {
        case .directManipulation: return 0
        case .selection: return 0.18
        case .disclosure: return 0.24
        case .transientFeedback: return 0.16
        }
    }

    package static func animation(_ role: Role) -> Animation? {
        switch role {
        case .directManipulation:
            return nil
        case .selection:
            // A short, zero-bounce spring can retarget without a timing-curve
            // restart when someone reverses a selection rapidly.
            return .smooth(duration: duration(role))
        case .disclosure:
            return .smooth(duration: duration(role))
        case .transientFeedback:
            // This role is for opacity, not moving a notice through content.
            return .easeOut(duration: duration(role))
        }
    }

    static func transaction(_ role: Role) -> Transaction {
        var transaction = Transaction(animation: animation(role))
        transaction.disablesAnimations = transaction.animation == nil
        return transaction
    }
}
