# mgt-test: macos
"""The delivered ZIP passes only if a fresh extraction of it verifies."""


import contextlib
import hashlib
import io
import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

import module_support
import product_support
import verify_module_build
from build_support_fixture import compile_build_tool
from reference_module_project import MODULE_ID, create_swift_project


def sign(app):
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(app)], check=True, capture_output=True)


def staged_app(project, dist, selection, sdk_path, build_tool):
    """Stage a small App with the real Reference Swift worker."""
    shutil.copy2(ROOT / "app.json", project / "app.json")
    env = dict(os.environ, SDKROOT=sdk_path, MGT_BUILD_ROOT=str(project))

    def packaging(*arguments):
        command = [build_tool, *arguments]
        return subprocess.run(command, cwd=project, env=env, check=True, stdout=subprocess.PIPE).stdout

    plan = project / "delivered-selection.json"
    plan.write_bytes(packaging("product-selection", MODULE_ID))
    app = dist / f"{selection.app.display_name}.app"
    resources = app / "Contents/Resources"
    packaging("stage-runtime", plan, project, resources)
    (resources / "ACTIVE_GAME_ID").write_text(f"{selection.selection_id}\n", encoding="utf-8")
    for module in selection.modules:
        for library in module.native_libraries:
            native = resources / "Modules" / module.id / "native" / library.filename
            native.parent.mkdir(parents=True, exist_ok=True)
            native.write_bytes(b"fixture library")
    # build.sh sets these modes after staging. Without this the result depends on the
    # checkout's umask: a restrictive umask can leave source files at 0600.
    for name in ("Backend", "Modules"):
        for path in (resources / name).rglob("*"):
            if path.is_file():
                path.chmod(0o644)
    executable = app / "Contents/MacOS" / selection.app.executable
    executable.parent.mkdir()
    shutil.copyfile("/usr/bin/true", executable)
    executable.chmod(0o755)
    (app / "Contents/Info.plist").write_bytes(
        plistlib.dumps(
            {
                "CFBundleIdentifier": selection.app.bundle_identifier,
                "CFBundleName": selection.app.display_name,
                "CFBundleDisplayName": selection.app.display_name,
                "CFBundleExecutable": selection.app.executable,
            }
        )
    )
    swiftc = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
    packaging("build-swift-workers", plan, app / "Contents", swiftc)
    packaging("sign-swift-workers", plan, app / "Contents")
    packaging("clean-signing-metadata", app, "--staging-root", dist)
    return app


def verify_delivery(dist, archive, delivered_app=None, *, linked_sdk=None, probe=False):
    """Run the workflow command; delivered_app stands in for a ZIP that differs from dist."""
    write = verify_module_build.write_archive
    stderr = io.StringIO()
    with patch.object(verify_module_build, "write_archive", side_effect=lambda app, path: write(delivered_app or app, path)), (
        contextlib.redirect_stderr(stderr)
    ), contextlib.redirect_stdout(io.StringIO()):
        args = [MODULE_ID, "--dist-dir", str(dist), "--archive", str(archive),
                "--require-python-free", "--require-lldb-free"]
        if probe:
            args.append("--probe-local-swift-workers")
        if linked_sdk is not None:
            args += ["--linked-sdk", linked_sdk]
        status = verify_module_build.main(args)
    return status, stderr.getvalue()


def compile_executable(executable, selection, sdk_path, minimum):
    slices = []
    for architecture in selection.architectures:
        target = executable.with_name(architecture)
        subprocess.run(
            ["xcrun", "clang", "-isysroot", sdk_path, "-target", f"{architecture}-apple-macosx{minimum}",
             "-x", "c", "-", "-o", str(target)],
            input="int main(void) { return 0; }\n", text=True, check=True, capture_output=True,
        )
        slices.append(target)
    subprocess.run(["xcrun", "lipo", "-create", *map(str, slices), "-output", str(executable)],
                   check=True, capture_output=True)
    for target in slices:
        target.unlink()


