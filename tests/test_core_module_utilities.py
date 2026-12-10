"""Portable unit tests for Core shared backend utilities and adapter resource resolution."""

from __future__ import annotations

import json
from pathlib import Path
import plistlib
import struct
import sys
import tempfile
import uuid
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import AdapterError, GameAdapterContext  # noqa: E402
from core.command_contract import (  # noqa: E402
    command_budget_audit,
    command_metadata,
    command_spec,
    save_editor_command_specs,
)
from core.diagnostics import DiagnosticReportBuilder  # noqa: E402
from core.macho import (  # noqa: E402
    CPU_TYPE_ARM64,
    CPU_TYPE_X86_64,
    FAT_MAGIC,
    FAT_MAGIC_64,
    LC_UUID,
    MH_DYLIB,
    MH_MAGIC_64,
    format_uuid,
    macho_slice_uuid,
    macho_uuid_or_none,
)
from core.module_manifest import GameModuleManifest  # noqa: E402
from core.protocol import APP_BACKEND_VERSION, HOST_PROTOCOL_VERSION  # noqa: E402
from core.steam_install import (  # noqa: E402
    acf_install_dir,
    is_complete_app_bundle,
    launch_steam_app,
    parse_vdf,
    resolve_steam_bundle_install,
    steam_library_entries,
)


def _thin_macho64(cputype: int, raw_uuid: bytes, *, filetype: int = 2) -> bytes:
    uuid_cmd = struct.pack("<II", LC_UUID, 24) + raw_uuid
    header = struct.pack("<8I", MH_MAGIC_64, cputype, 0, filetype, 1, len(uuid_cmd), 0, 0)
    return header + uuid_cmd


def _fat_macho(slices: tuple[tuple[int, bytes], ...]) -> bytes:
    header = struct.pack(">II", FAT_MAGIC, len(slices))
    cursor = 8 + 20 * len(slices)
    entries = []
    blobs = []
    for cputype, blob in slices:
        entries.append(struct.pack(">5I", cputype, 0, cursor, len(blob), 3))
        blobs.append(blob)
        cursor += len(blob)
    return header + b"".join(entries) + b"".join(blobs)


def _fat_macho64(slices: tuple[tuple[int, bytes], ...]) -> bytes:
    header = struct.pack(">II", FAT_MAGIC_64, len(slices))
    cursor = 8 + 32 * len(slices)
    entries = []
    blobs = []
    for cputype, blob in slices:
        entries.append(struct.pack(">IIQQII", cputype, 0, cursor, len(blob), 3, 0))
        blobs.append(blob)
        cursor += len(blob)
    return header + b"".join(entries) + b"".join(blobs)


def test_command_contract_helpers() -> None:
    validator = lambda params: params  # noqa: E731
    invoker = lambda adapter, params: {"ok": True}  # noqa: E731
    specs = (
        command_spec("connect", timeout=12, inner=6, trusted=False, offline=True),
        command_spec("apply", timeout=4, inner=1.5, trusted=True, request_id=True, validate=validator, invoke=invoker),
    )
    meta = command_metadata(specs)
    assert meta == (
        {
            "name": "connect",
            "timeoutSeconds": 12.0,
            "requiresTrustedTarget": False,
            "supportsOfflineIntent": True,
            "requiresTargetOwnership": True,
        },
        {
            "name": "apply",
            "timeoutSeconds": 4.0,
            "requiresTrustedTarget": True,
            "supportsOfflineIntent": False,
            "requiresTargetOwnership": False,
        },
    )
    assert command_metadata((command_spec("launch", timeout=5, trusted=False, owner=True),))[0][
        "requiresTargetOwnership"
    ]
    audit = command_budget_audit(specs)
    assert audit == (
        {"name": "connect", "timeoutSeconds": 12.0, "worstCaseInnerSeconds": 6.0},
        {"name": "apply", "timeoutSeconds": 4.0, "worstCaseInnerSeconds": 1.5},
    )
    save_specs = save_editor_command_specs(
        open_timeout=35.0,
        open_inner=25.0,
        operation_timeout=18.0,
        operation_inner=12.0,
        default_timeout=6.0,
        validators={"save_editor_open": validator},
        invokers={"save_editor_apply": invoker},
    )
    assert len(save_specs) == 11
    by_name = {item.name: item for item in save_specs}
    assert by_name["save_editor_open"].timeout_seconds == 35.0
    assert by_name["save_editor_apply"].worst_case_inner_seconds == 12.0
    assert all(not item.requires_trusted_target for item in save_specs)
    assert all(item.reply_kind == "independent" for item in save_specs)
    assert by_name["save_editor_open"].validate is validator
    assert by_name["save_editor_apply"].invoke is invoker


