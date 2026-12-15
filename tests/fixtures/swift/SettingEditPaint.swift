import AppKit

/// Sample the actual control, not a proxy or a SwiftUI body counter. Each
/// fixture calibrates against an ordinary busy request in the same window.
@MainActor
struct SettingEditPaint {
    private let host: NSView
    let rect: NSRect
    private let ready: [UInt8]

    init(_ host: NSView, _ control: NativeAccessibilityControl) {
        self.host = host
        rect = host.convert(host.window!.convertFromScreen(control.frame), from: nil).integral
        ready = Self.pixels(host, rect)
    }

    private static func pixels(_ host: NSView, _ rect: NSRect) -> [UInt8] {
        host.layoutSubtreeIfNeeded()
        guard !rect.isEmpty, host.bounds.contains(rect),
              let rep = host.bitmapImageRepForCachingDisplay(in: rect) else {
            fatalError("Control outside the rendered workbench: \(rect)")
        }
        host.cacheDisplay(in: rect, to: rep)
        guard !rep.isPlanar, let bytes = rep.bitmapData else { fatalError("No control pixels") }
        let size = rep.pixelsWide * rep.bitsPerPixel / 8
        return (0..<rep.pixelsHigh).flatMap {
            Array(UnsafeBufferPointer(start: bytes + $0 * rep.bytesPerRow, count: size))
        }
    }

    func delta() -> Int {
        let sample = Self.pixels(host, rect)
        precondition(sample.count == ready.count)
        return zip(sample, ready).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }
}
