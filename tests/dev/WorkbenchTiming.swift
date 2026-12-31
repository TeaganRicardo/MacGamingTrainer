@testable import TrainerCore
import AppKit
import QuartzCore
import Security
import SwiftUI

private struct MeasurementError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private final class TimingWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// TrainerGamePack checks the manifest, hashes and declaration. Check signatures
// in place as well. Neither the Worker nor its libraries are loaded.
private func verifyCode(in pack: TrainerGamePack) throws {
    let location = pack.location
    for file in location.manifest.files where file.path == location.manifest.worker.path || file.path.lowercased().hasSuffix(".dylib") {
        let url = location.rootURL.appendingPathComponent(file.path)
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate))
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), nil) == errSecSuccess else {
            throw MeasurementError("Invalid code signature in \(pack.identity.descriptor.id) at \(file.path)")
        }
    }
}

@MainActor
private func viewport(in host: NSView) throws -> NSClipView {
    // Retained pages stay mounted and may use alpha instead of isHidden.
    func visible(_ view: NSView) -> [NSScrollView] {
        guard !view.isHidden, view.alphaValue > 0 else { return [] }
        if view is TrainerSectionViewportProbe.Probe, let scroll = view.enclosingScrollView { return [scroll] }
        return view.subviews.flatMap(visible)
    }
    let active = visible(host)
    guard active.count == 1, let scroll = active.first else {
        throw MeasurementError("Expected one visible workbench, found \(active.count)")
    }
    return scroll.contentView
}

@MainActor
private final class Sample {
    private var start: CFTimeInterval = 0
    private var ticks: [Double] = []
    private var offsets: [[Double]] = []

    // A timer captures main-loop scheduling gaps. Bounds changes capture
    // native scroll positions. Neither counts frames presented by the display.
    func measure(_ kind: String, id: String, clip: NSClipView? = nil, action: () -> Void) -> [String: Any] {
        let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
            MainActor.assumeIsolated { self.ticks.append(CACurrentMediaTime()) }
        }
        RunLoop.main.add(timer, forMode: .common)
        let initial = clip.map { Double($0.bounds.minY) }
        var observer: NSObjectProtocol?
        if let clip, let initial {
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    let y = Double(clip.bounds.minY)
                    if y != (self.offsets.last?.last ?? initial) {
                        self.offsets.append([(CACurrentMediaTime() - self.start) * 1_000, y])
                    }
                }
            }
        }
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        start = CACurrentMediaTime()
        ticks.append(start)
        action()
        let sync = CACurrentMediaTime() - start
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let end = CACurrentMediaTime()
        let elapsed = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
        timer.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }

        ticks.append(end)
        let gaps = zip(ticks, ticks.dropFirst()).map { ($1 - $0) * 1_000 }.sorted()
        var result: [String: Any] = [
            "kind": kind, "id": id, "sync_ms": sync * 1_000,
            "observed_ms": (end - start) * 1_000, "main_cpu_ms": Double(elapsed) / 1e6,
            "main_max_ms": gaps.last!, "main_p95_ms": gaps[Int(ceil(Double(gaps.count) * 0.95)) - 1],
            "main_over_16_ms": gaps.filter { $0 > 16 }.count, "ticks": ticks.count - 2,
        ]
        if let clip, let initial {
            result["start_y"] = initial
            result["end_y"] = clip.bounds.minY
            result["scroll_ms_y"] = offsets
            result["scroll_last_ms"] = offsets.last?.first
            result["scroll_max_ms"] = zip(offsets, offsets.dropFirst()).map { $1[0] - $0[0] }.max()
        }
        return result
    }
}

