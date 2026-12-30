"""Prove the offline numeric gate rejects bad declarations in each PR scope."""

from copy import deepcopy
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from textwrap import dedent
from unittest import TestCase

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from command_metadata import CommandMetadataError, parse_command_contract  # noqa: E402
from generate_module_commands import check_scoped_bindings, render_contract, render_manifest_commands  # noqa: E402
from module_inventory import discover_module_ids  # noqa: E402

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


def manifest(identity, *, portable_test=None):
    data = {
        "id": identity,
        "appResources": [],
        "frontend": {"swiftModule": "Fixture", "sourceDirectory": "frontend"},
        "commandContract": {"metadata": "commands.json"},
    }
    if portable_test is not None:
        data["commandContract"]["portableNumericTest"] = portable_test
    return data


def discover(root, *args):
    """Run a fixture checkout's own copy of the test discovery."""
    return subprocess.run(["bash", root / "Tools/test_platform.sh", *args], capture_output=True, text=True, check=False)


def selected(root, platform, scope):
    result = discover(root, platform, "--scope", scope)
    assert result.returncode == 0, result
    return result.stdout.splitlines()


def check_schema(command_binary, root):
    raw = manifest("fixture")
    spec = parse_command_contract(raw)
    module = root / "Modules/fixture"
    (module / "frontend").mkdir(parents=True)

    def native(rows, *, declaration=raw):
        (module / "module.json").write_text(json.dumps(declaration), encoding="utf-8")
        (module / "commands.json").write_text(json.dumps(rows), encoding="utf-8")
        output = module / "current.swift"
        result = subprocess.run(
            [command_binary, "--command-contract", root, "fixture", output],
            capture_output=True, text=True, check=False, timeout=20,
        )
        return result, output

    for path in ("../test_other.py", "test_*.py"):
        with CASE.assertRaisesRegex(CommandMetadataError, "portableNumericTest must name"):
            parse_command_contract(manifest("fixture", portable_test=path))

    def probe(item, message):
        result, _ = native([row("set_value", item)])
        assert result.returncode == 2, (message, result)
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
    for invalid in (wrong, [row("enable_scale", right_toggle)], [row("set_scale", scale)]):
        assert native(invalid)[0].returncode == 2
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
    result, output = native(rows)
    assert result.returncode == 0 and output.read_bytes() == host.encode(), result

    # A Host factor descriptor retains the Decimal scale used by the old generator.
    trailing = value("displayScale", default=0.015, bounds=(0.0125, 0.0175), numeric={
        "meaning": "cappedScale", "unit": "factor", "basis": "trailingZeros",
        "step": None, "neutral": None, "clear": "reject", "toggleId": None,
    })
    trailing_rows = [row("set_display_scale", trailing)]
    result, output = native(trailing_rows)
    expected = render_contract(spec, trailing_rows)
    assert "1.2500" in expected and "1.7500" in expected
    assert result.returncode == 0 and output.read_bytes() == expected.encode(), result

    # A rounded Decimal quotient cannot establish exact divisibility.
    grid = value("smallStep", default=0.0, bounds=(0.0, 1.0), numeric={
        "meaning": "absoluteProbability", "unit": "percentage", "basis": "fineGrid",
        "step": 3e-50, "neutral": None, "clear": "reject", "toggleId": None,
    })
    probe(grid, "smallStep: upper bound step")
    grid["numeric"]["step"] = 1e-50
    divisible = [row("set_small_step", grid)]
    result, output = native(divisible)
    assert result.returncode == 0 and output.read_bytes() == render_contract(spec, divisible).encode(), result

    # An explicit command enum is not a reason to skip frontend.swiftModule validation.
    invalid_module = deepcopy(raw)
    invalid_module["commandContract"]["enumName"] = "ExplicitCommand"
    invalid_module["frontend"]["swiftModule"] = "Bad-Name"
    with CASE.assertRaisesRegex(CommandMetadataError, "frontend.swiftModule must be a Swift module identifier"):
        parse_command_contract(invalid_module)
    result, _ = native(rows, declaration=invalid_module)
    assert result.returncode == 2 and "frontend.swiftModule must be a Swift module identifier" in result.stderr, result

    # A Double comparison at these adjacent Int boundaries would admit a
    # default outside the declared range and reject a valid Int64.max bound.
    endpoint = value("maxCount", default=2**63 - 1, bounds=(2**63 - 2, 2**63 - 1), numeric={
        "meaning": "count", "unit": "count", "basis": "exactInteger", "step": 1,
        "neutral": None, "clear": "reject", "toggleId": None,
    })
    exact = [row("set_max", endpoint)]
    result, generated = native(exact)
    assert result.returncode == 0 and generated.read_bytes() == render_contract(spec, exact).encode(), result
    outside = dict(endpoint, default=2**63 - 3)
    probe(outside, "maxCount: encoded kind, type, range or default")
    return rows


