"""The release handoff matches the tested ZIP, not just a version or commit."""
import hashlib
import json
import os
import plistlib
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile

TOOL = Path(__file__).resolve().parents[1] / "Tools/verify_release_handoff.swift"


def test_handoff():
    with tempfile.TemporaryDirectory() as temp:
        repo = Path(temp)
        verifier = repo / "VerifyReleaseHandoff"
        subprocess.run(["swiftc", str(TOOL), str(TOOL.parent / "BuildSupport/MetadataJSON.swift"),
                        str(TOOL.parent / "BuildSupport/ReleaseArchiveProof.swift"),
                        "-o", str(verifier)], check=True)
        product = {
            "app": {"displayName": "Example", "bundleIdentifier": "org.example.app"},
            "architectures": ["arm64"], "minimumMacOS": "26.0", "modules": ["one", "two"],
        }
        version = {"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "4"}
        (repo / "app.json").write_text(json.dumps(product))
        (repo / "Info.plist").write_bytes(plistlib.dumps(version))

        def git(*args):
            return subprocess.check_output(["git", *args], cwd=repo, text=True).strip()

        git("init", "-q")
        git("add", "app.json", "Info.plist")
        git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
            "commit", "-qm", "candidate", "--no-gpg-sign")
        revision = git("rev-parse", "HEAD")
        # The local checkout may have advanced since the tested commit.
        (repo / "Info.plist").write_bytes(plistlib.dumps(dict(version, CFBundleVersion="5")))

        identity = {
            "origin": "ci", "sourceState": "clean", "sourceRevision": revision,
            "productSelection": "all", "moduleIDs": product["modules"],
        }
        info = dict(version, CFBundleIdentifier="org.example.app", LSArchitecturePriority=["arm64"],
                    LSMinimumSystemVersion="26.0", MGTBuildIdentity=identity)
        candidate = repo / "renamed.zip"

        def write(modules=product["modules"], **updates):
            with ZipFile(candidate, "w") as archive:
                archive.writestr("Example.app/Contents/Info.plist", plistlib.dumps(info | updates))
                archive.writestr("Example.app/Contents/Resources/GAME_MODULES.json", json.dumps(modules))
            return hashlib.sha256(candidate.read_bytes()).hexdigest()

        def check(digest, error=None, source=revision):
            result = subprocess.run([str(verifier), str(candidate), "--revision", source,
                                     "--sha256", digest], cwd=repo, capture_output=True, text=True)
            if error:
                assert result.returncode == 2 and not result.stdout and error in result.stderr, result
            else:
                assert result.returncode == 0, result.stderr
                receipt = json.loads(result.stdout)
                assert receipt["revision"] == source and receipt["sha256"] == digest
                assert receipt["version"] == "1.2.3" and receipt["build"] == "4"

        tested = write()
        check(tested)
        documented = subprocess.run(["bash", str(TOOL.with_suffix(".sh")), f"--revision={revision}",
                                     "--sha256", tested, str(candidate)], check=True,
                                    cwd=repo, capture_output=True, text=True)
        assert json.loads(documented.stdout)["sha256"] == tested
        assert hashlib.sha256(candidate.read_bytes()).hexdigest() == tested
        check(tested, "full", revision[:8])
        with ZipFile(candidate, "a") as archive:
            archive.comment = b"same content, different bytes"
        check(tested, "SHA-256")
        inner = candidate.read_bytes()
        with ZipFile(candidate, "w") as archive:
            archive.writestr("MacGamingTrainer.zip", inner)
        check(hashlib.sha256(candidate.read_bytes()).hexdigest(), "Info.plist")
        check(write(CFBundleVersion="5"), "CFBundleVersion")
        check(write(LSMinimumSystemVersion="14.0"), "LSMinimumSystemVersion")
        check(write(modules=["one"]), "GAME_MODULES.json")
        for key, value in [("sourceRevision", "a" * 40), ("origin", "local"), ("sourceState", "dirty"),
                           ("productSelection", "one"), ("moduleIDs", ["one"])]:
            check(write(MGTBuildIdentity=identity | {key: value}), key)

        # The final default product's actual source declaration determines
        # Core-only identity; neither a legacy stamp nor sibling inventory
        # can stand in for the empty installed App.
        product["modules"] = []
        (repo / "app.json").write_text(json.dumps(product))
        (repo / "Info.plist").write_bytes(plistlib.dumps(version))
        git("add", "app.json", "Info.plist")
        git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
            "commit", "-qm", "Core-only candidate", "--no-gpg-sign")
        core_revision = git("rev-parse", "HEAD")
        core_identity = identity | {"sourceRevision": core_revision, "productSelection": "core-only", "moduleIDs": []}
        check(write(modules=[], MGTBuildIdentity=core_identity), source=core_revision)
        check(write(modules=[], MGTBuildIdentity=core_identity | {"productSelection": "all"}),
              "productSelection", source=core_revision)
        check(write(modules=["one"], MGTBuildIdentity=core_identity), "GAME_MODULES.json", source=core_revision)
        check(write(modules=[], MGTBuildIdentity=core_identity | {"moduleIDs": ["one"]}), "moduleIDs", source=core_revision)


