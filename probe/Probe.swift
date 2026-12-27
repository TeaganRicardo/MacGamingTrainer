// Standalone experiment for issue #2280 (hover help of retained, unselected pages).
import AppKit
import SwiftUI
import ObjectiveC
import MachO

let variant: String = {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--variant"), i + 1 < args.count { return args[i + 1] }
    return "a"
}()
let outDir: String = ProcessInfo.processInfo.environment["PROBE_OUT"] ?? "."
let started = ProcessInfo.processInfo.systemUptime
func log(_ s: String) {
    let t = String(format: "%7.2f", ProcessInfo.processInfo.systemUptime - started)
    print("[\(variant) \(t)] \(s)")
    fflush(stdout)
}
func f(_ r: CGRect) -> String { String(format: "(%.0f,%.0f %.0fx%.0f)", r.minX, r.minY, r.width, r.height) }
func cls(_ o: Any?) -> String { o.map { String(NSStringFromClass(type(of: $0 as AnyObject)).suffix(90)) } ?? "nil" }

// MARK: model

final class PageModel: ObservableObject {
    let name: String
    @Published var tick = 0
    @Published var banner = false
    init(_ n: String) { name = n }
}
final class RootModel: ObservableObject {
    @Published var selected = "A"
    @Published var mounted: Set<String> = ["A"]
    @Published var noise = 0
    let pages = ["A": PageModel("A"), "B": PageModel("B")]
}
let root = RootModel()

struct ActiveKey: EnvironmentKey { static let defaultValue = true }
struct InheritedKey: EnvironmentKey { static let defaultValue = "default" }
extension EnvironmentValues {
    var pageActive: Bool { get { self[ActiveKey.self] } set { self[ActiveKey.self] = newValue } }
    var inherited: String { get { self[InheritedKey.self] } set { self[InheritedKey.self] = newValue } }
}

final class Weak<T: AnyObject> { weak var v: T?; init(_ v: T?) { self.v = v } }
@MainActor enum Reg {
    static var probe: [String: Weak<NSView>] = [:]
    static var kvo: [String: NSKeyValueObservation] = [:]
    static var observed: [String: ObjectIdentifier] = [:]
    static var hiddenChanges: [String: [Bool]] = ["A": [], "B": []]
    static var hovers: [String] = []
    static var ended: [String] = []
    static func scroll(_ p: String) -> NSScrollView? { probe[p]?.v?.enclosingScrollView }
    /// The view that a variant hides.
    static func hideTarget(_ p: String) -> NSView? {
        if variant.hasPrefix("c") {
            var v: NSView? = probe[p]?.v
            while let x = v { if x is PageHostMarker { return x }; v = x.superview }
            return nil
        }
        return scroll(p)
    }
    static func observe(_ p: String) {
        guard let t = hideTarget(p), observed[p] != ObjectIdentifier(t) else { return }
        observed[p] = ObjectIdentifier(t)
        kvo[p] = t.observe(\.isHidden, options: [.new, .old]) { _, c in
            let v = c.newValue ?? false
            MainActor.assumeIsolated { hiddenChanges[p]?.append(v) }
        }
    }
}

// MARK: content

enum Kind: String { case text, button, toggle, popup, field, plain }
let colW: CGFloat = 130
let sidePad: CGFloat = 16
let bannerH: CGFloat = 100
func rowH(_ p: String) -> CGFloat { p == "A" ? 34 : 46 }
let rowCount = 50
func kinds(_ p: String, _ r: Int) -> [Kind] {
    if p == "A" { return [.text, .button, .toggle, .popup, .field, .plain] }
    return r % 2 == 0 ? [.plain, .text, .button, .toggle, .popup, .field]
                      : [.popup, .field, .text, .plain, .plain, .button]
}

