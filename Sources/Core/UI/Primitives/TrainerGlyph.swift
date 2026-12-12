import AppKit
import SwiftUI

/// A template image works both in SwiftUI and when a Label becomes an NSMenuItem.
/// Each immutable drawing is shared by all rows at the same point size.
package struct TrainerGlyph: View {
    enum Size: Int { case metric = 12, compact = 16, row = 20 }

    private let icon: TrainerSemanticIcon
    private let size: Size
    private static var cache: [Size: [TrainerSemanticIcon: NSImage]] = [:]

    package init(_ icon: TrainerSemanticIcon) {
        self.init(icon, size: .compact)
    }

    init(_ icon: TrainerSemanticIcon, size: Size) {
        self.icon = icon
        self.size = size
    }

    package var body: some View {
        Self.image(icon, size: size).accessibilityHidden(true)
    }

    static func image(_ icon: TrainerSemanticIcon, size: Size = .compact) -> Image {
        if let image = cache[size]?[icon] { return Image(nsImage: image) }
        let side = CGFloat(size.rawValue)
        let path = TrainerGlyphPath(icon, small: size == .metric).path.cgPath
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: bounds.width / 24, y: bounds.height / 24)
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(path)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        cache[size, default: [:]][icon] = image
        return Image(nsImage: image)
    }
}

extension Label where Title == Text, Icon == Image {
    @MainActor init(_ title: String, trainerIcon: TrainerSemanticIcon) {
        self.init { Text(verbatim: title) } icon: { TrainerGlyph.image(trainerIcon) }
    }
}
