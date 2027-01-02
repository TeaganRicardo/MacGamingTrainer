# mgt-test: both
"""Contract tests for BuildSupport pack.json emission, verification, and hostCapabilities parity."""

from __future__ import annotations

import hashlib
import json
import os
import plistlib
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from build_support_fixture import compile_build_tool

# Fixed contract representatives. Real producers verify their own signed files;
# the current-tree declaration scan below never creates a staged Pack.
MODULE_DIRS = {
    "reference_fixture": ROOT / "ContractFixtures/reference_module",
    "reference_pack": ROOT / "ContractFixtures/reference_pack",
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


def native_resource_paths(raw: dict) -> list[str]:
    paths = ["native/" + lib["filename"] for lib in raw.get("nativeLibraries", [])]
    if raw.get("buildRequirements", {}).get("processTimeWarp"):
        paths += ["native/libMGTTimeWarp.dylib", "native/LICENSE.fishhook"]
    return paths


class PackManifestContractTests(unittest.TestCase):
    build_tool: Path
    _tmpdir: tempfile.TemporaryDirectory[str]

    @classmethod
    def setUpClass(cls) -> None:
        cls._tmpdir = tempfile.TemporaryDirectory(prefix="mgt-pack-contract-")
        cls.build_tool = compile_build_tool(Path(cls._tmpdir.name) / "mgt-build-tool")

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmpdir.cleanup()

    def test_independent_publication_uses_one_verified_artifact(self) -> None:
        # Real local Git/tag history and native publication. ZIP inputs are
        # metadata fixtures; the Mac archive journeys own native signatures.
        # Publication must consume these pre-existing exact bytes, not build.
        with tempfile.TemporaryDirectory(prefix="mgt-independent-publisher-") as temporary:
            base = Path(temporary).resolve()
            repo, origin, output = base / "source", base / "origin.git", base / "out"
            alias = base / "output-alias"
            alias.symlink_to(base, target_is_directory=True)
            requested_output = alias / "out"
            repo.mkdir(); output.mkdir()
            subprocess.run(["git", "init", "--bare", "-q", origin], check=True)

            def git(*args: str) -> str:
                return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()

            git("init", "-q")
            git("config", "user.name", "Fixture")
            git("config", "user.email", "fixture@example.invalid")
            git("remote", "add", "origin", str(origin))
            app = json.loads((ROOT / "app.json").read_bytes())
            app["modules"] = []
            (repo / "app.json").write_text(json.dumps(app))
            info = plistlib.loads((ROOT / "Info.plist").read_bytes())
            info.update(CFBundleShortVersionString="1.2.3", CFBundleVersion="1")
            (repo / "Info.plist").write_bytes(plistlib.dumps(info))
            reference = json.loads((MODULE_DIRS["reference_pack"] / "module.json").read_bytes())
            for game, version in [("alpha", "1.9.0"), ("beta", "99.0.0"), ("gamma", "1.0.0"), ("delta", "1.0.0")]:
                module = repo / "Modules" / game
                module.mkdir(parents=True)
                raw = {**reference, "id": game, "displayName": game.title(), "packVersion": version}
                raw.pop("frontend", None)
                raw["buildRequirements"] = {**raw["buildRequirements"], "minimumMacOS": "26.1", "architectures": ["arm64"]}
                (module / "module.json").write_text(json.dumps(raw))
            pin = repo / "tests/fixtures/core_compatibility/release.json"
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps({"id": "core", "version": "1.2.3", "build": "4", "tag": "v1.2.3+b4"}))
            tool_dir = repo / "Tools"
            tool_dir.mkdir()
            (tool_dir / "prepare_release_artifact.sh").write_text(
                '#!/bin/bash\necho "Unexpected rebuild" >&2\nexit 7\n')
            git("add", ".")
            git("commit", "-qm", "published", "--no-gpg-sign")
            previous_revision = git("rev-parse", "HEAD")
            for tag in ["v1.2.3", "pack-alpha-v1.9.0", "pack-beta-v99.0.0"]:
                git("tag", tag)
            info["CFBundleVersion"] = "2"
            (repo / "Info.plist").write_bytes(plistlib.dumps(info))
            alpha = repo / "Modules/alpha/module.json"
            raw = json.loads(alpha.read_bytes())
            raw["packVersion"] = "1.10.0"
            raw["supportedBuild"] = {"bundleVersion": "1234", "steamBuildID": "5678"}
            alpha.write_text(json.dumps(raw))
            git("add", ".")
            git("commit", "-qm", "candidate", "--no-gpg-sign")
            revision = git("rev-parse", "HEAD")
            short = git("rev-parse", "--short=8", "HEAD")
            git("push", "-q", "origin", "HEAD:main", "--tags")

            binary_dir = base / "bin"
            binary_dir.mkdir()
            gh = binary_dir / "gh"
            gh.write_text('#!/bin/bash\nexec "$FIXTURE_PYTHON" "$FIXTURE_GH" "$@"\n')
            gh.chmod(0o755)
            intercept = binary_dir / "git"
            # Only URL reports and simulated tag races need the fixture. Let
            # every other invocation run Git without starting an interpreter.
            intercept.write_text("""#!/bin/bash
verb=$1
if [[ "$verb" == -C ]]; then verb=$3; fi
if [[ "$verb" == remote || ( "$verb" == push && "$FIXTURE_MODE" == claim-* ) ]]; then
    exec "$FIXTURE_PYTHON" "$FIXTURE_INTERCEPT" "$@"
fi
exec "$FIXTURE_REAL_GIT" "$@"
""")
            intercept.chmod(0o755)
            git_intercept = base / "git.py"
            git_intercept.write_text("""import os, pathlib, sys
args = sys.argv[1:]
git = os.environ["FIXTURE_REAL_GIT"]
mode = os.environ.get("FIXTURE_MODE")
if "remote" in args and "get-url" in args:
    push = "--push" in args
    count_file = pathlib.Path(os.environ["FIXTURE_COUNT"])
    count = int(count_file.read_text()) + 1
    count_file.write_text(str(count))
    expected = "https://github.com/Fixture/Repository" if push else "https://github.com/fixture/repository.git"
    if mode == "wrong-origin" and not push or mode == "wrong-push" and push:
        print("https://github.com/other/repository.git")
    elif mode == "multiple-push" and push:
        print(expected + "\\nhttps://github.com/other/repository.git")
    elif mode == "changed-origin" and count > 2:
        print("https://github.com/other/repository.git")
    else:
        print(expected)
    sys.exit(0)
if mode in ("claim-other", "claim-same") and "push" in args and ":refs/tags/" in args[-1]:
    import subprocess
    revision, ref = args[-1].split(":", 1)
    if mode == "claim-other":
        revision = os.environ["FIXTURE_PREVIOUS"]
    subprocess.run([git, "--git-dir", os.environ["FIXTURE_ORIGIN"], "update-ref", ref, revision], check=True)
os.execv(git, [git, *args])
""")
            journal, count = base / "journal.jsonl", base / "origin-count"
            public = base / "releases"
            public.mkdir()
            latest_file = public / "latest"
            latest_file.write_text("v1.2.3")
            pretend_gh = base / "gh.py"
            pretend_gh.write_text("""import hashlib, json, os, pathlib, shutil, sys
command, action, tag, *args = sys.argv[1:]
assert command == "release"
root = pathlib.Path(os.environ["FIXTURE_PUBLIC"])
release = root / tag
mode = os.environ.get("FIXTURE_MODE")
if action == "create":
    archive, checksum = map(pathlib.Path, args[:2])
    with open(os.environ["FIXTURE_JOURNAL"], "a") as log:
        log.write(json.dumps(["gh", *sys.argv[1:], hashlib.sha256(archive.read_bytes()).hexdigest()]) + "\\n")
    release.mkdir() # never replace an existing release
    (release / "draft").touch()
    shutil.copy2(archive, release / archive.name)
    if mode == "upload-failed": sys.exit(7) # partial upload; draft not public
    shutil.copy2(checksum, release / checksum.name)
    (release / "draft").unlink()
    if "--latest=true" in args: (root / "latest").write_text(tag)
    if mode == "upload-response-lost": sys.exit(7) # publication occurred, response lost
elif action == "upload":
    assert (release / "draft").is_file() and "--clobber" not in args
    for name in args:
        path = pathlib.Path(name)
        destination = release / path.name
        assert not destination.exists()
        shutil.copy2(path, destination)
elif action == "edit":
    assert args == ["--draft=false", "--latest=false"]
    (release / "draft").unlink()
else: raise AssertionError(sys.argv)
""")
            env = {**os.environ, "MGT_BUILD_ROOT": str(repo),
                   "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REF": "refs/heads/main",
                   "GITHUB_SHA": revision, "GITHUB_REPOSITORY": "fixture/repository", "GITHUB_SERVER_URL": "https://github.com", "GH_HOST": "other.example",
                   "PATH": str(binary_dir) + os.pathsep + os.environ["PATH"],
                   "FIXTURE_PYTHON": sys.executable, "FIXTURE_GH": str(pretend_gh), "FIXTURE_JOURNAL": str(journal),
                   "FIXTURE_REAL_GIT": shutil.which("git"), "FIXTURE_INTERCEPT": str(git_intercept), "FIXTURE_PUBLIC": str(public),
                   "FIXTURE_ORIGIN": str(origin), "FIXTURE_PREVIOUS": previous_revision, "FIXTURE_COUNT": str(count), "LC_ALL": "C"}

            def fixture(target, mode=""):
                game = "core" if target == ["core"] else target[1]
                if game == "core":
                    name = f"MacGamingTrainer-Core-1.2.3-b2-{short}.zip"
                else:
                    raw = json.loads((repo / "Modules" / game / "module.json").read_bytes())
                    version = raw["packVersion"]
                    name = f"MacGamingTrainer-{game}-{version}-{short}.zip"
                archive = output / name
                archive.unlink(missing_ok=True)
                with zipfile.ZipFile(archive, "w") as zipped:
                    if game == "core":
                        identity = dict(sourceRevision=revision, sourceState="clean", origin="ci",
                                        productSelection="core-only", moduleIDs=[])
                        metadata = dict(CFBundleShortVersionString="1.2.3", CFBundleVersion="2",
                                        CFBundleIdentifier=app["app"]["bundleIdentifier"],
                                        LSMinimumSystemVersion=app["minimumMacOS"], LSArchitecturePriority=app["architectures"],
                                        MGTBuildIdentity=identity)
                        if mode == "core-wrong-version": metadata["CFBundleShortVersionString"] = "9.0.0"
                        if mode == "core-wrong-build": metadata["CFBundleVersion"] = "99"
                        if mode == "core-wrong-revision": identity["sourceRevision"] = previous_revision
                        if mode == "core-dirty": identity["sourceState"] = "dirty"
                        if mode == "core-local": identity["origin"] = "local"
                        if mode == "core-bundled": identity["productSelection"] = "all"
                        if mode == "core-modules": identity["moduleIDs"] = ["alpha"]
                        contents = app["app"]["displayName"] + ".app/Contents/"
                        zipped.writestr(contents + "Info.plist", plistlib.dumps(metadata))
                        zipped.writestr(contents + "Resources/GAME_MODULES.json", json.dumps(["alpha"] if mode == "core-inventory" else []))
                    else:
                        manifest = dict(packSchemaVersion=1, id="beta" if mode == "sibling" else game,
                            displayName=raw["displayName"], packVersion="99.0.0" if mode == "pack-wrong-version" else version,
                            moduleProtocolVersion=99 if mode == "pack-wrong-protocol" else raw["protocolVersion"],
                            hostProtocolRange=dict(minimum=6, maximum=6), requiredCoreCapabilities=["file_channel_v1", "workbench_v1"],
                            worker=dict(path=f"worker/{game}-worker", architectures=["x86_64"] if mode == "pack-wrong-arch" else ["arm64"],
                                        sha256="0" * 64, signingIdentifier="com.example.fixture"),
                            targetApplication=raw["targetApplication"],
                            capabilities=dict(recoversLostOutcomes=False, quitResetSettingsPaths=[], presentationKeyPrefix="fixture.", workbench="workbench.json"),
                            commands=[], resources=[], files=[])
                        zipped.writestr(f"{game}.pack/pack.json", json.dumps(manifest))
                digest = hashlib.sha256(archive.read_bytes()).hexdigest()
                checksum = archive.with_name(name + ".sha256")
                checksum.write_text(("0" * 64 if mode == "checksum" else digest) + "  " + name + "\n")
                if mode == "changed": archive.write_bytes(archive.read_bytes() + b"!")
                if mode == "archive-symlink":
                    original = output / "symlink-target.zip"
                    original.unlink(missing_ok=True)
                    archive.rename(original)
                    archive.symlink_to(original)
                return str(requested_output / name), "f" * 64 if mode == "wrong-digest" else digest

            def run(*args, mode="", error=None):
                count.write_text("0")
                journal.write_text("")
                result = subprocess.run([str(self.build_tool), *args], cwd=repo,
                    env={**env, "FIXTURE_MODE": mode, "GITHUB_EVENT_NAME": "push" if mode == "wrong-event" else "workflow_dispatch"},
                    text=True, capture_output=True)
                if error is not None:
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertIn(error, result.stderr)
                else:
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                return result

            def assert_publication(target, tag, latest):
                artifact, digest = fixture(target)
                before = Path(artifact).read_bytes()
                run("verify-tested-independent-release", *target, artifact, digest)
                self.assertEqual(journal.read_text(), "")
                self.assertEqual(git("ls-remote", "--refs", "origin", "refs/tags/" + tag), "")
                run("publish-independent-release", *target, artifact, digest)
                upload, = map(json.loads, journal.read_text().splitlines())
                self.assertEqual(upload[:4], ["gh", "release", "create", tag])
                # Foundation and Python may spell the system temporary
                # directory as /var or /private/var on macOS. Prove the same
                # physical files were uploaded and our own alias was removed.
                for sent, accepted in [(upload[4], artifact), (upload[5], artifact + ".sha256")]:
                    self.assertTrue(Path(sent).samefile(accepted))
                    self.assertEqual(Path(sent).name, Path(accepted).name)
                    self.assertNotIn(alias.name, Path(sent).parts)
                self.assertEqual(upload[upload.index("--repo") + 1], "github.com/fixture/repository")
                self.assertIn("--verify-tag", upload)
                notes = upload[upload.index("--notes") + 1]
                self.assertIn("https://github.com/fixture/repository#download", notes)
                # A player reads which game and App a module is for before downloading it.
                tested = "Tested with [App 1.2.3 (build 4)](https://github.com/fixture/repository/releases/tag/v1.2.3+b4)."
                self.assertEqual(tested in notes, target[0] == "pack")
                self.assertEqual("The module for Alpha 1234 (Steam build 5678)." in notes, target == ["pack", "alpha"])
                self.assertNotIn("--target", upload)
                self.assertEqual(upload[-2:], [latest, digest])
                self.assertEqual(Path(artifact).read_bytes(), before)
                ref = "refs/tags/" + tag
                self.assertEqual(git("ls-remote", "--refs", "origin", ref), revision + "\t" + ref)
                release = public / tag
                self.assertFalse((release / "draft").exists())
                self.assertEqual((release / Path(artifact).name).read_bytes(), before)
                self.assertEqual((release / Path(artifact + ".sha256").name).read_bytes(), Path(artifact + ".sha256").read_bytes())

            if sys.platform == "darwin":
                # Darwin aliases /var with /private/var. Exercise actual tag and
                # upload paths on that filesystem once, including the sidecar.
                pack = json.loads(run("plan-independent-release", "pack", "alpha").stdout)
                assert_publication(["pack", "alpha"], pack["tag"], "--latest=false")
                return

            core = json.loads(run("plan-independent-release", "core").stdout)
            pack = json.loads(run("plan-independent-release", "pack", "alpha").stdout)
            self.assertEqual((core["tag"], core["build"], pack["tag"], pack["build"]),
                             ("v1.2.3+b2", "2", "pack-alpha-v1.10.0", ""))
            self.assertEqual((pack["minimumMacOS"], pack["architectures"]), ("26.1", ["arm64"]))
            run("plan-independent-release", "pack", "beta", error="not higher")
            run("plan-independent-release", "pack", "../alpha", error="Expected core or pack")
            app["modules"] = ["alpha"]
            (repo / "app.json").write_text(json.dumps(app))
            run("plan-independent-release", "pack", "alpha", error="unbundled production")
            app["modules"] = []
            (repo / "app.json").write_text(json.dumps(app))
            alpha_ref, core_ref = "refs/tags/" + pack["tag"], "refs/tags/" + core["tag"]
            for mode, error in [
                ("wrong-event", "main GitHub Actions release dispatch"),
                ("wrong-origin", "must designate exactly"), ("wrong-push", "must designate exactly"),
                ("multiple-push", "must designate exactly"), ("changed-origin", "must designate exactly"),
                ("archive-symlink", "archive name or checksum"), ("checksum", "SHA-256 sidecar changed"),
                ("changed", "SHA-256 sidecar changed"), ("wrong-digest", "SHA-256 sidecar changed"),
                ("sibling", "Pack identity"), ("pack-wrong-version", "Pack identity"),
                ("pack-wrong-protocol", "Pack identity"), ("pack-wrong-arch", "Pack identity"),
            ]:
                run("publish-independent-release", "pack", "alpha", *fixture(["pack", "alpha"], mode), mode=mode, error=error)
                self.assertEqual(journal.read_text(), "")
                self.assertEqual(git("ls-remote", "--refs", "origin", alpha_ref), "")
            for mode, error in [
                ("core-wrong-version", "CFBundleShortVersionString"), ("core-wrong-build", "CFBundleVersion"),
                ("core-wrong-revision", "sourceRevision"), ("core-dirty", "sourceState"), ("core-local", "origin"),
                ("core-bundled", "productSelection"), ("core-modules", "moduleIDs"), ("core-inventory", "GAME_MODULES.json"),
            ]:
                run("publish-independent-release", "core", *fixture(["core"], mode), mode=mode, error=error)
                self.assertEqual(journal.read_text(), "")
                self.assertEqual(git("ls-remote", "--refs", "origin", core_ref), "")
            for mode, owner, error in [("claim-other", previous_revision, "Tag claim"),
                                       ("claim-same", revision, "already existed")]:
                run("publish-independent-release", "pack", "alpha", *fixture(["pack", "alpha"]), mode=mode, error=error)
                self.assertEqual(journal.read_text(), "")
                self.assertEqual(git("ls-remote", "--refs", "origin", alpha_ref), owner + "\t" + alpha_ref)
                subprocess.run(["git", "--git-dir", origin, "update-ref", "-d", alpha_ref], check=True)
            assert_publication(["pack", "alpha"], pack["tag"], "--latest=false")
            gamma = fixture(["pack", "gamma"])
            gamma_tag = "pack-gamma-v1.0.0"
            gamma_ref = "refs/tags/" + gamma_tag
            gamma_bytes = Path(gamma[0]).read_bytes()
            run("publish-independent-release", "pack", "gamma", *gamma, mode="upload-failed",
                error="Inspect the release and any draft; recover manually")
            self.assertEqual(git("ls-remote", "--refs", "origin", gamma_ref), revision + "\t" + gamma_ref)
            upload, = map(json.loads, journal.read_text().splitlines())
            self.assertEqual(upload[-1], gamma[1])
            self.assertTrue((public / gamma_tag / "draft").exists())
            self.assertEqual((public / gamma_tag / Path(gamma[0]).name).read_bytes(), gamma_bytes)
            self.assertFalse((public / gamma_tag / Path(gamma[0] + ".sha256").name).exists())
            self.assertEqual(latest_file.read_text(), "v1.2.3")
            self.assertEqual(git("ls-remote", "--refs", "origin", core_ref), "")
            run("publish-independent-release", "pack", "gamma", *gamma, error="not higher")
            self.assertEqual(journal.read_text(), "")
            # Manual recovery uploads only the missing accepted sidecar, never
            # rebuilds, overwrites an existing asset, or moves the claimed tag.
            subprocess.run([str(gh), "release", "upload", gamma_tag, gamma[0] + ".sha256"], env=env, check=True)
            subprocess.run([str(gh), "release", "edit", gamma_tag, "--draft=false", "--latest=false"], env=env, check=True)
            self.assertFalse((public / gamma_tag / "draft").exists())
            self.assertEqual((public / gamma_tag / Path(gamma[0]).name).read_bytes(), gamma_bytes)
            self.assertEqual((public / gamma_tag / Path(gamma[0] + ".sha256").name).read_bytes(), Path(gamma[0] + ".sha256").read_bytes())
            self.assertEqual(git("ls-remote", "--refs", "origin", gamma_ref), revision + "\t" + gamma_ref)
            self.assertEqual(latest_file.read_text(), "v1.2.3")

            delta = fixture(["pack", "delta"])
            delta_tag = "pack-delta-v1.0.0"
            delta_ref = "refs/tags/" + delta_tag
            run("publish-independent-release", "pack", "delta", *delta, mode="upload-response-lost",
                error="Inspect the release and any draft; recover manually")
            self.assertFalse((public / delta_tag / "draft").exists())
            self.assertEqual((public / delta_tag / Path(delta[0]).name).read_bytes(), Path(delta[0]).read_bytes())
            self.assertEqual((public / delta_tag / Path(delta[0] + ".sha256").name).read_bytes(), Path(delta[0] + ".sha256").read_bytes())
            self.assertEqual(git("ls-remote", "--refs", "origin", delta_ref), revision + "\t" + delta_ref)
            self.assertEqual(latest_file.read_text(), "v1.2.3")
            run("publish-independent-release", "pack", "delta", *delta, error="not higher")
            self.assertEqual(journal.read_text(), "")
            assert_publication(["core"], core["tag"], "--latest=true")
            self.assertEqual(latest_file.read_text(), core["tag"])
            git("fetch", "--tags", "origin")
            run("plan-independent-release", "core", error="CFBundleVersion")
            (repo / "not-committed").write_text("dirty")
            run("publish-independent-release", "core", *fixture(["core"]), error="not clean")
            self.assertEqual(journal.read_text(), "")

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

        # The portable integrity fixture does not execute native code. Still
        # stage every library/license the real pack must carry, so its emitted
        # manifest proves their presence regardless of the Host architecture.
        for relative in native_resource_paths(raw):
            path = pack_dir / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            if relative == "native/LICENSE.fishhook":
                shutil.copy2(ROOT / "Native/ProcessTimeWarp/vendor/fishhook/LICENSE", path)
            else:
                path.write_bytes(("inert native fixture: " + relative).encode())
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

    @unittest.skipUnless(sys.platform == "linux", "Portable release wrapper transaction and SDK spy")
    def test_candidate_pair_not_replaced_on_known_failure(self) -> None:
        # Exercise the real wrapper publication logic, independently of the
        # signed Mac compiler journey, without building another Worker.
        with tempfile.TemporaryDirectory(prefix="mgt-candidate-pair-") as td:
            base = Path(td)
            tool = base / "verifier"
            tool.write_text('''#!/bin/bash
set -euo pipefail
case "$1" in
    build-pack)
        [[ "$6" == --sdk && "$7" == "$MGT_TEST_SDK" ]]
        mkdir -p "$5"
        printf '%s' '{"id":"reference_pack","packVersion":"1.0.0"}' > "$5/pack.json"
        ;;
    verify-pack)
        while [[ "$1" != --archive ]]; do shift; done
        [[ "$3" == --linked-sdk && "$4" == "27.2" ]] || { echo "fixture linked SDK mismatch" >&2; exit 2; }
        printf '%s' verified-candidate > "$2"
        [[ "${MGT_TEST_VERIFY_FAIL:-}" != yes ]]
        ;;
    *) exit 3 ;;
esac
''')
            tool.chmod(0o755)
            # Stub only SDK selection; the real verifier journey below
            # still checks the signed binary's physical SDK and minimum.
            xcrun = base / "xcrun"
            xcrun.write_text(r'''#!/bin/bash
set -euo pipefail
[[ "$1" == --sdk ]]
if [[ "$2" == macosx && "$3" == --show-sdk-path ]]; then
    printf '%s\n' "$MGT_TEST_SDK"
elif [[ "$2" == "$MGT_TEST_SDK" && "$3" == --show-sdk-version ]]; then
    printf '27.2\n'
else
    exit 3
fi
''')
            xcrun.chmod(0o755)
            if sys.platform != "darwin":
                # Only the shell transaction is under test; the platform and
                # verifier spies do not represent a valid signed artifact.
                uname = base / "uname"
                uname.write_text("#!/bin/sh\nprintf 'Darwin\\n'\n")
                uname.chmod(0o755)
            revision = subprocess.check_output(["git", "rev-parse", "--short=8", "HEAD"], cwd=ROOT, text=True).strip()
            output = base / "candidates"
            output.mkdir()
            archive = output / f"MacGamingTrainer-reference_pack-1.0.0-{revision}.zip"
            checksum = Path(str(archive) + ".sha256")
            command = ["bash", str(ROOT / "Tools/prepare_release_artifact.sh"), "pack", str(MODULE_DIRS["reference_pack"]), str(output)]
            env = {**os.environ, "MGT_BUILD_TOOL": str(tool), "MGT_PACKAGING_SDK": "27.2",
                   "MGT_TEST_SDK": str(base / "selected-sdk"), "SDKROOT": str(base / "other-sdk"),
                   "PATH": str(base) + os.pathsep + os.environ["PATH"]}
            archive.write_bytes(b"prior-archive")
            checksum.mkdir()
            refusal = subprocess.run(command, env=env, cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(refusal.returncode, 0)
            self.assertIn("Invalid release candidate destination", refusal.stderr)
            self.assertEqual(archive.read_bytes(), b"prior-archive")
            self.assertTrue(checksum.is_dir())
            checksum.rmdir()
            checksum.write_bytes(b"prior-checksum")
            refusal = subprocess.run(command, env={**env, "MGT_TEST_VERIFY_FAIL": "yes"}, cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(refusal.returncode, 0)
            self.assertEqual(archive.read_bytes(), b"prior-archive")
            self.assertEqual(checksum.read_bytes(), b"prior-checksum")
            # The pinned expected SDK cannot be silently replaced with the
            # selected SDK's version to get a successful artifact receipt.
            refusal = subprocess.run(command, env={**env, "MGT_PACKAGING_SDK": "27.1"},
                                     cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(refusal.returncode, 0)
            self.assertIn("fixture linked SDK mismatch", refusal.stderr)
            self.assertEqual(archive.read_bytes(), b"prior-archive")
            self.assertEqual(checksum.read_bytes(), b"prior-checksum")
            passed = subprocess.run(command, env=env, cwd=ROOT, capture_output=True, text=True, check=True)
            self.assertIn("MGT_ARTIFACT_RESULT ", passed.stdout)
            self.assertEqual(archive.read_bytes(), b"verified-candidate")
            self.assertEqual(checksum.read_text(), hashlib.sha256(archive.read_bytes()).hexdigest() + "  " + archive.name + "\n")
            self.assertEqual(set(output.iterdir()), {archive, checksum})
            # Without a CI pin, query the version of that exact selected SDK.
            env.pop("MGT_PACKAGING_SDK")
            unpinned = subprocess.run(command, env=env, cwd=ROOT, capture_output=True, text=True, check=True)
            self.assertIn("MGT_ARTIFACT_RESULT ", unpinned.stdout)
            self.assertEqual(set(output.iterdir()), {archive, checksum})

    @unittest.skipUnless(sys.platform == "darwin", "macOS compiler SDK environment contract")
    def test_pack_compiler_sdk_matches_linker_environment(self) -> None:
        # No native compile or signing: use the real pack compiler route with
        # a spy, so a stale inherited SDKROOT cannot shadow explicit --sdk.
        with tempfile.TemporaryDirectory(prefix="mgt-pack-sdk-route-") as td:
            root = Path(td)
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            compiler = root / "compiler"
            compiler.write_text(r'''#!/bin/sh
printf '%s\n' "$@" > "$MGT_TEST_ARGS"
printf '%s\n' "${SDKROOT:-}" > "$MGT_TEST_ENV"
while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then shift; printf 'inert compiler fixture' > "$1"; fi
    shift
done
''')
            compiler.chmod(0o755)
            args, environment = root / "args", root / "sdkroot"
            module = root / "source"
            shutil.copytree(MODULE_DIRS["reference_pack"], module)
            declaration = module / "module.json"
            raw = json.loads(declaration.read_text())
            self.assertNotIn("frontend", raw)
            raw["buildRequirements"].update(minimumMacOS="26.1", architectures=[os.uname().machine])
            declaration.write_text(json.dumps(raw))
            invocation = [str(self.build_tool), "build-pack", "--module-dir", str(module),
                          "--output", str(root / "pack"), "--compiler", str(compiler), "--sdk", sdk, "--skip-sign"]
            env = {**os.environ, "SDKROOT": str(root / "incorrect-sdk"),
                   "MGT_TEST_ARGS": str(args), "MGT_TEST_ENV": str(environment)}
            result = subprocess.run(invocation, cwd=ROOT, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            flags = args.read_text().splitlines()
            self.assertEqual(flags[flags.index("-sdk") + 1], sdk)
            self.assertEqual(environment.read_text().strip(), sdk)
            self.assertEqual(flags[flags.index("-target") + 1], f"{os.uname().machine}-apple-macosx26.1")
            self.assertEqual(json.loads((root / "pack/pack.json").read_text())["worker"]["architectures"], [os.uname().machine])
            self.assertEqual(env["SDKROOT"], str(root / "incorrect-sdk"))

    def test_frontend_free_pack_platform_and_binding(self) -> None:
        # Both the emitter and source verifier use the same pure pack platform.
        # Inert payload is only a portable manifest test; the hosted native
        # compiler-spy test above proves the actual compiler arguments.
        with tempfile.TemporaryDirectory(prefix="mgt-pack-platform-") as td:
            root = Path(td)
            source = root / "source"
            shutil.copytree(MODULE_DIRS["reference_pack"], source)
            declaration = source / "module.json"
            raw = json.loads(declaration.read_text())
            self.assertNotIn("frontend", raw)
            raw["buildRequirements"].update(minimumMacOS="26.1", architectures=["arm64"])
            declaration.write_text(json.dumps(raw))
            pack = root / "pack"
            value = json.loads(self.stage_pack_tree("reference_pack", source, pack).read_text())
            self.assertEqual(value["worker"]["architectures"], ["arm64"])
            if sys.platform == "linux":
                receipt = json.loads(self.run_tool("verify-pack", pack, "--module-dir", source).stdout)
                self.assertEqual(receipt["minimumMacOS"], "26.1")
            # Emission uses declared paths and staged resource bytes, not a complete source export.
            emitted = (pack / "pack.json").read_bytes()
            items = source / "items.json"
            items.unlink()
            self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                          "--worker", "worker/reference_pack-worker")
            self.assertEqual((pack / "pack.json").read_bytes(), emitted)
            self.run_tool("verify-pack", pack)
            missing = self.run_tool("verify-pack", pack, "--module-dir", source, check=False)
            self.assertEqual(missing.returncode, 2)
            self.assertIn("items.json", missing.stderr)
            for bad in ({"source": "../items.json", "destination": "items.json"},
                        {"source": "items.json", "destination": "items.json", "extra": True}):
                resources = [bad if r["destination"] == "items.json" else r for r in raw["appResources"]]
                declaration.write_text(json.dumps({**raw, "appResources": resources}))
                refused = self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                                        "--worker", "worker/reference_pack-worker", check=False)
                self.assertEqual(refused.returncode, 2)
                self.assertEqual((pack / "pack.json").read_bytes(), emitted)
            for bad in ({"architectures": ["arm64", "arm64"]}, {"minimumMacOS": "bad"}):
                declaration.write_text(json.dumps({**raw, "buildRequirements": {**raw["buildRequirements"], **bad}}))
                refused = self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                                        "--worker", "worker/reference_pack-worker", check=False)
                self.assertEqual(refused.returncode, 2)
                self.assertEqual(json.loads((pack / "pack.json").read_text()), value)
            declaration.write_text(json.dumps({**raw, "frontend": {"minimumMacOS": "26.0"}}))
            refused = self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                                    "--worker", "worker/reference_pack-worker", check=False)
            self.assertIn("Bundled frontend is no longer supported", refused.stderr)
            self.assertEqual(json.loads((pack / "pack.json").read_text()), value)

    def test_shared_control_text_negotiates_core_capability(self) -> None:
        capability = "shared_control_titles_v1"
        with tempfile.TemporaryDirectory(prefix="mgt-shared-control-text-") as td:
            root = Path(td)
            source = root / "source"
            shutil.copytree(MODULE_DIRS["reference_pack"], source)
            pack = root / "pack"
            declaration = source / "module.json"
            workbench = source / "workbench.json"

            # Recreate the earlier published vocabulary in the temporary copy.
            # Old packs keep their own titles and mount on the new Core.
            plan = json.loads(workbench.read_bytes())
            next(row for section in plan["sections"] for group in section["groups"]
                 for row in group.get("rows", []) if row["kind"] == "speed")["title"] = "referencePack.speed"
            next(metric for section in plan["sections"] for group in section["groups"]
                 for metric in group.get("metrics", []) if metric["id"] == "power")["resetTitle"] = "referencePack.resetPower"
            workbench.write_text(json.dumps(plan))
            for locale, speed_label, reset_label in (
                ("en", "Game Speed", "Restore {0} to Default"),
                ("zh-CN", "游戏速度", "恢复{0}默认值"),
            ):
                path = source / f"presentation/Localization/reference_pack.{locale}.json"
                table = json.loads(path.read_bytes())
                table["entries"].update({"referencePack.speed": speed_label, "referencePack.resetPower": reset_label})
                path.write_text(json.dumps(table))
            original = workbench.read_bytes()
            manifest_path = self.stage_pack_tree("reference_pack", source, pack)
            old = json.loads(manifest_path.read_bytes())
            self.assertNotIn(capability, old["requiredCoreCapabilities"])
            self.run_tool("verify-pack", pack)

            for row_id, field, key in (("gameSpeed", "title", "host.control.gameSpeed"),
                                       ("addGold", "button", "host.refresh")):
                with self.subTest(field=field):
                    plan = json.loads(original)
                    row = next(r for section in plan["sections"] for group in section["groups"]
                               for r in group.get("rows", []) if r["id"] == row_id)
                    row[field] = key  # No Pack table entry for a Host key.
                    workbench.write_text(json.dumps(plan))
                    self.stage_pack_tree("reference_pack", source, pack)
                    emitted = manifest_path.read_bytes()
                    shared = json.loads(emitted)
                    self.assertEqual(shared["requiredCoreCapabilities"].count(capability), 1)
                    self.run_tool("verify-pack", pack)

                    # Older Core cannot supply the key: the declared capability
                    # must not be silently removed to mount the new pack.
                    shared["requiredCoreCapabilities"].remove(capability)
                    manifest_path.write_text(json.dumps(shared))
                    refusal = self.run_tool("verify-pack", pack, check=False)
                    self.assertIn("omits a capability", refusal.stderr)
                    manifest_path.write_bytes(emitted)

                    row[field] = "host.control.unknown"
                    (pack / "workbench.json").write_text(json.dumps(plan))
                    refused = self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                                            "--worker", "worker/reference_pack-worker", check=False)
                    self.assertIn("is not a Host text that packs may use", refused.stderr)
                    self.assertEqual(manifest_path.read_bytes(), emitted)

    @unittest.skipUnless(sys.platform == "linux", "real signed candidate probe runs in macOS pack journey")
    def test_independent_pack_source_and_hello_contract(self) -> None:
        # Cheap portable negative controls: no game, no second Mac compiler run.
        # The actual built Worker/ZIP is exercised by the native pack journey.
        with tempfile.TemporaryDirectory(prefix="mgt-pack-source-probe-") as td:
            root = Path(td)
            source = MODULE_DIRS["reference_pack"]
            pack = root / "reference.pack"
            self.stage_pack_tree("reference_pack", source, pack)
            manifest = json.loads((pack / "pack.json").read_bytes())
            worker = pack / manifest["worker"]["path"]
            game = {"id": manifest["id"], "displayName": manifest["displayName"],
                    "protocolVersion": manifest["moduleProtocolVersion"], "targetApplication": manifest["targetApplication"]}
            if save := manifest.get("saveManagement"):
                game["saveManagement"] = {"supported": True, **{k: save[k] for k in ("hotBackup", "restorePolicy", "stagedRestore")}}
            host = manifest["hostProtocolRange"]["maximum"]

            def seal(version: str) -> None:
                reply = {"type": "result", "id": "hello", "gameID": manifest["id"], "protocolVersion": host,
                         "moduleProtocolVersion": manifest["moduleProtocolVersion"], "ok": True,
                         "result": {"backendVersion": version, "game": game, "hostProtocolVersion": host,
                                    "hostProtocolRange": manifest["hostProtocolRange"]}}
                worker.write_text("#!/bin/sh\nread line || exit 1\nprintf '%s\\n' " +
                                  shlex.quote(json.dumps(reply)) + "\nif read another; then exit 3; fi\n")
                args = ["emit-pack-manifest", "--manifest", source / "module.json", "--pack-dir", pack,
                        "--worker", manifest["worker"]["path"]]
                self.run_tool(*args)

            seal(manifest["packVersion"])
            args = ("verify-pack", pack, "--module-dir", source, "--probe-local-worker")
            result = json.loads(self.run_tool(*args).stdout)
            self.assertTrue(result["localWorkerProbed"])
            self.assertEqual(result["verification"], "portable-source")

            seal("99.0.0")
            self.run_tool("verify-pack", pack)  # hash-consistent, but wrong Worker version
            self.assertIn("backendVersion mismatch", self.run_tool(*args, check=False).stderr)
            seal(manifest["packVersion"])

            extra = pack / "unowned.txt"
            extra.write_text("sealed but not declared")
            seal(manifest["packVersion"])
            self.assertIn("outside its declared resources", self.run_tool(*args, check=False).stderr)
            extra.unlink()
            resource = pack / "items.json"
            content = resource.read_bytes()
            resource.write_bytes(content + b"\n")
            seal(manifest["packVersion"])
            self.assertIn("differs from source", self.run_tool(*args, check=False).stderr)
            resource.write_bytes(content)
            seal(manifest["packVersion"])
            self.run_tool(*args)
            zip_path = root / "not-macos.zip"
            refusal = self.run_tool(*args, "--archive", zip_path, "--linked-sdk", "27.2", check=False)
            self.assertIn("requires macOS", refusal.stderr)
            self.assertFalse(zip_path.exists())

    @unittest.skipUnless(sys.platform == "linux", "Portable representative resource and command declaration contract")
    def test_emit_and_verify_pack_contract(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-emit-contract-") as td:
            base = Path(td)
            # One native-bearing representative exercises file inventory,
            # dependency refusal, TimeWarp license and runtime/source metadata
            # projection independently of the number of real game producers.
            native_source = base / "source"
            shutil.copytree(MODULE_DIRS["reference_pack"], native_source)
            manifest_file = native_source / "module.json"
            raw = json.loads(manifest_file.read_bytes())
            raw["nativeLibraries"] = [
                {"source": "library.c", "filename": "libFixture.dylib", "architectures": ["arm64", "x86_64"]},
            ]
            (native_source / "library.c").write_text("int fixture(void) { return 0; }\n")
            raw["buildRequirements"]["processTimeWarp"] = True
            raw["supportedBuild"] = {
                "architecture": "arm64", "uuid": "B1234567-1234-1234-1234-123456789ABC",
                "originalExecutableSHA256": "a" * 64, "steamBuildID": "1",
                "buildVersion": "fixture", "referenceDirectory": "evidence",
            }
            (native_source / "evidence").mkdir()
            manifest_file.write_text(json.dumps(raw))
            workbench = native_source / "workbench.json"
            plan = json.loads(workbench.read_bytes())
            from fixtures.pack_choice_editor import declaration
            editor = declaration()
            editor["editor"]["inputs"][0]["retainChoice"] = True
            editor["editor"]["actions"][1].update(subject="editMode", inputIDs=["editMode"])
            editor["editor"]["layout"]["settingsSubject"] = "editSubject"
            plan["sections"][1]["groups"].append(editor)
            plan["shortcuts"] = {"retired": ["oldGift"]}
            workbench.write_text(json.dumps(plan))
            for game_id, module_dir in (("reference_fixture", MODULE_DIRS["reference_fixture"]),
                                        ("reference_pack", native_source)):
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
                plan_path = pack["capabilities"].get("workbench")
                if plan_path:
                    plan = json.loads((pack_dir / plan_path).read_bytes())
                    follows_subject = any(group.get("editor", {}).get("layout", {}).get("settingsSubject")
                                          for section in plan["sections"] for group in section["groups"])
                    def owner_retained_choice(value):
                        if isinstance(value, dict):
                            return (value.get("kind") == "choice" and value.get("retainChoice") is True
                                    and value.get("dependsOn") is None) or any(
                                        owner_retained_choice(child) for child in value.values())
                        if isinstance(value, list):
                            return any(owner_retained_choice(child) for child in value)
                        return False

                    for cap, required in [
                        ("editor_subject_settings_v1", follows_subject),
                        ("owner_retained_choice_v1", owner_retained_choice(plan)),
                        ("page_order_shortcuts_v1", "slots" not in plan.get("shortcuts", {"slots": []})),
                    ]:
                        self.assertEqual(cap in pack["requiredCoreCapabilities"], required, game_id)
                        if required:
                            understated = {**pack, "requiredCoreCapabilities": [c for c in pack["requiredCoreCapabilities"] if c != cap]}
                            pack_json_path.write_text(json.dumps(understated))
                            rejected = self.run_tool("verify-pack", pack_dir, check=False)
                            self.assertNotEqual(rejected.returncode, 0, game_id)
                            self.assertIn("omits a capability", rejected.stderr)
                            pack_json_path.write_text(json.dumps(pack))
                self.assertTrue(
                    FORBIDDEN_TOP_LEVEL_KEYS.isdisjoint(pack.keys()),
                    f"{game_id} leaked build keys: {FORBIDDEN_TOP_LEVEL_KEYS & set(pack.keys())}",
                )
                if "supportedBuild" in pack:
                    self.assertNotIn("referenceDirectory", pack["supportedBuild"], game_id)
                module = json.loads((module_dir / "module.json").read_bytes())
                source_rules = {
                    row["name"]: row for row in json.loads(
                        (module_dir / module["commandContract"]["metadata"]).read_bytes())
                }
                for row in pack["commands"]:
                    expected = {
                        "name", "timeoutSeconds", "requiresTrustedTarget",
                        "requiresTargetOwnership", "supportsOfflineIntent",
                    }
                    # The optional rule is carried only when true. Old packs
                    # omit it and continue to be conservatively mutating.
                    if source_rules[row["name"]].get("pureObservation", False):
                        expected.add("pureObservation")
                        self.assertIs(row["pureObservation"], True, game_id)
                    self.assertEqual(set(row.keys()), expected, game_id)
                native = set(native_resource_paths(module))
                self.assertIs(module["buildRequirements"]["swiftWorker"], True, game_id)
                declared = {row["destination"] for row in module["appResources"]} | native
                self.assertEqual(set(pack["resources"]), declared, game_id)
                self.assertEqual({entry["path"] for entry in pack["files"]},
                                 declared | {pack["worker"]["path"]}, game_id)
                resident = set(module.get("hostCapabilities", {}).get("residentResources", []))
                resident.update(path for path in native if path.endswith(".dylib"))
                self.assertEqual(set(pack["capabilities"].get("residentResources", [])), resident, game_id)
                hashes = {entry["path"]: entry["sha256"] for entry in pack["files"]}
                for path in resident:
                    self.assertEqual(hashes[path], hashlib.sha256((pack_dir / path).read_bytes()).hexdigest(), path)
                raw_commands = json.loads((module_dir / "commands.json").read_text(encoding="utf-8"))
                self.assertEqual(len(pack["commands"]), len(raw_commands), game_id)

                # Exercise each real dependency against the exact tree just verified.
                self.check_required_native_resources(game_id, module_dir / "module.json", pack_dir, pack_json_path,
                                                     native_resource_paths(module))

    def check_required_native_resources(self, game_id, declaration, pack, pack_json, required):
        original = pack_json.read_bytes()
        for relative in required:
            with self.subTest(game=game_id, mandatory=relative):
                path = pack / relative
                data = path.read_bytes()
                path.unlink()
                refused = self.run_tool("verify-pack", pack, check=False)
                self.assertNotEqual(refused.returncode, 0)
                self.assertIn(relative, refused.stderr)
                refused = self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                                        "--worker", f"worker/{game_id}-worker", check=False)
                self.assertNotEqual(refused.returncode, 0)
                self.assertIn(relative, refused.stderr)
                self.assertEqual(pack_json.read_bytes(), original)
                path.write_bytes(data)
                self.run_tool("verify-pack", pack)

    def test_build_pack_never_replaces_source_or_unrelated_content(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-pack-publication-") as td:
            root = Path(td)
            module = root / "source-parent/reference_fixture"
            shutil.copytree(MODULE_DIRS["reference_fixture"], module)
            manifest = module / "module.json"
            original_manifest = manifest.read_bytes()
            marker = root / "compiler-invoked"
            compiler = root / "compiler"
            compiler.write_text(
                "#!/bin/sh\n"
                f"printf called > {shlex.quote(str(marker))}\n"
                'while [ "$#" -gt 0 ]; do\n'
                '  if [ "$1" = "-o" ]; then shift; printf "#!/bin/sh\\nexit 0\\n# replacement\\n" > "$1"; chmod +x "$1"; exit 0; fi\n'
                "  shift\ndone\nexit 1\n"
            )
            compiler.chmod(0o755)

            def files(directory: Path) -> dict[str, bytes]:
                return {p.relative_to(directory).as_posix(): p.read_bytes()
                        for p in directory.rglob("*") if p.is_file()}

            def build(output: Path, *args: str, check: bool = True, invokes_compiler: bool = False):
                marker.unlink(missing_ok=True)
                result = self.run_tool("build-pack", "--module-dir", module, "--output", output,
                                       "--compiler", compiler, "--skip-sign", *args, check=check)
                if not check:
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertEqual(marker.exists(), invokes_compiler, result.stderr)
                return result

            unrelated = root / "unrelated"
            unrelated.mkdir()
            (unrelated / "keep.txt").write_text("this is not a pack")
            (module.parent / "keep.txt").write_text("source sibling")
            source_before, unrelated_before = files(module.parent), files(unrelated)
            alias = root / "source-parent-alias"
            alias.symlink_to(module.parent, target_is_directory=True)
            for destination in (module, module.parent, alias / module.name, unrelated):
                build(destination, check=False)
                self.assertEqual(files(module.parent), source_before)
                self.assertEqual(files(unrelated), unrelated_before)

            output = root / "reference.pack"
            self.stage_pack_tree("reference_fixture", module, output)
            prior = files(output)
            other_id, other_module = next((id_, path) for id_, path in MODULE_DIRS.items() if id_ != "reference_fixture")
            wrong_pack = root / "other.pack"
            self.stage_pack_tree(other_id, other_module, wrong_pack)
            wrong_before = files(wrong_pack)
            build(wrong_pack, check=False)
            self.assertEqual(files(wrong_pack), wrong_before)

            # Only a Swift Worker may be built, including when the declaration
            # omits the field. Refuse before invoking a compiler on either lane.
            missing = json.loads(original_manifest)
            del missing["buildRequirements"]["swiftWorker"]
            manifest.write_text(json.dumps(missing))
            result = build(output, check=False)
            self.assertIn("swiftWorker", result.stderr)
            self.assertEqual(files(output), prior)
            manifest.write_bytes(original_manifest)

            # Independent packs may share resource names, but a single declaration
            # must not claim the same packaged path under case-variant spelling.
            duplicate = json.loads(original_manifest)
            duplicate["appResources"].append({"source": "commands.json", "destination": "COMMANDS.json"})
            manifest.write_text(json.dumps(duplicate))
            result = build(output, check=False)
            self.assertIn("Packaged module path conflict", result.stderr)
            self.assertEqual(files(output), prior)
            manifest.write_bytes(original_manifest)

            # External module declarations must follow the normal native source
            # and output rules *before* invoking either compiler.
            (module / "fixture.c").write_text("int fixture(void) { return 0; }\n")
            (module.parent / "outside.c").write_text("int outside(void) { return 1; }\n")
            for bad in (
                {"source": "fixture.c", "filename": "../outside.dylib"},
                {"source": "../outside.c", "filename": "libFixture.dylib"},
                {"source": "fixture.c", "filename": "libFixture.dylib", "extraSources": ["../outside.c"]},
            ):
                raw = json.loads(original_manifest)
                raw["nativeLibraries"] = [bad]
                manifest.write_text(json.dumps(raw))
                result = build(output, check=False)
                self.assertRegex(result.stderr, r"Invalid native|native source")
                self.assertEqual(files(output), prior)
            manifest.write_bytes(original_manifest)

            if sys.platform == "linux":
                host = os.uname().machine.replace("aarch64", "arm64")
                wrong_arch = "arm64" if host == "x86_64" else "x86_64"
                result = build(output, "--arch", wrong_arch, check=False)
                self.assertIn("current host architecture", result.stderr)
                self.assertEqual(files(output), prior)

            # A genuine same-ID verified pack can be replaced. Failure during
            # a subsequent compiler invocation must keep every previous byte.
            build(output)
            self.assertTrue(marker.exists())
            replacement = files(output)
            self.assertNotEqual(replacement["worker/reference_fixture-worker"], prior["worker/reference_fixture-worker"])
            self.run_tool("verify-pack", output)
            compiler.write_text(f"#!/bin/sh\nprintf called > {shlex.quote(str(marker))}\nexit 23\n")
            build(output, check=False, invokes_compiler=True)
            self.assertEqual(files(output), replacement)
            self.run_tool("verify-pack", output)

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

            # The typed Core GamePackManifestTests cover the complete disk
            # integrity and raw JSON schema refusal matrix. This case proves
            # the same rejection reaches the verify-pack CLI.
            # emit-pack-manifest refuses symlinked --pack-dir before writing inside target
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

            # emit-pack-manifest refuses non-regular .DS_Store directories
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

            # emit-pack-manifest populates omitted saveManagement default fields from module.json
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

    def test_reference_pack_declares_passive_reads(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-pack-passive-") as td:
            receipt = self.stage_pack_tree("reference_pack", MODULE_DIRS["reference_pack"], Path(td) / "pack")
            rules = {row["name"]: row for row in json.loads(receipt.read_bytes())["commands"]}
            for name in ("status", "diagnostics"):
                with self.subTest(command=name):
                    self.assertIs(rules[name].get("pureObservation"), True)
                    self.assertFalse(rules[name]["requiresTargetOwnership"])
                    self.assertFalse(rules[name]["requiresTrustedTarget"])
            for name in ("set_enabled", "live_set", "disable_all"):
                self.assertFalse(rules[name].get("pureObservation", False))

    def test_source_command_validation_before_publication(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-pack-source-") as td:
            root = Path(td)
            source = root / "Modules/reference_pack"
            shutil.copy2(ROOT / "Info.plist", root)
            shutil.copytree(MODULE_DIRS["reference_pack"], source)
            pack = root / "pack"
            receipt = self.stage_pack_tree("reference_pack", source, pack)
            approved = receipt.read_bytes()
            declaration = source / "module.json"
            metadata = source / "commands.json"
            original = metadata.read_bytes()
            emit = ("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                    "--worker", "worker/reference_pack-worker")
            verify = ("verify-pack", pack, "--module-dir", source)

            def validate():
                return subprocess.run([self.build_tool, "validate-module", "reference_pack"], cwd=root,
                                      env={**os.environ, "MGT_BUILD_ROOT": str(root)}, capture_output=True, text=True)

            def rejected(reason, mutation):
                with self.subTest(command="validate-module", mutation=mutation):
                    result = validate()
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertIn(reason, result.stderr)
                for args in (emit, verify):
                    with self.subTest(command=args[0], mutation=mutation):
                        result = self.run_tool(*args, check=False)
                        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                        self.assertIn(reason, result.stderr)
                        self.assertEqual(receipt.read_bytes(), approved)

            valid = validate()
            self.assertEqual(valid.returncode, 0, valid.stderr)
            for field, value, reason in [
                ("extra", True, "Invalid command fields"),
                ("pureObservation", None, "Expected boolean: pureObservation"),
                ("controls", "invalid", "Controls must be an array"),
                ("controls", [{"id": "bad", "kind": "value"}], "Invalid fields for bad"),
            ]:
                rows = json.loads(original)
                rows[0][field] = value
                metadata.write_text(json.dumps(rows))
                rejected(reason, {field: value})
            metadata.write_bytes(original)
            original_manifest = declaration.read_bytes()
            for paths in (["unlisted.json"], ["workbench.json"] * 2):
                manifest = json.loads(original_manifest)
                manifest["hostCapabilities"]["residentResources"] = paths
                declaration.write_text(json.dumps(manifest))
                rejected("residentResources", paths)

            manifest = json.loads(original_manifest)
            manifest["appResources"].append(manifest["appResources"][0])
            declaration.write_text(json.dumps(manifest))
            rejected("Packaged module path conflict", "duplicate destination")

    def test_pack_command_bounds_and_observed_path_collisions(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-pack-admission-") as td:
            base = Path(td)
            module = base / "source"
            shutil.copytree(MODULE_DIRS["reference_fixture"], module)
            pack = base / "pack"
            manifest_path = self.stage_pack_tree("reference_fixture", module, pack)
            source_manifest = module / "module.json"
            commands_path = module / "commands.json"
            original_manifest, original_commands = source_manifest.read_bytes(), commands_path.read_bytes()
            original_pack = manifest_path.read_bytes()

            def emit(directory=pack):
                return self.run_tool("emit-pack-manifest", "--manifest", source_manifest, "--pack-dir", directory,
                                     "--worker", "worker/reference_fixture-worker", check=False)

            # The external sealed command admission matrix is owned by
            # GamePackManifestTests; here prove native source errors cannot
            # replace an existing pack.json.
            for timeout in (1e-12, 86_400.1, 1e30):
                rows = json.loads(original_commands)
                rows[0]["timeoutSeconds"] = timeout
                commands_path.write_text(json.dumps(rows), encoding="utf-8")
                refused = emit()
                self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
                self.assertEqual(manifest_path.read_bytes(), original_pack)
                commands_path.write_bytes(original_commands)
                source = json.loads(original_manifest)
                source["commandContract"]["defaultTimeoutSeconds"] = timeout
                source_manifest.write_text(json.dumps(source), encoding="utf-8")
                refused = emit()
                self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
                self.assertEqual(manifest_path.read_bytes(), original_pack)
                source_manifest.write_bytes(original_manifest)

            rows = json.loads(original_commands)
            rows[0].update(requiresTrustedTarget=True, requiresTargetOwnership=False, supportsOfflineIntent=True)
            commands_path.write_text(json.dumps(rows), encoding="utf-8")
            refused = emit()
            self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
            self.assertEqual(manifest_path.read_bytes(), original_pack)
            commands_path.write_bytes(original_commands)

            # A pure observation is explicit, preserved by authoring, and
            # cannot also change durable detached intent.
            rows = json.loads(original_commands)
            rows[0].update(supportsOfflineIntent=False, pureObservation=True)
            commands_path.write_text(json.dumps(rows), encoding="utf-8")
            emitted = emit()
            self.assertEqual(emitted.returncode, 0, emitted.stdout + emitted.stderr)
            packed = json.loads(manifest_path.read_bytes())
            first = next(row for row in packed["commands"] if row["name"] == rows[0]["name"])
            self.assertIs(first["pureObservation"], True)
            self.run_tool("verify-pack", pack)
            first.update(requiresTrustedTarget=True, requiresTargetOwnership=True, supportsOfflineIntent=True)
            manifest_path.write_text(json.dumps(packed), encoding="utf-8")
            refused = self.run_tool("verify-pack", pack, check=False)
            self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
            manifest_path.write_bytes(original_pack)
            rows[0].update(requiresTrustedTarget=True, requiresTargetOwnership=True, supportsOfflineIntent=True)
            commands_path.write_text(json.dumps(rows), encoding="utf-8")
            refused = emit()
            self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
            self.assertEqual(manifest_path.read_bytes(), original_pack)
            commands_path.write_bytes(original_commands)

            # Distinct actual paths may coexist on a case-sensitive/normalization-
            # sensitive filesystem. Make contents identical so a String-keyed
            # dictionary overwrite used to hide the undeclared canonical alias.
            for index, (first, second) in enumerate((("Case.txt", "case.txt"), ("caf\u00e9.txt", "cafe\u0301.txt"))):
                collision = base / f"collision-{index}"
                shutil.copytree(pack, collision)
                payload = b"same contents"
                (collision / first).write_bytes(payload)
                try:
                    with (collision / second).open("xb") as duplicate:
                        duplicate.write(payload)
                except FileExistsError:
                    # APFS may already prevent the two spellings coexisting.
                    continue
                plan = json.loads(original_pack)
                plan["files"].append({"path": first, "sha256": hashlib.sha256(payload).hexdigest(), "bytes": len(payload)})
                collision_manifest = collision / "pack.json"
                collision_manifest.write_text(json.dumps(plan), encoding="utf-8")
                before = collision_manifest.read_bytes()
                refused = self.run_tool("verify-pack", collision, check=False)
                self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
                self.assertIn("colliding on-disk paths", refused.stderr)
                refused = emit(collision)
                self.assertEqual(refused.returncode, 2, refused.stdout + refused.stderr)
                self.assertIn("colliding on-disk paths", refused.stderr)
                self.assertEqual(collision_manifest.read_bytes(), before)

    @unittest.skipUnless(sys.platform == "linux", "Portable resource catalog validation")
    def test_declared_resource_catalog(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-resource-contract-") as td:
            base = Path(td)
            module = base / "reference_pack"
            shutil.copytree(MODULE_DIRS["reference_pack"], module)
            module_json = module / "module.json"
            raw = json.loads(module_json.read_bytes())
            raw["appResources"].append({"source": "resources.json", "destination": "resources.json"})
            module_json.write_text(json.dumps(raw), encoding="utf-8")
            directory = {
                "groups": [{"id": "currency", "names": {"en": "Currency", "zh-CN": "货币"}},
                           {"id": "other", "names": {"en": "Other", "zh-CN": "其他"}}],
                "items": [{"id": "currency/101", "group": "currency", "names": {"en": "Coins", "zh-CN": "金币"},
                           "params": {"store": "currency", "item": 101}, "icon": "coin"},
                          {"id": "other/201", "group": "other", "names": {"en": "Shell", "zh-CN": "贝壳"},
                           "params": {"store": "other", "item": 201},
                           "descriptions": {"en": "A shell", "zh-CN": "一个贝壳"}}],
            }
            (module / "resources.json").write_text(json.dumps(directory), encoding="utf-8")
            commands = module / "commands.json"
            rows = json.loads(commands.read_bytes())
            rows.append({**next(row for row in rows if row["name"] == "status"), "name": "read_resources"})
            commands.write_text(json.dumps(rows), encoding="utf-8")
            path = module / "workbench.json"
            plan = json.loads(path.read_bytes())
            editor = {"id": "resources", "title": "referencePack.gold", "icon": "chest", "catalog": "resources.json",
                      "initialItem": "currency/101", "count": {"minimum": 0, "maximum": 9999},
                      "action": {"command": "set_gold", "valueParam": "value"},
                      "lock": {"command": "set_enabled", "valueParam": "locked"},
                      "refresh": {"command": "read_resources"}}
            plan["sections"][0]["groups"].append({"kind": "resourceEditor", "editor": editor})
            path.write_text(json.dumps(plan), encoding="utf-8")
            pack = base / "pack"
            manifest = self.stage_pack_tree("reference_pack", module, pack)
            self.run_tool("verify-pack", pack)

            def reseal(file: str, text: str) -> None:
                p = pack / file
                p.write_text(text, encoding="utf-8")
                data = json.loads(manifest.read_bytes())
                next(entry for entry in data["files"] if entry["path"] == file).update(
                    sha256=hashlib.sha256(p.read_bytes()).hexdigest(), bytes=p.stat().st_size)
                manifest.write_text(json.dumps(data), encoding="utf-8")

            def refused(fragment: str) -> None:
                result = self.run_tool("verify-pack", pack, check=False)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn(fragment, result.stderr)

            for fragment, change in [
                ("duplicate or empty item IDs", lambda d: d["items"][1].update(id="currency/101")),
                ("duplicate native item addresses", lambda d: d["items"][1].update(params=d["items"][0]["params"])),
                ("unknown or unused group", lambda d: d["items"][1].update(group="missing")),
                ("both languages", lambda d: d["items"][0]["names"].pop("zh-CN")),
                ("item parameters overlap", lambda d: d["items"][0]["params"].update(value=1)),
                ("exact integer tokens", lambda d: d["items"][0]["params"].update(item=101.0)),
                ("unknown item icon", lambda d: d["items"][0].update(icon="unknown")),
            ]:
                with self.subTest(fragment=fragment):
                    altered = json.loads(json.dumps(directory))
                    change(altered)
                    reseal("resources.json", json.dumps(altered))
                    refused(fragment)
            reseal("resources.json", json.dumps(directory).replace('"item": 101', '"item": 101, "item": 102'))
            refused("Duplicate JSON key")
            reseal("resources.json", json.dumps(directory))
            for fragment, change in [
                ("not declared", lambda e: e.update(catalog="missing.json")),
                ("unknown initial item", lambda e: e.update(initialItem="missing")),
                ("distinct resource refresh command", lambda e: e["refresh"].update(command="status")),
                ("needs a resource catalog or a refresh command", lambda e: (e.pop("catalog"), e.pop("refresh"))),
            ]:
                with self.subTest(fragment=fragment):
                    altered = json.loads(json.dumps(plan))
                    change(altered["sections"][0]["groups"][-1]["editor"])
                    reseal("workbench.json", json.dumps(altered))
                    refused(fragment)
            # Other newly declared session/diagnostics reads are not the
            # independently coalesced resource refresh route either.
            for alter in (
                lambda d: d["session"].update(passiveRefresh={"command": "read_resources"}),
                lambda d: d["management"]["diagnostics"].update(passive={"command": "read_resources"}),
            ):
                altered = json.loads(json.dumps(plan))
                alter(altered)
                reseal("workbench.json", json.dumps(altered))
                refused("distinct resource refresh command")
            dynamic = json.loads(json.dumps(plan))
            dynamic["sections"][0]["groups"][-1]["editor"].pop("catalog")
            reseal("workbench.json", json.dumps(dynamic))
            self.run_tool("verify-pack", pack)

    @unittest.skipUnless(sys.platform == "linux", "Portable availability declaration validation")
    def test_live_workbench_availability_contract(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-live-availability-") as td:
            base = Path(td)
            source = base / "source"
            shutil.copytree(MODULE_DIRS["reference_pack"], source)
            commands = source / "commands.json"
            rules = json.loads(commands.read_bytes())
            for name, trusted, ownership, observation in (
                ("fixture_connect", True, True, False),
                ("fixture_launch", True, True, False),
                ("fixture_disconnect", True, True, False),
                ("fixture_quit", True, True, False),
                ("fixture_local_disconnect", False, False, False),
                ("fixture_local_disable_all", False, True, False),
                ("fixture_local_quit", False, False, False),
                ("fixture_live_status", True, True, False),
                ("fixture_passive_status", False, False, True),
            ):
                entry = dict(name=name, timeoutSeconds=6.0, requiresTrustedTarget=trusted,
                             requiresTargetOwnership=ownership, supportsOfflineIntent=False)
                if observation:
                    entry["pureObservation"] = True
                rules.append(entry)
            commands.write_text(json.dumps(rules), encoding="utf-8")
            declaration = source / "workbench.json"
            original = json.loads(declaration.read_bytes())
            original["session"].update(
                connect={"command": "fixture_connect"},
                disconnect={"command": "fixture_disconnect"},
                quit={"command": "fixture_quit"},
                localDisconnect={"command": "fixture_local_disconnect"},
                localDisableAll={"command": "fixture_local_disable_all"},
                localQuit={"command": "fixture_local_quit"},
            )
            declaration.write_text(json.dumps(original), encoding="utf-8")
            pack = base / "pack"
            manifest = self.stage_pack_tree("reference_pack", source, pack)
            original_manifest = json.loads(manifest.read_bytes())
            self.assertFalse(original_manifest["capabilities"]["recoversLostOutcomes"])
            self.run_tool("verify-pack", pack)

            def rule(document: dict, command: str) -> dict:
                return next(entry for entry in document["commands"] if entry["name"] == command)

            def fixture(change) -> None:
                plan = json.loads(json.dumps(original))
                document = json.loads(json.dumps(original_manifest))
                change(plan, document)
                workbench = pack / "workbench.json"
                workbench.write_text(json.dumps(plan), encoding="utf-8")
                next(entry for entry in document["files"] if entry["path"] == "workbench.json").update(
                    sha256=hashlib.sha256(workbench.read_bytes()).hexdigest(), bytes=workbench.stat().st_size)
                manifest.write_text(json.dumps(document), encoding="utf-8")

            def explicit_passive(plan: dict, document: dict) -> None:
                # Ordinary reads can synchronize runtime effects. The same
                # truly passive command may supply distinct diagnostic params.
                plan["session"].update(refresh={"command": "fixture_live_status",
                                                 "offline": {"command": "status"}},
                                       passiveRefresh={"command": "fixture_passive_status"})
                rule(document, "diagnostics").pop("pureObservation")
                plan["management"]["diagnostics"]["passive"] = {
                    "command": "fixture_passive_status", "params": {"diagnostics": True}}

            def optional_roles(plan: dict, _: dict) -> None:
                for name in ("disableAll", "localDisableAll", "quit", "localQuit"):
                    plan["session"].pop(name)

            def durable_quit(_: dict, document: dict) -> None:
                document["capabilities"]["quitResetSettingsPaths"] = ["reference_pack/settings.json"]
                rule(document, "fixture_local_quit")["requiresTargetOwnership"] = True

            # A live pack need not implement retained-receipt recovery or
            # invent cleanup roles it does not offer, nor duplicate local
            # release commands for an entirely ephemeral quit policy.
            for valid in (
                explicit_passive,
                optional_roles,
                durable_quit,
                lambda p, _: p["session"].update(localQuit={"command": "fixture_local_disconnect"}),
                lambda p, _: p["session"]["refresh"].update(offline={"command": "fixture_passive_status"}),
                lambda p, _: p["session"]["quit"].update(offline={"command": "status"}),
                lambda p, _: p["session"]["disconnect"].update(offline={"command": "status"}),
            ):
                fixture(valid)
                self.run_tool("verify-pack", pack)

            for fragment, change in (
                ("session.connect live action cannot use a pureObservation command",
                 lambda p, m: (p["session"].update(passiveRefresh={"command": "fixture_connect"}),
                               rule(m, "fixture_connect").update(pureObservation=True, requiresTrustedTarget=False,
                                                                 requiresTargetOwnership=False))),
                ("session.connect offline action cannot use a pureObservation command",
                 lambda p, _: p["session"]["connect"].update(offline={"command": "status"})),
                ("session.launch offline action cannot use a pureObservation command",
                 lambda p, _: p["session"].update(launch={"command": "fixture_launch", "offline": {"command": "status"}})),
                ("session.disableAll offline action cannot use a pureObservation command",
                 lambda p, _: p["session"]["disableAll"].update(offline={"command": "status"})),
                ("session.quit offline action cannot use a pureObservation command",
                 lambda p, m: (durable_quit(p, m), p["session"]["quit"].update(offline={"command": "status"}))),
                ("session.localDisconnect is required", lambda p, _: p["session"].pop("localDisconnect")),
                ("session.localDisableAll is required", lambda p, _: p["session"].pop("localDisableAll")),
                ("session.localQuit is required", lambda p, _: p["session"].pop("localQuit")),
                ("session.localQuit must be a distinct local-only action", lambda p, _: p["session"].pop("quit")),
                ("session.localDisconnect must be a distinct local-only action",
                 lambda p, _: p["session"].update(localDisconnect={"command": "fixture_disconnect", "params": {"local": True}})),
                ("session.localDisableAll must be a distinct local-only action",
                 lambda p, _: p["session"].update(localDisableAll={"command": "fixture_quit"})),
                ("session.localQuit must be a distinct local-only action",
                 lambda p, _: p["session"]["localQuit"].update(offline={"command": "fixture_passive_status"})),
                ("session.localDisconnect must not require target ownership",
                 lambda _, m: rule(m, "fixture_local_disconnect").update(requiresTargetOwnership=True)),
                ("session.localDisconnect must use a local-only command",
                 lambda _, m: rule(m, "fixture_local_disconnect").update(requiresTrustedTarget=True)),
                ("session.localDisableAll must require ownership",
                 lambda _, m: rule(m, "fixture_local_disable_all").update(requiresTargetOwnership=False)),
                ("session.localDisableAll must use a local-only command",
                 lambda _, m: rule(m, "fixture_local_disable_all").update(pureObservation=True)),
                ("session.localQuit must require ownership",
                 lambda _, m: m["capabilities"].update(quitResetSettingsPaths=["reference_pack/settings.json"])),
                ("session.refresh (no session.passiveRefresh) must use a pureObservation command",
                 lambda _, m: rule(m, "status").pop("pureObservation")),
                ("session.refresh (no session.passiveRefresh) must use a pureObservation command",
                 lambda _, m: rule(m, "status").update(requiresTrustedTarget=True)),
                ("session.refresh (no session.passiveRefresh) must use a pureObservation command",
                 lambda _, m: rule(m, "status").update(requiresTargetOwnership=True)),
                ("session.refresh (no session.passiveRefresh) must use a pureObservation command",
                 lambda p, _: p["session"]["refresh"].update(offline={"command": "fixture_live_status"})),
                ("session.passiveRefresh must use a pureObservation command",
                 lambda p, _: p["session"].update(passiveRefresh={"command": "fixture_live_status"})),
                ("session.passiveRefresh must use a pureObservation command",
                 lambda p, m: (p["session"].update(passiveRefresh={"command": "fixture_passive_status"}),
                               rule(m, "fixture_passive_status").update(requiresTargetOwnership=True))),
                ("management.diagnostics (no passive alternative) must use a pureObservation command",
                 lambda _, m: rule(m, "diagnostics").pop("pureObservation")),
                ("management.diagnostics.passive must use a pureObservation command",
                 lambda p, _: p["management"]["diagnostics"].update(passive={"command": "fixture_live_status"})),
                ("management.diagnostics.passive must use a pureObservation command",
                 lambda p, m: (p["management"]["diagnostics"].update(passive={"command": "fixture_passive_status"}),
                               rule(m, "fixture_passive_status").update(requiresTrustedTarget=True))),
            ):
                with self.subTest(fragment=fragment):
                    fixture(change)
                    result = self.run_tool("verify-pack", pack, check=False)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn(fragment, result.stderr)

            # Source packaging cannot bypass the same rejection that applies
            # when a sealed bundle is verified or installed.
            fixture(lambda p, _: p["session"].pop("localDisconnect"))
            refused = self.run_tool("emit-pack-manifest", "--manifest", source / "module.json",
                                    "--pack-dir", pack, "--worker", "worker/reference_pack-worker", check=False)
            self.assertNotEqual(refused.returncode, 0, refused.stdout)
            self.assertIn("session.localDisconnect is required", refused.stderr)

    @unittest.skipUnless(sys.platform == "linux", "Portable workbench shape and localization validation")
    def test_declared_workbench_refusals(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mgt-workbench-") as td:
            pack = Path(td) / "pack"
            module = MODULE_DIRS["reference_pack"]
            manifest = self.stage_pack_tree("reference_pack", module, pack)
            declared = json.loads(manifest.read_bytes())
            self.assertEqual(declared["capabilities"]["workbench"], "workbench.json")
            self.assertIn("workbench_v1", declared["requiredCoreCapabilities"])
            workbench = pack / "workbench.json"
            # Exercise optional reset labels as well as the starter defaults.
            implicit = json.loads(workbench.read_bytes())
            implicit["sections"][0]["groups"][0]["metrics"][4].pop("resetTitle")
            original = json.dumps(implicit)
            chinese = pack / "reference_pack.zh-CN.json"

            def metric(plan: dict, index: int = 0) -> dict:
                return plan["sections"][0]["groups"][0]["metrics"][index]

            def row(plan: dict, index: int = 0) -> dict:
                return own(plan, ("enabled", "addGold")[index])

            def own(plan: dict, control: str) -> dict:
                """A row of the new kinds, by its ID."""
                rows = [entry for section in plan["sections"] for group in section["groups"]
                        for entry in group.get("rows", []) + ([group["row"]] if "row" in group else [])]
                return next(entry for entry in rows if entry["id"] == control)

            def work(plan: dict) -> dict:
                return plan["management"]["maintenance"][0]

            def newer(plan: dict) -> None:
                # A newer declaration is refused for its version, not for a field this Core cannot name.
                plan["workbenchVersion"] = 2
                plan["layout"] = {}

            max_edit = {"id": "maxHealth", "count": {"minimum": 1, "maximum": 200},
                        "action": {"command": "set_value", "valueParam": "value"}}
            lock = {"id": "ownLock", "action": {"command": "set_enabled", "valueParam": "value"}}
            refusals = {
                "management.fileTransform needs the commands missing_catalog, missing_export": lambda plan:
                    plan["management"].update(fileTransform={"labels": "referencePack.file.", "icon": "workshop",
                        "catalog": "missing_catalog", "export": "missing_export", "categories": [], "ruleIcons": {}}),
                "Only vital cards have a maximum": lambda plan: metric(plan).update(maximumEdit=max_edit),
                "A card cannot have two locks": lambda plan: metric(plan).update(lock=lock),
                "maxHealth needs a valueParam": lambda plan: metric(plan, 2).update(
                    maximumEdit={**max_edit, "action": {"command": "set_value"}}),
                "Unsupported workbenchVersion 2": newer,
                "Unknown field in pack: color": lambda plan: metric(plan).update(color="red"),
                "Unknown workbench row kind slider": lambda plan: row(plan).update(kind="slider"),
                "Unknown workbench button for toggle": lambda plan: row(plan).update(button="referencePack.gold"),
                "unknown icon sparkle": lambda plan: row(plan).update(icon="sparkle"),
                "unknown tint red": lambda plan: metric(plan).update(tint="red"),
                "enabled uses the undeclared command launch": lambda plan: row(plan)["action"].update(command="launch"),
                "enabled needs a valueParam": lambda plan: row(plan)["action"].pop("valueParam"),
                "addGold has no value to send": lambda plan: row(plan, 1)["action"].update(valueParam="value"),
                "gold sends value twice": lambda plan: metric(plan)["edit"]["action"].update(params={"value": 1}),
                "gold has invalid bounds": lambda plan: metric(plan)["edit"]["count"].update(minimum=10_000),
                "names the unknown switch missing": lambda plan: metric(plan).update(feature="missing"),
                "duplicate control ID gold": lambda plan: row(plan, 1).update(id="gold"),
                "duplicate section ID values": lambda plan: plan["sections"][1].update(id="values"),
                "referencePack.missing is not in both string tables": lambda plan: row(plan).update(title="referencePack.missing"),
                "anotherGame.title is outside the pack's own keys": lambda plan: row(plan).update(title="anotherGame.title"),
                "host.quit is not a Host text that packs may use": lambda plan: row(plan).update(title="host.quit"),
                "declare connect and disconnect together": lambda plan: plan["session"].update(connect={"command": "status"}),
                "launch needs connect and disconnect": lambda plan: plan["session"].update(launch={"command": "status"}),
                "deferAutomaticConnectUntilReady needs connect and disconnect": lambda plan: plan["session"].update(deferAutomaticConnectUntilReady={"ready": ["runtimeReady"], "reset": ["runtimeReset"]}),
                "Invalid automatic connection readiness signals": lambda plan: plan["session"].update(deferAutomaticConnectUntilReady={"ready": ["mainMenu"], "reset": ["mainMenu"]}),
                "Invalid automatic connection readiness signals.": lambda plan: plan["session"].update(deferAutomaticConnectUntilReady={"ready": ["initialMenu"], "reset": ["runtimeReset"]}),
                "automatic connection readiness signals": lambda plan: plan["session"].update(deferAutomaticConnectUntilReady={"ready": ["runtimeReady", "runtimeReady"], "reset": ["runtimeReset"]}),
                "automatic connection readiness signals.": lambda plan: plan["session"].update(deferAutomaticConnectUntilReady={"ready": ["runtimeReady"], "reset": []}),
                "session.runtimeReset needs connect and is only a command": lambda plan: plan["session"].update(runtimeReset={"command": "status"}),
                "observedReadiness needs connect and disconnect": lambda plan: plan["session"].update(observedReadiness=True),
                "session.launch uses the undeclared command launch_game": lambda plan: plan["session"].update(launch={"command": "launch_game"}),
                "session.passiveRefresh uses the undeclared command keep": lambda plan: plan["session"].update(passiveRefresh={"command": "keep"}),
                "session.passiveRefresh has no offline alternative": lambda plan: plan["session"].update(passiveRefresh={"command": "status", "offline": {"command": "set_enabled"}}),
                "session.passiveRefresh must use a pureObservation command": lambda plan: plan["session"].update(passiveRefresh={"command": "set_enabled"}),
                "management.diagnostics.passive uses the undeclared command keep": lambda plan: plan["management"]["diagnostics"].update(passive={"command": "keep"}),
                "management.diagnostics.passive has no offline alternative": lambda plan: plan["management"]["diagnostics"].update(passive={"command": "status", "offline": {"command": "set_enabled"}}),
                "management.diagnostics.passive must use a pureObservation command": lambda plan: plan["management"]["diagnostics"].update(passive={"command": "set_enabled"}),
                "session.reacquire uses the undeclared command keep": lambda plan: plan["session"].update(reacquire={"command": "keep"}),
                "session.reacquire has only a command": lambda plan: plan["session"].update(reacquire={"command": "status", "params": {"stale": True}}),
                "Pack workbench: session.reacquire has only a command": lambda plan: plan["session"].update(reacquire={"command": "status", "offline": {"command": "set_enabled"}}),
                "session.restore uses the undeclared command keep": lambda plan: plan["session"]["restore"].update(command="keep"),
                # A constant could replace a setting that the Worker reported.
                "session.restore has only a command": lambda plan: plan["session"]["restore"].update(params={"enabled": False}),
                "Pack workbench: session.restore has only a command":
                    lambda plan: plan["session"]["restore"].update(offline={"command": "status"}),
                "declare the management group once": lambda plan: plan["sections"].pop(),
                # What the management group offers.
                "Unknown field in pack: workshop": lambda plan: plan["management"].update(workshop={}),
                "Unknown field in pack: title": lambda plan: plan["management"]["profiles"].update(title="referencePack.gold"),
                "Unknown field in pack: commands": lambda plan: plan["management"]["saveEditor"].update(commands=[]),
                "referencePack.absent is not in both string tables":
                    lambda plan: plan["management"]["diagnostics"].update(help="referencePack.absent"),
                "host.diagnostics.title is not a Host text that packs may use":
                    lambda plan: plan["management"]["profiles"].update(help="host.diagnostics.title"),
                "unknown icon purse": lambda plan: plan["management"]["saveEditor"]["icons"].update(purse="purse"),
                "duplicate control ID forgetSkills": lambda plan: row(plan, 1).update(id="forgetSkills"),
                "forgetSkills has no value to send": lambda plan: work(plan)["action"].update(valueParam="value"),
                "forgetSkills uses the undeclared command prepare": lambda plan: work(plan)["action"].update(command="prepare"),
                "forgetSkills only runs without the game": lambda plan: work(plan)["action"].update(offline={"command": "disable_all"}),
                "referencePack.nowhere is not in both string tables": lambda plan: work(plan).update(confirm="referencePack.nowhere"),
                "Unknown field in pack: shortcut": lambda plan: work(plan).update(shortcut=True),
                "referencePack.noMetricTerm is not in both string tables":
                    lambda plan: metric(plan)["searchTerms"].append("referencePack.noMetricTerm"),
                "referencePack.noRowTerm is not in both string tables":
                    lambda plan: own(plan, "gameSpeed").update(searchTerms=["referencePack.noRowTerm"]),
                # Offline requests are checked like the connected ones.
                "enabled uses the undeclared command save": lambda plan: row(plan)["action"]["offline"].update(command="save"),
                "enabled sends value twice": lambda plan: row(plan)["action"]["offline"].update(params={"value": True}),
                "enabled sends the same request offline": lambda plan: row(plan)["action"].update(offline={}),
                "Unknown field in pack: when": lambda plan: row(plan)["action"]["offline"].update(when="menu"),
                # Metric styles.
                "invalid String value gauge": lambda plan: metric(plan).update(style="gauge"),
                "health must use the percent style and percent bounds together": lambda plan: metric(plan, 2).update(style="percent"),
                "power must use the percent style and percent bounds together": lambda plan: metric(plan, 4).pop("edit"),
                "Unknown workbench count next to percent":
                    lambda plan: metric(plan, 4)["edit"].update(count={"minimum": 0, "maximum": 1}),
                # The editor computes in Decimal, which ends long before Double.
                "power has percentages that cannot be edited exactly":
                    lambda plan: metric(plan, 4)["edit"]["percent"].update(maximum=1e200),
                "luck has percentages that cannot be edited exactly":
                    lambda plan: own(plan, "luck")["percent"].update(step=1e-200),
                "luck has a bound that its editor refuses": lambda plan: own(plan, "luck")["percent"].update(step=30),
                "power has an invalid step": lambda plan: metric(plan, 4)["edit"]["percent"].update(step=0),
                # Rows.
                "luck needs a reset value": lambda plan: own(plan, "luck")["percent"].pop("reset"),
                "luck has invalid bounds": lambda plan: own(plan, "luck")["percent"].update(minimum=101),
                "Unknown workbench percent for select": lambda plan: own(plan, "slot").update(percent={"minimum": 0, "maximum": 1}),
                "Unknown workbench shortcut for speed": lambda plan: own(plan, "gameSpeed").update(shortcut=True),
                "Unknown workbench retainsSelection for select": lambda plan: own(plan, "slot").update(retainsSelection=True),
                "Unknown workbench repeatable for select": lambda plan: own(plan, "slot").update(repeatable=True),
                "addGold repeatable actions cannot be destructive": lambda plan: own(plan, "addGold").update(repeatable=True, destructive=True),
                "setQuality repeatable actions cannot be destructive": lambda plan: own(plan, "setQuality").update(repeatable=True, repeatableChoice="quality"),
                "repeatableChoice requires a declared required choice input": lambda plan: own(plan, "setLevel").update(repeatableChoice="level"),
                "Unknown workbench sorted for action": lambda plan: own(plan, "setLevel").update(sorted=True),
                "Unknown workbench destructive for select": lambda plan: own(plan, "slot").update(destructive=True),
                "slot needs a valueParam": lambda plan: own(plan, "slot")["action"].pop("valueParam"),
                "gameSpeed needs a group of its own": lambda plan: plan["sections"][1]["groups"][0]["rows"].append(
                    plan["sections"][1]["groups"].pop(1)["rows"][0]),
                "declare game speed once": lambda plan: plan["sections"][1]["groups"].append(
                    {"kind": "rows", "rows": [{**own(plan, "gameSpeed"), "id": "secondSpeed"}]}),
                "disableAll is the name of a shortcut of Core": lambda plan: row(plan, 1).update(id="disableAll"),
                "layoutVersion is the name of a shortcut of Core": lambda plan: row(plan, 1).update(id="layoutVersion"),
                "declare at most 100 shortcuts": lambda plan: plan["sections"][1]["groups"][0]["rows"].extend(
                    {**row(plan, 1), "id": f"extra{index}"} for index in range(99)),
                # Inputs.
                "Unknown workbench input kind text": lambda plan: own(plan, "setLevel")["inputs"][0].update(kind="text"),
                "Unknown workbench count for choice":
                    lambda plan: own(plan, "setQuality")["inputs"][0].update(count={"minimum": 0, "maximum": 1}),
                "Unknown workbench sorted for number": lambda plan: own(plan, "setLevel")["inputs"][0].update(sorted=True),
                "level has invalid bounds": lambda plan: own(plan, "setLevel")["inputs"][0]["count"].update(maximum=0),
                "duplicate control ID quality": lambda plan: own(plan, "setLevel")["inputs"][0].update(id="quality"),
                "learnSkill sends skill twice": lambda plan: own(plan, "learnSkill")["inputs"][0].update(param="skill"),
                "setLevel may have one input, two choices, or a choice followed by a number":
                    lambda plan: own(plan, "setLevel")["inputs"].append(own(plan, "setQuality")["inputs"].pop()),
                "takeItem needs up to two settings and then the item as a choice":
                    lambda plan: own(plan, "takeItem")["inputs"].reverse(),
                "takeItem cannot have a shortcut": lambda plan: own(plan, "takeItem").update(shortcut=True),
                "takeItem cannot have a shortcut or be destructive": lambda plan: own(plan, "takeItem").update(destructive=True),
            }
            def reseal(path: Path, text: str) -> None:
                path.write_text(text, encoding="utf-8")
                current = json.loads(manifest.read_bytes())
                entry = next(item for item in current["files"] if item["path"] == path.name)
                entry.update(bytes=path.stat().st_size, sha256=hashlib.sha256(path.read_bytes()).hexdigest())
                manifest.write_text(json.dumps(current), encoding="utf-8")

            def verify_refused(reason: str) -> None:
                refused = self.run_tool("verify-pack", pack, check=False)
                self.assertNotEqual(refused.returncode, 0, refused.stdout)
                self.assertIn(reason, refused.stderr)

            plan = json.loads(original)
            metric(plan, 2).update(maximumEdit={**max_edit, "title": "referencePack.health", "searchTerms": ["referencePack.arrows"]}, lock=lock)
            metric(plan, 4).update(lock={**lock, "id": "powerLock"})
            reseal(workbench, json.dumps(plan))
            self.run_tool("verify-pack", pack)

            metric(plan, 2)["maximumEdit"].pop("title")
            reseal(workbench, json.dumps(plan))
            verify_refused("maxHealth needs a title for independent search.")
            metric(plan, 2)["maximumEdit"]["title"] = "referencePack.noMaxTitle"
            reseal(workbench, json.dumps(plan))
            verify_refused("referencePack.noMaxTitle")
            metric(plan, 2)["maximumEdit"]["title"] = "referencePack.health"

            metric(plan, 4).pop("lock")
            metric(plan, 4).update(feature="enabled")
            reseal(workbench, json.dumps(plan))
            self.run_tool("verify-pack", pack)

            def capability(cap: str, required: bool) -> None:
                current = json.loads(manifest.read_bytes())
                capabilities = [name for name in current["requiredCoreCapabilities"] if name != cap]
                if required:
                    capabilities.append(cap)
                current["requiredCoreCapabilities"] = capabilities
                manifest.write_text(json.dumps(current), encoding="utf-8")

            # Released packs declare an order with gaps and its old storage.
            layout = {"slots": ["addGold", None, "enabled", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"],
                      "storageVersion": 6, "aliases": {"oldGold": "addGold"}, "retired": ["oldGift"],
                      "legacyProfileDefaults": [{"oldGold": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"},
                                                 "oldGift": {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"}}]}
            sample = json.loads(original)
            sample["shortcuts"] = layout
            reseal(workbench, json.dumps(sample))
            self.run_tool("verify-pack", pack)
            original_layout = layout.copy()
            for change, reason in [
                ({"slots": ["addGold", "addGold", "enabled", "decreaseGameSpeed", "increaseGameSpeed", "disableAll"]},
                 "shortcut slots must name every canonical action exactly once."),
                ({"slots": original_layout["slots"] + [None] * 144}, "shortcut slots exceed physical capacity."),
                ({"aliases": {"enabled": "addGold"}}, "invalid shortcut aliases or retired IDs."),
                ({"aliases": {"layoutVersion": "addGold"}}, "invalid shortcut aliases or retired IDs."),
                ({"retired": ["layoutVersion"]}, "invalid shortcut aliases or retired IDs."),
                ({"storageVersion": 0}, "invalid shortcut storage version."),
                ({"storageVersion": 6.0}, "shortcut storageVersion must be an integer token."),
                ({"legacyProfileDefaults": [{"oldGold": {"keyCode": 18.0, "modifiers": 6144, "keyLabel": "1"}}]},
                 "shortcut keyCode must be an integer token."),
                ({"legacyProfileDefaults": [{"alien": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"}}]},
                 "invalid legacy Profile shortcut table."),
                ({"actionPrefix": "another."}, "invalid shortcut storage prefix."),
            ]:
                sample["shortcuts"] = {**original_layout, **change}
                reseal(workbench, json.dumps(sample))
                verify_refused(reason)

            # Current packs declare only what Profiles need. Earlier versions of Core cannot read that.
            order = {key: original_layout[key] for key in ("slots", "storageVersion")}
            metadata = {key: value for key, value in original_layout.items() if key not in order}
            sample["shortcuts"] = {**metadata, "speedPrecision": "float32"}
            reseal(workbench, json.dumps(sample))
            verify_refused("omits a capability")
            capability("page_order_shortcuts_v1", True)
            self.run_tool("verify-pack", pack)
            for change, reason in [
                ({"slots": order["slots"]}, "shortcut slots and storageVersion belong together."),
                ({"storageVersion": order["storageVersion"]}, "shortcut slots and storageVersion belong together."),
                ({"actionPrefix": "shortcut."}, "shortcut slots and storageVersion belong together."),
                ({"aliases": {"enabled": "addGold"}}, "invalid shortcut aliases or retired IDs."),
                ({"retired": ["oldGold"]}, "invalid shortcut aliases or retired IDs."),
            ]:
                sample["shortcuts"] = {**metadata, **change}
                reseal(workbench, json.dumps(sample))
                verify_refused(reason)
            capability("page_order_shortcuts_v1", False)

            reseal(workbench, original)

            for reason, change in refusals.items():
                with self.subTest(reason=reason):
                    plan = json.loads(original)
                    change(plan)
                    # Matching hashes are not enough to make a valid declaration.
                    reseal(workbench, json.dumps(plan))
                    verify_refused(reason)

            # Opt-in percent receipt labels are validated at the same seal boundary,
            # without allowing a count card or an unlocalized module key.
            sample = json.loads(original)
            labels = {"waiting": "referencePack.gold", "saved": "referencePack.gold", "applied": "referencePack.gold"}
            metric(sample, 4)["edit"]["receiptFeedback"] = labels
            reseal(workbench, json.dumps(sample))
            self.run_tool("verify-pack", pack)
            labels["saved"] = "referencePack.missing"
            reseal(workbench, json.dumps(sample))
            verify_refused("referencePack.missing is not in both string tables")
            labels["saved"] = "referencePack.gold"
            metric(sample)["edit"]["receiptFeedback"] = labels
            reseal(workbench, json.dumps(sample))
            verify_refused("metric receipt feedback needs percentage bounds")

            # An editor action asks first. An older App would not.
            sample = json.loads(original)
            operation = {"id": "clearEggs", "button": "referencePack.gold", "action": {"command": "set_value"},
                         "inputIDs": ["eggOwner"], "subject": "eggOwner", "destructive": True,
                         "confirmation": {"title": "referencePack.gold", "message": "referencePack.health"}}
            sample["sections"][1]["groups"].append({"kind": "editor", "editor": {
                "id": "eggs", "title": "referencePack.gold", "icon": "chart", "actions": [operation],
                "inputs": [{"kind": "choice", "id": "eggOwner", "title": "referencePack.gold", "param": "owner"}],
                "layout": {"rows": [["eggOwner", "clearEggs"]]}}})
            reseal(workbench, json.dumps(sample))
            verify_refused("omits a capability")
            capability("editor_confirmation_v1", True)
            self.run_tool("verify-pack", pack)
            operation["confirmation"]["message"] = "referencePack.missing"
            reseal(workbench, json.dumps(sample))
            verify_refused("referencePack.missing is not in both string tables")
            capability("editor_confirmation_v1", False)

            # A published v1 Pack may still carry the retired declaration;
            # validate its historical shape without providing an editor.
            sample = json.loads(original)
            tool = {"labels": "referencePack.file.", "icon": "workshop", "catalog": "status", "export": "set_value",
                    "categories": [{"id": "data", "title": "referencePack.gold", "icon": "box"}], "ruleIcons": {"count": "chart"}}
            sample["management"]["fileTransform"] = tool
            reseal(workbench, json.dumps(sample))
            self.run_tool("verify-pack", pack)
            tool["labels"] = "referencePack.file"
            reseal(workbench, json.dumps(sample))
            verify_refused("fileTransform labels needs a localization prefix ending in a dot.")
            tool["labels"] = "referencePack.file."
            tool["categories"] *= 2
            reseal(workbench, json.dumps(sample))
            verify_refused("fileTransform needs distinct categories.")

            # Only the existing single/dual choice and the actual mixed row
            # are admitted. A third input still belongs to an acquisition.
            mixed = json.loads(original)
            entry = own(mixed, "setQuality")
            entry["inputs"].append({**own(mixed, "setLevel")["inputs"][0], "id": "mixedLevel", "param": "level"})
            entry["retainsSelection"] = True
            entry["inputs"][0]["retainChoice"] = True
            reseal(workbench, json.dumps(mixed))
            verify_refused("omits a capability")
            capability("owner_retained_choice_v1", True)
            self.run_tool("verify-pack", pack)
            entry["inputs"].append({**entry["inputs"][0], "id": "thirdChoice", "param": "third", "retainChoice": False})
            reseal(workbench, json.dumps(mixed))
            verify_refused("setQuality may have one input, two choices, or a choice followed by a number")
            capability("owner_retained_choice_v1", False)

            from fixtures.pack_choice_editor import declaration
            def editor_plan():
                result = json.loads(original)
                result["sections"][1]["groups"].append(declaration())
                return result
            valid_editor = editor_plan()
            reseal(workbench, json.dumps(valid_editor))
            self.run_tool("verify-pack", pack)
            owner_editor = editor_plan()
            owner_editor["sections"][1]["groups"][-1]["editor"]["inputs"][0]["retainChoice"] = True
            reseal(workbench, json.dumps(owner_editor))
            verify_refused("omits a capability")
            capability("owner_retained_choice_v1", True)
            self.run_tool("verify-pack", pack)
            capability("owner_retained_choice_v1", False)
            for change, reason in [
                (lambda e: e["inputs"][0].update(retainChoice=True, preference="badSharedOwner"), "retained top-level choice needs its own observed owner"),
                (lambda e: e["inputs"][0].update(dependsOn="editSubject"), "needs an earlier choice"),
                (lambda e: e.update(searchInput="editLevel"), "Editor search needs a choice input"),
                (lambda e: e["actions"][0]["inputIDs"].remove("editSource"), "omits a dependent input's owner"),
                (lambda e: e["actions"][0].update(subject="editLevel"), "needs a required selected subject"),
                (lambda e: e["actions"][0].update(changes=["editSubject"]), "invalid edited input IDs"),
                (lambda e: e["inputs"][3].update(retainChoice=True), "can retain only a choice"),
                (lambda e: e["inputs"].append(dict(e["inputs"][0], id="sixth")), "one to five inputs"),
                (lambda e: e.pop("layout"), "layout"),
                (lambda e: e["layout"].update(width=200), "Unknown field in pack: width"),
                (lambda e: e["layout"].update(settingsSubject="editLevel"), "initial operation subject"),
                (lambda e: e["layout"].update(confirmSettingsChange=True), "settings subject and confirmation labels"),
                (lambda e: e["layout"]["rows"][1].remove("editMode"), "layout must place editMode exactly once"),
                (lambda e: e["layout"]["rows"][1].append("editGrade"), "layout must place editGrade exactly once"),
                (lambda e: e["layout"]["rows"][1].append("resetGrade"), "layout names unknown resetGrade"),
                (lambda e: e["layout"]["header"].append(e["layout"]["rows"][1].pop()), "layout header takes inputs only, not editorRemove"),
                (lambda e: e["layout"]["rows"].append([]), "layout has an empty row"),
                (lambda e: e["actions"][1].update(changes=["editSource"]), "editorRemove must stand right after the input it edits"),
            ]:
                editor = editor_plan()
                change(editor["sections"][1]["groups"][-1]["editor"])
                reseal(workbench, json.dumps(editor))
                verify_refused(reason)
            # An action that edits one input follows it, and nothing has to stand beside the title.
            editor = editor_plan()
            declared = editor["sections"][1]["groups"][-1]["editor"]
            declared["actions"][1]["changes"] = ["editSource"]
            declared["layout"] = {"rows": [["editSource", "editorRemove", "editSubject", "editGrade", "editLevel"], ["editMode", "editorAcquire"]]}
            reseal(workbench, json.dumps(editor))
            self.run_tool("verify-pack", pack)

            for low, high in [(0, 1000), (10, 500)]:
                declared = json.loads(original)
                own(declared, "gameSpeed")["percent"] = {"minimum": low, "maximum": high, "step": None, "factor": True, "reset": 1}
                metric(declared, 4)["edit"]["percent"]["step"] = None
                reseal(workbench, json.dumps(declared))
                self.run_tool("verify-pack", pack)
            own(declared, "gameSpeed")["percent"] = {"minimum": 10, "maximum": 500, "step": None, "factor": True, "reset": 0}
            reseal(workbench, json.dumps(declared))
            verify_refused("gameSpeed has a speed reset outside its editable range.")
            declared = json.loads(original)
            own(declared, "luck")["percent"]["reset"] = None
            own(declared, "luck")["pairedAction"] = {"id": "pairedLuck", "button": "referencePack.gold", "shortcut": True, "shortcutTitle": "referencePack.health", "action": {"command": "status"}}
            own(declared, "enabled")["multiplier"] = {"id": "gain", "percent": {"minimum": 100, "maximum": 10000, "factor": True, "step": None},
                "preset": 2, "action": {"command": "set_value", "params": {"field": "gain"}, "valueParam": "value"}}
            metric(declared).update(help="referencePack.power.help")
            metric(declared, 4).update(style="stat", relative={
                "measurement": "referencePack.level.detail", "resetTitle": "referencePack.gold", "clearTitle": "referencePack.health",
                "clear": {"id": "clearPower", "action": {"command": "status"}}})
            confirm = {"id": "confirm", "kind": "action", "title": "referencePack.health", "icon": "shield",
                "button": "referencePack.gold", "action": {"command": "status"},
                "confirmation": {"title": "referencePack.health", "message": "referencePack.power.help"}}
            declared["sections"][1]["groups"][0]["rows"].append(confirm)
            # Released packs carry a column count. Core accepts and ignores it.
            declared["sections"][0]["groups"][0]["columns"] = 5
            reseal(workbench, json.dumps(declared))
            self.run_tool("verify-pack", pack)
            confirm["shortcut"] = True
            reseal(workbench, json.dumps(declared))
            verify_refused("confirm confirmation requires an ordinary action without inputs or shortcut.")
            confirm.pop("shortcut")
            gain = own(declared, "enabled")["multiplier"]
            gain["help"] = "referencePack.power.help"
            reseal(workbench, json.dumps(declared))
            verify_refused("gain needs a title for independent search.")
            gain["title"] = "referencePack.power"
            gain["searchTerms"] = ["referencePack.gifts"]
            reseal(workbench, json.dumps(declared))
            self.run_tool("verify-pack", pack)
            gain["searchTerms"] = ["referencePack.noRateTerm"]
            reseal(workbench, json.dumps(declared))
            verify_refused("referencePack.noRateTerm")
            gain["searchTerms"] = ["referencePack.gifts"]
            gain["preset"] = 0
            reseal(workbench, json.dumps(declared))
            verify_refused("gain has an invalid multiplier preset.")
            gain["preset"] = 2
            gain["resetTitle"] = "referencePack.gold"
            gain["percent"]["reset"] = 0
            reseal(workbench, json.dumps(declared))
            verify_refused("gain has an invalid multiplier reset.")
            gain["percent"]["reset"] = 1
            metric(declared, 4)["unit"] = "seconds"
            reseal(workbench, json.dumps(declared))
            verify_refused("power has an incompatible stat unit.")
            metric(declared, 4).pop("unit")
            metric(declared, 4).pop("relative")
            metric(declared, 4).update(style="percent", resetTitle="referencePack.gold", lock={**lock, "id": "powerResetLock"})
            metric(declared, 4)["edit"]["percent"].update(meaning="addedPoints", factor=False, reset=100)
            reseal(workbench, json.dumps(declared))
            self.run_tool("verify-pack", pack)
            metric(declared, 4).pop("lock")
            metric(declared, 4).update(feature="enabled")
            reseal(workbench, json.dumps(declared))
            self.run_tool("verify-pack", pack)
            metric(declared, 4).pop("feature")
            metric(declared, 4)["edit"]["percent"]["factor"] = True
            reseal(workbench, json.dumps(declared))
            verify_refused("power added points cannot be encoded as a factor.")
            metric(declared, 4)["edit"]["percent"]["factor"] = False
            metric(declared).update(style="clock")
            reseal(workbench, json.dumps(declared))
            self.run_tool("verify-pack", pack)

            compact = json.loads(original)
            parent = own(compact, "enabled")
            option = {"kind": "toggle", "id": "force", "title": "referencePack.health", "icon": "shield",
                      "action": {"command": "set_enabled", "valueParam": "value"}}
            picker = {"kind": "select", "id": "rarity", "title": "referencePack.quality", "icon": "chart",
                      "action": {"command": "select_slot", "valueParam": "slot"}}
            parent["options"] = [option, {**option, "id": "forceTwo"}, picker]
            reseal(workbench, json.dumps(compact))
            self.run_tool("verify-pack", pack)
            for invalid in [[picker, option], [option, picker, {**picker, "id": "otherPicker"}],
                            [{**option, "shortcut": True}, picker],
                            [{**option, "options": [option, picker]}, picker]]:
                parent["options"] = invalid
                reseal(workbench, json.dumps(compact))
                verify_refused("enabled options need one or two ordinary switches and one picker.")
            parent["options"] = [{**option, "id": "enabled"}, picker]
            reseal(workbench, json.dumps(compact))
            verify_refused("duplicate control ID enabled")

            for token in ["null", "1.0", "1e0", "1.0000000000000001", "true"]:
                with self.subTest(workbenchVersion=token):
                    reseal(workbench, original.replace('"workbenchVersion": 1', '"workbenchVersion": ' + token, 1))
                    verify_refused("workbenchVersion must be an integer")
            for token in ["25.0", "25e0", "25.00000000000000001"]:
                with self.subTest(constant=token):
                    reseal(workbench, original.replace('"amount": 25', '"amount": ' + token, 1))
                    verify_refused("must be integer tokens")
            for bad, key in [
                (original.replace('"workbenchVersion": 1', r'"workbenchVersion": 1, "workbench\u0056ersion": 1', 1),
                 "workbenchVersion"),
                (original.replace('"amount": 25', r'"amount": 25, "am\u006funt": 25', 1), "amount"),
            ]:
                reseal(workbench, bad)
                verify_refused(f"Duplicate JSON key '{key}'")
            reseal(workbench, original)
            # An entry needs all of its commands, and an editor needs saves to edit.
            sealed = manifest.read_text(encoding="utf-8")
            for entry, missing in [("profiles", "manage_newer_profile"), ("diagnostics", "diagnostics"),
                                   ("saveEditor", "save_editor_apply")]:
                with self.subTest(missing=missing):
                    fewer = json.loads(sealed)
                    fewer["commands"] = [rule for rule in fewer["commands"] if rule["name"] != missing]
                    manifest.write_text(json.dumps(fewer), encoding="utf-8")
                    verify_refused(f"management.{entry} needs the commands {missing}.")
            # Replacing a damaged save is optional, but takes both of its commands.
            recovery = [{"name": "save_editor_" + name, "timeoutSeconds": 30.0, "requiresTrustedTarget": False,
                         "supportsOfflineIntent": False, "requiresTargetOwnership": False}
                        for name in ("preview_recovery", "confirm_recovery")]
            for present, missing in [recovery, recovery[::-1]]:
                with self.subTest(missing=missing["name"]):
                    partial = json.loads(sealed)
                    partial["commands"].append(present)
                    manifest.write_text(json.dumps(partial), encoding="utf-8")
                    verify_refused(f"management.saveEditor needs the commands {missing['name']}.")
            complete = json.loads(sealed)
            complete["commands"] += recovery
            manifest.write_text(json.dumps(complete), encoding="utf-8")
            self.run_tool("verify-pack", pack)
            saveless = json.loads(sealed)
            del saveless["saveManagement"]
            manifest.write_text(json.dumps(saveless), encoding="utf-8")
            verify_refused("management.saveEditor needs saveManagement")
            manifest.write_text(sealed, encoding="utf-8")
            # Exact versions, escaped unique keys and decimal bounds still work.
            valid = original.replace('"workbenchVersion"', r'"workbench\u0056ersion"', 1).replace('"minimum": 0', '"minimum": 0.0', 1)
            reseal(workbench, valid)
            self.run_tool("verify-pack", pack)
            reseal(workbench, original)

            def refuses(reason: str, declaration: Path = module / "module.json") -> None:
                refused = self.run_tool("emit-pack-manifest", "--manifest", declaration, "--pack-dir", pack,
                                        "--worker", "worker/reference_pack-worker", check=False)
                self.assertNotEqual(refused.returncode, 0)
                self.assertIn(reason, refused.stderr)

            strings = chinese.read_text(encoding="utf-8")
            table = json.loads(strings)
            # Validate the same dictionary and version through both runtime
            # verify-pack and the emitter, including headerless duplicate keys.
            entries = json.dumps(table["entries"], ensure_ascii=False)
            for header in ['"schemaVersion": null,', '"schemaVersion": 1.0,', '"schemaVersion": 1e0,',
                           '"schemaVersion": 1.0000000000000001,']:
                bad = "{" + header + '"entries":' + entries + "}"
                reseal(chinese, bad)
                verify_refused("unsupported schemaVersion")
                refuses("unsupported schemaVersion")
            for bad in [
                '{' + r'"schemaVersion": 1, "schema\u0056ersion": 1,' + '"entries":' + entries + "}",
                '{"entries":{' + r'"referencePack.gold": "first", "referencePack.\u0067old": "second",' + entries[1:],
            ]:
                reseal(chinese, bad)
                verify_refused("Duplicate JSON key")
                refuses("Duplicate JSON key")
            reseal(chinese, strings)
            self.run_tool("verify-pack", pack)
            del table["entries"]["referencePack.gold"]
            chinese.write_text(json.dumps(table), encoding="utf-8")
            refuses("referencePack.gold is not in both string tables")
            chinese.write_text(json.dumps({**json.loads(strings), "schemaVersion": 2}), encoding="utf-8")
            refuses("reference_pack.zh-CN.json has an unsupported schemaVersion")
            chinese.write_text(strings, encoding="utf-8")
            source = Path(td) / "source"
            shutil.copytree(module, source)
            raw = json.loads((source / "module.json").read_text(encoding="utf-8"))
            raw["hostCapabilities"]["quitResetSettingsPaths"] = ["reference_pack/settings.json"]
            (source / "module.json").write_text(json.dumps(raw), encoding="utf-8")
            refuses("quitResetSettingsPaths needs session.quit", source / "module.json")

if __name__ == "__main__":
    unittest.main(verbosity=2)
