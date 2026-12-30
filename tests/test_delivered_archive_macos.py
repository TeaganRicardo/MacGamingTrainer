# mgt-test: macos
"""The delivered ZIP passes only if a fresh extraction of it verifies."""


import argparse
import hashlib
import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

from build_support_fixture import compile_build_tool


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
    assert prepared.returncode == 0, (prepared.stdout, prepared.stderr)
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
    verify_core_archive(root, build_tool, source, native_zip)


def verify_core_archive(root, build_tool, source, native_zip):
    """Reuse the producer's exact accepted ZIP, not a second Core build."""
    assert not (source / "Modules").exists()
    assert not (source / "ContractFixtures").exists()
    expected_digest = hashlib.sha256(native_zip.read_bytes()).hexdigest()
    dist = root / "archive-extraction"
    env = dict(os.environ, MGT_BUILD_ROOT=str(source), MGT_BUILD_TOOL=str(build_tool),
               MGT_BUILD_OUTPUT_DIR=str(dist), PYTHONDONTWRITEBYTECODE="1")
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
    product_info = plistlib.loads((contents / "Info.plist").read_bytes())
    source_info = plistlib.loads((source / "Info.plist").read_bytes())
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        assert product_info[key] == source_info[key]
    identity = product_info["MGTBuildIdentity"]
    assert identity["productSelection"] == "core-only" and identity["moduleIDs"] == []
    if (source / ".git").exists():
        revision = subprocess.check_output(["git", "rev-parse", "--verify", "HEAD"], cwd=source, text=True).strip()
        assert identity["sourceRevision"] == revision and identity["sourceState"] == "clean"

    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-version"], text=True).strip()
    # No --manifest: the native tool must resolve the packaged core-only
    # identity directly. Verify a fresh extraction, signature, no game binding
    # symbols and the zero-Worker inventory; no App or game is launched.
    assert native_zip.is_file()  # the candidate entry point ran this same native verification
    prior_zip = root / "core-only-prior.zip"
    shutil.copyfile(native_zip, prior_zip)
    # Use the actual signed Core distribution and demand a fresh extraction.
    # A bad linked SDK or damaged signature cannot replace a prior good ZIP.
    prior_zip.chmod(0o600)
    prior = prior_zip.read_bytes()

    def refuses(directory, linked_sdk, reason):
        refused = subprocess.run([build_tool, "verify-module-build", "core-only",
                                  "--dist-dir", str(directory), "--archive", str(prior_zip),
                                  "--linked-sdk", linked_sdk, "--require-python-free", "--require-lldb-free",
                                  "--verify-host-selection", "--probe-local-swift-workers"],
                                 cwd=source, env=env, capture_output=True, text=True)
        assert refused.returncode == 2 and reason in refused.stderr, refused.stderr
        assert prior_zip.read_bytes() == prior and stat.S_IMODE(prior_zip.stat().st_mode) == 0o600

    refuses(dist, "1.0", "Linked SDK/minimum mismatch")
    damaged = root / "damaged-core"
    copy = damaged / app.name
    shutil.copytree(app, copy, symlinks=True)
    info = copy / "Contents/Info.plist"
    data = plistlib.loads(info.read_bytes())
    data["FixtureSignatureTamper"] = True
    info.write_bytes(plistlib.dumps(data))
    refuses(damaged, sdk, "codesign")

    # The directory-only entry point must enforce the same sealed Core App
    # and per-slice entitlement policy even when it never writes a ZIP.
    def check_native(directory, reason=None, *, archive=False):
        command = [build_tool, "verify-module-build", "core-only", "--dist-dir", str(directory)]
        if archive:
            command.extend(["--archive", str(prior_zip)])
        result = subprocess.run(command, cwd=source, env=env, capture_output=True, text=True)
        if reason is None:
            assert result.returncode == 0, result.stderr
        else:
            assert result.returncode == 2 and reason in result.stderr, (result.stdout, result.stderr)
            if archive:
                assert prior_zip.read_bytes() == prior and stat.S_IMODE(prior_zip.stat().st_mode) == 0o600

    check_native(dist)
    # An empty directory can disappear without breaking the signature. Require
    # the explicit zero-Worker inventory in both the App and a fresh extraction.
    missing = root / "missing-helpers-core"
    shutil.copytree(app, missing / app.name, symlinks=True)
    (missing / app.name / "Contents/Helpers").rmdir()
    for archive in (False, True):
        check_native(missing, "Helpers", archive=archive)
    check_native(damaged, "codesign")
    entitlements = root / "extra.plist"
    entitlements.write_bytes(plistlib.dumps({"com.example.fixture": True}))
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", "--entitlements",
                    str(entitlements), str(copy)], check=True)
    check_native(damaged, "must not have entitlements")
    assert hashlib.sha256(native_zip.read_bytes()).hexdigest() == expected_digest
    print("core_only_build_and_archive_ok")


