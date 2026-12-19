"""Prove the offline numeric gate rejects bad declarations in each PR scope."""

from copy import deepcopy
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from unittest import TestCase
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from ci_scope import ci_plan  # noqa: E402
from command_metadata import CommandMetadataError, parse_command_contract  # noqa: E402
from generate_module_commands import check_scoped_bindings, render_contract, render_manifest_commands  # noqa: E402
from module_inventory import discover_module_ids  # noqa: E402
from test_platform import select_tests  # noqa: E402

CASE = TestCase()
NUMERIC = {
    "meaning": "relativeScale",
    "unit": "factor",
    "basis": "fixtureBase",
    "step": None,
    "neutral": 100,
    "clear": "neutral",
    "toggleId": None,
}


def row(name, control):
    return dict(
        name=name,
        timeoutSeconds=6.0,
        requiresTrustedTarget=False,
        supportsOfflineIntent=False,
        requiresTargetOwnership=False,
        controls=[control],
    )


def value(identity, *, default=1.0, bounds=(0.0, 100.0), numeric=NUMERIC):
    item = dict(
        id=identity,
        kind="value",
        default=default,
        bounds=bounds,
        valueParam="value",
        fixedParams={},
        labelKey=None,
        shortcutId=None,
    )
    if numeric is not None:
        item["numeric"] = (
            dict(
                storageUnit=numeric["unit"],
                precision="integer" if type(default) is int else "roundTrip",
                rounding="reject",
                lock="unsupported",
            )
            | numeric
        )
    return item


def toggle(identity):
    return dict(value(identity, default=False, bounds=None, numeric=None), kind="toggle")


def manifest(identity):
    return {
        "id": identity,
        "appResources": [],
        "frontend": {"swiftModule": "Fixture", "sourceDirectory": "frontend"},
        "commandContract": {"metadata": "commands.json"},
    }


def check_schema():
    spec = parse_command_contract(manifest("fixture"))

    def probe(item, message):
        for worker in (False, True):
            with CASE.assertRaisesRegex(CommandMetadataError, message):
                render_contract(spec, [row("set_value", item)], worker=worker)

    probe(value("forgotten", numeric=None), "forgotten: explicit numeric declaration")
    probe(value("chance", numeric=dict(NUMERIC, meaning="absoluteProbability")), "chance: encoded unit")
    probe(
        value(
            "chance",
            default=25.0,
            bounds=(0, 150),
            numeric=dict(NUMERIC, meaning="absoluteProbability", unit="percentage", neutral=None, clear="reject"),
        ),
        "chance: absolute probability range",
    )
    probe(value("factor", default=150.0, bounds=(0.0, 10.0)), "factor: encoded kind, type, range or default")
    probe(value("scale", numeric=dict(NUMERIC, basis=" ")), "scale: numeric basis")
    probe(value("scale", numeric=dict(NUMERIC, step=60)), "scale: upper bound step")
    probe(
        value("wholeFactor", default=1, bounds=(1, 20), numeric=dict(NUMERIC, step=50)),
        "wholeFactor: integer encoding step",
    )
    probe(value("scale", numeric=dict(NUMERIC, neutral=150)), "scale: relative scale neutral")
    probe(
        value(
            "chance",
            default=0.0,
            numeric=dict(NUMERIC, meaning="absoluteProbability", unit="percentage", neutral=None, clear="neutral"),
        ),
        "chance: clear behavior",
    )
    probe(value("scale", numeric=dict(NUMERIC, step=1e-129)), "scale: display step precision")

    probe(value("scale", numeric=dict(NUMERIC, storageUnit="percentage")), "scale: storageUnit")
    probe(value("scale", numeric=dict(NUMERIC, rounding="truncate")), "scale: rounding")
    probe(value("scale", numeric=dict(NUMERIC, lock="observed")), "scale: lock")
    scale = value("scale", numeric=dict(NUMERIC, toggleId="scaleEnabled"))
    wrong_toggle = dict(toggle("scaleEnabled"), valueId="otherScale")
    right_toggle = dict(wrong_toggle, valueId="scale")
    wrong = [row("set_scale", scale), row("enable_scale", wrong_toggle)]
    with CASE.assertRaisesRegex(CommandMetadataError, "scale: paired toggle"):
        render_contract(spec, wrong)
    with CASE.assertRaisesRegex(CommandMetadataError, "scaleEnabled: paired numeric field"):
        render_contract(spec, [row("enable_scale", right_toggle)])
    with CASE.assertRaisesRegex(CommandMetadataError, "scale: paired toggle"):
        render_contract(spec, [row("set_scale", scale)])

    chance = value(
        "chance",
        default=25.0,
        numeric={
            "meaning": "absoluteProbability",
            "unit": "percentage",
            "basis": "oneRoll",
            "step": None,
            "neutral": None,
            "clear": "reject",
            "toggleId": None,
        },
    )
    count = value(
        "gold",
        default=0,
        bounds=(0, 9999),
        numeric={
            "meaning": "count",
            "unit": "count",
            "basis": "ownedGold",
            "step": 1,
            "neutral": None,
            "clear": "reject",
            "toggleId": None,
        },
    )
    rows = [
        row("set_scale", scale),
        row("enable_scale", right_toggle),
        row("set_chance", chance),
        row("set_gold", count),
    ]
    host, worker = (render_contract(spec, rows, worker=flag) for flag in (False, True))
    assert host.count("static let percentField") == 2
    assert 'percent: 0 ... 10000, reset: 100,' in host
    assert 'binding: .init(valueID: id, toggleID: "scaleEnabled")' in host
    assert '.absoluteProbability, encodedAs: .percentage, basis: "oneRoll",' in host
    assert "percent: 0 ... 100," in host
    assert worker.count("static func params(_ value: Double)") == 2
    assert "static func params(_ value: Int)" in worker
    assert "percentField" not in worker
    return rows