def test_release_dispatch():
    """Exercise the actual shell dispatch with local, inert artifacts and fake GitHub CLI."""
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary).resolve()
        repo, artifacts, bin_dir = root / "source", root / "artifacts", root / "bin"
        repo.mkdir(); artifacts.mkdir(); bin_dir.mkdir()
        (repo / "app.json").write_text('{"modules":["alpha","beta"]}')
        subprocess.run(["git", "init", "-q", repo], check=True)

        def git(*args):
            return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()

        git("add", "app.json")
        git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "old", "--no-gpg-sign")
        git("tag", "v0.6.1")
        (repo / "app.json").write_text('{"modules":[]}')
        for game in ("alpha", "beta"):
            module = repo / "Modules" / game
            module.mkdir(parents=True)
            (module / "module.json").write_text(json.dumps(dict(id=game, packVersion="1.0.0")))
        pins = repo / "tests/fixtures/pack_compatibility/releases.json"
        pins.parent.mkdir(parents=True)
        pins.write_text(json.dumps({"releases": [{"tag": tag} for tag in (
            "pack-alpha-v1.0.0", "pack-alpha-v1.10.0", "pack-beta-v1.0.0")]}))
        core_pin = repo / "tests/fixtures/core_compatibility/release.json"
        core_pin.parent.mkdir()
        core = {"tag": "v0.7.0", "revision": "a" * 40, "sha256": "b" * 64}
        core_pin.write_text(json.dumps({"id": "core", **core}))
        git("add", ".")
        git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "candidate", "--no-gpg-sign")
        revision = git("rev-parse", "HEAD")
        short = revision[:8]
        core_folder, pack_folder = artifacts / "core", artifacts / "packs"
        core_folder.mkdir(); pack_folder.mkdir()
        digests = {}
        for game in ("core", "alpha", "beta"):
            name = "MacGamingTrainer.zip" if game == "core" else f"MacGamingTrainer-{game}-1.0.0-{short}.zip"
            path = (core_folder if game == "core" else pack_folder) / name
            with ZipFile(path, "w") as archive:
                archive.writestr("fixture", game)
            digests[game] = hashlib.sha256(path.read_bytes()).hexdigest()
            if game != "core":
                path.with_name(name + ".sha256").write_text(f"{digests[game]}  {name}\n")

        (pack_folder / "reverse-core-admission.json").write_text(json.dumps({
            "schemaVersion": 1, "sourceRevision": revision, "core": core,
            "candidates": {game: {"archive": f"MacGamingTrainer-{game}-1.0.0-{short}.zip",
                                  "sha256": digests[game], "outcome": "admitted",
                                  "missingCapabilities": []} for game in ("alpha", "beta")},
        }))
        journal = root / "journal.jsonl"
        fake = root / "fake.py"
        fake.write_text(r"""
# The dispatch checks start a fresh CLI for each operation. Only downloads,
# filtering and artifact validation need the heavier standard library modules.
import json, os, sys
cmd, *args = sys.argv[1:]
mode = os.environ.get("MODE", "")
def log(*row):
    with open(os.environ["JOURNAL"], "a") as out: out.write(json.dumps(row) + "\n")
sha = os.environ["GITHUB_SHA"]
if cmd == "gh":
    if args[0] == "api" and args[1].endswith("/releases/latest"):
        assert args[1] == f"repos/{os.environ['GITHUB_REPOSITORY']}/releases/latest"
        log("latest-core")
        if mode == "latest-core-failed": sys.exit(1)
        result = {"tag_name": "v0.7.0", "draft": False, "prerelease": False}
        if mode == "latest-core-newer": result["tag_name"] = "v0.7.0+b14"
        if mode == "latest-core-pack": result["tag_name"] = "pack-alpha-v1.0.0"
        if mode == "latest-core-draft": result["draft"] = True
        if mode == "latest-core-prerelease": result["prerelease"] = True
        if mode == "latest-core-missing": result.pop("tag_name")
        print(json.dumps(result))
    elif args[0] == "api" and args[1].endswith("/releases?per_page=100"):
        import subprocess
        assert args[1] == f"repos/{os.environ['GITHUB_REPOSITORY']}/releases?per_page=100"
        assert "--paginate" in args
        log("stable-releases")
        if mode == "release-list-failed": sys.exit(1)
        def release(tag, draft=False, prerelease=False):
            return dict(tag_name=tag, draft=draft, prerelease=prerelease)
        # Two deliberately unsorted pages; 1.10.0 must outrank 1.9.0.
        pages = [[release("v0.9.0"), release("pack-alpha-v1.10.0"),
                  release("pack-beta-v99.0.0", draft=True)],
                 [release("pack-alpha-v1.9.0"), release("pack-beta-v1.0.0"),
                  release("pack-alpha-v9.0.0", prerelease=True)]]
        if mode == "missing-newest": pages[1].append(release("pack-alpha-v1.11.0"))
        if mode == "missing-new-pack": pages[1].append(release("pack-gamma-v1.0.0"))
        for page in pages:
            subprocess.run(["jq", "-r", args[-1]], input=json.dumps(page), text=True, check=True)
    elif args[0] == "api" and "/jobs?" in args[1]:
        assert args[1] == f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['CANDIDATE_RUN']}/jobs?filter=latest&per_page=100"
        assert "--paginate" in args and 'select(.name == "compatibility (all)")' in args[-1]
        log("compatibility")
        if mode in ("missing-compatibility", "representative-compatibility"):
            pass  # Neither has an all-cohort job.
        else:
            row = "\t".join(("0" * 40 if mode == "wrong-compatibility-sha" else sha,
                              "in_progress" if mode == "unfinished-compatibility" else "completed",
                              "failure" if mode == "failed-compatibility" else "success"))
            print(row)
            if mode == "duplicate-compatibility": print(row)
    elif args[0] == "api" and "/artifacts?" in args[1]:
        assert args[1] == f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['CANDIDATE_RUN']}/artifacts?per_page=100"
        assert "--paginate" in args and "select(.expired == false)" in args[-1]
        prefix = "MGT-pack-candidates-" + sha
        suffixes = {
            "batched": ["-alpha", "-beta"],
            "missing-batch": ["-alpha"],
            "duplicate-batch": ["-alpha", "-alpha+beta"],
            "mixed-batch": ["", "-alpha"],
            "wrong-batch": ["-alpha_extra", "-beta"],
            "batched-corrupt": ["-alpha", "-beta"],
        }.get(mode, [""])
        print("\n".join(prefix + suffix for suffix in suffixes))
        log("artifacts")
    elif args[0] == "api":
        log("run", args[-1])
        value = dict(head_sha=sha, head_branch="main", repository=dict(full_name=os.environ["GITHUB_REPOSITORY"]),
                     path=".github/workflows/build2-macos.yml@main", event="workflow_dispatch", status="completed", conclusion="success")
        if mode == "wrong-sha": value["head_sha"] = "1" * 40
        if mode == "wrong-workflow": value["path"] = ".github/workflows/release.yml@main"
        if mode == "wrong-repo": value["repository"]["full_name"] = "other/repo"
        if mode == "wrong-event": value["event"] = "pull_request"
        if mode == "failed-run": value["conclusion"] = "failure"
        print(json.dumps(value))
    elif args[:2] == ["run", "download"]:
        import pathlib, shutil
        name, out = args[args.index("--name") + 1], pathlib.Path(args[args.index("--dir") + 1])
        assert args[2] == os.environ["CANDIDATE_RUN"]
        assert args[args.index("--repo") + 1] == os.environ["GITHUB_REPOSITORY"]
        kind = "core" if name == "MacGamingTrainer-" + sha else "packs"
        prefix = ("MacGamingTrainer-" if kind == "core" else "MGT-pack-candidates-") + sha
        assert name == prefix or (kind == "packs" and name.startswith(prefix + "-"))
        suffix = name.removeprefix(prefix)
        ids = suffix[1:].split("+") if suffix else []
        log("download", kind + (":" + "+".join(ids) if ids else ""))
        for path in (pathlib.Path(os.environ["ARTIFACTS"]) / kind).iterdir():
            if path.name == "reverse-core-admission.json":
                if mode == "reverse-missing": continue
                receipt = json.loads(path.read_bytes())
                if ids:
                    receipt["candidates"] = {game: row for game, row in receipt["candidates"].items() if game in ids}
                if mode == "reverse-schema": receipt["schemaVersion"] = 2
                if mode == "reverse-source": receipt["sourceRevision"] = sha[:8]
                if mode == "reverse-core-tag": receipt["core"]["tag"] = "v0.6.9"
                if mode == "reverse-core-revision": receipt["core"]["revision"] = "c" * 40
                if mode == "reverse-core-sha": receipt["core"]["sha256"] = "c" * 64
                candidate = receipt["candidates"].get("alpha")
                if candidate is not None:
                    if mode == "reverse-archive": candidate["archive"] = "wrong.zip"
                    if mode == "reverse-digest": candidate["sha256"] = "0" * 64
                    if mode == "reverse-required":
                        candidate.update(outcome="requires-new-core", missingCapabilities=["future_capability"])
                    if mode == "reverse-missing-capability": candidate["missingCapabilities"] = ["future_capability"]
                    if mode == "reverse-wrong-id":
                        receipt["candidates"]["another"] = receipt["candidates"].pop("alpha")
                if mode == "reverse-second-refused":
                    receipt["candidates"]["beta"].update(outcome="requires-new-core", missingCapabilities=["new_capability"])
                (out / path.name).write_text(json.dumps(receipt) +
                                             ("\n" + json.dumps(receipt) if mode == "reverse-duplicate" else ""))
                continue
            if mode == "missing-beta" and "-beta-" in path.name: continue
            if ids and not any("-" + game + "-" in path.name for game in ids): continue
            shutil.copy2(path, out / path.name)
            if mode == "batched-corrupt" and "-beta-" in path.name and path.suffix == ".zip":
                with (out / path.name).open("ab") as changed: changed.write(b"changed")
    elif args[:2] == ["release", "view"]:
        log("prior-pack", args[2])
        if mode == "missing-prior": sys.exit(1)
        game = args[2].split("-")[1]
        name = f"MacGamingTrainer-{game}-1.0.0-{sha[:8]}.zip"
        if mode == "wrong-prior-assets": name = "unrelated.zip"
        print(json.dumps(dict(isDraft=False, isPrerelease=False, assets=[{"name": name}, {"name": name + ".sha256"}])))
    elif args[:2] == ["release", "download"]:
        import pathlib, shutil
        game = args[2].split("-")[1]
        name = f"MacGamingTrainer-{game}-1.0.0-{sha[:8]}.zip"
        assert [args[i + 1] for i, arg in enumerate(args) if arg == "--pattern"] == [name, name + ".sha256"]
        out = pathlib.Path(args[args.index("--dir") + 1])
        for asset in (name, name + ".sha256"):
            shutil.copy2(pathlib.Path(os.environ["ARTIFACTS"]) / "packs" / asset, out / asset)
        if mode == "wrong-prior-bytes":
            with open(out / name, "ab") as changed: changed.write(b"changed")
        if mode == "wrong-prior-sidecar":
            (out / (name + ".sha256")).write_text(f"{'0' * 64}  {name}\n")
        log("prior-bytes", game)
    else: raise AssertionError(args)
elif cmd == "verifier":
    op, *target = args
    if op == "plan-independent-release":
        game = "core" if target == ["core"] else target[1]
        print(json.dumps(dict(version="0.7.0" if game == "core" else "1.0.0", build="13", shortRevision=sha[:8])))
    elif op in ("verify-tested-independent-release", "publish-independent-release"):
        import hashlib, pathlib
        game = "core" if target[0] == "core" else target[1]
        path, expected = pathlib.Path(target[-2]), target[-1]
        assert hashlib.sha256(path.read_bytes()).hexdigest() == expected
        assert path.with_name(path.name + ".sha256").read_text() == expected + "  " + path.name + "\n"
        log("check" if op.startswith("verify") else "publish", game, expected)
        if op.startswith("publish") and game == "beta" and mode == "publish-failed": sys.exit(2)
    elif op == "verify-module-build":
        assert "--archive" not in target and "--linked-sdk" in target and "--require-python-free" in target
        log("native", "core")
        if mode == "invalid-native": sys.exit(2)
    elif op == "verify-pack":
        import pathlib
        assert "--archive" not in target and "--module-dir" in target and "--probe-local-worker" in target
        assert os.environ["MGT_LUA52"] == os.environ["FIXTURE_EXPECTED_LUA"]
        log("native", pathlib.Path(target[0]).stem)
    else: raise AssertionError(args)
elif cmd == "ditto":
    import pathlib
    assert args[:2] == ["-x", "-k"] and pathlib.Path(args[2]).is_file()
    log("extract", pathlib.Path(args[2]).name)
else: raise AssertionError(cmd)
""")
        for command in ("gh", "ditto", "verifier"):
            executable = bin_dir / command
            executable.write_text(f'#!/bin/bash\nexec "$FIXTURE_PYTHON" -IS "$FIXTURE_SCRIPT" {command} "$@"\n')
            executable.chmod(0o755)
        tools = repo / "Tools"
        (tools / "BuildSupport").mkdir(parents=True)
        (tools / "ci_prerequisites").mkdir()
        (tools / "BuildSupport/compile.sh").write_text('cp "$FIXTURE_VERIFIER" "$1"\nchmod +x "$1"\n')
        (tools / "ci_prerequisites/lua52.sh").write_text('exit 0\n')
        import sys
        env = {**os.environ, "PATH": str(bin_dir) + os.pathsep + os.environ["PATH"],
               "FIXTURE_PYTHON": sys.executable, "FIXTURE_SCRIPT": str(fake), "FIXTURE_VERIFIER": str(bin_dir / "verifier"),
               "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REF": "refs/heads/main",
               "GITHUB_SHA": revision, "GITHUB_REPOSITORY": "example/repo", "CANDIDATE_RUN": "12345",
               "ARTIFACTS": str(artifacts), "JOURNAL": str(journal), "MGT_PACKAGING_SDK": "27.2"}

        # Simulate a fresh runner even when a local verification lane exports its own Lua cache.
        env.pop("MGT_PREREQUISITES_CACHE_DIR", None)
        env["MGT_LUA52"] = str(root / "stale-lua")

        def run(mode="", *, target="all", pack="", expected=digests, succeeds=False, attempted=(), custom_cache=False):
            journal.write_text("")
            with tempfile.TemporaryDirectory(dir=root) as runner:
                cache = Path(runner) / ("custom cache" if custom_cache else "ci-prerequisites")
                dispatch = {**env, "MODE": mode, "RELEASE_TARGET": target, "PACK_ID": pack,
                            "TESTED_SHA256": json.dumps(expected), "RUNNER_TEMP": runner,
                            "FIXTURE_EXPECTED_LUA": str(cache / "lua-5.2.4/src/lua")}
                if custom_cache:
                    dispatch["MGT_PREREQUISITES_CACHE_DIR"] = str(cache)
                result = subprocess.run(["bash", str(TOOL.parent / "publish_tested_release.sh")], cwd=repo,
                                        env=dispatch, capture_output=True, text=True)
                assert (result.returncode == 0) == succeeds, result
                rows = [json.loads(row) for row in journal.read_text().splitlines()]
                if not succeeds:
                    assert tuple(row[1] for row in rows if row[0] == "publish") == attempted, rows
                return rows

        for target in ("core", "all"):
            rows = run(target=target, pack="unexpected", expected=digests if target == "all" else {"core": digests["core"]})
            assert all(row[0] != "download" for row in rows), rows
        for mode in ("wrong-sha", "wrong-workflow", "wrong-repo", "wrong-event", "failed-run"):
            rows = run(mode)
            assert [row[0] for row in rows] == ["run"], rows
        missing_compatibility = ("missing-compatibility", "representative-compatibility",
                                 "wrong-compatibility-sha", "unfinished-compatibility",
                                 "failed-compatibility", "duplicate-compatibility")
        for mode in missing_compatibility:
            for target in ("core", "all"):
                rows = run(mode, target=target)
                assert [row[0] for row in rows] == ["run", "compatibility"], rows
        rows = run("missing-compatibility", target="pack", pack="alpha",
                   expected={"alpha": digests["alpha"]}, succeeds=True)
        assert not any(row[0] in ("compatibility", "stable-releases") for row in rows)
        for mode in ("missing-newest", "missing-new-pack", "release-list-failed"):
            for target in ("core", "all"):
                rows = run(mode, target=target)
                assert [row[0] for row in rows] == ["run", "compatibility", "stable-releases"], rows
        rows = run("missing-newest", target="pack", pack="alpha",
                   expected={"alpha": digests["alpha"]}, succeeds=True)
        assert "latest-core" in [row[0] for row in rows]
        assert not any(row[0] == "stable-releases" for row in rows)
        for mode in ("latest-core-failed", "latest-core-newer", "latest-core-pack",
                     "latest-core-draft", "latest-core-prerelease", "latest-core-missing"):
            rows = run(mode, target="pack", pack="alpha", expected={"alpha": digests["alpha"]})
            assert [row[0] for row in rows] == ["run", "latest-core"], rows
        rows = run("latest-core-newer")
        assert [row[0] for row in rows] == ["run", "compatibility", "stable-releases", "latest-core"], rows
        for mode in ("reverse-missing", "reverse-duplicate", "reverse-schema", "reverse-source", "reverse-core-tag",
                     "reverse-core-revision", "reverse-core-sha", "reverse-archive", "reverse-digest",
                     "reverse-required", "reverse-missing-capability", "reverse-wrong-id"):
            run(mode, target="pack", pack="alpha", expected={"alpha": digests["alpha"]})
        run("reverse-required")
        run("reverse-second-refused")  # every selected Pack must be admitted before any tag
        rows = run("reverse-second-refused", target="pack", pack="alpha",
                   expected={"alpha": digests["alpha"]}, succeeds=True)
        assert [row[1] for row in rows if row[0] == "publish"] == ["alpha"], rows
        run(expected={"core": digests["core"]})
        run("missing-beta")
        run(expected=digests | {"core": "0" * 64})
        run("invalid-native")
        # Once a Pack upload fails, the actual all-products dispatch must
        # stop before claiming or publishing Core as the repository latest.
        run("publish-failed", attempted=("alpha", "beta"))
        rows = run(succeeds=True)
        assert [row[1] for row in rows if row[0] == "publish"] == ["alpha", "beta", "core"], rows
        assert [row[1] for row in rows if row[0] == "native"] == ["alpha", "beta", "core"], rows
        assert max(i for i, row in enumerate(rows) if row[0] == "native") < min(i for i, row in enumerate(rows) if row[0] == "publish"), rows
        rows = run(target="pack", pack="alpha", expected={"alpha": digests["alpha"]}, succeeds=True, custom_cache=True)
        assert [row[1] for row in rows if row[0] == "download"] == ["packs"]
        assert [row[1] for row in rows if row[0] == "publish"] == ["alpha"]
        rows = run("batched", succeeds=True)
        assert [row[1] for row in rows if row[0] == "download"] == ["core", "packs:alpha", "packs:beta"]
        assert [row[1] for row in rows if row[0] == "publish"] == ["alpha", "beta", "core"]
        rows = run("batched", target="pack", pack="beta", expected={"beta": digests["beta"]}, succeeds=True)
        assert [row[1] for row in rows if row[0] == "download"] == ["packs:beta"]
        assert [row[1] for row in rows if row[0] == "publish"] == ["beta"]
        for mode in ("missing-batch", "duplicate-batch", "mixed-batch", "wrong-batch", "batched-corrupt"):
            run(mode)
        git("remote", "add", "origin", str(repo))
        git("tag", "pack-alpha-v1.0.0", "v0.6.1")
        git("tag", "pack-beta-v1.0.0")
        run(target="core", expected={"core": digests["core"]})  # incomplete accepted cohort
        run("missing-prior", target="core")
        run("wrong-prior-assets", target="core")
        run(target="core")  # tag points at old source
        git("tag", "-f", "pack-alpha-v1.0.0")
        run("wrong-prior-bytes", target="core")
        run("wrong-prior-sidecar", target="core")
        run(target="core", expected=digests | {"beta": "0" * 64})
        rows = run("latest-core-newer", target="core", succeeds=True)
        assert not any(row[0] == "latest-core" for row in rows)
        assert [row[1] for row in rows if row[0] == "download"] == ["core"]
        assert [row[1] for row in rows if row[0] == "prior-bytes"] == ["alpha", "beta"]
        assert [row[1] for row in rows if row[0] == "publish"] == ["core"]
        git("tag", "v0.7.0")
        rows = run(target="core", expected={"core": digests["core"]}, succeeds=True)
        assert not any(row[0] in ("prior-pack", "prior-bytes") for row in rows)


if __name__ == "__main__":
    test_handoff()
    test_release_dispatch()
    print("release_handoff_ok")
