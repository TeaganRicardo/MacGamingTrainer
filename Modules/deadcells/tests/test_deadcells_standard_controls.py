"""Exercise generated requests against the port's real detached preference consumer."""

from dataclasses import replace
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "Tools")]
from core.command_contract import command_metadata  # noqa: E402
from games.deadcells.command_contract import COMMAND_SPECS  # noqa: E402
from games.deadcells.cheats import DEAD_CELLS_CHEAT_CATALOG  # noqa: E402
from games.deadcells.runtime.fields import FIELDS  # noqa: E402
from generate_module_commands import render_commands, render_controls  # noqa: E402


def probe():
    toggle = DEAD_CELLS_CHEAT_CATALOG.definition("invincibility")
    multiplier = DEAD_CELLS_CHEAT_CATALOG.definition("cellsMultiplier")
    field = next(item for item in FIELDS if item.name == multiplier.id)
    rows = command_metadata(
        tuple(COMMAND_SPECS.values()),
        standard_controls=(toggle, replace(multiplier, bounds=(field.minimum, field.maximum))),
    )
    # The port's production contract stays unchanged. Opt just these two
    # catalog entries into the same generation in the disposable fixture.
    members = "\n".join(render_controls("DeadCellsCommand", list(rows)))
    return render_commands("deadcells", worker=True) + "\nextension DeadCellsCommand {\n" + members + "\n}\n"


CHECKS = """
typealias Toggle = DeadCellsCommand.Invincibility
typealias Multiplier = DeadCellsCommand.CellsMultiplier
var adapter = DeadCellsPreferences()
precondition(Toggle.command == .setDesired && Multiplier.command == .setDesired)
precondition(Toggle.shortcutID == "invincibility")
precondition(adapter.desired["invincible"] as? Bool == Toggle.defaultValue)
precondition(adapter.desired[Multiplier.id] as? Int == Multiplier.defaultValue)
_ = try adapter.set(Toggle.params(true))
precondition(adapter.desired["invincible"] as? Bool == true && adapter.desired[Toggle.id] == nil)
let limit = Multiplier.bounds.upperBound
_ = try adapter.set(Multiplier.params(limit))
do {
    _ = try adapter.set(Multiplier.params(limit + 1))
    fatalError("out-of-range integer accepted")
} catch let error as WorkerFailure {
    precondition(error.code == "invalid_value")
}
precondition(adapter.preferencesPending && adapter.desired[Multiplier.id] as? Int == limit)
"""


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        main = root / "main.swift"
        preferences = Path(__file__).resolve().parents[1] / "worker/DeadCellsPreferences.swift"
        # Linux Foundation does not re-export CFBooleanGetTypeID.
        main.write_text("import CoreFoundation\n" + preferences.read_text() + probe() + CHECKS)
        binary = root / "probe"
        subprocess.run([
            "swiftc", "-package-name", "StandardControls", ROOT / "Sources/Core/Runtime/BackendWire.swift",
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift", ROOT / "Sources/Backend/WorkerAdapter.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift", main, "-o", binary,
        ], check=True, timeout=90)
        subprocess.run([binary], check=True, timeout=10)
