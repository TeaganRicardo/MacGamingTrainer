#!/usr/bin/env python3
"""Compare the reference fixture SwiftPM and direct Worker build graphs."""
from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools"))
from native_build_tool import native_run  # noqa: E402


def generated(root, target, scratch):
    root, target = root.resolve(), target.resolve()
    binding = scratch / "direct-binding.swift"
    paths = json.loads(native_run(root, "prepare-worker-inputs", root, "--module-dir", target.parent, binding).stdout)
    aliases = """
import TrainerBackendCore
typealias BackendFiles = TrainerBackendCore.BackendFiles
typealias BackendStorageError = TrainerBackendCore.BackendStorageError
typealias TrainerJSON = TrainerBackendCore.TrainerJSON
typealias LosslessJSONScalars = TrainerBackendCore.LosslessJSONScalars
typealias BackendDiagnostic = TrainerBackendCore.BackendDiagnostic
typealias TrainerTargetExecutable = TrainerBackendCore.TrainerTargetExecutable
typealias SteamBundleInstall = TrainerBackendCore.SteamBundleInstall
typealias LuaLiteral = TrainerBackendCore.LuaLiteral
typealias AtomicFilePublication = TrainerBackendCore.AtomicFilePublication
#if canImport(Darwin)
typealias BackendLogTail<Event: Sendable> = TrainerBackendCore.BackendLogTail<Event>
#endif
#if canImport(MachO)
typealias RegularFileIdentity = TrainerBackendCore.RegularFileIdentity
typealias ExecutableUUIDProof = TrainerBackendCore.ExecutableUUIDProof
#endif
"""
    excluded = {root / path.resolve(strict=True).relative_to(ROOT)
                for path in (ROOT / "Plugins/TrainerBackendCore").glob("*.swift")}
    expected = {"WorkerBinding.swift": binding.read_bytes() + aliases.encode()}
    for value in paths:
        source = Path(value)
        if source.is_relative_to(root / "Sources") and source not in excluded:
            assert source.name not in expected, source
            expected[source.name] = source.read_bytes()
    return expected


