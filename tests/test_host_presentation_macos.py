# mgt-test: macos
"""Run isolated Host localization and diagnostic journeys from one Swift build."""


import json
import os
from pathlib import Path
import plistlib
import selectors
import shutil
import subprocess
import tempfile
import unittest
from build_support_fixture import compile_build_tool
from swiftpm_offline_fixture import build_offline_fixture

ROOT = Path(__file__).resolve().parents[1]
SWIFT = shutil.which("swiftc")
assert SWIFT, "swiftc is required for the macOS Host presentation tests"

ENTRYPOINT = """
@MainActor
@main
struct HostPresentationEntrypoint {
    static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--localization"] {
            LocalizationBehaviorTest.main()
        } else if CommandLine.arguments.dropFirst() == ["--held-hotkey"] {
            HostHotkeyHoldJourney.run()
        } else {
            try HostFeedbackDiagnosticsTest.main()
        }
    }
}
"""


def stage_localizations(directory):
    for language in ("zh-CN", "en"):
        target = directory / f"{language}.lproj"
        target.mkdir(parents=True)
        shutil.copy2(ROOT / f"Resources/Localization/{language}.lproj/Host.strings", target / "Host.strings")


def check_localization(executable):
    # No `check=True`. The harness runs the binary and re-raises
    # CalledProcessError when it fails, and that exception's message is only
    # `died with <Signals.SIGTRAP: 5>` -- the diagnostic the child actually
    # printed is captured and then thrown away. So a genuine assertion failure
    # and a genuine crash became indistinguishable from outside, and the gate had
    # to fall back on the bare signal to recognise a Swift catch at all. The
    # signal is not evidence: a force-unwrap nil produces exactly the same one.
    # Asserting on the captured output instead keeps the reason, which is what
    # lets the classifier tell an assertion from a crash.
    result = subprocess.run([str(executable), "--localization"], text=True, capture_output=True)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "host_localization_behavior_ok" in result.stdout

    print("host_localization_runtime_behavior_ok")