def check_scopes(root, rows, command_binary):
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

    def declare(path, identity, commands, *, generate=True, portable_test=None):
        raw = manifest(identity, portable_test=portable_test)
        module = write(f"{path}/module.json", json.dumps(raw))
        write(f"{path}/commands.json", json.dumps(commands))
        if generate:
            expected = render_manifest_commands(module, raw, parse_command_contract(raw))
            return write(f"{path}/frontend/Generated/FixtureCommand.generated.swift", expected)
        return None

    def linux_runner(scope):
        return subprocess.run(["bash", "Tools/run_linux_checks.sh", "--scope", scope], cwd=root,
                              text=True, capture_output=True, check=False,
                              env={**os.environ, "MGT_NUMERIC_FIXTURE_TOOL": str(command_binary)})

    def cli(scope):
        return subprocess.run(
            [sys.executable, "-B", root / "Tools/generate_module_commands.py", "--check", "--scope", scope],
            cwd=root, text=True, capture_output=True, check=False,
        )

    git("init", "-q", "--template=")
    # Like the real checkout, keep Python import caches out of the scoped commits.
    write(".git/info/exclude", "__pycache__/\n")
    (root / "Tools").mkdir()
    for name in ("generate_module_commands.py", "command_metadata.py", "module_inventory.py", "numeric_control.py",
                 "test_platform.sh", "test_platform.swift",
                 "verification_slots.sh", "run_linux_checks.sh"):
        shutil.copyfile(ROOT / "Tools" / name, root / "Tools" / name)
    write("Tools/python_static_checks.py", """print('{"sources": []}')""")
    write("Tools/validate_game_module.sh", "exit 0")
    write("Tools/generate_module_commands.sh", '#!/usr/bin/env bash\nexec "$MGT_NUMERIC_FIXTURE_TOOL" --command-contract "$PWD" "$@"\n')
    write("app.json", '{"modules":["product"]}')
    write("tests/test_core_model.py", '# mgt-test: macos core.model ok')
    write("Modules/product/tests/test_product_model.py",
          '# mgt-test: macos product.model ok')
    write("tests/test_core_numeric.py", "print('fixture Core numeric ok')")
    write("Modules/product/tests/test_product_numeric.py", "print('fixture product numeric ok')")
    declare("Modules/product", "product", rows, portable_test="test_product_numeric.py")
    reference = declare("ContractFixtures/reference_module", "reference_fixture", rows, portable_test="test_core_numeric.py")
    git("add", "-A")

    # These unrelated symbols appear in module-scoped sources; do not lint arbitrary
    # math, UI geometry, or copied raw diagnostics as if they were editors.
    write(
        "Modules/product/frontend/Layout.swift",
        """let iconScale = 1.25
let historicalLog = "old 1.25× and 150%"
let title = "6 × 4"
""",
    )
    git("add", "-A")
    assert check_scoped_bindings(root, "product") == ["product"]
    assert cli("product").returncode == 0
    result = linux_runner("product")
    assert result.returncode == 0 and "PASS: Modules/product/tests/test_product_numeric.py" in result.stdout, result
    assert selected(root, "macos", "product") == ["Modules/product/tests/test_product_model.py"]

    # A previously registered fixture does not cover a fresh authored editor.
    authored = write(
        "Modules/product/frontend/Authored.swift",
        'let countEditor = TrainerCore.TrainerNumberField()\n',
    )
    git("add", str(authored))
    rejected = linux_runner("product")
    assert rejected.returncode == 1 and (
        "Authored.swift: TrainerNumberField: shared numeric editor inventory expected 0, got 1"
        in rejected.stderr
    ), rejected
    assert linux_runner("core").returncode == 0

    product_manifest = root / "Modules/product/module.json"
    product = json.loads(product_manifest.read_text(encoding="utf-8"))
    product["commandContract"]["sharedNumericEditorInventory"] = {"Authored.swift": {"TrainerNumberField": 1}}
    product_manifest.write_text(json.dumps(product), encoding="utf-8")
    result = linux_runner("product")
    assert result.returncode == 0 and "PASS: Modules/product/tests/test_product_numeric.py" in result.stdout, result

    # A parser can fill its pipe and close stdout before reporting failure.
    # The gate must drain all output and still reject the nonzero exit.
    with tempfile.TemporaryDirectory(prefix="mgt-parser-failure-") as temporary:
        parser = Path(temporary) / "swiftc"
        parser.write_text("#!/bin/sh\nprintf '%262144s' ''\nexec 1>&-\nsleep 0.05\nexit 7\n")
        parser.chmod(0o755)
        plan = Path(temporary) / "plan"
        plan.write_text("Modules/product/tests/test_product_numeric.py\n")
        failed = subprocess.run(
            [command_binary, "--command-contract", root, "--check", "--scope", "product",
             "--require-portable-numeric", "--portable-plan", plan],
            env={**os.environ, "PATH": temporary + os.pathsep + os.environ["PATH"]},
            capture_output=True, text=True, timeout=20,
        )
        assert failed.returncode == 2 and "Authored.swift: cannot parse numeric editor uses" in failed.stderr, failed

    # A second use in the same previously reviewed file must fail too.
    authored.write_text(
        'let countEditor = TrainerCore.TrainerNumberField()\nlet otherEditor = TrainerNumberField()\n',
        encoding="utf-8",
    )
    rejected = linux_runner("product")
    assert rejected.returncode == 1 and (
        "Authored.swift: TrainerNumberField: shared numeric editor inventory expected 1, got 2"
        in rejected.stderr
    ), rejected
    # Reusing an already declared percentage field in a new typed renderer
    # must still be reviewed. No new TrainerPercentField is authored below.
    newline = chr(10)
    existing_line = 'let countEditor = TrainerCore.TrainerNumberField()' + newline
    for renderer in ("TrainerMultiplierMetricCard", "TrainerFeatureMultiplierRow"):
        authored.write_text(existing_line + newline.join((
            f'let multiplier = TrainerCore.{renderer}(field: Existing.percentField)',
            f'let label = "{renderer}(150%)" // not a second editor',
            "",
        )), encoding="utf-8")
        inventory = product["commandContract"]["sharedNumericEditorInventory"]["Authored.swift"]
        rejected = linux_runner("product")
        assert rejected.returncode == 1 and (
            f"Authored.swift: {renderer}: shared numeric editor inventory expected 0, got 1"
            in rejected.stderr
        ), rejected
        inventory[renderer] = 1
        product_manifest.write_text(json.dumps(product), encoding="utf-8")
        assert linux_runner("product").returncode == 0
        del inventory[renderer]
        product_manifest.write_text(json.dumps(product), encoding="utf-8")
    authored.unlink()

    # Scope selection must not hide a newly added editor in a shipped module.
    bad = [*rows, row("set_extra", value("extraCount", numeric=None))]
    declare("Modules/product", "product", bad, generate=False)
    rejected = cli("product")
    assert rejected.returncode == 2 and "product: extraCount: explicit numeric declaration" in rejected.stderr, rejected
    assert cli("core").returncode == 0
    declare("Modules/product", "product", rows, portable_test="test_product_numeric.py")

    write("Modules/unbundled/tests/test_unbundled_model.py",
          '# mgt-test: macos unbundled.model ok')
    declare("Modules/unbundled", "unbundled", bad, generate=False)
    git("add", "-A")
    assert set(discover_module_ids(root)) == {"product", "unbundled"}
    portable = "Modules/unbundled/tests/test_unbundled_numeric.py"
    native = "Modules/unbundled/tests/test_unbundled_model.py"
    assert selected(root, "linux", "unbundled") == []
    assert selected(root, "macos", "unbundled") == [native]
    rejected = cli("unbundled")
    assert rejected.returncode == 2 and "unbundled: extraCount: explicit numeric declaration" in rejected.stderr, rejected
    with CASE.assertRaisesRegex(CommandMetadataError, "unbundled: extraCount: explicit numeric declaration"):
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
    # A toggle-only module does not need a numeric fixture. A custom catalog
    # can register one without generated values and cannot point at a missing test.
    non_numeric = [row("enable_preview", toggle("preview"))]
    fixture = Path(portable).name
    declare("Modules/unbundled", "unbundled", non_numeric)
    result = linux_runner("unbundled")
    assert result.returncode == 1 and "numeric scope: expected commandContract.portableNumericTest" in result.stderr, result
    numeric_manifest = manifest("unbundled")
    numeric_manifest["commandContract"]["portableNumericTest"] = None
    write("Modules/unbundled/module.json", json.dumps(numeric_manifest))
    result = linux_runner("unbundled")
    assert result.returncode == 0 and "executed 0 of 0 scheduled" in result.stdout, result
    # A hand-built editor can share a generic command and have no generated
    # value row. Ignore secondary text and layout arithmetic; reject a real use.
    custom = write("Modules/unbundled/frontend/Custom.swift",
                   '// TrainerNumberField()\nlet note = "TrainerPercentField, 150%, 1.5×"\nlet scale = 2 * 3\n')
    git("add", str(custom))
    assert linux_runner("unbundled").returncode == 0
    for source in ("let amount = TrainerCore.TrainerNumberField()", "typealias CountEditor = TrainerNumberField",
                   "func make() -> TrainerNumberField { .init() }"):
        custom.write_text(source + "\n")
        result = linux_runner("unbundled")
        assert result.returncode == 1 and "Custom.swift: TrainerNumberField: expected" in result.stderr, result
    for renderer in ("TrainerMultiplierMetricCard", "TrainerFeatureMultiplierRow"):
        custom.write_text(f"let editor = {renderer}(field: Existing.percentField)" + newline, encoding="utf-8")
        result = linux_runner("unbundled")
        assert result.returncode == 1 and f"Custom.swift: {renderer}: expected" in result.stderr, result
    custom.write_text("// no numeric editor in the rest of this fixture\n", encoding="utf-8")
    declare("Modules/unbundled", "unbundled", non_numeric, portable_test=fixture)
    result = linux_runner("unbundled")
    assert result.returncode == 1 and f"{portable}: expected a tracked portable numeric test" in result.stderr, result

    # Correct declarations and a native-only test are not portable evidence.
    declare("Modules/unbundled", "unbundled", fixed)
    result = linux_runner("unbundled")
    assert result.returncode == 1 and "extraCount: expected commandContract.portableNumericTest" in result.stderr, result
    declare("Modules/unbundled", "unbundled", fixed, portable_test=fixture)
    write(portable, "# mgt-test: both\n")
    result = linux_runner("unbundled")
    assert result.returncode == 1 and f"{portable}: expected a tracked portable numeric test" in result.stderr, result
    git("add", portable)
    write(portable, "# mgt-test: macos\n")
    result = linux_runner("unbundled")
    assert result.returncode == 1 and "got platform 'macos'" in result.stderr, result
    write(portable, "# mgt-test: both\n")
    result = linux_runner("unbundled")
    assert result.returncode == 0 and f"PASS: {portable}" in result.stdout, result
    assert selected(root, "linux", "unbundled") == [portable]
    assert selected(root, "macos", "unbundled") == [native, portable]
    assert check_scoped_bindings(root, "unbundled") == ["unbundled"]
    accepted = cli("unbundled")
    assert accepted.returncode == 0 and accepted.stdout.strip() == "Checked command and numeric declarations: unbundled", accepted
    git("add", "-A")

    # The migrated source pack no longer has an authored SwiftUI binding or
    # source reference inventory. The actual Worker binding and same selected
    # portable test still run; a stale frontend count cannot replace them.
    pure = manifest("unbundled", portable_test=fixture)
    pure.pop("frontend")
    pure["hostCapabilities"] = {"recoversLostOutcomes": False, "quitResetSettingsPaths": [],
                                "presentationKeyPrefix": "unbundled.", "workbench": "workbench.json"}
    pure["buildRequirements"] = {"swiftWorker": True, "minimumMacOS": "26.0"}
    declaration = root / "Modules/unbundled/module.json"
    declaration.write_text(json.dumps(pure))
    generated = root / "Modules/unbundled/frontend/Generated/FixtureCommand.generated.swift"
    generated.unlink()
    rejected = linux_runner("unbundled")
    assert rejected.returncode != 0 and "no unique tracked native Pack parity owner and mounted driver" in rejected.stderr, rejected
    # This synthetic checkout tests discovery registration, not execution of a
    # mounted pack. Preserve the production gate's required tracked owner and
    # two shared driver paths rather than bypassing it for this fixture.
    paths = (
        "Modules/unbundled/tests/pack_parity/FixturePackParity.swift",
        "tests/fixtures/swift/pack_parity/MountedPackParity.swift",
        "tests/stage5_pack_parity.py",
    )
    for path in paths:
        write(path, "// Synthetic discovery fixture\n" if path.endswith(".swift") else "# Synthetic discovery fixture\n")
    git("add", *paths)
    coverage = discover(root, "macos", "--scope", "unbundled", "--native-numeric-coverage")
    assert coverage.returncode == 0 and (
        "tests/stage5_pack_parity.py\tnative.stage5_pack_parity.unbundled\tstage5_pack_parity_scope_ok_unbundled"
        in coverage.stdout.splitlines()
    ), coverage
    result = linux_runner("unbundled")
    assert result.returncode == 0, result
    assert check_scoped_bindings(root, "unbundled", require_portable_numeric=True) == ["unbundled"]
    assert not generated.exists()
    explicit = root / "pure-generated.swift"
    out = subprocess.run([str(command_binary), "--command-contract", str(root), "unbundled", str(explicit)],
                         cwd=root, capture_output=True, text=True)
    assert out.returncode == 0, out.stderr
    expected = render_manifest_commands(declaration, pure, parse_command_contract(pure), worker=True)
    assert explicit.read_text() == expected
    # Retain strict portable admission, including native-only declarations.
    write(portable, "# mgt-test: macos\n")
    result = linux_runner("unbundled")
    assert result.returncode == 1 and "got platform 'macos'" in result.stderr, result
    write(portable, "# mgt-test: both\n")
    invalid = deepcopy(pure)
    invalid["commandContract"]["sharedNumericEditorInventory"] = {}
    declaration.write_text(json.dumps(invalid))
    result = linux_runner("unbundled")
    assert result.returncode == 1 and "must not declare a frontend numeric editor inventory" in result.stderr, result
    with CASE.assertRaisesRegex(CommandMetadataError, "must not declare a frontend numeric editor inventory"):
        check_scoped_bindings(root, "unbundled")
    # A declared workbench can use a generic command with no generated value
    # row. It still needs its independent portable proof.
    invalid = deepcopy(pure)
    invalid["commandContract"]["portableNumericTest"] = None
    declaration.write_text(json.dumps(invalid))
    write("Modules/unbundled/commands.json", json.dumps(non_numeric))
    result = linux_runner("unbundled")
    assert result.returncode == 1 and "declared workbench requires commandContract.portableNumericTest" in result.stderr, result
    with CASE.assertRaisesRegex(CommandMetadataError, "declared workbench requires commandContract.portableNumericTest"):
        check_scoped_bindings(root, "unbundled", require_portable_numeric=True)
    declare("Modules/unbundled", "unbundled", fixed, portable_test=fixture)

    # Manifest identity is independent of app.json and of the generated binding.
    wrong = write("Modules/unbundled/module.json", json.dumps(manifest("mistyped")))
    rejected = cli("unbundled")
    assert rejected.returncode == 2 and "must match directory 'unbundled'" in rejected.stderr, rejected
    wrong.write_text(json.dumps(manifest("unbundled", portable_test=fixture)))

    write(
        "tests/test_core_model.py",
        """# mgt-test: macos core.model ok
# changed Core model fixture
""",
    )
    assert check_scoped_bindings(root, "core") == ["reference_fixture"]
    assert selected(root, "macos", "core") == ["tests/test_core_model.py"]
    result = linux_runner("core")
    assert result.returncode == 0 and "PASS: tests/test_core_numeric.py" in result.stdout, result
    accepted = cli("core")
    assert accepted.returncode == 0 and accepted.stdout.strip() == "Checked command and numeric declarations: reference_fixture", accepted
    reference.write_text(reference.read_text().replace("percent: 0 ... 10000", "percent: 0 ... 100"))
    rejected = cli("core")
    assert rejected.returncode == 2 and "reference_fixture:" in rejected.stderr and "generated binding mismatch" in rejected.stderr, rejected
    with CASE.assertRaisesRegex(CommandMetadataError, r"reference_fixture: .*generated binding mismatch.*10000.*100"):
        check_scoped_bindings(root, "core")
    assert check_scoped_bindings(root, "product") == ["product"]
    # A standalone install of the template cannot mask the Core fixture.
    declare("Modules/reference_fixture", "reference_fixture", rows)
    assert check_scoped_bindings(root, "reference_fixture") == ["reference_fixture"]
    with CASE.assertRaisesRegex(CommandMetadataError, r"reference_fixture: .*generated binding mismatch"):
        check_scoped_bindings(root, "all")