def verify_real_core_only_build(root, build_tool):
    """Build the actual empty Host once; do not discover or compile any game."""
    source, dist = root / "core-source", root / "core-dist"
    source.mkdir()
    # Standalone exported Core: retain product metadata (which names games),
    # but deliberately provide neither Modules nor ContractFixtures.
    for name in ("Sources", "Tools", "Native", "Resources"):
        shutil.copytree(ROOT / name, source / name, symlinks=True,
                        ignore=shutil.ignore_patterns("__pycache__", ".DS_Store"))
    for name in ("app.json", "Info.plist", "build.sh", "AppIcon.icns"):
        shutil.copy2(ROOT / name, source / name)
    env = dict(os.environ, MGT_BUILD_ROOT=str(source), MGT_BUILD_TOOL=str(build_tool),
               MGT_BUILD_OUTPUT_DIR=str(dist),
               PYTHONDONTWRITEBYTECODE="1")
    candidates = root / "core-candidates"
    prepared = subprocess.run(["bash", "Tools/prepare_release_artifact.sh", "core", str(candidates)],
                              cwd=source, env=env, capture_output=True, text=True)
    assert prepared.returncode == 0, prepared.stdout + prepared.stderr
    receipt_line = next(line for line in prepared.stdout.splitlines() if line.startswith("MGT_ARTIFACT_RESULT "))
    print(receipt_line)
    receipt = json.loads(receipt_line.removeprefix("MGT_ARTIFACT_RESULT "))
    native_zip = Path(receipt["archive"])
    assert receipt["kind"] == "core" and receipt["verification"] == "local-macos"
    product = plistlib.loads((source / "Info.plist").read_bytes())
    assert receipt["version"] == product["CFBundleShortVersionString"] and receipt["build"] == product["CFBundleVersion"]
    assert receipt["bytes"] == native_zip.stat().st_size
    assert receipt["sha256"] == hashlib.sha256(native_zip.read_bytes()).hexdigest()
    subprocess.run(["shasum", "-a", "256", "-c", native_zip.name + ".sha256"], cwd=candidates, check=True)
    subprocess.run(["ditto", "-x", "-k", str(native_zip), str(dist)], check=True)
    plan = json.loads(subprocess.check_output([build_tool, "product-selection", ":core"], cwd=source, env=env))
    assert plan["id"] == "core-only" and plan["moduleIDs"] == plan["swiftWorkerIDs"] == plan["modules"] == []
    app = dist / f'{plan["app"]["displayName"]}.app'
    contents, resources = app / "Contents", app / "Contents/Resources"
    assert (contents / "MacOS" / plan["app"]["executable"]).is_file()
    assert (resources / "ACTIVE_GAME_ID").read_text().strip() == "core-only"
    assert json.loads((resources / "GAME_MODULES.json").read_text()) == []
    for empty in (resources / "Modules", contents / "Helpers"):
        assert empty.is_dir() and not empty.is_symlink() and not list(empty.iterdir()), empty
    assert not (resources / "Backend").exists()
    identity = plistlib.loads((contents / "Info.plist").read_bytes())["MGTBuildIdentity"]
    assert identity["productSelection"] == "core-only" and identity["moduleIDs"] == []

    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
    args = ["core-only", "--dist-dir", str(dist), "--linked-sdk", sdk, "--require-python-free", "--require-lldb-free",
            "--verify-host-selection", "--probe-local-swift-workers"]
    # No --manifest: the native tool must resolve the packaged core-only
    # identity directly. Verify a fresh extraction, signature, no game binding
    # symbols and the zero-Worker inventory; no App or game is launched.
    assert native_zip.is_file()  # the candidate entry point ran this same native verification
    python_zip = root / "core-only-python.zip"
    subprocess.run([sys.executable, source / "Tools/verify_module_build.py", *args, "--archive", str(python_zip)],
                   cwd=source, env=env, check=True)
    assert python_zip.is_file()
    print("core_only_build_and_archive_ok")


