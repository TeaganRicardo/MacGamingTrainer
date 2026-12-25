# mgt-test: both
"""Contract tests for BuildSupport pack.json emission, verification, and hostCapabilities parity."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

MODULE_DIRS: dict[str, Path] = {
    "deadcells": ROOT / "Modules/deadcells",
    "dave_the_diver": ROOT / "Modules/dave_the_diver",
    "hades": ROOT / "Modules/hades",
    "hades2": ROOT / "Modules/hades2",
    "reference_fixture": ROOT / "ContractFixtures/reference_module",
}

FORBIDDEN_TOP_LEVEL_KEYS = {
    "frontend",
    "buildRequirements",
    "app",
    "appResources",
    "commandContract",
    "nativeLibraries",
    "schemaVersion",
    "protocolVersion",
}


class PackManifestContractTests(unittest.TestCase):
    build_tool: Path
    _tmpdir: tempfile.TemporaryDirectory[str]

    @classmethod
    def setUpClass(cls) -> None:
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="mgt-pack-contract-")
        cls.build_tool = Path(cls._tmpdir.name) / "mgt-build-tool"
        subprocess.run(
            ["bash", str(ROOT / "Tools/BuildSupport/compile.sh"), str(cls.build_tool)],
            cwd=ROOT,
            check=True,
            capture_output=True,
            text=True,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def run_tool(self, *args: str | Path, check: bool = True) -> subprocess.CompletedProcess[str]:
        res = subprocess.run(
            [str(self.build_tool), *(str(a) for a in args)],
            cwd=ROOT,
            text=True,
            capture_output=True,
            check=False,
        )
        if check and res.returncode != 0:
            self.fail(f"Tool failed ({res.returncode}): {args}\nstdout:\n{res.stdout}\nstderr:\n{res.stderr}")
        return res

    def stage_pack_tree(self, game_id: str, module_dir: Path, pack_dir: Path) -> Path:
        pack_dir.mkdir(parents=True, exist_ok=True)
        manifest_path = module_dir / "module.json"
        raw = json.loads(manifest_path.read_text(encoding="utf-8"))

        worker_rel = f"worker/{game_id}-worker"
        worker_file = pack_dir / worker_rel
        worker_file.parent.mkdir(parents=True, exist_ok=True)
        worker_file.write_bytes(b"#!/bin/sh\nexit 0\n")
        worker_file.chmod(0o755)

        for resource in raw.get("appResources", []):
            raw_source = resource["source"]
            if raw_source.startswith("@supportedBuild/"):
                rel = raw_source[len("@supportedBuild/"):]
                src = module_dir / raw["supportedBuild"]["referenceDirectory"] / rel
            else:
                src = module_dir / raw_source
            dst = pack_dir / resource["destination"]
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)

        self.run_tool(
            "emit-pack-manifest",
            "--manifest",
            manifest_path,
            "--pack-dir",
            pack_dir,
            "--worker",
            worker_rel,
        )
        return pack_dir / "pack.json"

    def test_emit_and_verify_pack_for_all_modules(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-emit-all-") as td:
            base = Path(td)
            for game_id, module_dir in MODULE_DIRS.items():
                pack_dir = base / game_id
                pack_json_path = self.stage_pack_tree(game_id, module_dir, pack_dir)
                self.assertTrue(pack_json_path.is_file(), game_id)

                verified = self.run_tool("verify-pack", pack_dir)
                summary = json.loads(verified.stdout)
                self.assertEqual(summary["id"], game_id)
                self.assertEqual(summary["packSchemaVersion"], 1)

                pack = json.loads(pack_json_path.read_text(encoding="utf-8"))
                self.assertEqual(pack["packSchemaVersion"], 1, game_id)
                self.assertEqual(pack["id"], game_id, game_id)
                self.assertTrue(
                    FORBIDDEN_TOP_LEVEL_KEYS.isdisjoint(pack.keys()),
                    f"{game_id} leaked build keys: {FORBIDDEN_TOP_LEVEL_KEYS & set(pack.keys())}",
                )
                if "supportedBuild" in pack:
                    self.assertNotIn("referenceDirectory", pack["supportedBuild"], game_id)
                for row in pack["commands"]:
                    self.assertEqual(
                        set(row.keys()),
                        {
                            "name",
                            "timeoutSeconds",
                            "requiresTrustedTarget",
                            "requiresTargetOwnership",
                            "supportsOfflineIntent",
                        },
                        game_id,
                    )
                raw_commands = json.loads((module_dir / "commands.json").read_text(encoding="utf-8"))
                self.assertEqual(len(pack["commands"]), len(raw_commands), game_id)

    def test_verify_pack_refusals(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-verify-refuse-") as td:
            base = Path(td)
            canonical = base / "canonical"
            self.stage_pack_tree("reference_fixture", MODULE_DIRS["reference_fixture"], canonical)

            def clone_pack(name: str) -> Path:
                dst = base / name
                shutil.copytree(canonical, dst)
                return dst

            # 1. Tampered file hash (same size)
            tampered_hash = clone_pack("tampered_hash")
            cmd_path = tampered_hash / "commands.json"
            data = bytearray(cmd_path.read_bytes())
            data[-2] = ord(" ") if data[-2] != ord(" ") else ord("\n")
            cmd_path.write_bytes(bytes(data))
            res = self.run_tool("verify-pack", tampered_hash, check=False)
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)

            # 2. Modified file size
            tampered_size = clone_pack("tampered_size")
            (tampered_size / "commands.json").write_bytes((tampered_size / "commands.json").read_bytes() + b"\n")
            res = self.run_tool("verify-pack", tampered_size, check=False)
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)

            # 3. Missing declared file
            missing_file = clone_pack("missing_file")
            (missing_file / "SidebarIcon.icns").unlink()
            res = self.run_tool("verify-pack", missing_file, check=False)
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)

            # 4. Unlisted extra file
            extra_file = clone_pack("extra_file")
            (extra_file / "unlisted.txt").write_text("rogue", encoding="utf-8")
            res = self.run_tool("verify-pack", extra_file, check=False)
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)

            # 5. Symlink inside pack
            symlink_pack = clone_pack("symlink_pack")
            outside = base / "outside.txt"
            outside.write_text("outside", encoding="utf-8")
            os.symlink(outside, symlink_pack / "linked.txt")
            res = self.run_tool("verify-pack", symlink_pack, check=False)
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)

            # 6. Newer schema version (packSchemaVersion: 2 + unknown v2 field)
            v2_pack = clone_pack("v2_pack")
            manifest_obj = json.loads((v2_pack / "pack.json").read_text(encoding="utf-8"))
            manifest_obj["packSchemaVersion"] = 2
            manifest_obj["futurePolicy"] = {"enabled": True}
            (v2_pack / "pack.json").write_text(json.dumps(manifest_obj), encoding="utf-8")
            res = self.run_tool("verify-pack", v2_pack, check=False)
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)
            self.assertIn("packSchemaVersion", res.stderr)

            # 7. emit-pack-manifest refuses symlinked --pack-dir before writing inside target
            sym_target = base / "sym_target"
            shutil.copytree(canonical, sym_target)
            (sym_target / "pack.json").unlink()
            sym_pack_dir = base / "sym_pack_link"
            os.symlink(sym_target, sym_pack_dir)
            ref_manifest = MODULE_DIRS["reference_fixture"] / "module.json"
            res = self.run_tool(
                "emit-pack-manifest",
                "--manifest",
                ref_manifest,
                "--pack-dir",
                sym_pack_dir,
                "--worker",
                "worker/reference_fixture-worker",
                check=False,
            )
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)
            self.assertFalse((sym_target / "pack.json").exists())

            # 8. emit-pack-manifest refuses non-regular .DS_Store directories
            ds_dir_pack = clone_pack("ds_dir_pack")
            (ds_dir_pack / "pack.json").unlink()
            (ds_dir_pack / ".DS_Store").mkdir()
            res = self.run_tool(
                "emit-pack-manifest",
                "--manifest",
                ref_manifest,
                "--pack-dir",
                ds_dir_pack,
                "--worker",
                "worker/reference_fixture-worker",
                "--output",
                base / "outside-pack.json",
                check=False,
            )
            self.assertEqual(res.returncode, 2, res.stdout + res.stderr)

            # 9. emit-pack-manifest populates omitted saveManagement default fields from module.json
            defaults_dir = base / "defaults_module"
            shutil.copytree(MODULE_DIRS["reference_fixture"], defaults_dir)
            defaults_manifest = defaults_dir / "module.json"
            manifest_data = json.loads(defaults_manifest.read_text(encoding="utf-8"))
            manifest_data["saveManagement"] = {"roots": manifest_data["saveManagement"]["roots"]}
            defaults_manifest.write_text(json.dumps(manifest_data), encoding="utf-8")
            defaults_pack = base / "defaults_pack"
            self.stage_pack_tree("reference_fixture", defaults_dir, defaults_pack)
            emitted_defaults = json.loads((defaults_pack / "pack.json").read_text(encoding="utf-8"))
            self.assertEqual(emitted_defaults["saveManagement"]["hotBackup"], True)
            self.assertEqual(emitted_defaults["saveManagement"]["restorePolicy"], "hotPreferred")
            self.assertEqual(emitted_defaults["saveManagement"]["stagedRestore"], False)

    def test_host_capabilities_match_frontend_game_modules(self) -> None:
        for game_id, module_dir in MODULE_DIRS.items():
            manifest = json.loads((module_dir / "module.json").read_text(encoding="utf-8"))
            declared = manifest["hostCapabilities"]

            frontend_swift = "\n".join(
                p.read_text(encoding="utf-8") for p in sorted((module_dir / "frontend").rglob("*.swift"))
            )
            module_files = [
                p for p in sorted((module_dir / "frontend").glob("*.swift")) if "TrainerGameModule" in p.read_text()
            ]
            self.assertEqual(len(module_files), 1, game_id)
            module_text = module_files[0].read_text(encoding="utf-8")

            # recoversLostOutcomes: defaults to false unless declared true
            recover_match = re.search(r"static let recoversLostOutcomes\s*=\s*(true|false)", module_text)
            expected_recover = recover_match.group(1) == "true" if recover_match else False
            self.assertEqual(declared["recoversLostOutcomes"], expected_recover, game_id)

            # quitResetSettingsPaths: defaults to [] unless declared
            quit_match = re.search(r"static let quitResetSettingsPaths\s*=\s*\[([^\]]*)\]", module_text)
            if quit_match:
                expected_quit = [
                    item.replace("\\(descriptor.id)", game_id)
                    for item in re.findall(r'"([^"]+)"', quit_match.group(1))
                ]
            else:
                expected_quit = []
            self.assertEqual(declared["quitResetSettingsPaths"], expected_quit, game_id)

            # presentationKeyPrefix: string literal or Presentation.Key.prefix constant
            prefix_match = re.search(r'static let presentationKeyPrefix\s*=\s*"([^"]+)"', module_text)
            if prefix_match:
                expected_prefix = prefix_match.group(1)
            else:
                indirect = re.search(r"static let presentationKeyPrefix\s*=\s*([A-Za-z0-9_.]+)", module_text)
                self.assertIsNotNone(indirect, game_id)
                key_name = indirect.group(1).split(".")[-1]
                key_match = re.search(rf'static let {re.escape(key_name)}\s*=\s*"([^"]+)"', frontend_swift)
                self.assertIsNotNone(key_match, game_id)
                expected_prefix = key_match.group(1)
            self.assertEqual(declared["presentationKeyPrefix"], expected_prefix, game_id)

            # sidebarIconResource: declared in *Module.swift or Presentation config
            icon_match = re.search(r'sidebarIconResource:\s*"([^"]+)"', frontend_swift)
            expected_icon = icon_match.group(1) if icon_match else None
            self.assertEqual(declared.get("sidebarIconResource"), expected_icon, game_id)


if __name__ == "__main__":
    unittest.main(verbosity=2)