def test_macho_uuid_inspection() -> None:
    arm_uuid = uuid.UUID("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")
    x86_uuid = uuid.UUID("11111111-2222-3333-4444-555555555555")
    assert format_uuid(arm_uuid.bytes) == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    assert format_uuid(arm_uuid.bytes, dashed=False) == "AAAAAAAABBBBCCCCDDDDEEEEEEEEEEEE"

    with tempfile.TemporaryDirectory(prefix="mgt-macho-util-") as tmp:
        base = Path(tmp)
        thin = base / "thin.dylib"
        thin.write_bytes(_thin_macho64(CPU_TYPE_ARM64, arm_uuid.bytes, filetype=MH_DYLIB))
        assert macho_slice_uuid(thin, architecture="arm64", require_filetype=MH_DYLIB) == str(arm_uuid).upper()
        assert macho_uuid_or_none(thin, architecture="arm64") == str(arm_uuid).upper()

        fat = base / "universal"
        fat.write_bytes(
            _fat_macho(
                (
                    (CPU_TYPE_X86_64, _thin_macho64(CPU_TYPE_X86_64, x86_uuid.bytes)),
                    (CPU_TYPE_ARM64, _thin_macho64(CPU_TYPE_ARM64, arm_uuid.bytes)),
                )
            )
        )
        assert macho_slice_uuid(fat, architecture="x86_64") == str(x86_uuid).upper()
        assert macho_slice_uuid(fat, architecture="arm64", dashed=False) == str(arm_uuid).replace("-", "").upper()

        fat64 = base / "universal64"
        fat64.write_bytes(
            _fat_macho64(
                (
                    (CPU_TYPE_X86_64, _thin_macho64(CPU_TYPE_X86_64, x86_uuid.bytes)),
                    (CPU_TYPE_ARM64, _thin_macho64(CPU_TYPE_ARM64, arm_uuid.bytes)),
                )
            )
        )
        assert macho_slice_uuid(fat64, architecture="arm64") == str(arm_uuid).upper()

        # Inspecting a game image must not allocate a copy of the entire executable.
        large_thin = base / "large-thin"
        large_thin.write_bytes(_thin_macho64(CPU_TYPE_ARM64, arm_uuid.bytes) + bytes(4 * 1024 * 1024))
        with patch.object(type(large_thin), "read_bytes", side_effect=AssertionError("whole-file read")):
            assert macho_slice_uuid(large_thin, architecture="arm64") == str(arm_uuid).upper()

        try:
            macho_slice_uuid(fat, architecture="arm64", allow_fat=False)
        except ValueError as error:
            assert "Universal Mach-O" in str(error)
        else:
            raise AssertionError("universal image passed allow_fat=False")

        corrupt = base / "corrupt"
        corrupt.write_bytes(b"not-a-macho")
        assert macho_uuid_or_none(corrupt, architecture="arm64") is None
        assert macho_uuid_or_none(base / "missing", architecture="arm64") is None


def test_steam_install_and_launch_helpers() -> None:
    vdf_text = """
    // Library folders fixture
    "libraryfolders"
    {
        "0"
        {
            "path" "/Volumes/External\\tGames"
            "apps"
            {
                "999001" "12345"
            }
        }
    }
    """
    parsed = parse_vdf(vdf_text)
    assert parsed["libraryfolders"]["0"]["apps"]["999001"] == "12345"

    with tempfile.TemporaryDirectory(prefix="mgt-steam-util-") as tmp:
        home = Path(tmp)
        steam_cfg = home / "Library/Application Support/Steam/steamapps"
        steam_cfg.mkdir(parents=True)
        external_lib = home / "ExtLibrary"
        external_apps = external_lib / "steamapps"
        bundle = external_apps / "common/ExampleGame/Example.app"
        exe = bundle / "Contents/MacOS/ExampleExe"
        exe.parent.mkdir(parents=True)
        exe.write_bytes(b"")
        with (bundle / "Contents/Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleExecutable": "ExampleExe", "CFBundleIdentifier": "com.example.game"}, handle)

        acf = external_apps / "appmanifest_999001.acf"
        acf.write_text('"AppState" { "installdir" "ExampleGame" }\n', encoding="utf-8")
        (steam_cfg / "libraryfolders.vdf").write_text(
            f'"libraryfolders" {{ "0" {{ "path" "{external_lib}" "apps" {{ "999001" "1" }} }} }}\n',
            encoding="utf-8",
        )

        entries = steam_library_entries(home, "999001")
        assert entries == [
            (external_lib, {"999001"}),
            (home / "Library/Application Support/Steam", set()),
        ]
        assert acf_install_dir(acf) == "ExampleGame"
        assert is_complete_app_bundle(bundle, executable_name="ExampleExe", bundle_identifier="com.example.game")
        assert not is_complete_app_bundle(bundle, executable_name="ExampleExe", bundle_identifier="com.other")

        resolved_bundle, resolved_exe, resolved_acf = resolve_steam_bundle_install(
            steam_app_id="999001",
            app_dirname="FallbackDir",
            app_name="Example.app",
            executable_name="ExampleExe",
            bundle_identifier="com.example.game",
            home=home,
        )
        assert (resolved_bundle, resolved_exe, resolved_acf) == (bundle, exe, acf)

        launched = []
        launch_steam_app(
            "steam://run/999001",
            timeout_seconds=15.0,
            run=lambda cmd, timeout, check: launched.append((cmd, timeout, check)),
        )
        assert launched == [(["/usr/bin/open", "steam://run/999001"], 15.0, True)]
        try:
            launch_steam_app(None, timeout_seconds=5.0, missing_message="missing steam id")
        except RuntimeError as error:
            assert "missing steam id" in str(error)
        else:
            raise AssertionError("launch_steam_app accepted None URL")