def test_delivered_archive_rejects_bad_content_and_signatures():
    with tempfile.TemporaryDirectory(prefix="mgt-delivered-archive-") as temporary, patch.object(
        verify_module_build, "_verify_shipped_runtime"
    ), patch.object(verify_module_build, "_verify_native_library_architectures"):
        root = Path(temporary)
        project = root / "project"
        create_swift_project(project)
        orig_roots = (module_support.ROOT, product_support.ROOT, verify_module_build.ROOT)
        module_support.ROOT = project
        product_support.ROOT = project
        verify_module_build.ROOT = project
        try:
            selection = product_support.load_selection(MODULE_ID)
            dist = root / "dist"
            sdk_path = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            build_tool = compile_build_tool(root / "build-tool")
            app = staged_app(project, dist, selection, sdk_path, build_tool)
            sign(app)
            prior = root / "delivered.zip"
            prior.write_bytes(b"previous")
            prior.chmod(0o600)
            with patch.object(verify_module_build, "WorkerSession", wraps=verify_module_build.WorkerSession) as session:
                outcome = verify_delivery(dist, prior)
                assert outcome == (0, ""), outcome
                assert stat.S_IMODE(prior.stat().st_mode) == 0o600
                session.assert_not_called()
                outcome = verify_delivery(dist, root / "probed.zip", probe=True)
                assert outcome == (0, ""), outcome
                session.assert_called_once()
                (argv,) = session.call_args.args
                resources = argv[1].parents[2]
                assert not resources.is_relative_to(dist.resolve())
                assert argv == [
                    resources.parent / f"Helpers/{MODULE_ID}-worker",
                    resources / "Modules" / MODULE_ID / "module.json",
                    "--game", MODULE_ID,
                ]
                assert session.call_args.kwargs["manifest"] == resources / "Modules" / MODULE_ID / "module.json"
                assert not session.call_args.kwargs["home"].exists()

            original_send = verify_module_build.WorkerSession.send

            def wrong_identity(worker, request):
                assert request["command"] == "hello"
                receipt = original_send(worker, request)
                receipt["result"]["game"]["id"] = "wrong-module"
                return receipt

            with patch.object(verify_module_build.WorkerSession, "send", wrong_identity):
                status, diagnostic = verify_delivery(dist, root / "bad-hello.zip", probe=True)
                assert status == 2 and "hello did not identify" in diagnostic, diagnostic

            app_resource = Path("Contents/Resources/Modules") / MODULE_ID / "commands.json"

            def alter_signed_plist(copy):
                info = copy / "Contents/Info.plist"
                data = plistlib.loads(info.read_bytes())
                data["FixtureSignatureTamper"] = True
                info.write_bytes(plistlib.dumps(data))

            defects = (
                ("missing", lambda copy: (copy / app_resource).unlink(), True, "missing: ["),
                ("corrupt", lambda copy: (copy / app_resource).write_bytes(b"{}"), True,
                 "Declared module app resource is missing or differs from source"),
                ("signature", alter_signed_plist, False, "failed strict signature verification"),
            )
            prior_bytes = prior.read_bytes()
            for name, damage, resign, reason in defects:
                delivered = root / name / app.name
                shutil.copytree(app, delivered, symlinks=True)
                damage(delivered)
                if resign:
                    sign(delivered)
                archive = prior if name == "signature" else root / f"{name}.zip"
                with patch.object(verify_module_build, "WorkerSession") as session:
                    status, diagnostic = verify_delivery(dist, archive, delivered, probe=True)
                    session.assert_not_called()
                assert status == 2 and reason in diagnostic, (name, status, diagnostic)
                if archive == prior:
                    assert archive.read_bytes() == prior_bytes
                    assert stat.S_IMODE(archive.stat().st_mode) == 0o600
                else:
                    assert not archive.exists()

            sdk_version = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
            executable = app / "Contents/MacOS" / selection.app.executable
            compile_executable(executable, selection, sdk_path, selection.minimum_macos)
            sign(app)
            outcome = verify_delivery(dist, root / "sdk-ok.zip", linked_sdk=sdk_version)
            assert outcome == (0, ""), outcome

            # Another validly signed App may still have incorrect Mach-O metadata.
            # Patch the compiled fixture to the linked-SDK regression (SDK equals deployment target).
            wrong = executable.with_name("wrong-sdk")
            subprocess.run(
                ["xcrun", "vtool", "-set-build-version", "macos", selection.minimum_macos, selection.minimum_macos,
                 "-replace", "-output", str(wrong), str(executable)],
                check=True, capture_output=True,
            )
            wrong.replace(executable)
            sign(app)
            status, diagnostic = verify_delivery(dist, root / "wrong-sdk.zip", linked_sdk=sdk_version)
            assert status == 2 and f"linked SDK is {selection.minimum_macos}" in diagnostic, diagnostic

            higher_minimum = f"{int(selection.minimum_macos.split('.')[0]) + 1}.0"
            compile_executable(executable, selection, sdk_path, higher_minimum)
            sign(app)
            status, diagnostic = verify_delivery(dist, root / "wrong-minimum.zip", linked_sdk=sdk_version)
            assert status == 2 and f"minimum macOS is {higher_minimum}" in diagnostic, diagnostic
        finally:
            module_support.ROOT, product_support.ROOT, verify_module_build.ROOT = orig_roots
        verify_real_core_only_build(root, build_tool)