def check_scopes(root, rows):
    def git(*args):
        return subprocess.check_output(
            ["git", "-C", root, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", *args],
            encoding="utf-8",
        ).strip()

    def write(path, data):
        result = root / path
        result.parent.mkdir(parents=True, exist_ok=True)
        result.write_text(data, encoding="utf-8")
        return result

    def commit():
        git("add", "-A")
        git("-c", "core.hooksPath=/dev/null", "commit", "-qm", "fixture")
        return git("rev-parse", "HEAD")

    def declare(path, identity, commands, *, generate=True):
        module = write(f"{path}/module.json", json.dumps(manifest(identity)))
        write(f"{path}/commands.json", json.dumps(commands))
        if generate:
            raw = manifest(identity)
            expected = render_manifest_commands(module, raw, parse_command_contract(raw))
            return write(f"{path}/frontend/Generated/FixtureCommand.generated.swift", expected)
        return None

    def check_plan(base, scope):
        for macos in (False, True):
            plan = ci_plan(base, root, macos=macos)
            assert plan["scopes"] == [scope], plan
            assert [lane["scopes"] for lane in plan["macos_jobs"]] == [[scope]], plan

    def cli(scope):
        return subprocess.run(
            [sys.executable, "-B", root / "Tools/generate_module_commands.py", "--check", "--scope", scope],
            cwd=root, text=True, capture_output=True, check=False,
        )

    git("init", "-q", "--template=")
    (root / "Tools").mkdir()
    for name in ("generate_module_commands.py", "command_metadata.py", "module_inventory.py", "numeric_control.py"):
        shutil.copyfile(ROOT / "Tools" / name, root / "Tools" / name)
    write("app.json", '{"modules":["product"]}')
    write("tests/test_core_model.py", 'MGT_PLATFORM = "macos"')
    write("Modules/product/tests/test_product_model.py", 'MGT_PLATFORM = "macos"')
    declare("Modules/product", "product", rows)
    reference = declare("ContractFixtures/reference_module", "reference_fixture", rows)
    base = commit()

    # These unrelated symbols appear in a module-only diff; do not lint arbitrary
    # math, UI geometry, or copied raw diagnostics as if they were editors.
    write(
        "Modules/product/frontend/Layout.swift",
        """let iconScale = 1.25
let historicalLog = "old 1.25× and 150%"
let title = "6 × 4"
""",
    )
    current = commit()
    check_plan(base, "product")
    assert check_scoped_bindings(root, "product") == ["product"]

    write("Modules/unbundled/tests/test_unbundled_model.py", 'MGT_PLATFORM = "macos"')
    write("Modules/unbundled/tests/test_unbundled_numeric.py", 'MGT_PLATFORM = "both"')
    bad = [*rows, row("set_extra", value("missingCount", numeric=None))]
    declare("Modules/unbundled", "unbundled", bad, generate=False)
    new_pr = commit()
    check_plan(current, "unbundled")
    assert set(discover_module_ids(root)) == {"product", "unbundled"}
    portable = "Modules/unbundled/tests/test_unbundled_numeric.py"
    native = "Modules/unbundled/tests/test_unbundled_model.py"
    assert select_tests("linux", root=root, scope="unbundled") == [portable]
    assert select_tests("macos", root=root, scope="unbundled") == [native, portable]
    rejected = cli("unbundled")
    assert rejected.returncode == 2 and "unbundled: missingCount: explicit numeric declaration" in rejected.stderr, rejected
    with CASE.assertRaisesRegex(CommandMetadataError, "unbundled: missingCount: explicit numeric declaration"):
        check_scoped_bindings(root, "unbundled")
    fixed = deepcopy(bad)
    fixed[-1]["controls"][0].update(
        id="extraCount",
        default=0,
        bounds=[0, 100],
        numeric={
            "storageUnit": "count",
            "precision": "integer",
            "rounding": "reject",
            "lock": "unsupported",
            "meaning": "count",
            "unit": "count",
            "basis": "fixtureCount",
            "step": 1,
            "neutral": None,
            "clear": "reject",
            "toggleId": None,
        },
    )
    declare("Modules/unbundled", "unbundled", fixed)
    assert check_scoped_bindings(root, "unbundled") == ["unbundled"]
    accepted = cli("unbundled")
    assert accepted.returncode == 0 and accepted.stdout.strip() == "Checked command and numeric declarations: unbundled", accepted
    fixed_pr = commit()
    assert ci_plan(current, root)["scopes"] == ["unbundled"] and fixed_pr != new_pr

    write(
        "tests/test_core_model.py",
        """MGT_PLATFORM = "macos"
# changed Core model fixture
""",
    )
    commit()
    check_plan(fixed_pr, "core")
    assert check_scoped_bindings(root, "core") == ["reference_fixture"]
    reference.write_text(reference.read_text().replace("percent: 0 ... 10000", "percent: 0 ... 100"))
    with CASE.assertRaisesRegex(CommandMetadataError, r"reference_fixture: .*generated binding mismatch.*10000.*100"):
        check_scoped_bindings(root, "core")
    assert check_scoped_bindings(root, "product") == ["product"]
    # A standalone install of the template cannot mask the Core fixture.
    declare("Modules/reference_fixture", "reference_fixture", rows)
    assert check_scoped_bindings(root, "reference_fixture") == ["reference_fixture"]
    with CASE.assertRaisesRegex(CommandMetadataError, r"reference_fixture: .*generated binding mismatch"):
        check_scoped_bindings(root, "all")


def main():
    rows = check_schema()
    with tempfile.TemporaryDirectory(prefix="mgt-numeric-gate-") as temporary:
        with patch.dict(os.environ, {"MGT_CI_FULL": "0"}):
            check_scopes(Path(temporary).resolve(), rows)
    assert check_scoped_bindings(ROOT, "core") == ["reference_fixture"]
    print("numeric declarations: portable product-only, unbundled first PR, and Core/Reference checks passed")


if __name__ == "__main__":
    main()