struct NativePopup: NSViewRepresentable {
    let id: String; let title: String; let tip: String
    func makeNSView(context: Context) -> NSPopUpButton {
        let b = NSPopUpButton(frame: .zero, pullsDown: false)
        b.controlSize = .small
        b.identifier = .init(id)
        return b
    }
    func updateNSView(_ b: NSPopUpButton, context: Context) {
        if b.titleOfSelectedItem != title { b.removeAllItems(); b.addItem(withTitle: title) }
        b.toolTip = tip.isEmpty ? nil : tip
    }
}
struct NativeField: NSViewRepresentable {
    let id: String; let placeholder: String
    final class C: NSObject, NSTextFieldDelegate {
        func controlTextDidEndEditing(_ n: Notification) {
            let f = n.object as? NSTextField
            MainActor.assumeIsolated { Reg.ended.append("\(f?.identifier?.rawValue ?? "?")='\(f?.stringValue ?? "")'") }
        }
    }
    func makeCoordinator() -> C { C() }
    func makeNSView(context: Context) -> NSTextField {
        let t = NSTextField(string: "")
        t.controlSize = .small
        t.identifier = .init(id)
        t.delegate = context.coordinator
        return t
    }
    func updateNSView(_ t: NSTextField, context: Context) { t.placeholderString = placeholder }
}

final class ProbeView: NSView {
    var page = ""
    var active = true
    var pending: DispatchWorkItem?
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
    func apply() {
        Reg.probe[page] = Weak(self)
        DispatchQueue.main.async { Reg.observe(self.page) }
        guard variant.hasPrefix("b") else { return }
        pending?.cancel(); pending = nil
        guard let s = enclosingScrollView else { return }
        if active { if s.isHidden { s.isHidden = false } }
        else if variant == "blate" {
            let w = DispatchWorkItem { [weak self] in
                guard let self, !self.active else { return }
                self.enclosingScrollView?.isHidden = true
            }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: w)
        } else if !s.isHidden { s.isHidden = true }
    }
}
struct ViewportProbe: NSViewRepresentable {
    let page: String; let active: Bool
    func makeNSView(context: Context) -> ProbeView { let v = ProbeView(); v.page = page; v.active = active; return v }
    func updateNSView(_ v: ProbeView, context: Context) { v.page = page; v.active = active; v.apply() }
}

struct Cell: View {
    let page: String; let row: Int; let kind: Kind; let tick: Int
    @Environment(\.pageActive) private var active
    private var tip: String { variant == "d" && !active ? "" : "\(page)|\(kind.rawValue)|\(row)" }
    var body: some View {
        Group {
            switch kind {
            case .text: Text("\(page) text \(row) t\(tick)").frame(width: colW - 10, height: 24).help(tip)
            case .button: Button("\(page) btn \(row)") {}.frame(width: colW - 10, height: 24).help(tip)
            case .toggle: Toggle("\(page) tgl \(row)", isOn: .constant(row % 2 == 0)).toggleStyle(.switch)
                    .controlSize(.mini).frame(width: colW - 10, height: 24).help(tip)
            case .popup: NativePopup(id: "\(page)|popup|\(row)", title: "\(page)\(row) t\(tick)", tip: tip)
                    .frame(width: colW - 10, height: 22)
            case .field: NativeField(id: "\(page)|field|\(row)", placeholder: "\(page)\(row) t\(tick)")
                    .frame(width: colW - 10, height: 22).help(tip)
            case .plain: Text("\(page) plain \(row)").frame(width: colW - 10, height: 24)
                    .onHover { if $0 { Reg.hovers.append("\(page)|plain|\(row)") } }
            }
        }
        .frame(width: colW, height: rowH(page))
    }
}