def test_unchanged_game_libraries_keep_their_identity():
    """A running game refuses a Worker whose library differs, so only a code change may alter one."""
    sdk_path = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    clang = subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
    with tempfile.TemporaryDirectory(prefix="mgt-native-identity-") as temporary:
        root = Path(temporary)
        build_tool = compile_build_tool(root / "build-tool")
        native = root / "module/native"
        native.mkdir(parents=True)
        for name in ("mailbox", "query"):
            (native / f"{name}.c").write_text(f"int {name}(void) {{ return 1; }}\n", encoding="utf-8")
        manifest = root / "module.json"
        manifest.write_text(json.dumps({
            "nativeLibraries": [{"source": f"native/{name}.c", "filename": f"{name}.dylib"} for name in ("mailbox", "query")],
            "buildRequirements": {"processTimeWarp": True},
            "supportedBuild": {"architecture": "arm64"},
        }), encoding="utf-8")

        def build(name):
            stage, output = root / name / "stage", root / name / "output"
            stage.mkdir(parents=True)
            helper = output / "core/libMGTTimeWarp.dylib"
            options = ["--clang", clang, "--sdk", sdk_path, "--minimum-macos", "14.0", "--architectures", "arm64"]
            for source, extra in (
                (ROOT / "Native/ProcessTimeWarp", ["--process-time-warp", "--output-dir", helper.parent]),
                (native.parent, ["--output-dir", output / "game", "--process-time-warp-helper", helper]),
            ):
                subprocess.run([build_tool, "build-native", manifest, source, stage, *extra, *options],
                               cwd=ROOT, check=True, capture_output=True)
            return {path.name: path.read_bytes() for path in output.rglob("*.dylib")}

        first = build("first")
        assert len(first) == 3 and build("another-folder") == first
        # Reconnecting checks only the mailbox library, so it must also change with the other one.
        (native / "query.c").write_text("int query(void) { return 2; }\n", encoding="utf-8")
        changed = build("changed")
        assert changed["mailbox.dylib"] != first["mailbox.dylib"]
        assert changed["libMGTTimeWarp.dylib"] == first["libMGTTimeWarp.dylib"]


if __name__ == "__main__":
    test_unchanged_game_libraries_keep_their_identity()
    test_delivered_archive_rejects_bad_content_and_signatures()
    print("delivered_archive_ok")