def main():
    with tempfile.TemporaryDirectory(prefix="native-bindings-") as directory:
        scratch = Path(directory)
        binary = scratch / "BindingGenerator"
        subprocess.run([
            "swiftc", "-package-name", "MacGamingTrainer", *sorted((ROOT / "Tools/BindingGenerator").glob("*.swift")),
            ROOT / "Tools/BuildSupport/Manifest.swift", ROOT / "Tools/BuildSupport/ModuleManifestContract.swift",
            ROOT / "Tools/BuildSupport/MetadataJSON.swift", ROOT / "Tools/BuildSupport/TrainerJSON.swift",
            ROOT / "Tools/BuildSupport/SupportedBuild.swift", ROOT / "Tools/BuildSupport/BuildManifest.swift",
            "-o", binary,
        ], check=True)
        refused = subprocess.run([binary, ROOT, scratch / "catalog", "TrainerApp", ROOT / "Sources"],
                                 capture_output=True, text=True)
        assert refused.returncode != 0 and not (scratch / "catalog").exists(), refused
        graph = json.loads(subprocess.check_output(["swift", "package", "--package-path", ROOT, "dump-package"], text=True))
        storage = next(target for target in graph["targets"] if target["name"] == "TrainerBackendCore")
        app = next(target for target in graph["targets"] if target["name"] == "TrainerApp")
        assert not app.get("pluginUsages")
        assert not storage.get("pluginUsages")
        assert storage["path"] == "Plugins/TrainerBackendCore"
        assert not storage.get("sources"), "SDK source membership is discovered from its checked-in links"
        assert len(list((ROOT / storage["path"]).glob("*.swift"))) == 7
        target = ROOT / "ContractFixtures/reference_module/worker"
        output = scratch / "reference"
        command = [str(binary), str(ROOT), str(output), "ReferenceFixtureWorker", str(target)]
        subprocess.run(command, check=True)
        expected = generated(ROOT, target, scratch)
        actual = {p.name: p.read_bytes() for p in output.glob("*.swift")}
        assert actual == expected
        mtimes = {p.name: p.stat().st_mtime_ns for p in output.glob("*.swift")}
        (output / "Stale.swift").write_text("obsolete")
        subprocess.run(command, check=True)
        assert not (output / "Stale.swift").exists()
        assert {p.name: p.stat().st_mtime_ns for p in output.glob("*.swift")} == mtimes
        total = len(actual)

        # Source export discovery and actual numeric metadata, not checked-in output text.
        exported = scratch / "export"
        exported.mkdir()
        for relative in ["Sources/Core", "Sources/Backend", "ContractFixtures/reference_module"]:
            src, dst = ROOT / relative, exported / relative
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(src, dst)
        module = exported / "ContractFixtures/reference_module"
        output = scratch / "mutated"
        metadata = module / "commands.json"
        original = json.loads(metadata.read_text())
        assert any(row.get("controls") for row in original)
        def run(expect_success=True):
            result = subprocess.run([binary, exported, output, "ReferenceFixtureWorker", module / "worker"], capture_output=True, text=True)
            assert (result.returncode == 0) == expect_success, result.stderr
            return result.stderr
        run()
        expected = generated(exported, module / "worker", scratch)
        assert (output / "WorkerBinding.swift").read_bytes() == expected["WorkerBinding.swift"]
        # A source export can contain directories whose names end in .swift
        # and generated scratch files. Only production source files belong in
        # the plugin's output list, including real sources inside the former.
        backend = exported / "Sources/Backend"
        nested = backend / "Fixture.swift" / "NestedFixture.swift"
        cached = backend / "__pycache__" / "Transient.swift"
        for source in (nested, cached):
            source.parent.mkdir()
            source.write_text(f"enum {source.stem} {{}}\n")
        run()
        assert {p.name for p in output.glob("*.swift")} == set(expected) | {nested.name}
        assert (output / nested.name).read_bytes() == nested.read_bytes()
        # A second file with a storage basename is a collision, even though
        # the canonical copy belongs to the separate storage module.
        collision = nested.with_name("BackendFiles.swift")
        collision.write_text("enum OtherStorage {}\n")
        assert "Duplicate Swift worker filename: BackendFiles.swift" in run(False)
        collision.unlink()
        for mutation in ["timeout", "step", "missing_label", "pair"]:
            rows = json.loads(json.dumps(original))
            if mutation == "timeout":
                rows[0]["timeoutSeconds"] = 0
            else:
                value = next(c for r in rows for c in r.get("controls", []) if c["kind"] == "value")
                if mutation == "step":
                    value["numeric"]["step"] = -1
                elif mutation == "missing_label":
                    value["labelKey"] = "does.not.exist"
                else:
                    value["numeric"]["toggleId"] = "doesNotExist"
            metadata.write_text(json.dumps(rows))
            direct = native_run(exported, "prepare-worker-inputs", exported, "--module-dir", module,
                                scratch / "direct-binding.swift", check=False)
            assert direct.returncode == 2, (mutation, direct.stderr)
            run(False)
        metadata.write_text(json.dumps(original))
        rows = json.loads(json.dumps(original))
        rows[0]["timeoutSeconds"] = 12.5
        metadata.write_text(json.dumps(rows))
        run()
        expected = generated(exported, module / "worker", scratch)
        assert (output / "WorkerBinding.swift").read_bytes() == expected["WorkerBinding.swift"]

        # The last of repeated keys is effective, including escaped keys in
        # manifests, command metadata, and localization tables.
        declaration = module / "module.json"
        raw = json.loads(declaration.read_bytes())
        declaration.write_text(r'{"appResourc\u0065s": [], ' + json.dumps(raw)[1:])
        metadata.write_text(json.dumps(rows).replace('"timeoutSeconds": 12.5',
                                                     '"timeoutSeconds": 0, "timeoutSeconds": 12.5', 1))
        locale = next(asset["source"] for asset in raw["appResources"]
                      if asset["destination"].endswith(".en.json"))
        locale_path = module / locale
        locale_path.write_text('{"entries": {}, ' + locale_path.read_text().lstrip()[1:])
        run()
        expected = generated(exported, module / "worker", scratch)
        assert (output / "WorkerBinding.swift").read_bytes() == expected["WorkerBinding.swift"]

        # In a checkout the index selects names, but the working tree owns the bytes.
        subprocess.run(["git", "init", "-q", exported], check=True)
        subprocess.run(["git", "-C", exported, "add", "-f", "Sources/Backend"], check=True)
        extra = backend / "NewInput.swift"
        extra.write_text("enum Before {}\n")
        run()
        assert not (output / extra.name).exists()
        subprocess.run(["git", "-C", exported, "add", "-f", extra], check=True)
        extra.write_text("enum After {}\n")
        run()
        assert (output / extra.name).read_bytes() == extra.read_bytes()
        assert not (output / cached.name).exists()
        print(f"PASS: Reference fixture generation, {total} byte-identical files; checkout/export/mutation/stale/unchanged-output checks")


if __name__ == "__main__":
    main()
