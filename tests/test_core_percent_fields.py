#!/usr/bin/env python3
"""Portable Core percent fields and control presentation contracts."""

from pathlib import Path
import subprocess
import sys
import tempfile

MGT_PLATFORM = "both"

ROOT = Path(__file__).resolve().parents[1]
CASES = r"""
import Foundation
let en = Locale(identifier: "en_US")
let de = Locale(identifier: "de_DE")
let factor = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "sample",
                                 percent: 0...10000, reset: 100)
let percent = TrainerPercentField(.relativeScale, encodedAs: .percentage, basis: "sample", percent: 0...1000)
let probability = TrainerPercentField(.absoluteProbability, encodedAs: .percentage, basis: "roll", percent: 0...100)
let wholeFactor = TrainerPercentField(.relativeScale, encodedAs: .factor, basis: "count", percent: 100...2000, step: 100)
func reject(_ f: TrainerPercentField, _ s: String, _ expected: TrainerPercentField.InputError,
            locale: Locale = Locale(identifier: "en_US")) {
    do { _ = try f.parse(s, locale: locale); fatalError("accepted \(s)") }
    catch { precondition(error as? TrainerPercentField.InputError == expected, "\(s): \(error)") }
}
func expect(_ f: TrainerPercentField, _ input: String, _ number: Double, _ text: String, locale: Locale = Locale(identifier: "en_US")) throws {
    let result = try f.parse(input, locale: locale)
    precondition(result == number && f.display(result) == text, "\(input) -> \(result) -> \(f.display(result))")
}
for (range, step, mapping) in [(0.1...5.0, 0.1, TrainerSliderMapping.gameSpeed),
                               (0.25...3.0, 0.05, .wholeGameSpeed)] {
    precondition(mapping.range == range && mapping.step == step)
    precondition(mapping.position(for: 0) == 0 && mapping.position(for: 8) == 1)
    let tick = mapping.value(at: mapping.position(for: 0.3))
    precondition(tick == 0.3 && TrainerPercentField.gameSpeed.display(tick) == "30%")
    for detent in [0.5, 1, 2] {
        let detentPosition = mapping.position(for: detent)
        precondition(mapping.value(at: mapping.settledPosition(detentPosition + 0.02)) == detent)
    }
    precondition(mapping.value(at: 0) == range.lowerBound && mapping.value(at: 1) == range.upperBound)
    let geometry = TrainerSliderGeometry(width: 200, thumbDiameter: 20)
    var drag = TrainerSliderDrag()
    let start = mapping.position(for: 1)
    let pointer = geometry.x(at: start)
    let end = geometry.x(at: mapping.position(for: 2))
    precondition(drag.update(startX: pointer, pointerX: end, currentPosition: start, geometry: geometry) != nil)
    drag.cancel()
    precondition(drag.finish(pointerX: end, geometry: geometry) == nil)
    precondition(drag.update(startX: pointer, pointerX: end, currentPosition: start, geometry: geometry) != nil)
    let release = drag.finish(pointerX: end, geometry: geometry)
    precondition(release.map { mapping.value(at: mapping.settledPosition($0)) } == 2)
    precondition(drag.finish(pointerX: end, geometry: geometry) == nil)
}
try expect(factor, "150", 1.5, "150%")
try expect(factor, " １５０％ ", 1.5, "150%")
try expect(factor, "236%", 2.36, "236%")
try expect(factor, "0.05%", 0.0005, "0.05%")
try expect(factor, "125.55", 1.2555, "125.55%")
try expect(factor, "125,55%", 1.2555, "125.55%", locale: de)
try expect(factor, "  ", 1, "100%")
try expect(factor, "10000%", 100, "10000%")
try expect(percent, "80.1234%", 80.1234, "80.1234%")
try expect(percent, "150", 150, "150%")
try expect(probability, "0", 0, "0%")
try expect(wholeFactor, "200%", 2, "200%")
for (input, encoded, display) in [("25%", 0.25, "25%"), ("112.5%", 1.125, "112.5%"),
                                  ("236%", 2.36, "236%"), ("0%", 0, "0%"), ("800%", 8, "800%")] {
    try expect(.gameSpeed, input, encoded, display)
}
precondition(TrainerPercentField.gameSpeed.offset(1.125, by: 10) == 1.225)
precondition(TrainerPercentField.gameSpeed.offset(1.2, by: -10) == 1.1)
precondition(TrainerPercentField.gameSpeed.offset(8, by: 10) == 8.1)
precondition(TrainerPercentField.gameSpeed.offset(0, by: -10) == 0)
precondition(TrainerPercentField.wholeGameSpeed.offset(0.25, by: -10) == 0.25)
try expect(.gameSpeed, "", 1, "100%")
try expect(.wholeGameSpeed, "", 1, "100%")
try expect(.wholeGameSpeed, "25%", 0.25, "25%")
try expect(.wholeGameSpeed, "125%", 1.25, "125%")
reject(.wholeGameSpeed,"112.5%",.invalidStep)
reject(.wholeGameSpeed,"0%",.outsideRange)
reject(factor,"1.000000000000000000001%",.invalid)
precondition(TrainerPercentField.wholeGameSpeed.display(1.125)=="112.5%")
precondition(TrainerPercentField.wholeGameSpeed.display(2.675)=="267.5%")

reject(probability, "150", .outsideRange)
reject(wholeFactor, "150%", .invalidStep)
reject(wholeFactor, "99.9999999999999999%", .outsideRange)
for text in ["", "%", "50%%", "infinity", "nan", "1e900", "1,234.5", "10,000", "1 000", "++4", "١٢٣", "40%5"] {
    reject(percent, text, .invalid)
}
for text in ["2×", "2x", "2X"] { reject(factor, text, .legacyFactor(percent: "200")) }
for input in ["100","150","200"] {
    let first = try factor.parse(input) * 80, second = try percent.parse(input) * 80 / 100
    precondition(first == second)
}
print("passed percentage encodings, boundaries, legacy units, locale, invalid input and round trips")
"""