struct Page: View {
    @ObservedObject var model: PageModel
    let active: Bool
    @Environment(\.inherited) private var inherited
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.banner {
                    Text("\(model.name) banner t\(model.tick) env=\(inherited)").font(.title).frame(height: bannerH)
                }
                ForEach(0..<rowCount, id: \.self) { r in
                    HStack(spacing: 0) {
                        ForEach(Array(kinds(model.name, r).enumerated()), id: \.offset) { _, k in
                            Cell(page: model.name, row: r, kind: k, tick: model.tick)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, sidePad)
            .background(ViewportProbe(page: model.name, active: active).allowsHitTesting(false))
        }
        .overlay(alignment: .bottom) { Text("\(model.name) feedback env=\(inherited)").padding(6).background(.yellow).padding(16) }
        .environment(\.pageActive, active)
    }
}

protocol PageHostMarker: NSView {}
final class PageHost: NSHostingView<AnyView>, PageHostMarker {}
struct HostedPage<Content: View>: NSViewRepresentable {
    let active: Bool
    let content: Content
    func root(_ c: Context) -> AnyView { AnyView(content.environment(\.self, c.environment)) }
    func makeNSView(context: Context) -> PageHost {
        let h = PageHost(rootView: root(context))
        h.sizingOptions = []
        h.isHidden = !active
        return h
    }
    func updateNSView(_ h: PageHost, context: Context) {
        h.rootView = root(context)
        if h.isHidden == active { h.isHidden = !active }
    }
}

struct RootView: View {
    @ObservedObject var model = root
    @ViewBuilder func page(_ n: String) -> some View {
        let active = model.selected == n
        let p = Page(model: model.pages[n]!, active: active)
        switch variant {
        case "c": HostedPage(active: active, content: p)
        case "c2": HostedPage(active: active, content: p).ignoresSafeArea(edges: .top)
        default: p
        }
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack { Text("sidebar \(model.selected)"); Text("noise \(model.noise)") }
                .frame(width: 149).frame(maxHeight: .infinity)
            Rectangle().fill(.gray).frame(width: 1).ignoresSafeArea(edges: .top)
            ZStack(alignment: .topLeading) {
                ForEach(["A", "B"].filter { model.mounted.contains($0) }, id: \.self) { n in
                    page(n)
                        .opacity(model.selected == n ? 1 : 0)
                        .allowsHitTesting(model.selected == n)
                        .zIndex(model.selected == n ? 1 : 0)
                }
            }
            .animation(.easeOut(duration: 0.18), value: model.selected)
        }
        .environment(\.inherited, "fromRoot")
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .automatic) { Color.clear.frame(width: 1, height: 1).allowsHitTesting(false) }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(minWidth: 500, minHeight: 300)
        .onAppear { Task { @MainActor in await Driver().run() } }
    }
}

@main struct ProbeApp: App {
    init() {
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300])
        NSApplication.shared.setActivationPolicy(.regular)
    }
    var body: some Scene {
        Window("Probe", id: "main") { RootView() }
            .windowStyle(.hiddenTitleBar).windowToolbarStyle(.unified)
            .defaultSize(width: 1000, height: 700)
    }
}

// MARK: driver

func rootIsNSObject(_ c: AnyClass) -> Bool {
    var x: AnyClass? = c
    while let y = x { if y == NSObject.self { return true }; x = class_getSuperclass(y) }
    return false
}
@MainActor var asked: [String] = []

@MainActor final class Driver {
    var win: NSWindow!
    var bad = 0, good = 0