def check_native_execution(root):
    tools = root / "Tools"
    tools.mkdir(parents=True)
    for name in ("test_platform.sh", "test_platform.swift",
                 "verification_slots.sh", "run_linux_checks.sh", "run_macos_checks.sh"):
        shutil.copyfile(ROOT / "Tools" / name, tools / name)
    # Isolate the preflight's effect on the required Linux outcome. Generated
    # metadata validity is exercised separately by check_schema/check_scopes.
    (tools / "python_static_checks.py").write_text("print(" + repr(json.dumps({"sources": []})) + ")")
    (tools / "validate_game_module.sh").write_text("exit 0")
    (tools / "generate_module_commands.sh").write_text("exit 0")
    module = root / "Modules/unbundled"
    path = module / "tests/test_unbundled_model_flow.py"
    path.parent.mkdir(parents=True)
    (module / "module.json").write_text('{"id":"unbundled"}')
    subprocess.run(["git", "init", "-q", "--template=", root], check=True)
    source = r'''
import os
import sys
from macos_fixture_policy import launch_fixture

if not __debug__:
    sys.exit("The test runner disabled Python assertions")

MODE = os.environ["NUMERIC_FIXTURE_MODE"]

def child(code, journey="unbundled.numeric"):
    result = launch_fixture(
        [sys.executable, "-c", code], journey=journey, budgets={journey: 15},
        native_completion="native_numeric_ok", capture_output=True, text=True,
    )
    print(result.stdout, end="")

if MODE == "marker-only":
    print("native_numeric_ok")
elif MODE == "wrapper-only":
    child("pass")
    print("native_numeric_ok")
elif MODE == "unrelated-child":
    child("pass")
    child('print("native_numeric_ok")', "different.native")
elif MODE == "split-failure":
    child("pass")
    child('print("native_numeric_ok"); raise SystemExit(4)')
elif MODE == "child-fails":
    child('print("native_numeric_ok"); raise SystemExit(4)')
elif MODE == "wrong-journey":
    child('print("native_numeric_ok")', "different.native")
elif MODE == "missing-completion":
    child("pass")
elif MODE == "verified":
    child('print("native_numeric_ok")')
'''
    mac_code = "# mgt-test: macos unbundled.numeric native_numeric_ok\n" + source

    def coverage():
        return discover(root, "macos", "--scope", "unbundled", "--native-numeric-coverage")

    path.write_text(mac_code)
    untracked = coverage()
    assert untracked.returncode == 2 and "unbundled: no tracked macOS test" in untracked.stderr, untracked

    path.write_text(source)  # Tracked, but Linux-only by default.
    subprocess.run(["git", "-C", root, "add", "Modules"], check=True)
    linux_only = coverage()
    assert linux_only.returncode == 2 and "unbundled: no tracked macOS test" in linux_only.stderr, linux_only
    # Both drivers must execute assertions even if the calling shell requests -O.
    base_env = dict(os.environ, PYTHONPATH=str(Path(__file__).resolve().parent), PYTHONOPTIMIZE="1",
                    NUMERIC_FIXTURE_MODE="empty")

    def runner(script, env=base_env):
        return subprocess.run(
            ["bash", f"Tools/{script}", "--scope", "unbundled"],
            cwd=root, env=env, capture_output=True, text=True,
        )

    missing = runner("run_linux_checks.sh")
    assert missing.returncode == 1 and "FAILED: Verify scheduled native numeric coverage" in missing.stderr, missing
    assert "executed 1 of 1 scheduled (1 passed, 0 failed)" in missing.stdout, missing

    path.write_text(mac_code.replace("unbundled.numeric native_numeric_ok", "incomplete", 1))
    incomplete = coverage()
    assert incomplete.returncode == 2 and "expected # mgt-test:" in incomplete.stderr, incomplete

    path.write_text(mac_code)
    assert coverage().stdout == (
        "Modules/unbundled/tests/test_unbundled_model_flow.py\tunbundled.numeric\tnative_numeric_ok\n"
    )
    planned = runner("run_linux_checks.sh")
    assert planned.returncode == 0 and "PASS: Verify scheduled native numeric coverage" in planned.stdout, planned
    path.write_text(mac_code.replace("# mgt-test: macos ", "# mgt-test: both ", 1))
    check_failed_binding_bootstrap(root, tools, path, base_env)
    path.write_text(mac_code)
    for mode in ("empty", "marker-only", "wrapper-only", "unrelated-child", "split-failure",
                 "child-fails", "wrong-journey", "missing-completion", "verified"):
        result = runner("run_macos_checks.sh", dict(base_env, NUMERIC_FIXTURE_MODE=mode))
        if mode == "verified":
            assert result.returncode == 0 and "macos_checks_ok" in result.stdout, result
        else:
            assert result.returncode == 1 and "did not complete required native numeric journey" in result.stderr, (
                mode, result
            )

    # A previous test's successful transcript must not satisfy the next one.
    second = module / "tests/test_z_empty_model_flow.py"
    second.write_text(mac_code.split("MODE = ", 1)[0])
    subprocess.run(["git", "-C", root, "add", str(second)], check=True)
    stale = runner("run_macos_checks.sh", dict(base_env, NUMERIC_FIXTURE_MODE="verified"))
    assert stale.returncode == 1 and f"PASS: {path.relative_to(root)}" in stale.stdout, stale
    assert f"ERROR: {second.relative_to(root)} did not complete required native numeric journey" in stale.stderr, stale

    # A pure declared pack belongs to the existing artifact job, never a
    # synthetic or duplicate macOS test discovery entry. Missing, untracked,
    # or ambiguous owner code cannot satisfy its native coverage registration.
    path.write_text("print('portable only')\n")
    second.write_text("print('portable only')\n")
    (module / "module.json").write_text(json.dumps({
        "id": "unbundled", "hostCapabilities": {"workbench": "workbench.json"},
    }))
    driver = root / "tests/stage5_pack_parity.py"
    shared = root / "tests/fixtures/swift/pack_parity/MountedPackParity.swift"
    owner = module / "tests/pack_parity/UnbundledPackParity.swift"
    for file in (driver, shared, owner):
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text("fixture\n")
    subprocess.run(["git", "-C", root, "add", str(driver), str(shared)], check=True)
    untracked_owner = coverage()
    assert untracked_owner.returncode == 2 and "no unique tracked native Pack parity owner" in untracked_owner.stderr, untracked_owner
    subprocess.run(["git", "-C", root, "add", str(owner)], check=True)
    registered = coverage()
    assert registered.returncode == 0 and registered.stdout == (
        "tests/stage5_pack_parity.py\tnative.stage5_pack_parity.unbundled\tstage5_pack_parity_scope_ok_unbundled\n"
    ), registered
    assert selected(root, "macos", "unbundled") == []
    core = root / "tests/test_core_numeric.py"
    core.write_text("# mgt-test: macos core.numeric native_core_ok\n")
    subprocess.run(["git", "-C", root, "add", str(core)], check=True)

    def inventory():
        return discover(root, "macos", "--scope", "all", "--native-numeric-coverage")

    full = inventory()
    assert full.returncode == 0 and full.stdout == (
        "tests/test_core_numeric.py\tcore.numeric\tnative_core_ok\n" + registered.stdout
    ), full
    nested = module / "nested/module.json"
    nested.parent.mkdir()
    nested.write_text('{"id":"nested"}')
    misplaced = inventory()
    assert misplaced.returncode == 2 and "directly below Modules" in misplaced.stderr, misplaced
    nested.unlink()
    extra = owner.with_name("OtherPackParity.swift")
    extra.write_text("fixture\n")
    subprocess.run(["git", "-C", root, "add", str(extra)], check=True)
    ambiguous = coverage()
    assert ambiguous.returncode == 2 and "no unique tracked native Pack parity owner" in ambiguous.stderr, ambiguous


