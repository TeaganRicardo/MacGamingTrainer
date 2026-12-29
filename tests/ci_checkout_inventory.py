"""Match the real checkout's plan, test discovery and Python sources to its Git index."""

import json
import os
from pathlib import Path
import subprocess
import sys


def check_python_sources(root: Path, sources: list[str]) -> None:
    # This check compares tracked Python filenames. Swift journeys and other
    # fixture data aren't part of the static checker inventory.
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z", "--",
         ":(glob)Tools/**/*.py", ":(glob)Tools/**/*.pyi",
         ":(glob)tests/**/*.py", ":(glob)tests/**/*.pyi",
         ":(glob)Modules/*/tools/**/*.py", ":(glob)Modules/*/tools/**/*.pyi",
         ":(glob)Modules/*/tests/**/*.py", ":(glob)Modules/*/tests/**/*.pyi"],
        cwd=root,
        text=True,
    ).split("\0")
    expected = {p for p in tracked if p and "__pycache__" not in Path(p).parts}
    assert set(sources) == expected, sorted(set(sources) ^ expected)


def check_repository(root: Path, router: Path, env) -> None:
    """A full run covers every scope once, and discovery lists every tracked test where it declares."""
    def discovered(*args: str) -> list[str]:
        return subprocess.check_output(
            ["bash", root / "Tools/test_platform.sh", *args], text=True, env=env,
        ).splitlines()

    modules = sorted(path.parent.name for path in (root / "Modules").glob("*/module.json"))
    scopes = ["core", "@native", "@sdk", "@tool", *modules]
    verification = json.loads(subprocess.check_output(
        [router, "--base", "HEAD", "--verify-plan", root, root / "Tools/test_platform.sh"],
        text=True, env={**env, "MGT_CI_FULL": "1", "MGT_CI_CORE_RELEASE": "0"},
    ))
    plan, preview = verification["mac"], verification["preview"]
    assert verification["portable"]["scopes"] == scopes, (verification["portable"], scopes)
    lanes = verification["macos_jobs"]
    active = json.loads("".join(discovered("--macos-scopes", *scopes)))
    assert plan.pop("macos_scopes") == active
    assert plan.pop("compatibility") == "all"
    batches = plan.pop("pack_batches")
    assert [item for row in batches for item in row["packs"]] == modules
    assert all(0 < len(row["packs"]) <= 5 for row in batches)
    assert not json.loads((root / "app.json").read_text())["modules"]
    packs = modules
    assert plan == {
        "run": True, "scopes": scopes, "app": True, "reason": "full run; full run",
        "packs": packs,
    }, plan
    assert preview["run"] is (root / "tests/native_speed_preview/fixture_scenarios.json").exists()
    assigned = [scope for lane in lanes for scope in lane["scopes"]]
    assert len(assigned) == len(set(assigned)) and sorted(assigned) == sorted(active), lanes
    assert [p for lane in lanes for p in lane["packs"]] == packs
    assert all(len(lane["packs"]) <= 5 and len(lane["scopes"]) <= 5 for lane in lanes)
    assert [lane["name"] for lane in lanes if lane["app"]] == ["compatibility (all)"]
    assert sum(lane["preview"] for lane in lanes) == int(preview["run"])

    paths = subprocess.check_output(
        ["git", "-C", root, "ls-files", "-z", "--", ":(glob)tests/test_*.py", ":(glob)Modules/*/tests/test_*.py"], text=True,
    ).rstrip("\0").split("\0")
    declared = {}
    for path in paths:
        lines = (root / path).read_text().splitlines()
        index = 1 if lines and lines[0].startswith("#!") else 0
        assert index < len(lines), f"{path}: missing test body"
        header = lines[index]
        prefix = "# mgt-test:"
        declared[path] = header[len(prefix):].split() if header.startswith(prefix) else ["linux"]
    macos = [path for path in paths if declared[path][0] in ("macos", "both")]
    assert discovered("macos", "--scope", "all") == macos
    assert discovered("linux", "--scope", "all") == [path for path in paths if declared[path][0] in ("linux", "both")]

    def owner(path):
        if path.startswith("Modules/"):
            return path.split("/")[1]
        return next((scope for scope in scopes if scope.startswith("@") and path.startswith(f"tests/test_{scope[1:]}_")), "core")

    owned = {scope: [path for path in macos if owner(path) == scope] for scope in scopes}
    for platform in ("linux", "macos"):
        for scope in scopes:
            selected = discovered(platform, "--scope", scope)
            assert selected == [p for p in paths if owner(p) == scope and declared[p][0] in (platform, "both")], scope
    assert active == [owner for owner, tests in owned.items() if tests]
    coverage = []
    for scope, tests in owned.items():
        coverage.extend("\t".join((path, *declared[path][1:])) for path in tests if declared[path][1:])
        if scope in packs:
            coverage.append(f"tests/stage5_pack_parity.py\tnative.stage5_pack_parity.{scope}\tstage5_pack_parity_scope_ok_{scope}")
    assert discovered("macos", "--scope", "all", "--native-numeric-coverage") == coverage


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Checkout verification requires Python assertions")
    repo = Path(__file__).resolve().parents[1]
    listing = json.loads(subprocess.check_output(
        [sys.executable, "-EsB", repo / "Tools/python_static_checks.py", "--list", "--scope", "all"],
        cwd=repo, text=True,
    ))
    check_python_sources(repo, listing["sources"])
    check_repository(repo, Path(sys.argv[1]), os.environ)
    print("ci_checkout_inventory_ok", file=sys.stderr)