    func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    // Global top-left coordinates for CGEvent.
    func cg(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: NSScreen.screens[0].frame.height - p.y) }
    func post(_ p: NSPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: cg(p), mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    func glide(to p: NSPoint) async {
        let from = NSEvent.mouseLocation
        for i in 1...6 {
            let t = CGFloat(i) / 6
            post(NSPoint(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t))
            await sleep(0.012)
        }
        post(NSPoint(x: p.x + 1, y: p.y)); await sleep(0.02); post(p)
    }
    var neutral: NSPoint { NSPoint(x: win.frame.minX + 60, y: win.frame.minY + 60) }

    func strings(_ v: NSView) -> [String] {
        var out: [String] = []
        if let t = v as? NSTextField { out.append(t.stringValue) }
        else if let t = v as? NSTextView { out.append(t.string) }
        for s in v.subviews { out += strings(s) }
        return out
    }
    func tipText(_ w: NSWindow) -> String {
        guard let c = w.contentView else { return "<nocontent>" }
        let s = strings(c).filter { !$0.isEmpty }
        if !s.isEmpty { return s.joined(separator: "/") }
        if let l = c.accessibilityValue() as? String, !l.isEmpty { return "ax:" + l }
        if let l = w.accessibilityTitle(), !l.isEmpty { return "axw:" + l }
        return "<unreadable \(cls(c)) subs=\(c.subviews.map { cls($0) })>"
    }
    func tips() -> [NSWindow] {
        NSApp.windows.filter { $0 !== win && $0.isVisible && $0.alphaValue > 0.05 && cls($0).contains("ToolTip") }
    }
    func tipStrings() -> [String] { tips().map { tipText($0) } }

    // Geometry: which logical element of page p lies at a screen point.
    func docPoint(_ p: String, _ s: NSPoint) -> NSPoint? {
        guard let sv = Reg.scroll(p), let d = sv.documentView else { return nil }
        var q = d.convert(win.convertPoint(fromScreen: s), from: nil)
        if !d.isFlipped { q.y = d.bounds.height - q.y }
        return q
    }
    func top(_ p: String) -> CGFloat { root.pages[p]!.banner ? bannerH : 0 }
    func element(_ p: String, _ s: NSPoint) -> (name: String, kind: Kind)? {
        guard let q = docPoint(p, s) else { return nil }
        let y = q.y - top(p), x = q.x - sidePad
        guard x >= 0, y >= 0 else { return nil }
        let r = Int(y / rowH(p)), c = Int(x / colW)
        guard r < rowCount, c < 6 else { return nil }
        let dy = abs(y - (CGFloat(r) + 0.5) * rowH(p)), dx = abs(x - (CGFloat(c) + 0.5) * colW)
        guard dy < 10, dx < 58 else { return nil }
        let k = kinds(p, r)[c]
        return ("\(p)|\(k.rawValue)|\(r)", k)
    }
    func screenPoint(_ p: String, row: Int, col: Int, dy: CGFloat = 0) -> NSPoint? {
        guard let sv = Reg.scroll(p), let d = sv.documentView else { return nil }
        var q = NSPoint(x: sidePad + (CGFloat(col) + 0.5) * colW, y: top(p) + (CGFloat(row) + 0.5) * rowH(p) + dy)
        if !d.isFlipped { q.y = d.bounds.height - q.y }
        let w = d.convert(q, to: nil)
        let clip = sv.convert(sv.bounds, to: nil).insetBy(dx: 0, dy: 60)
        guard clip.contains(w) else { return nil }
        return win.convertPoint(toScreen: w)
    }
    func setScroll(_ p: String, _ y: CGFloat) {
        guard let sv = Reg.scroll(p) else { return }
        sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
    }
    func offset(_ p: String) -> CGFloat { Reg.scroll(p)?.contentView.bounds.origin.y ?? -999 }

    /// For each column and B-row parity pick a visible point lying in a cell of both pages.
    func points(top t: String, under u: String) -> [NSPoint] {
        var out: [NSPoint] = []
        for parity in 0..<2 { for c in 0..<6 {
            var best: NSPoint?
            search: for r in stride(from: parity, to: rowCount, by: 2) { for dy in stride(from: CGFloat(-8), through: 8, by: 2) {
                guard let s = screenPoint(t, row: r, col: c, dy: dy) else { continue }
                if element(u, s) != nil { best = s; break search }
            } }
            if let best { out.append(best) }
        } }
        return out
    }

    func hover(_ phase: String, top t: String, under u: String?, at p: NSPoint) async {
        await glide(to: neutral); await sleep(0.25)
        asked = []; Reg.hovers = []
        await glide(to: p); await sleep(1.0)
        let first = tipStrings()
        let e = element(t, p), h = u.flatMap { element($0, p) }
        let want = e.map { $0.kind == .plain ? [] : [$0.name] } ?? []
        let ok = first == want
        if ok { good += 1 } else { bad += 1 }
        let ml = NSEvent.mouseLocation
        log("HOVER \(ok ? "OK   " : "WRONG") \(phase) top=\(e?.name ?? "-") under=\(h?.name ?? "-") tips=\(first) asked=\(asked.suffix(4)) onHover=\(Reg.hovers)"
            + (abs(ml.x - p.x) + abs(ml.y - p.y) > 3 ? " POINTER-OFF \(ml) want \(p)" : ""))
    }
    func hoverAll(_ phase: String, top t: String, under u: String) async {
        for p in points(top: t, under: u) { await hover(phase, top: t, under: u, at: p) }
    }

    func shot(_ name: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let r = win.frame, o = cg(NSPoint(x: r.minX, y: r.maxY))
        p.arguments = ["-x", "-R", "\(Int(o.x)),\(Int(o.y)),\(Int(r.width)),\(Int(r.height))", "\(outDir)/\(variant)-\(name).png"]
        do { try p.run(); p.waitUntilExit(); log("SHOT \(name) exit=\(p.terminationStatus)") } catch { log("SHOT \(name) failed \(error)") }
    }

    // MARK: dumps
    func area(_ a: NSTrackingArea) -> String {
        let ui = a.userInfo.map { d in d.map { "\($0.key)=\(String(describing: $0.value).prefix(60))" }.joined(separator: ",") } ?? "nil"
        return "\(f(a.rect)) opt=0x\(String(a.options.rawValue, radix: 16)) owner=\(cls(a.owner)) info={\(ui.prefix(160))}"
    }
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap { all($0) } }
    func chain(_ v: NSView?) -> String {
        var out: [String] = []; var x = v
        while let y = x { out.append("\(cls(y))\(f(y.frame))\(y.isHidden ? " HIDDEN" : "") a=\(y.alphaValue) lo=\(y.layer?.opacity ?? -1)"); x = y.superview }
        return out.joined(separator: "\n        <- ")
    }
    func dump(_ title: String) {
        log("DUMP \(title)")
        guard let c = win.contentView else { return }
        let views = all(c)
        var count: [String: Int] = [:]; views.forEach { count[cls($0), default: 0] += 1 }
        log("  classes: " + count.sorted { $0.value > $1.value }.map { "\($0.key)x\($0.value)" }.joined(separator: ", "))
        for p in ["A", "B"] {
            guard let sv = Reg.scroll(p) else { continue }
            log("  page \(p) scroll chain:\n        \(chain(sv))")
            log("  page \(p) insets=\(sv.contentInsets) clip=\(f(sv.contentView.bounds)) doc=\(cls(sv.documentView)) \(f(sv.documentView?.frame ?? .zero)) flipped=\(sv.documentView?.isFlipped ?? false)")
        }
        var shown: [String: Int] = [:]
        for v in views where v.toolTip != nil || !v.trackingAreas.isEmpty {
            let k = cls(v) + (v.toolTip != nil ? "+tip" : ""); shown[k, default: 0] += 1
            guard shown[k]! <= 3 else { continue }
            log("  V \(cls(v)) \(f(v.frame)) win=\(f(v.convert(v.bounds, to: nil))) toolTip=\(v.toolTip ?? "nil") super=\(cls(v.superview)) areas=\(v.trackingAreas.count)")
            for a in v.trackingAreas.prefix(5) { log("      area \(area(a))") }
        }
        log("  carriers: \(shown)")
    }
    func runtimeInfo() {
        log("OS \(ProcessInfo.processInfo.operatingSystemVersionString) postAccess=\(CGPreflightPostEventAccess()) screenAccess=\(CGPreflightScreenCaptureAccess()) AXTrusted=\(AXIsProcessTrusted())")
        if let m = NSClassFromString("NSToolTipManager") {
            var n: UInt32 = 0
            if let l = class_copyMethodList(m, &n) { log("NSToolTipManager: " + (0..<Int(n)).map { NSStringFromSelector(method_getName(l[$0])) }.joined(separator: " ")); free(l) }
        }
        // Classes that answer tooltip strings themselves; log each question.
        let sel = NSSelectorFromString("view:stringForToolTip:point:userData:")
        if ProcessInfo.processInfo.environment["PROBE_NOSWIZZLE"] != nil { return }
        var classes: [AnyClass] = []
        for i in 0..<_dyld_image_count() {
            guard let ip = _dyld_get_image_name(i) else { continue }
            guard ["AppKit", "SwiftUI", "SwiftUICore"].contains((String(cString: ip) as NSString).lastPathComponent) else { continue }
            var n: UInt32 = 0
            guard let names = objc_copyClassNamesForImage(ip, &n) else { continue }
            for j in 0..<Int(n) { if let c = NSClassFromString(String(cString: names[j])), rootIsNSObject(c) { classes.append(c) } }
            free(UnsafeMutableRawPointer(mutating: names))
        }
        log("scanned \(classes.count) classes")
        for c in classes {
            var mc: UInt32 = 0
            guard let ms = class_copyMethodList(c, &mc) else { continue }
            defer { free(ms) }
            for j in 0..<Int(mc) where method_getName(ms[j]) == sel {
                let name = NSStringFromClass(c)
                log("tooltip owner class: \(name) in \(class_getImageName(c).map { (String(cString: $0) as NSString).lastPathComponent } ?? "?")")
                typealias Fn = @convention(c) (AnyObject, Selector, NSView, Int, NSPoint, UnsafeMutableRawPointer?) -> NSString?
                let old = unsafeBitCast(method_getImplementation(ms[j]), to: Fn.self)
                let block: @convention(block) (AnyObject, NSView, Int, NSPoint, UnsafeMutableRawPointer?) -> NSString? = { o, v, t, p, d in
                    let s = old(o, sel, v, t, p, d)
                    MainActor.assumeIsolated { asked.append("\(name.suffix(40))→\(s ?? "nil")") }
                    return s
                }
                method_setImplementation(ms[j], imp_implementationWithBlock(block))
            }
        }
    }

    func find(_ id: String) -> NSView? { all(win.contentView!).first { $0.identifier?.rawValue == id } }
    func vis(_ p: String) {
        guard let sv = Reg.scroll(p) else { return }
        var samples: [String] = []
        let col = p == "A" ? 3 : 4
        for r in stride(from: 0, to: rowCount, by: p == "A" ? 1 : 2) {
            guard let b = find("\(p)|popup|\(r)") else { continue }
            _ = col
            let inClip = b.convert(b.bounds, to: sv)
            let viewport = sv.bounds
            let part = inClip.intersection(viewport)
            let cls = part.isNull || part.height <= 0 ? "out" : (part.height < inClip.height - 0.5 ? "PART" : "in")
            samples.append("\(r):\(cls) geo=\(part.isNull ? 0 : Int(part.height)) visH=\(Int(b.visibleRect.height)) hid=\(b.isHiddenOrHasHiddenAncestor)")
        }
        var keep: [String] = []
        for k in [":in", ":PART", ":out"] { keep += samples.filter { $0.contains(k) }.prefix(k == ":PART" ? 3 : 2) }
        let wrong = samples.filter { s in (s.contains(":out") && !s.contains("visH=0")) || (s.contains(":in") && s.contains("visH=0")) }
        log("VIS page \(p) selected=\(root.selected == p) off=\(Int(offset(p))) insetTop=\(Int(sv.contentInsets.top)) \(keep) mismatches=\(wrong.count) \(wrong.prefix(3))")
    }
    func hiddenState(_ why: String) {
        let s = ["A", "B"].map { p in "\(p): target=\(Reg.hideTarget(p)?.isHidden == true ? "hidden" : "shown") changes=\(Reg.hiddenChanges[p]!) sv=\(Reg.scroll(p).map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue), radix: 16) } ?? "nil")" }
        log("HIDDEN after \(why): selected=\(root.selected) \(s)")
        Reg.hiddenChanges = ["A": [], "B": []]
    }

    func run() async {
        await sleep(1)
        guard let w = NSApp.windows.first(where: { $0.contentView != nil && $0.title == "Probe" }) else { log("no window"); exit(2) }
        win = w
        DispatchQueue.global().asyncAfter(deadline: .now() + 140) { log("WATCHDOG"); exit(3) }
        runtimeInfo()
        log("screen \(NSScreen.screens.map { f($0.frame) }) scale=\(NSScreen.main?.backingScaleFactor ?? 0)")
        let sf = NSScreen.screens[0].visibleFrame
        w.setFrame(NSRect(x: sf.minX + 20, y: sf.maxY - 690, width: 1000, height: 680), display: true)
        w.level = .floating
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        await sleep(1)
        log("active=\(NSApp.isActive) key=\(w.isKeyWindow) frame=\(f(w.frame)) styleMask=\(w.styleMask.rawValue) contentLayout=\(f(w.contentLayoutRect)) occl=\(w.occlusionState.contains(.visible))")
        shot("0-A-initial")

        // Control: one page only.
        for c in 0..<6 { if let p = screenPoint("A", row: 6, col: c) { await hover("only-A", top: "A", under: nil, at: p) } }
        if variant == "a" { dump("only A, unscrolled") }
        setScroll("A", 217); await sleep(0.3)
        for c in 0..<6 { if let p = screenPoint("A", row: 14, col: c) { await hover("only-A-scrolled", top: "A", under: nil, at: p) } }

        // A draft being edited in A.
        let field = find("A|field|15") as? NSTextField
        w.makeFirstResponder(field)
        (field?.currentEditor() as? NSTextView)?.insertText("draftA", replacementRange: NSRange(location: 0, length: 0))
        let fieldID = field.map { ObjectIdentifier($0) }
        log("EDIT begin fr=\(cls(w.firstResponder)) text='\(field?.stringValue ?? "?")'")
        Reg.ended = []
        let offA = offset("A")

        // Pointer rests on an A text with its tooltip showing while the page switches.
        if let p = screenPoint("A", row: 14, col: 0) {
            await glide(to: neutral); await sleep(0.3); await glide(to: p); await sleep(1.0)
            log("REST before switch tips=\(tipStrings())")
        }
        root.mounted.insert("B"); root.selected = "B"
        for d in [0.1, 0.3, 0.6, 1.0] { await sleep(d); log("REST after switch (+\(d)) tips=\(tipStrings())") }
        hiddenState("first switch to B")
        log("EDIT after switch fr=\(cls(w.firstResponder)) ended=\(Reg.ended)")
        dump("B selected over A")
        vis("A"); vis("B")
        await hoverAll("B-unscrolled", top: "B", under: "A")
        setScroll("B", 333); await sleep(0.4)
        shot("1-B-scrolled")
        vis("B")
        await hoverAll("B-scrolled", top: "B", under: "A")
        // Longer hold: does a second tooltip join?
        let hold = points(top: "B", under: "A")
        if hold.count > 1 {
            await glide(to: neutral); await sleep(0.3); await glide(to: hold[1])
            for _ in 0..<4 { await sleep(1); let l = tips(); log("HOLD top=\(element("B", hold[1])?.name ?? "-") under=\(element("A", hold[1])?.name ?? "-") tips=\(l.map { "\(tipText($0))@\(f($0.frame))" })") }
            let me = getpid()
            let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { ($0["kCGWindowOwnerPID"] as? Int32) == me }
            log("CGWINDOWS \(info.map { "layer=\($0["kCGWindowLayer"] ?? "") bounds=\(($0["kCGWindowBounds"] as? [String: Any])?.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ") ?? "")" }) allWindows=\(NSApp.windows.map { "\(cls($0)) vis=\($0.isVisible)" })")
            shot("2-B-hold")
        }
        // Real wheel scrolling under a resting pointer.
        if let p = hold.dropFirst().first {
            await glide(to: neutral); await sleep(0.3); await glide(to: p); await sleep(0.8)
            let before = tipStrings(), o = offset("B")
            for _ in 0..<5 { CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -12, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap); await sleep(0.03) }
            await sleep(1.2)
            let mid = tipStrings(); let pp = NSPoint(x: p.x + 2, y: p.y); post(pp); await sleep(1.0)
            log("WHEEL off \(Int(o))->\(Int(offset("B"))) before=\(before) rest=\(mid) nudged=\(tipStrings()) top=\(element("B", pp)?.name ?? "-") under=\(element("A", pp)?.name ?? "-")")
        }

        // Everything that could make SwiftUI rewrite isHidden, and hidden updates.
        root.noise += 1; await sleep(0.3); hiddenState("unrelated root state")
        root.pages["B"]!.tick += 1; await sleep(0.3); hiddenState("B state")
        root.pages["A"]!.tick = 7; await sleep(0.3)
        log("UPDATE hidden A native popup title=\((find("A|popup|15") as? NSPopUpButton)?.titleOfSelectedItem ?? "nil") (want A15 t7)")
        hiddenState("A state")
        let h0 = Reg.scroll("A")?.documentView?.frame.height ?? 0
        root.pages["A"]!.banner = true; await sleep(0.4)
        log("LAYOUT hidden A banner doc \(Int(h0))->\(Int(Reg.scroll("A")?.documentView?.frame.height ?? 0)) off=\(Int(offset("A"))) popup15=\(find("A|popup|15").map { f($0.convert($0.bounds, to: Reg.scroll("A")?.documentView)) } ?? "nil")")
        hiddenState("A banner")
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY + 80, width: 1080, height: 600), display: true); await sleep(0.5)
        log("RESIZE svA=\(f(Reg.scroll("A")?.frame ?? .zero)) svB=\(f(Reg.scroll("B")?.frame ?? .zero)) docA=\(f(Reg.scroll("A")?.documentView?.frame ?? .zero))")
        hiddenState("window resize")
        w.contentView?.needsLayout = true; w.contentView?.layoutSubtreeIfNeeded(); w.displayIfNeeded(); await sleep(0.2)
        hiddenState("forced layout")
        vis("A")

        // Back to A.
        var t = Transaction(animation: nil); t.disablesAnimations = true
        withTransaction(t) { root.selected = "A" }
        await sleep(0.02); shot("3-A-shown-now"); await sleep(0.8)
        shot("4-A-shown-later")
        hiddenState("back to A")
        let field2 = find("A|field|15") as? NSTextField
        log("KEPT scroll \(Int(offA))->\(Int(offset("A"))) sameField=\(field2.map { ObjectIdentifier($0) } == fieldID) draft='\(field2?.stringValue ?? "nil")' ended=\(Reg.ended) svA=\(f(Reg.scroll("A")?.frame ?? .zero))")
        vis("A"); vis("B")
        await hoverAll("A-over-hidden-B", top: "A", under: "B")

        // Rapid switching with animation.
        Reg.hiddenChanges = ["A": [], "B": []]
        for i in 0..<11 { root.selected = i % 2 == 0 ? "B" : "A"; await sleep(0.06) }
        await sleep(0.8)
        hiddenState("11 rapid switches")
        shot("5-B-after-rapid")
        let last = points(top: "B", under: "A")
        for p in last.prefix(4) { await hover("B-after-rapid", top: "B", under: "A", at: p) }
        log("SUMMARY good=\(good) wrong=\(bad)")
        exit(0)
    }
}
