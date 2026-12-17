"""Shared runtime readiness gates defer refreshes until the Host can consume them."""
import shutil
import subprocess
import tempfile
from pathlib import Path

from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

root = Path(__file__).resolve().parents[1]

# Idle refresh admission is an executable gate over an observed lifecycle
# signal. Comment wording and the currently selected transport do not own it.
swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("swiftc required")
main_source = r'''
if !TrainerDeferredRefreshGate.shouldConsume(
    pending: true, connected: true, backendAvailable: true, busy: false, exiting: false
) {
    fatalError("an armed runtime-ready event must be consumable even if the previous GUI snapshot was ready")
}
if TrainerDeferredRefreshGate.shouldConsume(
    pending: false, connected: true, backendAvailable: true, busy: false, exiting: false
) {
    fatalError("no pending lifecycle refresh must mean no refresh")
}
if TrainerDeferredRefreshGate.shouldConsume(
    pending: true, connected: false, backendAvailable: true, busy: false, exiting: false
) {
    fatalError("detached trainer must not refresh runtime observations")
}
if TrainerDeferredRefreshGate.shouldConsume(
    pending: true, connected: true, backendAvailable: true, busy: true, exiting: false
) {
    fatalError("busy trainer must defer the lifecycle refresh")
}

if TrainerDeferredRefreshGate.shouldConsume(
    pending: true, connected: true, backendAvailable: false, busy: false, exiting: false
) {
    fatalError("unavailable backend must defer the lifecycle refresh")
}
if TrainerDeferredRefreshGate.shouldConsume(
    pending: true, connected: true, backendAvailable: true, busy: false, exiting: true
) {
    fatalError("an exiting trainer must not refresh runtime observations")
}
'''
with tempfile.TemporaryDirectory(prefix="mgt-background-boundary-") as temporary:
    main = Path(temporary) / "main.swift"
    binary = Path(temporary) / "refresh-gate"
    main.write_text(main_source)
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files.
    compile_swift_test(
        modules=[SwiftModule(SWIFT_CORE_MODULE, [root / "Sources/Core/Runtime/TrainerDeferredReadinessGate.swift"])],
        harness_sources=[main], output=binary, flags=(), swiftc=swiftc, cwd=root,
    )
    subprocess.run([str(binary)], check=True)

print('core_deferred_refresh_gate_ok')