def verify_build_identity(root, build_tool):
    source = root / "source"
    source.mkdir()
    selection = root / "selection.json"
    selection.write_text(json.dumps({"id": "core-only", "moduleIDs": []}))
    asset = root / "asset.plist"
    asset.write_bytes(plistlib.dumps({"NSAccentColorName": "Fixture"}))
    info = root / "Info.plist"
    shutil.copy2(ROOT / "Info.plist", info)

    def identity(checkout):
        subprocess.run([build_tool, "patch-info-plist", info, "org.example.fixture", "Fixture",
                        "26.0", "0", asset, "arm64", "--source-root", checkout,
                        "--selection-manifest", selection], check=True)
        return plistlib.loads(info.read_bytes())["MGTBuildIdentity"]

    def git(*args):
        return subprocess.check_output(["git", "-C", source, *args], text=True).strip()

    unknown = identity(source)
    assert unknown["sourceRevision"] == unknown["sourceState"] == unknown["origin"] == "unknown"
    git("init", "-q")
    tracked = source / "tracked"
    tracked.write_text("one")
    git("add", "tracked")
    git("-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
        "-c", "commit.gpgsign=false", "commit", "-qm", "fixture")
    clean = identity(source)
    assert clean["sourceRevision"] == git("rev-parse", "HEAD")
    assert clean["sourceState"] == "clean" and clean["moduleIDs"] == []
    nested = source / "nested"
    nested.mkdir()
    assert identity(nested) == unknown
    tracked.write_text("two")
    assert identity(source) == {**clean, "sourceState": "dirty"}
    git("add", "tracked")
    assert identity(source)["sourceState"] == "dirty"
    git("restore", "--source=HEAD", "--staged", "--worktree", "tracked")
    (source / "untracked").write_text("two")
    assert identity(source)["sourceState"] == "dirty"


def test_delivered_archive_rejects_bad_content_and_signatures():
    with tempfile.TemporaryDirectory(prefix="mgt-delivered-archive-") as temporary:
        root = Path(temporary)
        build_tool = compile_build_tool(root / "build-tool")
        fixtures = root / "identity"
        fixtures.mkdir()
        verify_build_identity(fixtures, build_tool)
        verify_real_core_only_build(root, build_tool)