def check_failed_binding_bootstrap(root, tools, path, base_env):
    """Execute the hosted step with a failed shared compile and a good isolated scope."""
    job = root / "job"
    job.mkdir()
    (job / "linux-scope-lint.tsv").write_text("unbundled\tsuccess\n")
    bin_dir = job / "bin"
    bin_dir.mkdir()
    jq = bin_dir / "jq"
    jq.write_text(
        "#!/bin/bash\n"
        "IFS= read -r scope\n"
        "[[ \"$*\" == '-er .[]' && \"$scope\" == '[\"unbundled\"]' ]] || exit 3\n"
        "printf 'unbundled\\n'\n"
    )
    jq.chmod(0o755)
    # A linker may leave a file behind even on failure. That file must not be
    # reused by the scoped gates, and successful scoped checks can't mask it.
    (tools / "compile_binding_tool.sh").write_text(
        '[[ "$1" == --compile ]] || exit 3\n'
        'printf "#!/bin/bash\\nexit 99\\n" > "$2"\n'
        'chmod +x "$2"\n'
        'exit 42\n'
    )
    for gate in ("generate_module_commands.sh", "validate_game_module.sh"):
        (tools / gate).write_text('[[ "$MGT_BINDING_TOOL" == */binding-tool ]]\n')
    workflow = (ROOT / ".github/workflows/build2-macos.yml").read_text()
    step = workflow.split("      - name: Run portable tests\n", 1)[1].split("\n  backend-contracts:", 1)[0]
    body = dedent(step.split("        run: |\n", 1)[1])
    result = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", body], cwd=root, capture_output=True, text=True,
        env=dict(base_env, PATH=f"{bin_dir}{os.pathsep}{base_env['PATH']}", RUNNER_TEMP=str(job),
                 LANE_SCOPES='["unbundled"]', GITHUB_STEP_SUMMARY=str(job / "summary")),
    )
    assert result.returncode == 1 and "Shared BindingGenerator compilation failed" in result.stdout, result
    assert "PASS: Validate numeric declarations and generated bindings (unbundled)" in result.stdout, result
    assert "PASS: Validate game module (unbundled)" in result.stdout, result
    assert f"PASS: {path.relative_to(root)}" in result.stdout, result
    assert "executed 1 of 1 scheduled (1 passed, 0 failed)" in result.stdout, result
    assert not list(job.glob("mgt-binding-tool.*")), result


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-numeric-gate-") as temporary:
        fixture = Path(temporary).resolve()
        command_binary = fixture / "numeric-contract"
        subprocess.run(
            ["bash", ROOT / "Tools/compile_binding_tool.sh", "--compile", command_binary, "MGTCommandContract"],
            check=True, timeout=90,
        )
        rows = check_schema(command_binary, fixture / "schema-sources")
        scopes_root = fixture / "scope-sources"
        scopes_root.mkdir()
        check_scopes(scopes_root, rows, command_binary)
    assert check_scoped_bindings(ROOT, "core") == ["reference_fixture"]
    # Darwin's /tmp alias exercises both spellings of the same checkout.
    with tempfile.TemporaryDirectory(prefix="mgt-native-numeric-gate-",
                                     dir="/tmp" if sys.platform == "darwin" else None) as temporary:
        check_native_execution(Path(temporary).resolve())
    print("numeric declarations: portable scopes passed; native numeric gate requires actual journey completion")


if __name__ == "__main__":
    if os.environ.get("MGT_TEST_PLATFORM_TOOL"):
        main()
    else:
        # Match CI when run standalone. Every synthetic checkout still invokes
        # its own discovery wrapper and supplies its own root and Git index.
        from unittest.mock import patch

        with tempfile.TemporaryDirectory(prefix="mgt-numeric-discovery-") as temporary:
            tool = Path(temporary).resolve() / "test-platform"
            subprocess.run(["bash", ROOT / "Tools/test_platform.sh", "--compile", tool], check=True, timeout=90)
            with patch.dict(os.environ, MGT_TEST_PLATFORM_TOOL=str(tool)):
                main()
