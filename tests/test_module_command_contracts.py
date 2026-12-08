"""Behavior contracts for generic module command contract generator and Swift flag emission."""

from __future__ import annotations

from pathlib import Path
import re
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Tools"), str(ROOT / "Backend")]

from reference_module_project import MODULE_ID, create_project  # noqa: E402
from swift_test_compiler import resolve_swiftc  # noqa: E402


def test_reference_module_command_contract_codegen_parity() -> None:
    generator = ROOT / "Tools/generate_module_commands.py"
    assert generator.is_file(), f"missing generic generator {generator}"
    with tempfile.TemporaryDirectory(prefix="mgt-ref-cmd-") as tmp:
        project = Path(tmp) / "project"
        module = create_project(project)
        checked_in = module / "frontend/Generated/ReferenceFixtureCommand.generated.swift"
        out = Path(tmp) / "ReferenceFixtureCommand.generated.swift"
        subprocess.run(
            [sys.executable, str(project / "Tools/generate_module_commands.py"), MODULE_ID, str(out)],
            cwd=project,
            check=True,
        )
        assert out.read_bytes() == checked_in.read_bytes(), "reference_fixture command contract drifted"


def test_small_timeout_values_preserved() -> None:
    import generate_module_commands as generator

    spec = SimpleNamespace(metadata="fixture:commands", enum_name="FixtureCommand", default_timeout_seconds=1e-10)
    rows = [
        {"name": "quick", "timeoutSeconds": 0.04, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
        {"name": "precise", "timeoutSeconds": 2e-10, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
        {"name": "normal", "timeoutSeconds": 1e-10, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
    ]
    with patch.object(generator, "load_manifest", return_value=SimpleNamespace(command_contract=spec)), patch.object(
        generator, "load_command_rows", return_value=rows
    ):
        text = generator.render_commands("fixture")
    for label, expected in (("case .quick", 0.04), ("case .precise", 2e-10), ("default", 1e-10)):
        value = re.search(re.escape(label) + r": return ([0-9.e+-]+)", text)
        assert value is not None and float(value.group(1)) == expected, text


def test_uniform_command_flag_contracts_typecheck() -> None:
    import generate_module_commands as generator

    swiftc = resolve_swiftc()
    cases = (
        (
            "AllDefaultTimeoutTrusted",
            6.0,
            [
                {"name": "status", "timeoutSeconds": 6.0, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
                {"name": "ping", "timeoutSeconds": 6.0, "requiresTrustedTarget": True, "supportsOfflineIntent": False},
            ],
        ),
        (
            "AllCustomOfflineUntrusted",
            6.0,
            [
                {"name": "inventory", "timeoutSeconds": 12.0, "requiresTrustedTarget": False, "supportsOfflineIntent": True},
                {"name": "save_apply", "timeoutSeconds": 18.0, "requiresTrustedTarget": False, "supportsOfflineIntent": True},
            ],
        ),
        (
            "SingleCustomTimeout",
            6.0,
            [
                {"name": "only_action", "timeoutSeconds": 15.0, "requiresTrustedTarget": False, "supportsOfflineIntent": False},
            ],
        ),
    )
    with tempfile.TemporaryDirectory(prefix="mgt-cmd-uniform-") as tmp:
        work = Path(tmp)
        for index, (enum_name, default_timeout, rows) in enumerate(cases):
            spec = SimpleNamespace(
                metadata="fixture:commands",
                enum_name=enum_name,
                default_timeout_seconds=default_timeout,
            )
            with patch.object(generator, "load_manifest", return_value=SimpleNamespace(command_contract=spec)), patch.object(
                generator, "load_command_rows", return_value=rows
            ):
                text = generator.render_commands("fixture")
            swift_file = work / f"{enum_name}_{index}.swift"
            swift_file.write_text(text, encoding="utf-8")
            subprocess.run(
                [swiftc, "-typecheck", "-warnings-as-errors", str(swift_file)],
                cwd=ROOT,
                check=True,
            )


if __name__ == "__main__":
    test_reference_module_command_contract_codegen_parity()
    test_small_timeout_values_preserved()
    test_uniform_command_flag_contracts_typecheck()
    print("module_command_contracts_ok")
