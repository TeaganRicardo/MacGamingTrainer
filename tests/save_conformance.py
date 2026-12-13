"""Format-neutral physical comparisons for generated Save fixtures."""

from replay_trace import Replay


def check_reply(label, actual, expected):
    """Use the same type- and presence-sensitive wire comparison as offline replay."""
    Replay("save.conformance", {}).check(label, 0, lambda: actual, expected)


def check_bytes(region: str, actual: bytes, expected: bytes) -> None:
    if actual != expected:
        common = min(len(actual), len(expected))
        first = next((i for i in range(common) if actual[i] != expected[i]), common)
        raise AssertionError(
            f"{region}: mismatch at byte {first}; got {len(actual)} bytes, expected {len(expected)}"
        )


def require_mismatch(label, compare, actual, expected):
    """A deliberately lossy transformation must fail the normal comparison."""
    try:
        compare(label, actual, expected)
    except AssertionError:
        return
    raise AssertionError(f"{label}: conformance check accepted data loss")