def check_feedback(executable, temp):
    def export_identity(stdout):
        assert "host_feedback_diagnostics_ok" in stdout
        return json.loads(next(line.removeprefix("appIdentity: ") for line in stdout.splitlines()
                               if line.startswith("appIdentity: ")))

    def check_export(binary):
        result = subprocess.run([str(binary)], cwd=temp, text=True, capture_output=True)
        assert result.returncode == 0, result.stdout + result.stderr
        return export_identity(result.stdout)

    unstamped = check_export(executable)
    assert unstamped["sourceRevision"] == unstamped["sourceState"] == "unknown"
    assert unstamped["productSelection"] == "unknown" and unstamped["moduleIDs"] == []

    build_tool = compile_build_tool(temp / "build-tool")
    # Use the actual packaging CLI to stamp two same-version bundles, then
    # move and run the Core diagnostics harness from each, outside the checkout.
    source = temp / "private-build-source"
    source.mkdir()
    def git(*args):
        return subprocess.check_output(["git", "-C", str(source), *args], text=True).strip()

    git("init", "-q")
    (source / "fixture").write_text("tracked content")
    git("add", "fixture")
    git("-c", "user.name=private-build-user", "-c", "user.email=fixture@example.invalid",
        "-c", "commit.gpgsign=false", "commit", "-qm", "fixture")
    sha = git("rev-parse", "HEAD")
    manifest = temp / "selection.json"
    module_ids = ["fixture_alpha", "fixture_beta"]
    manifest.write_text(json.dumps({"id": "all", "moduleIDs": module_ids}))
    asset = temp / "assets.plist"
    asset.write_bytes(plistlib.dumps({"NSAccentColorName": "AccentColor"}))

    def build_export(origin, state):
        staging = temp / f"stage-{state}.app"
        contents = staging / "Contents"
        resources = contents / "Resources"
        resources.mkdir(parents=True)
        macos = contents / "MacOS"
        macos.mkdir()
        app_binary = macos / "MacGamingTrainer"
        shutil.copy2(executable, app_binary)
        for language in ("zh-CN", "en"):
            shutil.copytree(temp / f"{language}.lproj", resources / f"{language}.lproj")
        info = contents / "Info.plist"
        shutil.copy2(ROOT / "Info.plist", info)
        env = dict(os.environ, GITHUB_ACTIONS="true" if origin == "ci" else "false",
                   GITHUB_SHA="f" * 40)
        subprocess.run([build_tool, "patch-info-plist", str(info),
                        "com.example.trainer.fixture", "Trainer Fixture", "26.0", "0", str(asset), "arm64",
                        "--source-root", str(source), "--selection-manifest", str(manifest)],
                       env=env, check=True)
        fields = plistlib.loads(info.read_bytes())
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(staging)],
                       check=True, capture_output=True)
        signing = subprocess.check_output(["codesign", "--display", "--verbose=4", str(staging)],
                                          text=True, stderr=subprocess.STDOUT)
        cdhash = next(line.removeprefix("CDHash=") for line in signing.splitlines() if line.startswith("CDHash="))
        moved = temp / f"relocated 外部 {state}.app"
        staging.rename(moved)
        identity = check_export(moved / app_binary.relative_to(staging))
        assert identity == fields["MGTBuildIdentity"] | {
            "version": fields["CFBundleShortVersionString"], "build": fields["CFBundleVersion"],
            "codeDirectoryHash": cdhash,
        }
        assert (identity["sourceRevision"], identity["origin"], identity["sourceState"]) == (sha, origin, state)
        assert identity["productSelection"] == "all" and identity["moduleIDs"] == module_ids
        assert "private-build" not in json.dumps(identity)
        return identity, moved

    clean, clean_app = build_export("ci", "clean")
    (source / "fixture").write_text("dirty content")
    dirty, dirty_app = build_export("local", "dirty")
    for key in ("version", "build", "sourceRevision"):
        assert clean[key] == dirty[key]
    assert clean["codeDirectoryHash"] != dirty["codeDirectoryHash"]

    # Changing a sealed bundle while the old process is idle must not give
    # its first manifest or diagnostic export the replacement's identity.
    installed = temp / "Installed.app"
    clean_app.rename(installed)
    retired = temp / "Retired.app"
    binary = installed / "Contents/MacOS/MacGamingTrainer"
    with subprocess.Popen([str(binary), "--wait-before-build-identity"], cwd=temp, text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as old:
        try:
            with selectors.DefaultSelector() as ready:
                ready.register(old.stdout, selectors.EVENT_READ)
                assert ready.select(timeout=10) and old.stdout.readline() == "ready\n"
            installed.rename(retired)
            dirty_app.rename(installed)
            shutil.rmtree(retired)
            stdout, stderr = old.communicate("continue\n", timeout=25)
            assert old.returncode == 0, stdout + stderr
            expired = export_identity(stdout)
            unknown = {key: "unknown" for key in clean if key != "moduleIDs"} | {"moduleIDs": []}
            assert expired in (clean, unknown), (expired, clean, dirty)
            print("replaced-host-first-query:", expired["sourceState"])
        finally:
            if old.poll() is None:
                old.kill()
    assert check_export(binary) == dirty


def check_held_hotkey(executable):
    result = subprocess.run([str(executable), "--held-hotkey"], text=True, capture_output=True, timeout=15)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "host_registered_speed_hold_receipts_ok" in result.stdout, result.stdout
    print("host_registered_speed_hold_receipts_ok")


def main():
    with tempfile.TemporaryDirectory(prefix="mgt-host-presentation-") as temporary:
        root = Path(temporary)
        localization_root = root / "localization"
        feedback_root = root / "feedback"
        stage_localizations(localization_root)
        stage_localizations(feedback_root)
        entrypoint = root / "HostPresentationEntrypoint.swift"
        entrypoint.write_text(ENTRYPOINT, encoding="utf-8")
        executable = localization_root / "host-presentation"
        fixtures = ROOT / "tests/fixtures/swift"
        build_offline_fixture(
            "host_presentation",
            harness_sources=[fixtures / "InMemoryDefaults.swift",
                             fixtures / "HostLocalizationBehaviorJourney.swift",
                             fixtures / "HostFeedbackDiagnosticsJourney.swift",
                             fixtures / "HostHotkeyHoldJourney.swift",
                             entrypoint],
            diagnostic_fixture=ROOT / "tests/fixtures/numeric_editor_contract/MetricCardCalls.swift",
            output=executable,
            swiftc=SWIFT,
            cwd=ROOT,
        )
        feedback_executable = feedback_root / executable.name
        shutil.copy2(executable, feedback_executable)
        journeys = unittest.TestSuite([
            unittest.FunctionTestCase(lambda: check_localization(executable), description="Host localization"),
            unittest.FunctionTestCase(lambda: check_feedback(feedback_executable, feedback_root),
                                      description="Host feedback and diagnostics"),
            unittest.FunctionTestCase(lambda: check_held_hotkey(executable), description="Registered speed hold and receipts"),
        ])
        if not unittest.TextTestRunner(verbosity=2).run(journeys).wasSuccessful():
            raise SystemExit(1)


if __name__ == "__main__":
    main()