def check_numeric_editor_declarations(root: Path):
    """Type-check actual TrainerNumberField use in a different module."""
    fixture = ROOT / "tests/fixtures/numeric_editor_contract"
    core = ROOT / "Sources/Core"
    flags = ["swiftc", "-package-name", "Trainer", "-I", str(root)]
    subprocess.run(
        [*flags, "-emit-module", "-module-name", "SwiftUI", "-emit-module-path", str(root / "SwiftUI.swiftmodule"),
         str(fixture / "SwiftUI.swift")],
        check=True,
    )
    subprocess.run(
        [*flags, "-emit-module", "-module-name", "TrainerCore", "-emit-module-path", str(root / "TrainerCore.swiftmodule"),
         str(fixture / "CoreDependencies.swift"), str(core / "Input/TrainerPercentField.swift"),
         str(core / "UI/Primitives/TrainerField.swift")],
        check=True,
    )
    command = [*flags, "-typecheck", "-module-name", "NumericFixture", str(fixture / "NumberFieldCalls.swift")]
    subprocess.run(command, check=True)
    for flag in ("OMIT_DIRECT_DECLARATION", "OMIT_QUALIFIED_DECLARATION"):
        result = subprocess.run([*command, "-D", flag], capture_output=True, text=True)
        assert result.returncode == 1 and "missing argument for parameter 'numeric'" in result.stderr, result.stderr
    print("compiled declared numeric editors and rejected both undeclared calls with Swift regex literals")


def main():
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        script = root / "main.swift"
        core = ROOT / "Sources/Core"
        ui = core / "UI"
        sources = [core / "Input/TrainerPercentField.swift", ui / "Primitives/TrainerSliderMapping.swift"]
        cases = CASES
        if sys.platform == "linux":
            sources += [
                ui / "TrainerPickerActionSizing.swift",
                ui / "TrainerFeedbackTiming.swift",
                ui / "TrainerOrderedOptionReconciler.swift",
                ROOT / "tests/fixtures/swift/CoreControlPresentation.swift",
            ]
            cases += "\nrunCoreControlPresentationChecks()\n"
        script.write_text(cases)
        binary = root / "test"
        subprocess.run(
            ["swiftc", "-swift-version", "6", "-package-name", "Trainer", "-whole-module-optimization",
             *sources, script, "-o", binary],
            check=True,
        )
        subprocess.run([binary], check=True, timeout=10)
        check_numeric_editor_declarations(root)


if __name__ == "__main__":
    main()
