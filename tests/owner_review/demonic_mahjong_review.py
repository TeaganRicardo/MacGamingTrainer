"""One-off actual signed planned Pack and native Core screenshot; not CI discovery."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from macos_fixture_policy import launch_fixture
from swift_fixture_layout import ROOT, SWIFT_CORE_MODULE, SwiftModule
from swiftpm_offline_fixture import build_offline_fixture

GAME = "demonic_mahjong"


def main(output: Path) -> None:
    assert sys.platform == "darwin"
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="mgt-planned-native-review-") as directory:
        base = Path(directory).resolve()
        home = base / "home"
        installed = home / "Library/Application Support/MacGamingTrainer/Modules"
        installed.mkdir(parents=True, mode=0o700)
        env = {**os.environ, "MGT_BUILD_ROOT": str(ROOT)}
        tool = subprocess.check_output(["bash", "Tools/BuildSupport/run.sh", "--tool-path"], cwd=ROOT, env=env, text=True).strip()
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        module = ROOT / "Modules" / GAME
        candidate = installed / f"{GAME}.pack"
        subprocess.run([tool, "build-pack", "--module-dir", module, "--output", candidate, "--sdk", sdk], cwd=ROOT, env=env, check=True)
        receipt = json.loads(subprocess.check_output([tool, "verify-pack", candidate, "--module-dir", module, "--probe-local-worker"], cwd=ROOT, env=env))
        assert receipt["id"] == GAME
        pack_digest = hashlib.sha256((candidate / "pack.json").read_bytes()).hexdigest()
        executable = base / "DemonicMahjongReview"
        fixtures = ROOT / "tests/fixtures/swift"
        build_offline_fixture("demonic_mahjong_owner_review",
            modules=[SwiftModule(SWIFT_CORE_MODULE, tuple(sorted((ROOT / "Sources/Core").rglob("*.swift"))), private=True)],
            support_flags=("-parse-as-library", "-swift-version", "5"),
            harness_sources=[Path(__file__).with_name("DemonicMahjongReview.swift"), fixtures / "InMemoryDefaults.swift",
                             fixtures / "NativeAccessibility.swift", ROOT / "Sources/ProductMigrations.swift"],
            output=executable, swiftc=shutil.which("swiftc"), cwd=ROOT)
        for language in ("en", "zh-CN"):
            shutil.copytree(ROOT / f"Resources/Localization/{language}.lproj", base / f"{language}.lproj")
        review_env = {**env, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(base)}
        for key in ("MGT_MODULE_RESOURCES_ROOT", "MGT_WORKER_LOCALIZATION_FILES", "MGT_SWIFTPM_MODULES"):
            review_env.pop(key, None)
        review_env["MGT_FIXTURE_PHASE_FILE"] = str(base / "phase")
        marker = "demonic_mahjong_native_review_ok"
        result = launch_fixture([str(executable), str(home), str(output)], journey="native.demonic_mahjong_owner_review",
            budgets={"native.demonic_mahjong_owner_review": 180.0}, native_completion=marker, phase_file=base / "phase",
            environ=review_env, cwd=base, env=review_env, text=True, capture_output=True)
        print(result.stdout, end="")
        if result.returncode or marker not in result.stdout.splitlines():
            raise RuntimeError(result.stderr)
        proof = json.loads((output / "native-review.json").read_bytes())
        expected = {"en", "zh-CN"}
        sections = set(proof["sections"])
        assert sections and not proof["connected"] and proof["status"] == "planned"
        for language in expected:
            localized = [x for x in proof["screenshots"] if x["language"] == language]
            assert {x["name"].split("-", 1)[1] for x in localized if x["kind"] == "section"} == sections
            assert any(x["kind"] == "tile" for x in localized)
        for image in proof["screenshots"]:
            payload = (output / image["file"]).read_bytes()
            assert payload.startswith(b"\x89PNG\r\n\x1a\n")
            image["sha256"] = hashlib.sha256(payload).hexdigest()
        manifest = candidate / "pack.json"
        assert hashlib.sha256(manifest.read_bytes()).hexdigest() == pack_digest
        archive = output / f"{GAME}-planned-review.pack.zip"
        sdk_version = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
        archive_receipt = json.loads(subprocess.check_output(
            [tool, "verify-pack", candidate, "--module-dir", module, "--archive", archive,
             "--linked-sdk", sdk_version, "--probe-local-worker"], cwd=ROOT, env=env))
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        assert archive_receipt["id"] == GAME and archive_receipt["sha256"] == digest
        assert archive_receipt["bytes"] == archive.stat().st_size and archive_receipt["verification"] == "local-macos"
        assert hashlib.sha256(manifest.read_bytes()).hexdigest() == pack_digest
        archive.with_name(archive.name + ".sha256").write_text(f"{digest}  {archive.name}\n")
        archive_receipt["archive"] = archive.name
        proof.update(reviewCommit=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
            plannedSourceTree=subprocess.check_output(["git", "rev-parse", "HEAD^1^{tree}"], cwd=ROOT, text=True).strip(),
            packManifestSHA256=pack_digest, signedPackVerification=receipt, signedPackArchive=archive_receipt)
        (output / "native-review.json").write_text(json.dumps(proof, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
