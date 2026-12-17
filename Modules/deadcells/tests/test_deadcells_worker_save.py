"""Replay generated Dead Cells codec and provider cases with one offline Swift build."""

import json
import os
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]
from core.module_manifest import GameModuleManifest, SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.save_resolution import SaveProviderContext, resolve_save_files  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
from deadcells_editor_vectors import prepare  # noqa: E402
import deadcells_save_vectors as vectors  # noqa: E402
from deadcells_save_vectors import check_scalar_edit, envelope, scalar_slot  # noqa: E402
from games.deadcells.editor.binary import SlotCodec  # noqa: E402
from games.deadcells.editor.binary.save_container import SaveContainer, SaveFormatError  # noqa: E402
from games.deadcells.editor.settings import SettingsCodec, SettingsFormatError  # noqa: E402
from games.deadcells.editor.workspace import make_settings_editor  # noqa: E402
from games.deadcells.save_provider import DeadCellsSaveProvider  # noqa: E402
from macos_fixture_policy import launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test  # noqa: E402

class DeadCellsOfflineSaveTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory(prefix="mgt-deadcells-save-probe-")
        cls.addClassCleanup(scratch.cleanup)
        cls.binary = Path(scratch.name) / "save-probe"
        worker = ROOT / "Modules/deadcells/worker"
        compile_swift_test(modules=[], output=cls.binary, harness_sources=[
            ROOT / "Sources/Core/Runtime/TrainerJSON.swift",
            ROOT / "Sources/Backend/State/BackendFiles.swift",
            *sorted((ROOT / "Sources/Backend/Save").glob("*.swift")),
            *sorted((worker / "Save").glob("*.swift")),
            worker / "DeadCellsJSON.swift",
            worker / "DeadCellsSaveProvider.swift",
            Path(__file__).with_name("fixtures") / "OfflineSaveProbe.swift",
        ])

    def test_codec(self):
        binary = self.binary
        # One set of generated inputs for two oracles: the Python codecs below, and the
        # independently written outcomes that deadcells_save_vectors.py replays alone.
        inputs = [raw for raw, _ in vectors.container_vectors()]
        cases = [(envelope(chunks), edits) for chunks, edits, _ in vectors.slot_vectors()]
        changes = [(name, raw, edits) for name, raw, edits, _ in vectors.settings_vectors()]
        scalar_input = scalar_slot(17)
        options, opaque = vectors.OPTIONS, vectors.OPAQUE_SETTINGS
        fields = ROOT / "Modules/deadcells/data/editor/settings_fields.json"

        with tempfile.TemporaryDirectory(prefix="mgt-slot-codec-") as temporary:
            directory = Path(temporary)
            for i, payload in enumerate(inputs):
                (directory / f"in-{i}").write_bytes(payload)
            for i, (payload, _) in enumerate(cases):
                (directory / f"slot-{i}").write_bytes(payload)
            (directory / "edits").write_text(json.dumps([list(edits.items()) for _, edits in cases]))
            for i, (_, raw, _) in enumerate(changes):
                (directory / f"settings-{i}").write_bytes(raw)
            (directory / "changes").write_text(json.dumps([[path == options, list(edits.items())] for path, _, edits in changes]))
            layouts = ROOT / "Modules/deadcells/data/editor/binary/enum_layouts.json"
            # #1530: replay the independent outcomes with only the prebuilt probe and stdlib.
            launch_fixture([sys.executable, "-I", "-S", vectors.__file__, binary, layouts, fields],
                           journey="deadcells_swift_slot", provisional=True, check=True)
            response = launch_fixture([binary, directory, str(len(inputs)), layouts, fields], journey="deadcells_swift_slot",
                                      provisional=True, capture_output=True, check=True)
            observed, reports, settings = json.loads(response.stdout)
            assert len(observed) == len(inputs)
            for i, payload in enumerate(inputs):
                try:
                    original = SaveContainer.decode(payload)
                except SaveFormatError as error:
                    assert observed[i] == str(error), (i, observed[i], error)
                    continue
                assert observed[i] == "ok", (i, observed[i])
                output = (directory / f"out-{i}").read_bytes()
                assert output[:5] == payload[:5] and output[25:59] == payload[25:59]
                expected = {**original.chunks, 1: original.chunks[1] + b"\0\xde\xad"}
                assert SaveContainer.decode(output).chunks == expected
            codec = SlotCodec("user_0.dat")
            assert len(reports) == len(cases)
            accepted = 0
            for i, (payload, edits) in enumerate(cases):
                try:
                    candidate = codec.decode(payload).stage(edits)
                except (SaveFormatError, SettingsFormatError) as error:
                    assert reports[i] == {"error": str(error)}, (i, error, reports[i])
                    assert not (directory / f"edited-{i}").exists()
                    continue
                accepted += 1
                entries = [[key, entry.value, entry.native_name or ""] for key, entry in candidate.entries.items()]
                assert reports[i] == {"entries": entries}, (i, reports[i], entries)
                output = (directory / f"edited-{i}").read_bytes()
                if not edits:
                    assert output == payload
                # Includes both checkpoint copies, opaque scene suffix and unknown chunks.
                assert SaveContainer.decode(output).chunks == candidate.container.chunks, i
                if payload == scalar_input:
                    check_scalar_edit(output)
            assert accepted == 14
            assert len(settings) == len(changes)
            for i, (path, payload, edits) in enumerate(changes):
                try:
                    candidate = SettingsCodec(path).decode(payload).stage(edits)
                except SettingsFormatError as error:
                    assert settings[i] == {"error": str(error)}, (i, error, settings[i])
                    assert not (directory / f"result-{i}").exists()
                    continue
                entries = [[key, list(entry.path), entry.field.kind, entry.value] for key, entry in candidate.entries.items()]
                assert settings[i] == {"entries": entries}, (i, settings[i], entries)
                output = (directory / f"result-{i}").read_bytes()
                assert json.loads(output) == json.loads(candidate.raw), i
                if payload == opaque:
                    assert output == opaque.replace(b"false", b"true")
            print(f"Dead Cells: {len(inputs)} container, {len(cases)} HXS slot and {len(changes)} settings comparisons match Python")

    def test_provider(self):
        binary = self.binary
        with tempfile.TemporaryDirectory(prefix="mgt-deadcells-member-") as temporary:
            home = Path(temporary)
            manifest = GameModuleManifest.load(ROOT / "Modules/deadcells/module.json", layout="source")
            module = manifest.source_path.parent
            fixture = prepare(home, module)
            provider = DeadCellsSaveProvider(SaveProviderContext(module))
            with patch.dict(os.environ, {"HOME": temporary}):
                expected = resolve_save_files(manifest.save_management, lambda _: provider)
            spec = SaveManagementSpec((SaveRootSpec("local", str(fixture), ("*.dat", "*.json")),), provider=None,
                                      hot_backup=True, restore_policy="hotPreferred", staged_restore=True)
            service = CoreSaveService("deadcells", spec, home / "python", lambda: True)
            editor = make_settings_editor(lambda: service).handle
            oracle = []
            for name in ("user_0.dat", "dc_options.json", "customGameData_0.json"):
                opened = editor("save_editor_open", {"source": {"rootId": "local", "relativePath": name}})
                for language in ("en", "zh-CN"):
                    oracle.append(editor("save_editor_query", {"workspaceId": opened["workspaceId"], "language": language, "limit": 200}))

            isolated = home / "isolated"
            for resource in ("module.json", "data/editor/labels.json", "data/editor/settings_fields.json",
                             "data/editor/binary/enum_layouts.json"):
                (isolated / resource).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(module / resource, isolated / resource)
            driver = shutil.copy2(Path(__file__).with_name("deadcells_editor_vectors.py"), isolated)
            shutil.copy2(Path(__file__).with_name("deadcells_save_vectors.py"), isolated)
            launch_fixture([sys.executable, "-I", "-S", driver, binary, isolated],
                           journey="deadcells_worker_save_provider", provisional=True, check=True)
            result = launch_fixture([binary, home, module / "data/editor"],
                                    journey="deadcells_worker_save_provider",
                                    provisional=True, capture_output=True, check=True)
            assert len(expected) == 15
            members, replies, defaults = json.loads(result.stdout)
            assert members == [{"rootId": f.root_id, "relativePath": f.relative_path} for f in expected]
            assert defaults == ["dc_options.json", None, "customGameData_0.json", "user_1.dat"]
            assert len(replies) == len(oracle)
            for actual, baseline in zip(replies, oracle):
                for result in (actual, baseline):
                    result.pop("workspaceId")
                    generation = result.pop("baselineGeneration")
                    for row in result["rows"]:
                        assert row.pop("baselineGeneration") == generation
                assert actual.keys() == baseline.keys(), (actual.keys(), baseline.keys())
                for key, expected_value in baseline.items():
                    if key != "rows":
                        assert actual[key] == expected_value, (key, actual[key], expected_value)
                assert len(actual["rows"]) == len(baseline["rows"])
                for actual_row, expected_row in zip(actual["rows"], baseline["rows"]):
                    assert actual_row == expected_row, (actual_row, expected_row)
            assert SlotCodec("user_0.dat").load(fixture / "user_0.dat").entries["checkpoint.money"].value == 321
            assert json.loads((fixture / "dc_options.json").read_bytes())["savedAssistMode"]["revealMap"] is True
            assert json.loads((fixture / "customGameData_0.json").read_bytes())["startingMoney"] == 1
            assert json.loads((fixture / "customGameData_1_customPreset_3.json").read_bytes()) == {
                "startingMoney": 42, "legendary": True, "unknown": 99,
            }
            print("Dead Cells Swift Save: 15 members, 6 bilingual queries, 4 hot applies, missing account, rollback and mixed MRU")

if __name__ == "__main__":
    unittest.main(verbosity=2)
