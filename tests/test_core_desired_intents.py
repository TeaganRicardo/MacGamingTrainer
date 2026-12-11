"""Portable contract for Core's queued desired intents (#1303)."""

import shutil
import subprocess
import tempfile
from pathlib import Path

from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
SWIFTC = shutil.which("swiftc")
if SWIFTC is None:
    print("core_desired_intents_swiftc_unavailable")
    raise SystemExit(0)

SOURCE = ROOT / "Sources/Core/Runtime/TrainerDesiredIntents.swift"
HARNESS = r"""
import Foundation
import TrainerCore

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

@main struct CheckDesiredIntents {
    static func main() {
        var intents = TrainerDesiredIntents<Bool>(acknowledged: false)
        check(intents.visible == false && intents.pending.isEmpty, "a new intent did not show the acknowledged value")
        let first = UUID()
        let second = UUID()
        intents.enqueue(.init(id: first, value: true))
        intents.enqueue(.init(id: second, value: false))
        check(intents.visible == false, "the newest queued value did not decide the control")

        // The newest request is refused while the earlier one is still queued.
        check(intents.settle(second), "the refused request did not settle its own entry")
        check(intents.visible == true && intents.pending.map(\.id) == [first],
              "a refused request hid the earlier queued value")
        check(!intents.settle(second), "a request settled twice")

        intents.acknowledged = true
        check(intents.settle(first) && intents.pending.isEmpty && intents.visible == true,
              "settling the last request did not show the acknowledged value")
        print("core_desired_intents_ok")
    }
}
"""

with tempfile.TemporaryDirectory(prefix="mgt-desired-intents-") as directory:
    folder = Path(directory)
    harness = folder / "main.swift"
    output = folder / "check"
    harness.write_text(HARNESS, encoding="utf-8")
    # Portable: the Linux lane has no SwiftUI/AppKit; this type is Foundation-only.
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [SOURCE])],
        harness_sources=[harness],
        output=output,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    result = subprocess.run([str(output)], text=True, capture_output=True, cwd=ROOT)
    assert result.returncode == 0, result.stdout + result.stderr
    print(result.stdout.strip())