def test_diagnostics_builder() -> None:
    builder = DiagnosticReportBuilder()
    builder.add("session", "fixture.session", True, "ok")
    builder.add("profile", "fixture.profile", False, "bad", name_arguments=[1], detail_arguments=["x"])
    builder.add_protocol_check("protocol", "fixture.protocol", "fixture.protocol.detail", module_protocol_version=3)
    builder.add_runtime_environment_check("env", "fixture.env", include_executable=False)
    report = builder.build(module_protocol_version=3, customField="yes")
    assert report["passed"] == 3 and report["total"] == 4
    assert report["protocolVersion"] == HOST_PROTOCOL_VERSION
    assert report["moduleProtocolVersion"] == 3
    assert report["backendVersion"] == APP_BACKEND_VERSION
    assert report["customField"] == "yes"
    assert report["checks"][1]["nameArguments"] == ["1"]
    assert report["checks"][2]["detailArguments"] == [str(HOST_PROTOCOL_VERSION), "3", APP_BACKEND_VERSION]


def test_context_resource_path() -> None:
    reference_dir = "evidence/standalone"
    declarations = {
        "id": "fixture",
        "displayName": "Fixture",
        "protocolVersion": 1,
        "backend": {"adapter": "games.fixture.adapter:Adapter"},
        "targetApplication": {"processName": "Fixture", "bundleIdentifier": "com.example.fixture"},
        "supportedBuild": {"referenceDirectory": reference_dir},
        "appResources": [
            {"source": "@supportedBuild/original.json", "destination": "renamed.json"},
            {"source": "frontend/labels.json", "destination": "locale/en.json"},
        ],
    }
    with tempfile.TemporaryDirectory(prefix="mgt-ctx-res-") as tmp:
        project = Path(tmp)
        bundle = project / "Fixture.app/Contents/Resources"
        module = project / "source/Contents/Resources/Modules/fixture"
        source_files = {
            "renamed.json": module / reference_dir / "original.json",
            "locale/en.json": module / "frontend/labels.json",
        }
        # The App keeps the module's shape and copies each resource to its destination.
        for declaration in (module / "module.json", bundle / "Modules/fixture/module.json"):
            declaration.parent.mkdir(parents=True)
            declaration.write_text(json.dumps(declarations), encoding="utf-8")
            layout = "source" if declaration.parent == module else "packaged"
            ctx = GameAdapterContext.from_manifest(GameModuleManifest.load(declaration, layout=layout), home=project)
            for destination, source in source_files.items():
                declared_source = declaration.parent / source.relative_to(module)
                declared_destination = declaration.parent / destination
                expected = declared_source if declaration.parent == module else declared_destination
                alternative = declared_destination if declaration.parent == module else declared_source
                alternative.parent.mkdir(parents=True, exist_ok=True)
                alternative.write_text("wrong resource", encoding="utf-8")
                expected.parent.mkdir(parents=True, exist_ok=True)
                expected.write_text(destination, encoding="utf-8")
                assert ctx.module_resource_path(destination) == expected.resolve()
                assert ctx.module_resource_path(destination).read_text(encoding="utf-8") == destination
                # A missing authoritative file must not silently select the other copy.
                expected.unlink()
                assert ctx.module_resource_path(destination) == expected.resolve()
                assert not ctx.module_resource_path(destination).exists()
            for bad in ("", "../outside", "/abs/path"):
                try:
                    ctx.module_resource_path(bad)
                except ValueError:
                    pass
                else:
                    raise AssertionError(f"unsafe relative resource accepted: {bad!r}")
            try:
                ctx.module_resource_path("original.json")
            except LookupError:
                pass
            else:
                raise AssertionError("undeclared resource destination accepted")


if __name__ == "__main__":
    test_command_contract_helpers()
    test_macho_uuid_inspection()
    test_steam_install_and_launch_helpers()
    test_diagnostics_builder()
    test_context_resource_path()
    print("core_module_utilities_ok")
