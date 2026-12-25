# mgt-test: macos
"""End-to-end Core-only test building and loading a signed standalone pack outside any .app bundle."""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from build_support_fixture import compile_build_tool
from swift_fixture_layout import ROOT, SWIFT_CORE_MODULE, SwiftModule
from swiftpm_offline_fixture import build_offline_fixture


HARNESS_SWIFT = r'''
import AppKit
import Foundation
import TrainerCore

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

@MainActor
private func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

@main
struct CoreOnlyStandalonePackHarness {
    @MainActor
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 3 else {
            fail("Expected <valid-pack-dir> <tampered-pack-dir>")
        }
        let validPackURL = URL(fileURLWithPath: args[1], isDirectory: true)
        let tamperedPackURL = URL(fileURLWithPath: args[2], isDirectory: true)

        // 1. Tampered standalone pack must fail closed before launching any Worker.
        do {
            _ = try GamePackLocation.loadStandalonePack(at: tamperedPackURL)
            fail("Tampered standalone pack unexpectedly validated")
        } catch let error as GamePackValidationError {
            switch error {
            case .fileHashMismatch, .fileSizeMismatch:
                break
            default:
                fail("Unexpected validation error for tampered pack: \(error)")
            }
        }

        // 2. Valid standalone pack loads location, strings, presentation icon, descriptor, and commands.
        let location = try GamePackLocation.loadStandalonePack(at: validPackURL)
        let descriptor = try location.makeDescriptor()
        let admissionTable = try location.makeCommandAdmissionTable()
        guard descriptor.id == "reference_fixture", descriptor.swiftWorker,
              admissionTable.rule(for: "set_gold")?.requiresTrustedTarget == true else {
            fail("Unexpected descriptor from standalone pack: \(descriptor)")
        }

        let strings = TrainerModuleStringTable(packLocation: location)
        guard strings.string("referenceFixture.metric.gold", language: .en) == "Gold",
              strings.string("referenceFixture.metric.gold", language: .zhCN) == "金币" else {
            fail("Standalone pack string table did not resolve expected entries")
        }

        let presentation = TrainerGamePresentation(packLocation: location)
        guard presentation.sidebarIcon(displayScale: 1) != nil else {
            fail("Standalone pack sidebar icon failed to load via GamePackLocation")
        }

        // 3. Start TrainerBackendSession directly from packLocation with no .app bundle.
        let session = try TrainerBackendSession(packLocation: location)
        guard session.hasTargetOwnership else {
            fail("Standalone session did not acquire its manifest target")
        }
        let nonOwner = try TrainerBackendSession(packLocation: location)
        guard !nonOwner.hasTargetOwnership else {
            fail("Second standalone session acquired the same manifest target")
        }
        var occupiedFailure: BackendFailure?
        var occupiedDone: Bool?
        nonOwner.send("set_enabled", params: ["value": true], connected: false,
                      operation: "occupied", requiresTrustedTarget: false, requiresTargetOwnership: false,
                      failed: { occupiedFailure = $0 }, completion: { occupiedDone = $0 })
        guard occupiedDone == false, occupiedFailure?.code == "target_ownership_unavailable" else {
            fail("Raw shared API bypassed manifest target ownership")
        }

        var logs: [String] = []
        let staleDescriptor = GameModuleDescriptor(
            id: descriptor.id, displayName: descriptor.displayName,
            targetProcessName: "Wrong Target", targetBundleIdentifier: "com.example.wrong-target",
            expectedHostProtocolRange: descriptor.expectedHostProtocolRange,
            expectedModuleProtocolVersion: descriptor.requiredModuleProtocolVersion,
            swiftWorker: true, supportsSaveManagement: true
        )
        do {
            try session.start(descriptor: staleDescriptor, applyPayload: { _ in }, resetGameState: {}, log: { _ in })
            fail("Wrong target descriptor for the same game ID was accepted")
        } catch let error as GamePackValidationError {
            guard case .invalidField = error, !session.isStarted else {
                fail("Unexpected mismatched descriptor failure: \(error)")
            }
        }
        try session.start(
            descriptor: descriptor,
            applyPayload: { _ in },
            resetGameState: {},
            log: { logs.append($0) }
        )

        var statusDone: Bool?
        session.send(
            commandName: "status",
            connected: false,
            operation: "status",
            completion: { statusDone = $0 }
        )
        guard waitUntil(6.0, { statusDone != nil }), statusDone == true else {
            fail("status command failed: logs=\(logs)")
        }

        // Undeclared command must fail closed without reaching the Worker.
        var undeclaredStarted = false
        var undeclaredFailure: BackendFailure?
        var undeclaredDone: Bool?
        session.send(
            commandName: "undeclared_pack_command",
            connected: true,
            operation: "undeclared",
            started: { undeclaredStarted = true },
            failed: { undeclaredFailure = $0 },
            completion: { undeclaredDone = $0 }
        )
        guard undeclaredDone == false, !undeclaredStarted, undeclaredFailure?.code == "invalid_request" else {
            fail("Undeclared command was not refused fail-closed")
        }

        // A caller may not replace the active pack's admission table with stale
        // or weaker rules for the same command name.
        let staleTable = try TrainerCommandAdmissionTable(packCommands: [
            TrainerCommandRule(name: "set_gold", timeoutSeconds: 6, requiresTrustedTarget: false,
                               requiresTargetOwnership: false, supportsOfflineIntent: false)
        ])
        var staleStarted = false
        var staleFailure: BackendFailure?
        var staleDone: Bool?
        session.send(commandName: "set_gold", using: staleTable, connected: true,
                     params: ["value": 55], operation: "stale admission",
                     started: { staleStarted = true }, failed: { staleFailure = $0 },
                     completion: { staleDone = $0 })
        guard staleDone == false, !staleStarted, staleFailure?.code == "invalid_request" else {
            fail("Stale external admission table replaced the manifest's rules")
        }

        var connectDone: Bool?
        session.send(
            commandName: "connect",
            connected: true,
            operation: "connect",
            completion: { connectDone = $0 }
        )
        guard waitUntil(6.0, { connectDone != nil }), connectDone == true else {
            fail("connect failed: logs=\(logs)")
        }

        var goldReply: BackendReply?
        var goldDone: Bool?
        session.send(
            commandName: "set_gold",
            connected: true,
            params: ["value": 99],
            operation: "set_gold",
            reply: { goldReply = $0 },
            completion: { goldDone = $0 }
        )
        guard waitUntil(6.0, { goldDone != nil }), goldDone == true else {
            fail("set_gold failed: logs=\(logs)")
        }
        let observedGold = (goldReply?.result?["gold"] as? Int) ?? (goldReply?.state?["gold"] as? Int)
        guard observedGold == 99 else {
            fail("Expected gold == 99, got \(String(describing: goldReply?.result)) / \(String(describing: goldReply?.state))")
        }

        var editorReply: BackendReply?
        var editorDone: Bool?
        session.send(
            commandName: "save_editor_open",
            connected: true,
            params: ["source": ["rootId": "main", "relativePath": "Slot1.json"], "language": "zh-CN"],
            operation: "save_editor_open",
            reply: { editorReply = $0 },
            completion: { editorDone = $0 }
        )
        guard waitUntil(6.0, { editorDone != nil }), editorDone == true else {
            fail("save_editor_open failed: logs=\(logs)")
        }
        let domains = editorReply?.result?["domains"] as? [[String: Any]]
        guard domains?.first?["id"] as? String == "inventory",
              domains?.first?["title"] as? String == "物品栏" else {
            fail("Worker did not resolve pack localization for save_editor_open: \(String(describing: editorReply?.result))")
        }

        // A trusted command can't bypass the restart fence by using the raw
        // shared Host API's weaker legacy flags. Pack admission stays bound.
        session.requireTargetRestart()
        var fencedFailure: BackendFailure?
        var fencedDone: Bool?
        session.send("set_enabled", params: ["value": true], operation: "fenced", requiresTrustedTarget: false,
                     failed: { fencedFailure = $0 }, completion: { fencedDone = $0 })
        guard fencedDone == false, fencedFailure?.code == "backend_cancelled" else {
            fail("Raw shared API bypassed the manifest's target trust")
        }
        session.stop()
        _ = waitUntil(2.0) { !session.isStarted }
        print("core_only_standalone_pack_resolution_ok")
    }
}
'''


