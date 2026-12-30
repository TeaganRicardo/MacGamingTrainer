import SwiftUI

/// Shared row geometry for managed item lists with compact numeric and picker
/// adjustment columns plus a trailing action control.
/// Game modules own item meaning and validation; Core owns row proportions so
/// disconnected and empty states align across modules.
package enum TrainerManagedRowLayout {
    package static let trailingActionWidth: CGFloat = 132

    package static func numericAdjustmentWidth(
        compactActionWidth: CGFloat,
        fieldWidth: CGFloat = TrainerTheme.standard.inlineFieldWidth
    ) -> CGFloat {
        42 + fieldWidth + compactActionWidth + 2 * TrainerTheme.inlinePairSpacing
    }

    package static func pickerAdjustmentWidth(
        compactActionWidth: CGFloat,
        pickerWidth: CGFloat
    ) -> CGFloat {
        48 + pickerWidth + compactActionWidth + 2 * TrainerTheme.inlinePairSpacing
    }

}
