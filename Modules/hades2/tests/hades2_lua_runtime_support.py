"""Hades II resident dispatch fixture and terminal-scenario isolation."""

from pathlib import Path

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
