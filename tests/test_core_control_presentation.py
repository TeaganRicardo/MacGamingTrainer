"""Compile the portable Core control presentation policies once."""

from pathlib import Path
import shutil
import subprocess
import tempfile

from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
if not SWIFTC:
    raise SystemExit("swiftc required for Core control presentation")

HARNESS = r"""
import Foundation

func checkSliderAndPicker() {
    func approx(_ a: Double, _ b: Double, _ eps: Double = 0.000001) -> Bool { abs(a - b) <= eps }
    func fail(_ message: String) -> Never {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }

    let mapping = TrainerSliderMapping.anchoredLogarithmic(
        values: [0.1, 0.5, 1.0, 2.0, 5.0],
        step: 0.1,
        detents: [0.5, 1.0, 2.0],
        magnetDistance: 0.10,
        settleDistance: 0.04
    )

    let expectedAnchors: [(Double, Double)] = [
        (0.1, 0.0), (0.5, 0.25), (1.0, 0.5), (2.0, 0.75), (5.0, 1.0)
    ]
    for (value, position) in expectedAnchors {
        if !approx(mapping.position(for: value), position) { fail("anchor \(value)") }
    }
    if mapping.marks != [0.1, 0.5, 1.0, 2.0, 5.0] { fail("visible marks") }
    if !approx(mapping.position(for: 20.0), 1.0) { fail("visual clamp") }

    for value in [0.1, 0.2, 0.5, 0.8, 1.0, 1.5, 2.0, 3.0, 4.4, 5.0] {
        if !approx(mapping.rawValue(at: mapping.position(for: value)), value, 0.00001) {
            fail("roundtrip \(value)")
        }
    }

    let one = mapping.position(for: 1.0)
    let strong = one + 0.030
    let soft = one + 0.070
    let outside = one + 0.110

    let strongMagnet = mapping.magnetizedPosition(strong)
    if !(strongMagnet > one && strongMagnet < strong) { fail("magnetic pull") }
    if strongMagnet - one > 0.015 { fail("magnetic pull must be perceptible") }
    if strongMagnet - one < 0.003 { fail("magnet must not pin pointer motion") }

    let softMagnet = mapping.magnetizedPosition(soft)
    if !(softMagnet > one && softMagnet < soft) { fail("soft magnetic pull") }
    if !approx(mapping.magnetizedPosition(outside), outside) { fail("magnet range") }

    if !approx(mapping.settledPosition(strong), one) { fail("release snap core") }
    if !approx(mapping.settledPosition(soft), softMagnet) { fail("release keeps continuous visual position") }
    if !approx(mapping.settledPosition(outside), outside) { fail("release outside range") }

    var previous = mapping.magnetizedPosition(one - 0.10)
    for i in 1...200 {
        let p = one - 0.10 + Double(i) * 0.001
        let current = mapping.magnetizedPosition(p)
        if current + 0.0000001 < previous { fail("magnetic curve monotonic") }
        previous = current
    }
    if abs(mapping.magnetizedPosition(one - 0.0001) - mapping.magnetizedPosition(one + 0.0001)) > 0.0001 {
        fail("magnetic center continuity")
    }
    if abs(mapping.magnetizedPosition(one + 0.0999) - (one + 0.0999)) > 0.0001 {
        fail("magnetic edge continuity")
    }

    let freePosition = 0.37
    let approximateValue = mapping.value(at: freePosition)
    if !approx(mapping.settledPosition(freePosition), mapping.magnetizedPosition(freePosition)) {
        fail("non-detent position must remain continuous")
    }
    if approx(mapping.position(for: approximateValue), freePosition, 0.0005) {
        fail("readout quantization must not define thumb position")
    }

    let a = mapping.rawValue(at: 0.61)
    let b = mapping.rawValue(at: 0.611)
    if approx(a, b, 0.000001) { fail("continuous curve") }
    if !approx(mapping.value(at: mapping.position(for: 2.36)), 2.4) { fail("effect step") }

    // Test the production gesture owner with physical points, including starts
    // away from the thumb, grab offsets, reversals, revocation and duplicate ends.
    let geometry = TrainerSliderGeometry(width: 220, thumbDiameter: 20)
    var drag = TrainerSliderDrag()
    for position in [0.0, 0.25, 0.5, 0.75, 1.0] {
        drag.reset()
        let x = geometry.x(at: position)
        let previous = position < 0.5 ? 1.0 : 0.0
        guard let preview = drag.update(startX: x, pointerX: x,
            currentPosition: previous, geometry: geometry) else { fail("missing track preview") }
        if !approx(preview, position) { fail("track click retained old thumb offset") }
        guard let release = drag.finish(pointerX: x, geometry: geometry) else { fail("missing click commit") }
        if !approx(release, position) || drag.isActive { fail("click completion") }
        if drag.finish(pointerX: x, geometry: geometry) != nil { fail("duplicate end committed twice") }
    }

    let start = geometry.x(at: 0.5) + 7
    guard let initial = drag.update(startX: start, pointerX: start,
        currentPosition: 0.5, geometry: geometry) else { fail("missing thumb press") }
    if !approx(initial, 0.5) { fail("thumb grab jumped") }
    for offset in [1.0, 14.0, -8.0, -9.0, 32.0, 0.0] {
        guard let position = drag.update(startX: start, pointerX: start + offset,
            currentPosition: 0.1, geometry: geometry) else { fail("missing drag update") }
        if !approx(geometry.x(at: position), geometry.x(at: 0.5) + offset) {
            fail("pointer tracking lost offset, followed an observation or lagged on reversal")
        }
    }
    drag.cancel()
    if drag.isActive { fail("cancel retained active drag") }
    if drag.update(startX: start, pointerX: start + 30,
        currentPosition: 0.1, geometry: geometry) != nil { fail("cancelled gesture restarted before release") }
    if drag.finish(pointerX: start + 30, geometry: geometry) != nil { fail("cancelled gesture committed") }
    if drag.update(startX: 10, pointerX: 10,
        currentPosition: 0.5, geometry: geometry) == nil { fail("new gesture did not recover") }
    drag.reset()
    if drag.finish(pointerX: 100, geometry: geometry) != nil { fail("system-reset gesture committed") }

    for width in [0.0, 12.0, 24.0, 80.0, 800.0] {
        let narrow = TrainerSliderGeometry(width: width, thumbDiameter: 20)
        for pointer in [-100.0, 0.0, 8.0, width, width + 100] {
            let position = narrow.position(at: pointer)
            if !position.isFinite || !(0...1).contains(position) { fail("degenerate or narrow geometry") }
            let x = narrow.x(at: position)
            if !x.isFinite || x < 0 || x > max(width, 0) { fail("thumb escaped control bounds") }
        }
    }

    // Magnetic preview affects the value, never the pointer geometry. The release
    // is then represented by the exact quantized value rather than a stale raw x.
    drag.reset()
    let raw = one + 0.03
    guard let precise = drag.update(startX: geometry.x(at: raw), pointerX: geometry.x(at: raw),
        currentPosition: 0, geometry: geometry) else { fail("missing detent preview") }
    if !approx(precise, raw) { fail("detent pinned pointer geometry") }
    let final = mapping.value(at: mapping.settledPosition(drag.finish(
        pointerX: geometry.x(at: raw), geometry: geometry)!))
    if !approx(final, 1.0) || !approx(mapping.position(for: final), one) { fail("detent release") }

    print("mapped_slider_math_ok")

    func checkSizing(_ condition: Bool, _ message: String) {
        if !condition { fail(message) }
    }
    func pickerWidth(_ row: CGFloat, _ trailing: [CGFloat], _ label: CGFloat = 200) -> CGFloat {
        TrainerPickerActionSizing.width(
            rowWidth: row,
            labelWidth: label,
            trailingWidths: trailing,
            minimumWidth: 216,
            maximumWidth: 420
        )
    }
    checkSizing(pickerWidth(716, [83.5, 88]) == 288.5, "minimum window width allocation")
    checkSizing(pickerWidth(1006, [83.5, 88]) == 420, "wide window fills capped picker lane")
    checkSizing(pickerWidth(716, [95.5, 88]) == 276.5, "localized shortcut changes allocation")
    checkSizing(pickerWidth(716, [88]) == 388, "missing shortcut does not create a phantom gap")
    checkSizing(pickerWidth(716, [0, 88]) == 388, "a measured zero-width shortcut must not add a gap")
    checkSizing(pickerWidth(716, []) == 420, "picker-only rows use their available lane")
    checkSizing(pickerWidth(716, [72, 88]) == 300, "numeric entry rows retain trailing controls")
    checkSizing(pickerWidth(716, [83.5, 88], 230) == 258.5, "label width is accounted for")
    checkSizing(pickerWidth(1, [83.5, 88]) == 216, "never allocate a negative width")
    checkSizing(pickerWidth(.nan, [83.5, 88]) == 216, "non-finite proposed width fallback")
    checkSizing(pickerWidth(716, [83.5, .nan]) == 216, "non-finite control fallback")
    let occupied = 200 + 8 + 3 * 16 + pickerWidth(716, [83.5, 88]) + 83.5 + 88
    checkSizing(occupied == 716, "narrow row should allocate exact remaining trailing space")
    let spare = 1006 - (200 + 8 + 3 * 16 + pickerWidth(1006, [83.5, 88]) + 83.5 + 88)
    checkSizing(spare >= 0, "wide layout overflowed instead of leaving leading gap")
    print("picker_action_sizing_math_ok")
}

func checkNoticeTiming() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }

    var timing = TrainerFeedbackTiming()
    let first = UUID()
    let second = UUID()
    check(timing.currentID == nil, "empty feedback should have no timer")
    check(timing.show(first, duration: TrainerFeedbackTiming.ordinaryDuration, at: 10), "new feedback should request one announcement")
    check(!timing.show(first, duration: TrainerFeedbackTiming.ordinaryDuration, at: 12), "same event must not restart or announce twice")
    timing.advance(first, at: 15.99)
    check(!timing.isFading, "feedback must remain readable for six seconds")
    timing.advance(first, at: 16)
    check(timing.isFading, "readable interval should begin the fade")
    timing.advance(first, at: 16.24)
    check(timing.currentID == first, "fade should retain its identity until complete")
    timing.advance(first, at: 16.25)
    check(timing.currentID == nil, "feedback should disappear after the fade")

    check(timing.show(first, duration: TrainerFeedbackTiming.ordinaryDuration, at: 100), "later feedback should show")
    check(timing.show(second, duration: TrainerFeedbackTiming.ordinaryDuration, at: 102), "new event should replace, without queueing")
    timing.advance(first, at: 999)
    check(timing.currentID == second && !timing.isFading, "stale timer dismissed newer feedback")
    timing.advance(second, at: 107.99)
    check(!timing.isFading, "replacement did not receive a full readable interval")
    timing.advance(second, at: 108)
    check(timing.isFading, "replacement fade did not begin")
    timing.advance(second, at: 108.25)
    check(timing.currentID == nil, "replacement feedback was retained indefinitely")

    check(timing.show(first, duration: TrainerFeedbackTiming.errorDuration, at: 200), "error should show")
    timing.advance(first, at: 207.99)
    check(!timing.isFading, "error needs eight readable seconds")
    timing.pause(first, at: 207.99)
    timing.advance(first, at: 1000)
    check(timing.currentID == first && !timing.isFading, "details interaction did not pause the error")
    timing.resume(first, at: 210.99)
    timing.advance(first, at: 210.99)
    check(!timing.isFading, "resume lost the remaining readable interval")
    timing.advance(first, at: 211.25)
    check(timing.currentID == nil, "resumed error did not expire")
    _ = timing.show(first, duration: 8, at: 300)
    timing.pause(first, at: 302)
    _ = timing.show(second, duration: 6, at: 303)
    timing.resume(first, at: 500)
    timing.advance(second, at: 309.25)
    check(timing.currentID == nil, "old details interaction paused a replacement")

    for index in 0..<1000 {
        _ = timing.show(UUID(), duration: TrainerFeedbackTiming.ordinaryDuration, at: Double(index))
    }
    timing.clear()
    check(timing.currentID == nil && !timing.isFading, "clear must discard only presentation timing")

    check(timing.synchronize(noticeID: first, duration: 6, visible: true, paused: false, at: 1000),
          "first visible event should announce")
    check(!timing.synchronize(noticeID: first, duration: 6, visible: false, paused: false, at: 1002),
          "hidden retained event should not announce")
    check(timing.currentID == first && timing.remainingReadableTime(at: 2000) == 4,
          "page switch lost the notice identity or remaining readable interval")
    check(!timing.synchronize(noticeID: first, duration: 6, visible: true, paused: false, at: 2000),
          "returning to a retained notice announced it twice")
    timing.advance(first, at: 2004.25)
    check(timing.currentID == nil, "returning page restarted the full notice lifetime")

    _ = timing.synchronize(noticeID: first, duration: 6, visible: true, paused: true, at: 3000)
    _ = timing.synchronize(noticeID: first, duration: 6, visible: false, paused: false, at: 3002)
    check(timing.remainingReadableTime(at: 4000) == 6, "hiding an already focused notice lost its pause")
    check(!timing.synchronize(noticeID: second, duration: 8, visible: false, paused: false, at: 4000),
          "a new hidden event announced before it became visible")
    check(timing.synchronize(noticeID: second, duration: 8, visible: true, paused: true, at: 5000),
          "new hidden event should first announce on return")
    check(timing.currentID == second && timing.remainingReadableTime(at: 6000) == 8,
          "replacement while focused lost its full readable interval")
    _ = timing.synchronize(noticeID: nil, duration: 6, visible: false, paused: false, at: 6000)
    check(timing.currentID == nil, "notice removal on a hidden page retained stale timing")
    print("feedback_notice_timing_ok")
}

func checkOptionReconciliation() {
    let order = ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary", "Perfect"]
    typealias Adjustment = TrainerOrderedOptionResolution.Adjustment
    func check(_ previous: String?, _ supported: [String], expected: String?, change: Adjustment) {
        let result = TrainerOrderedOptionReconciler.resolve(
            previous: previous, supported: supported, preferredOrder: order
        )
        precondition(result.option == expected,
            "bad option fallback for \(String(describing: previous)) -> \(supported)")
        precondition(result.adjustment == change, "bad adjustment state")
    }
    check("Heroic", ["Common", "Rare", "Epic"], expected: "Epic", change: .constrainedToSupported)
    check("Heroic", ["Common", "Legendary"], expected: "Common", change: .constrainedToSupported)
    check("Rare", ["Common", "Legendary"], expected: "Common", change: .constrainedToSupported)
    check("Common", ["Legendary"], expected: "Legendary", change: .constrainedToSupported)
    check("Epic", ["Epic"], expected: "Epic", change: .none)
    check(nil, ["Perfect", "Epic"], expected: "Epic", change: .constrainedToSupported)
    check("Heroic", [], expected: nil, change: .externallyControlled)
    check(nil, [], expected: nil, change: .none)
    let defined = TrainerOrderedOptionReconciler.resolve(
        previous: "Heroic", supported: ["Common", "Legendary"],
        preferredOrder: order, declaredDefault: "Legendary"
    )
    precondition(defined.option == "Legendary" && defined.requiresVisibleConfirmation)
    let unknown = TrainerOrderedOptionReconciler.resolve(
        previous: "Heroic", supported: ["NativeOnly"], preferredOrder: order
    )
    precondition(unknown.option == "NativeOnly")
    let repeated = TrainerOrderedOptionReconciler.resolve(
        previous: "Rare", supported: ["Common", "Rare", "Rare"], preferredOrder: order
    )
    precondition(repeated.option == "Rare" && !repeated.requiresVisibleConfirmation)
    print("acquisition_rarity_contract_ok")
}

checkSliderAndPicker()
checkNoticeTiming()
checkOptionReconciliation()
"""

with tempfile.TemporaryDirectory(prefix="mgt-core-control-presentation-") as temporary:
    folder = Path(temporary)
    harness, output = folder / "main.swift", folder / "control-presentation"
    harness.write_text(HARNESS, encoding="utf-8")
    ui = ROOT / "Sources/Core/UI"
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [
            ui / "Primitives/TrainerSliderMapping.swift",
            ui / "TrainerPickerActionSizing.swift",
            ui / "TrainerFeedbackTiming.swift",
            ui / "TrainerOrderedOptionReconciler.swift",
        ])],
        harness_sources=[harness], output=output, flags=(), swiftc=SWIFTC, cwd=ROOT,
    )
    subprocess.run([str(output)], check=True, cwd=ROOT, timeout=10)