CORE_MODULE = SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)


class PackRootResolutionTests(unittest.TestCase):
    def test_core_opens_shows_and_drives_a_declared_pack(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-declared-pack-") as td:
            tmp = Path(td)
            build_tool = compile_build_tool(tmp / "mgt-build-tool")
            home = tmp / "home"
            modules = home / "Library/Application Support/MacGamingTrainer/Modules"
            pack = modules / "reference"

            def build(module: Path, output: Path) -> None:
                subprocess.run([str(build_tool), "build-pack", "--module-dir", str(module), "--output", str(output)],
                               cwd=ROOT, check=True, capture_output=True, text=True)

            # One deliberately defective reply comes from the real fixture
            # Worker, not a fabricated callback into the model.
            source = tmp / "reference_pack"
            shutil.copytree(ROOT / "ContractFixtures/reference_pack", source)
            worker = source / "worker/ReferencePackWorker.swift"
            original_worker = worker.read_text(encoding="utf-8")
            assignment = '            gold = try amount(request.params["value"])'
            self.assertEqual(original_worker.count(assignment), 1)
            instrumented = original_worker.replace(
                assignment, assignment + '\n            if gold == 9998 { return TypedWorkerReply(body: ["accepted": true], target: .independent) }'
            )
            # The ordinary pack remains minimal. This copy exercises the
            # declaration's supported editable-real path via a real receipt.
            instrumented = instrumented.replace("private var gifts: Int64 = 0", "private var gifts: Double = 0")
            instrumented = instrumented.replace('"gifts": .init(value: .integer(gifts))', '"gifts": .init(value: .real(gifts))')
            instrumented = instrumented.replace("        case .disableAll: enabled = false", """        case .setGifts:
            switch request.params["value"] {
            case .integer(let value): gifts = Double(value)
            case .real(let value): gifts = value
            default: throw WorkerFailure.invalid("value must be numeric")
            }
        case .disableAll: enabled = false""")
            worker.write_text(instrumented, encoding="utf-8")
            declared_workbench = source / "workbench.json"
            plan = json.loads(declared_workbench.read_bytes())
            gifts = plan["sections"][0]["groups"][0]["metrics"][1]
            self.assertEqual(gifts["id"], "gifts")
            gifts["edit"] = {"count": {"minimum": 0, "maximum": 9999, "whole": False},
                             "action": {"command": "set_gifts", "valueParam": "value"}}
            declared_workbench.write_text(json.dumps(plan), encoding="utf-8")
            commands = source / "commands.json"
            rows = json.loads(commands.read_bytes())
            rows.append({**next(row for row in rows if row["name"] == "set_gold"), "name": "set_gifts"})
            commands.write_text(json.dumps(rows), encoding="utf-8")
            build(source, pack)
            other = tmp / "other_pack"
            shutil.copytree(source, other)
            for file in [path for path in other.rglob("*") if path.is_file()]:
                file.write_text(file.read_text(encoding="utf-8").replace("reference_pack", "other_pack"), encoding="utf-8")
                file.rename(file.with_name(file.name.replace("reference_pack", "other_pack")))
            build(other, modules / "same-keys")
            shutil.copytree(pack, modules / "second-copy")
            shutil.copytree(pack, modules / "damaged")
            with (modules / "damaged/workbench.json").open("a") as declaration:
                declaration.write("\n")
            for folder, name, original, replacement in [
                ("invalid-workbench-version", "workbench.json", '"workbenchVersion": 1', '"workbenchVersion": 1e0'),
                ("invalid-locale-version", "reference_pack.en.json", '"schemaVersion": 1', '"schemaVersion": null'),
                ("duplicate-locale-key", "reference_pack.en.json", '"referencePack.gold": "Gold"',
                 r'"referencePack.gold": "Gold", "referencePack.\u0067old": "Wrong"'),
            ]:
                damaged = modules / folder
                shutil.copytree(pack, damaged)
                path = damaged / name
                payload = path.read_text(encoding="utf-8").replace(original, replacement, 1).encode("utf-8")
                self.assertNotEqual(payload, path.read_bytes())
                path.write_bytes(payload)
                manifest = damaged / "pack.json"
                plan = json.loads(manifest.read_bytes())
                record = next(file for file in plan["files"] if file["path"] == name)
                record.update(bytes=len(payload), sha256=hashlib.sha256(payload).hexdigest())
                manifest.write_text(json.dumps(plan), encoding="utf-8")
            harness = tmp / "DeclaredPackJourney"
            build_offline_fixture(
                "declared_pack_core_only",
                modules=[CORE_MODULE],
                support_flags=("-parse-as-library", "-swift-version", "5"),
                harness_sources=[ROOT / "tests/fixtures/swift/DeclaredPackJourney.swift",
                                 ROOT / "tests/fixtures/swift/NativeAccessibility.swift"],
                output=harness,
                swiftc=shutil.which("swiftc"),
                cwd=ROOT,
            )
            env = {**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home)}
            env.pop("MGT_MODULE_RESOURCES_ROOT", None)
            run = subprocess.run([str(harness)], cwd=tmp, env=env, text=True, capture_output=True, timeout=60)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("declared_pack_journey_ok", run.stdout)

    def test_build_and_load_standalone_reference_pack_in_core_only_host(self) -> None:
        if sys.platform != "darwin":
            self.skipTest("macOS-only standalone codesign and AppKit presentation check")

        swiftc = shutil.which("swiftc")
        if not swiftc:
            self.fail("swiftc required")

        with tempfile.TemporaryDirectory(prefix="mgt-f7-standalone-") as td:
            tmp = Path(td)
            build_tool = compile_build_tool(tmp / "mgt-build-tool")

            pack_dir = tmp / "packs/reference_fixture.pack"
            built = subprocess.run(
                [
                    str(build_tool),
                    "build-pack",
                    "--module-dir",
                    str(ROOT / "ContractFixtures/reference_module"),
                    "--output",
                    str(pack_dir),
                    "--compiler",
                    swiftc,
                ],
                cwd=ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            summary = json.loads(built.stdout)
            self.assertEqual(summary["id"], "reference_fixture")
            self.assertEqual(summary["packSchemaVersion"], 1)

            verified = subprocess.run(
                [str(build_tool), "verify-pack", str(pack_dir)],
                cwd=ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(json.loads(verified.stdout)["id"], "reference_fixture")

            worker = pack_dir / "worker/reference_fixture-worker"
            subprocess.run(
                ["codesign", "--verify", "--strict", "--all-architectures", str(worker)],
                check=True,
                capture_output=True,
                text=True,
            )
            display = subprocess.run(
                ["codesign", "--display", "--verbose=2", str(worker)],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn(
                "Identifier=com.gao.macgamingtrainer.reference-fixture.reference_fixture-worker",
                display.stderr,
            )

            # Stage a tampered copy to prove Core refuses it before starting any Worker.
            tampered_pack = tmp / "packs/tampered.pack"
            shutil.copytree(pack_dir, tampered_pack)
            (tampered_pack / "commands.json").write_bytes((tampered_pack / "commands.json").read_bytes() + b"\n")

            # Build a Core-only Swift host binary (zero game modules compiled in).
            harness_source = tmp / "CoreOnlyHarness.swift"
            harness_source.write_text(HARNESS_SWIFT, encoding="utf-8")
            harness_bin = tmp / "CoreOnlyHarness"
            build_offline_fixture(
                "pack_root_resolution_core_only",
                modules=[CORE_MODULE],
                support_flags=("-parse-as-library", "-swift-version", "5"),
                harness_sources=[harness_source],
                output=harness_bin,
                swiftc=swiftc,
                cwd=ROOT,
            )

            home = tmp / "isolated-home"
            save_dir = home / "ReferenceFixture/Saves"
            save_dir.mkdir(parents=True)
            (save_dir / "Slot1.json").write_text('{"formatVersion":1,"gold":99}\n', encoding="utf-8")

            env = os.environ.copy()
            env["HOME"] = str(home)
            env["CFFIXED_USER_HOME"] = str(home)
            env.pop("MGT_MODULE_RESOURCES_ROOT", None)

            run_proc = subprocess.run(
                [str(harness_bin), str(pack_dir), str(tampered_pack)],
                cwd=tmp,
                env=env,
                text=True,
                capture_output=True,
                timeout=30,
            )
            self.assertEqual(run_proc.returncode, 0, run_proc.stdout + run_proc.stderr)
            self.assertIn("core_only_standalone_pack_resolution_ok", run_proc.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