@main @MainActor
private enum WorkbenchTiming {
    static func main() {
        do {
            let rows = try run()
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]))
        } catch {
            FileHandle.standardError.write(Data("Workbench measurement failed. \(error)\n".utf8))
            exit(1)
        }
    }

    static func run() throws -> [[String: Any]] {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3, let language = TrainerPresentationLanguage(rawValue: arguments[1]) else {
            throw MeasurementError("Pass a language and at least one pack directory.")
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard app.activationPolicy() == .prohibited else { throw MeasurementError("Cannot disable activation.") }
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let names = TrainerLocalizationStore(defaults: InMemoryDefaults(), defaultLanguage: language)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var contexts: [TrainerPackContext] = []
        var rows: [[String: Any]] = []
        for path in arguments.dropFirst(2) {
            let start = CACurrentMediaTime()
            let pack = try TrainerGamePack(verifying: URL(fileURLWithPath: path))
            try verifyCode(in: pack)
            let prefix = pack.identity.presentationKeyPrefix
            let id = pack.identity.descriptor.id
            guard !contexts.contains(where: { $0.id == id }),
                  prefix.isEmpty || names.canRegisterModulePresentation(prefix: prefix, replacing: "") else {
                throw MeasurementError("Duplicate module or overlapping presentation prefix for \(id)")
            }
            let verified = CACurrentMediaTime()
            let context = TrainerPackContext(
                identity: pack.identity, session: .unavailableFixture(),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) }),
                localization: names, startsBackendOnDemand: true, version: pack.version,
                makeModel: { TrainerPackModel(workbench: pack.workbench, commands: pack.commands, services: $0) }
            )
            contexts.append(context)
            let prepared = CACurrentMediaTime()
            // Local builds can share a version. Identify what Core actually
            // checked, without a second on-disk read or any installation path.
            let digest = try GamePackValidator.sha256Hex(of: encoder.encode(pack.location.manifest))
            rows.append(["kind": "prepare", "id": id, "version": pack.version, "manifest_digest": digest,
                         "verify_ms": (verified - start) * 1_000, "context_ms": (prepared - verified) * 1_000])
        }

        let application = TrainerApplicationCoordinator(contexts: contexts, localization: names)
        let rect = NSRect(x: -12_000, y: -12_000, width: 1160, height: 860)
        let window = TimingWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // AppKit can constrain a titled window back to a connected display
        // when ordering or resizing it. Keep the native layout active there
        // without covering the desktop or intercepting clicks.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView: TrainerGamePages(application: application)
            .trainerTheme(.standard).environmentObject(names))
        host.sizingOptions = []
        // A measurement must not keep a page alive by itself.
        let mounted = NSMapTable<NSString, NSClipView>.strongToWeakObjects()
        func activeClip(_ context: TrainerPackContext) throws -> NSClipView {
            guard application.selectedGameID == context.id, context.navigation.isVisible,
                  !window.isKeyWindow, !window.isMainWindow,
                  window.alphaValue == 0, window.ignoresMouseEvents else {
                throw MeasurementError("Unexpected page or window state for \(context.id)")
            }
            return try viewport(in: host)
        }
        rows.append(Sample().measure("initial", id: contexts[0].id) {
            window.contentView = host
            window.orderBack(nil)
            host.layoutSubtreeIfNeeded()
        })
        mounted.setObject(try activeClip(contexts[0]), forKey: contexts[0].id as NSString)
        for context in contexts.dropFirst() {
            rows.append(Sample().measure("cold", id: context.id) {
                application.selectedGameID = context.id
                host.layoutSubtreeIfNeeded()
            })
            mounted.setObject(try activeClip(context), forKey: context.id as NSString)
        }
        for context in contexts {
            if contexts.count > 1 {
                var event = Sample().measure("warm", id: context.id) {
                    application.selectedGameID = context.id
                    host.layoutSubtreeIfNeeded()
                }
                event["retained_viewport"] = try activeClip(context) === mounted.object(forKey: context.id as NSString)
                rows.append(event)
            }
            rows.append(Sample().measure("idle", id: context.id) {})
            for (kind, size) in [("grow", NSSize(width: 1300, height: 920)), ("shrink", rect.size)] {
                rows.append(Sample().measure(kind, id: context.id) {
                    window.setContentSize(size)
                    host.layoutSubtreeIfNeeded()
                })
            }
            let clip = try activeClip(context)
            let sections = context.presentation.sections()
            guard let first = sections.first, let last = sections.last, first.id != last.id else {
                rows.append(["kind": "skip_jumps", "id": context.id, "sections": sections.count])
                continue
            }
            for (kind, section) in [("jump_last", last), ("jump_first", first)] {
                var event = Sample().measure(kind, id: context.id, clip: clip) {
                    if let catalog = context.presentation.search() {
                        catalog.selectSection(section, navigate: context.navigation.navigate(to:))
                    } else {
                        section.onSelect?()
                        context.navigation.navigate(to: section.id)
                    }
                }
                event["destination"] = section.id
                event["selected"] = context.navigation.selection == section.id
                rows.append(event)
            }
        }
        return rows
    }
}
