"""The delivered ZIP passes only if a fresh extraction of it verifies."""

MGT_PLATFORM = "macos"

import contextlib
import io
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from shlex import quote
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

import module_support
import package_app
import product_support
from startup_bytecode import compile_startup
import verify_module_build
from clean_signing_metadata import clean_signing_metadata
from reference_module_project import MODULE_ID, create_project


def sign(app):
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(app)], check=True, capture_output=True)


def normalize_packaged_modes(app):
    """Set the modes build.sh sets after staging, whatever the umask.

    stage_runtime copies with `cp -p`, so staged files keep the checkout's
    modes. Under the self-hosted runner's umask 077 the checkout and every file
    this fixture writes are 0600, and verify_module_build requires 0644 for
    packaged module files. build.sh normalizes Backend, Modules and Info.plist
    to 0644 before signing; do the same here so the fixture App is the one the
    build would produce on any runner.
    """
    resources = app / "Contents/Resources"
    for directory in (resources / "Backend", resources / "Modules"):
        if directory.is_dir():
            for item in directory.rglob("*"):
                if item.is_file() and not item.is_symlink():
                    item.chmod(0o644)
    (app / "Contents/Info.plist").chmod(0o644)


def staged_app(project, dist, selection):
    """Stage a small App with an optional Reference Python adapter."""
    app = dist / f"{selection.app.display_name}.app"
    resources = app / "Contents/Resources"
    package_app.stage_runtime(selection.normalized(), project, resources)
    (resources / "ACTIVE_GAME_ID").write_text(f"{selection.selection_id}\n", encoding="utf-8")
    for module in selection.modules:
        for library in module.native_libraries:
            native = resources / "Modules" / module.id / "native" / library.filename
            native.parent.mkdir(parents=True, exist_ok=True)
            native.write_bytes(b"fixture library")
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
    normalize_packaged_modes(app)
    if not selection.python_ids:
        return app
    python = resources / "Python"
    python.mkdir()
    package_app.write_python_runtime_metadata(
        project / "Tools/python_runtime.json", python / "runtime.json", selection.architectures
    )
    for architecture in selection.architectures:
        interpreter = python / architecture / "bin/python3"
        interpreter.parent.mkdir(parents=True)
        # The fixture has no bundled CPython. Forward the extracted worker's exact argv.
        interpreter.write_text(f'#!/bin/sh\nexec {quote(sys.executable)} "$@"\n', encoding="utf-8")
        interpreter.chmod(0o755)
    compile_startup(resources, [Path("Modules") / MODULE_ID / "backend/adapter.py"])
    return app


def verify_delivery(dist, archive, delivered_app=None, *, linked_sdk=None, probe=False):
    """Run the workflow command; delivered_app stands in for a ZIP that differs from dist."""
    write = verify_module_build.write_archive
    stderr = io.StringIO()
    with patch.object(verify_module_build, "write_archive", side_effect=lambda app, path: write(delivered_app or app, path)), (
        contextlib.redirect_stderr(stderr)
    ), contextlib.redirect_stdout(io.StringIO()):
        args = [MODULE_ID, "--dist-dir", str(dist), "--archive", str(archive)]
        if probe:
            args.append("--probe-local-workers")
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


def test_delivered_archive_rejects_bad_content_and_signatures():
    with tempfile.TemporaryDirectory(prefix="mgt-delivered-archive-") as temporary, patch.object(
        verify_module_build, "_verify_shipped_runtime"
    ), patch.object(verify_module_build, "_verify_native_library_architectures"):
        root = Path(temporary)
        project = root / "project"
        create_project(project)
        orig_roots = (module_support.ROOT, product_support.ROOT, verify_module_build.ROOT)
        module_support.ROOT = project
        product_support.ROOT = project
        verify_module_build.ROOT = project
        try:
            selection = product_support.load_selection(MODULE_ID)
            dist = root / "dist"
            app = staged_app(project, dist, selection)
            clean_signing_metadata(app, dist)
            sign(app)
            prior = root / "delivered.zip"
            prior.write_bytes(b"previous")
            prior.chmod(0o600)
            with patch.object(verify_module_build, "WorkerSession", wraps=verify_module_build.WorkerSession) as session:
                result = verify_delivery(dist, prior)
                assert result == (0, ""), result
                assert stat.S_IMODE(prior.stat().st_mode) == 0o600
                session.assert_not_called()
                result = verify_delivery(dist, root / "probed.zip", probe=True)
                assert result == (0, ""), result
                session.assert_called_once()
                (argv,) = session.call_args.args
                resources = argv[0].parents[3]
                assert not resources.is_relative_to(dist.resolve())
                assert argv == [
                    resources / "Python" / selection.architectures[0] / "bin/python3", "-I", "-B", "-u",
                    resources / "Backend/core/server.py", "--game", MODULE_ID,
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

            module = selection.modules[0]
            backend_file = (
                verify_module_build._packaged_backend(module, Path("Contents/Resources/Modules") / module.id)
                / sorted(module.backend_files)[0]
            )
            interpreter = Path("Contents/Resources/Python") / selection.architectures[0] / "bin/python3"
            defects = (
                ("missing", lambda copy: (copy / backend_file).unlink(), True, "missing: ["),
                ("corrupt", lambda copy: (copy / backend_file).write_bytes(b"# corrupt\n"), True, "packaged backend file differs from source"),
                (
                    "signature",
                    lambda copy: (copy / interpreter).write_text("#!/bin/sh\nexit 1\n", encoding="utf-8"),
                    False,
                    "failed strict signature verification",
                ),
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

            sdk_path = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            sdk_version = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
            executable = app / "Contents/MacOS" / selection.app.executable
            compile_executable(executable, selection, sdk_path, selection.minimum_macos)
            sign(app)
            result = verify_delivery(dist, root / "sdk-ok.zip", linked_sdk=sdk_version)
            assert result == (0, ""), result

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


if __name__ == "__main__":
    test_delivered_archive_rejects_bad_content_and_signatures()
    print("delivered_archive_ok")