def test_native_library_source_inventory():
    """Use disposable C files to compare the checked-out, exported and fixture builds."""
    from build_module_native import build_libraries

    clang = subprocess.check_output(["xcrun", "--find", "clang"], text=True).strip()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    with tempfile.TemporaryDirectory(prefix="mgt-native-inputs-") as temporary:
        root = Path(temporary).resolve() / "another checkout"
        root.mkdir()
        tool = compile_build_tool(root / "build-tool")
        module = root / "module"
        native = module / "native"
        native.mkdir(parents=True)
        source, header = native / "sample.c", native / "sample.h"
        source.write_text('#include "sample.h"\nint sample(void) { return RESULT; }\n')
        header.write_text("#define RESULT 5\n")
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
        subprocess.run(["git", "add", "module"], cwd=root, check=True)
        stage, output = root / "stage", root / "output"
        stage.mkdir()
        manifest = root / "module.json"
        library = "libSample.dylib"
        settings = dict(clang=clang, sdk=sdk, architectures=["arm64"], minimum_macos="14.0")
        env = dict(os.environ, MGT_BUILD_ROOT=str(root))

        def build(src="native/sample.c", *, fixture=False, rejection=None):
            (output / library).unlink(missing_ok=True)
            record = {"nativeLibraries": [{"source": src, "filename": library}]}
            if fixture:
                try:
                    build_libraries(record, module, stage, output_dir=output, **settings)
                except subprocess.CalledProcessError as error:
                    if not rejection or error.returncode != 2:
                        raise
                    assert not (output / library).exists()
                    return
                assert not rejection, "Fixture accepted an input rejected by the product"
            else:
                manifest.write_text(json.dumps(record))
                result = subprocess.run(
                    [tool, "build-native", manifest, module, stage, "--output-dir", output,
                     "--clang", clang, "--sdk", sdk, "--minimum-macos", "14.0", "--architectures", "arm64"],
                    capture_output=True, text=True, env=env,
                )
                if rejection:
                    assert result.returncode == 2 and rejection in result.stderr, result
                    assert not (output / library).exists()
                    return
                assert result.returncode == 0, result.stderr
            return (output / library).read_bytes()

        original = build()
        assert build(fixture=True) == original, "Fixture and product disagree for the same inputs"
        (native / "scratch.h").write_text("/* not part of the build */\n")
        assert build() == original, "An untracked header changed the library identity"
        assert build(fixture=True) == original, "Fixture counted a file outside the module index"
        (native / "untracked.c").write_text("int sample(void) { return 2; }\n")
        build("native/untracked.c", rejection="untracked native source")
        build("native/untracked.c", fixture=True, rejection="untracked native source")
        (native / "untracked.c").unlink()
        # Excluding an untracked file from the digest alone is insufficient.
        # A quoted include can still pick it up beside the tracked source.
        subprocess.run(["git", "rm", "-q", "--cached", "--force", "module/native/sample.h"], cwd=root, check=True)
        build(rejection="sample.h")
        build(fixture=True, rejection="sample.h")
        subprocess.run(["git", "add", "module/native/sample.h"], cwd=root, check=True)
        # The product graph supports transitive includes, sibling paths,
        # spaces and include files without a .h suffix.
        (module / "shared").mkdir()
        forwarded = module / "shared/result value.inc"
        forwarded.write_text("#define RESULT 5\n")
        header.write_text('#include "../shared/result value.inc"\n')
        build(rejection="result value.inc")
        subprocess.run(["git", "add", "module/shared"], cwd=root, check=True)
        custom = build()
        assert custom == build(fixture=True)
        forwarded.write_text("#define RESULT 5\n// changed metadata\n")
        assert build() != custom, "Transitive inputs must participate in the identity"
        # An include from a sibling module also participates in the CI graph.
        sibling = root / "other.h"
        sibling.write_text("#define RESULT 5\n")
        subprocess.run(["git", "add", "other.h"], cwd=root, check=True)
        header.write_text('#include "../../other.h"\n')
        assert build() == build(fixture=True)
        header.write_text("#define RESULT 5\n// new metadata\n")
        assert build() != original, "A tracked header-only change must invalidate the native identity"
        header.rename(root / "real.h")
        header.symlink_to(root / "real.h")
        build(rejection="non-symlink")
        header.unlink()
        (root / "real.h").rename(header)
        (native / "scratch.h").unlink()
        native.rename(module / "c")
        subprocess.run(["git", "add", "-A", "module"], cwd=root, check=True)
        header = module / "c" / "sample.h"
        header.write_text('#include "../shared/result value.inc"\n')
        tracked = build("c/sample.c")
        module = module.rename(root.parent / "exported module")
        env["MGT_BUILD_ROOT"] = str(module)
        exported = build("c/sample.c")
        assert tracked == exported == build("c/sample.c", fixture=True)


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
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--standalone-export", action="store_true", help="Build the explicit no-Git source export")
    mode.add_argument("--archive", type=Path, help="Use the current Core producer's exact archive")
    parser.add_argument("--build-tool", type=Path)
    args = parser.parse_args()
    if bool(args.archive) != bool(args.build_tool):
        parser.error("--archive needs its producer's --build-tool")
    if args.archive:
        with tempfile.TemporaryDirectory(prefix="mgt-delivered-archive-") as temporary:
            verify_core_archive(Path(temporary), args.build_tool.resolve(strict=True), ROOT,
                                args.archive.resolve(strict=True))
    elif args.standalone_export:
        test_delivered_archive_rejects_bad_content_and_signatures()
    else:
        test_native_library_source_inventory()
        test_unchanged_game_libraries_keep_their_identity()
    print("delivered_archive_ok")
