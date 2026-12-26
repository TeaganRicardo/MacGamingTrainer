"""The release handoff matches the tested ZIP, not just a version or commit."""
import hashlib
import json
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


if __name__ == "__main__":
    test_handoff()
    print("release_handoff_ok")
