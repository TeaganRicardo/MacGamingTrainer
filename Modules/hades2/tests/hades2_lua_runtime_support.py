"""Hades II resident dispatch fixture and terminal-scenario isolation."""

from pathlib import Path
import subprocess
import tempfile
import textwrap

from lua_runtime_support import require_lua52

# Route harness dispatch through the production JSON boundary.
RESIDENT_DISPATCH_CONTRACT = Path(__file__).resolve().parent / "fixtures/resident_dispatch_contract.lua"


def terminal_case_sources(source, ranges, success_marker):
    """Run each terminal fault in a fresh Lua process with its normal preconditions.

    A fault permanently closes resident trust. Keep the successful scenarios
    together, then run each fault after its preceding successful scenarios;
    never reset production trust flags to continue a fixture.
    """
    spans = [(source.index(start), source.index(end)) for start, end in ranges]
    spans.sort()
    pieces, previous = [], 0
    cases = []
    for start, end in spans:
        assert previous <= start < end
        pieces.append(source[previous:start])
        cases.append(''.join(pieces) + source[start:end] + '\nprint(' + repr(success_marker) + ')\n')
        previous = end
    pieces.append(source[previous:])
    return [''.join(pieces), *cases]


def run_resident_cases(marker, cases):
    """Each case owns a fresh Lua process; report the actual dispatch transcript on failure.

    Cases contain (source, *arguments); no game state or terminal-trust reset
    is shared between scenarios.
    """
    root = Path(__file__).resolve().parents[3]
    lua = require_lua52(marker)
    runtime = root / "Modules/hades2/runtime/hades.lua"
    with tempfile.TemporaryDirectory(prefix="mgt-hades2-resident-") as td:
        harness = Path(td) / "case.lua"
        for source, *arguments in cases:
            harness.write_text(textwrap.dedent(source), encoding="utf-8")
            result = subprocess.run(
                [lua, str(harness), str(runtime), str(RESIDENT_DISPATCH_CONTRACT), *arguments],
                cwd=root, text=True, capture_output=True, timeout=30,
            )
            evidence = " ".join(arguments) + "\n" + result.stdout + result.stderr
            assert result.returncode == 0 and marker in result.stdout, evidence
            print((" ".join(arguments) + ": " if arguments else "") + result.stdout.strip())
