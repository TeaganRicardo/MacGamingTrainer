"""Portable negative controls for the actual native packaging verifier.

The real Mac suite verifies actual Mach-O signatures, SDKs and extracted ZIPs.
Here only unavailable macOS commands are fixture shims; every decision,
inventory check, parser and atomic publication is the shipping Swift tool.
"""
from pathlib import Path
import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile

from build_support_fixture import compile_build_tool

# Minimal external tool transcripts, including a second architecture. Do not
# reimplement the native verifier in Python to test a different implementation.
SHIM = r'''
import os, pathlib, plistlib, subprocess, sys
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
mode = os.environ.get("MGT_FIXTURE_MODE", "")
if name == "xcrun":
    if args[0] == "lipo":
        if "-archs" in args:
            print("arm64 x86_64")
        elif mode == "missing-arch" and args[1].endswith("fixture.dylib") and args[-1] == "x86_64":
            sys.exit("missing target slice")
    elif args[0] == "otool":
        file = pathlib.Path(args[-1])
        fat = file.read_bytes()[:4] == bytes.fromhex("cafebabe")
        arches = ["arm64", "x86_64"] if fat else [""]
        if file.name == "resource-helper" and mode == "missing-slice":
            arches.pop()
        if file.name == "resource-helper" and mode == "duplicate-slice":
            arches[-1] = "arm64"
        dep = "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)"
        for arch in arches:
            print(str(file) + (f" (architecture {arch}):" if arch else ":"))
            print(dep)
        if file.name == "resource-helper":
            dependencies = {"python": "@rpath/libpython3.15.dylib",
                            "lldb": "@rpath/DebuggerLLDBService.framework/DebuggerLLDBService"}
            if mode in dependencies:
                print("\t" + dependencies[mode] + " (compatibility version 1.0.0, current version 1.0.0)")
            elif mode == "malformed":
                print("not a dependency")
            elif mode == "warning":
                print("otool: truncated load command", file=sys.stderr)
    elif args[0] == "nm":
        print(args[2])
    elif args[0] == "swift-demangle":
        arch = sys.stdin.read().strip()
        print("nominal type descriptor for ExampleA.ExampleAGameModuleBinding")
        if mode == "host-mismatch" and arch == "x86_64":
            print("nominal type descriptor for ExampleB.ExampleBGameModuleBinding")
    else:
        sys.exit("Unexpected xcrun: " + repr(args))
elif name == "codesign":
    if args[0] == "--verify":
        if mode == "damaged":
            sys.exit("damaged signature")
    elif args[0] == "--display":
        identity = "org.example.game.fixture-worker" if mode != "wrong-identity" else "org.example.app.fixture-worker"
        print("Identifier=" + identity, file=sys.stderr)
        if mode == "entitlements":
            sys.stdout.buffer.write(plistlib.dumps({"unexpected": True}))
    else:
        sys.exit("Unexpected codesign: " + repr(args))
elif name == "ditto":
    if args[0] == "-c":
        source, dest = map(pathlib.Path, args[-2:])
        subprocess.run(["zip", "-q", "-r", str(dest), source.name], cwd=source.parent, check=True)
    elif args[0] == "-x":
        subprocess.run(["unzip", "-q", args[-2], "-d", args[-1]], check=True)
    else:
        sys.exit("Unexpected ditto: " + repr(args))
'''


def run_contract(root: Path, tool: Path) -> None:
    source = root / "source"
    dist = root / "dist"
    contents = dist / "Fixture.app/Contents"
    resources = contents / "Resources"
    helpers = contents / "Helpers"
    module = source / "Modules/fixture"
    packaged = resources / "Modules/fixture"
    nested = resources / "en.lproj/nested"
    for directory in (module, packaged / "native", packaged / "scripts", helpers, contents / "MacOS", nested):
        directory.mkdir(parents=True)
    arches = ["arm64", "x86_64"]
    app = {"bundleIdentifier": "org.example.app", "displayName": "Fixture", "executable": "Fixture"}
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": app["bundleIdentifier"], "CFBundleName": app["displayName"],
        "CFBundleDisplayName": app["displayName"], "CFBundleExecutable": app["executable"],
    }))
    (resources / "ACTIVE_GAME_ID").write_text("fixture\n")
    thin = bytes.fromhex("cffaedfe") + bytes(28)
    fat = bytes.fromhex("cafebabe00000002") + bytes(40)
    (contents / "MacOS/Fixture").write_bytes(thin)
    worker = helpers / "fixture-worker"
    worker.write_bytes(thin)
    worker.chmod(0o755)
    (packaged / "module.json").write_text("{}")
    shutil.copyfile(packaged / "module.json", module / "module.json")
    library = packaged / "native/fixture.dylib"
    library.write_bytes(fat)
    runtime = '驻留 "runtime".lua'
    source_lua, packaged_lua = module / runtime, packaged / "scripts" / runtime
    original = 'error("verification must not execute resident code")\n'
    source_lua.write_text(original)
    shutil.copyfile(source_lua, packaged_lua)
    selection = {
        "id": "fixture", "moduleIDs": ["fixture"], "swiftWorkerIDs": ["fixture"],
        "app": app, "frontend": {"architectures": arches, "minimumMacOS": "26.0",
                                "swift": {"modules": [{"role": "game", "name": "ExampleA"}]}},
        "modules": [{"id": "fixture", "app": {"bundleIdentifier": "org.example.game"},
                     "manifestPath": "Modules/fixture/module.json", "moduleDirectory": "Modules/fixture",
                     "buildRequirements": {"entitlements": "", "luaScripts": ["scripts/" + runtime]},
                     "nativeLibraries": [{"filename": library.name, "architectures": arches}],
                     "appResources": [{"source": "Modules/fixture/" + runtime, "destination": "scripts/" + runtime}]}],
    }
    plan = root / "selection.json"
    plan.write_text(json.dumps(selection))
    bin_path = root / "fixture-bin"
    bin_path.mkdir()
    shim = bin_path / "tool.py"
    shim.write_text(f"#!{sys.executable}\n" + SHIM)
    shim.chmod(0o755)
    for name in ("xcrun", "codesign", "ditto"):
        (bin_path / name).symlink_to(shim)
    env = dict(os.environ, MGT_BUILD_ROOT=str(source), PATH=str(bin_path) + os.pathsep + os.environ["PATH"])
    args = [str(tool), "verify-module-build", "fixture", "--manifest", str(plan), "--dist-dir", str(dist)]

    def verify(*extra, mode="", reject=None):
        result = subprocess.run([*args, *extra], env=dict(env, MGT_FIXTURE_MODE=mode), capture_output=True, text=True)
        if reject is None:
            assert result.returncode == 0, result.stderr
        else:
            assert result.returncode == 2 and reject in result.stderr, result.stderr

    free = ["--require-python-free", "--require-lldb-free"]
    verify(*free)
    for mode, reason in (("missing-arch", "missing target slice"), ("damaged", "damaged signature"),
                         ("wrong-identity", "Worker signature identity mismatch"),
                         ("entitlements", "Worker entitlement mismatch")):
        verify(*free, mode=mode, reject=reason)
    worker.chmod(0o644)
    verify(*free, reject="Worker is not executable")
    worker.chmod(0o755)
    worker.rename(root / "worker")
    verify(*free, reject="Workers differ from selection")
    (root / "worker").rename(worker)
    helpers.rename(root / "helpers")
    helpers.touch()
    verify(*free, reject="Expected directory")
    helpers.unlink()
    (root / "helpers").rename(helpers)

    for relative in ("Frameworks/Python.framework", "MacOS/libpython3.13.dylib"):
        extra = contents / relative
        extra.parent.mkdir(exist_ok=True)
        extra.touch()
        verify(*free, reject="Unexpected App paths")
        extra.unlink()
        if extra.parent.name == "Frameworks":
            extra.parent.rmdir()
    for harmless in ("python-help.txt", "lldb-help.txt", "liblldb-help.txt"):
        (nested / harmless).touch()
    verify(*free)
    for relative, policy in (
        ("__pycache__/fixture.CPYTHON-315.PYC", "Python"), ("Python.framework/Versions/3.15/Python", "Python"),
        ("python315.zip", "Python"), ("LLDB.framework/Versions/A/LLDB", "LLDB"),
        ("LLDBRPC.framework/LLDBRPC", "LLDB"), ("DebuggerLLDBService.framework/DebuggerLLDBService", "LLDB"),
        ("bin/lldb-server", "LLDB"), ("bin/lldb-mcp", "LLDB"), ("bin/debugserver", "LLDB"),
        ("_lldb.cpython-315t-darwin.so", "LLDB"),
    ):
        with tempfile.TemporaryDirectory(dir=nested) as case:
            path = Path(case) / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
            verify(*free, reject=f"Unexpected {policy} payload")
    image = nested / "resource-helper"
    image.write_bytes(fat)
    for mode, reason in (("python", "Unexpected Python linkage"), ("lldb", "Unexpected LLDB linkage"),
                         ("missing-slice", "Incomplete Mach-O linkage"), ("duplicate-slice", "Unexpected Mach-O linkage"),
                         ("malformed", "Unexpected Mach-O linkage"), ("warning", "Cannot inspect Mach-O linkage")):
        verify(*free, mode=mode, reject=reason)
    verify("--require-lldb-free", mode="python")
    verify("--require-python-free", mode="lldb")
    image.unlink()
    # The real Lua parser verifies the actual packaged Unicode path without executing it.
    packaged_lua.write_text("return false")
    verify(*free, reject="Packaged file differs from source")
    source_lua.write_text("local = invalid syntax\n")
    shutil.copyfile(source_lua, packaged_lua)
    verify(*free, reject="Command failed")
    source_lua.write_text(original)
    shutil.copyfile(source_lua, packaged_lua)

    archive = root / "Trainer ZIP.zip"
    archive.write_bytes(b"prior")
    archive.chmod(0o600)
    verify(*free, "--archive", str(archive), "--verify-host-selection", mode="host-mismatch",
           reject="Host linked modules mismatch (x86_64)")
    assert archive.read_bytes() == b"prior" and stat.S_IMODE(archive.stat().st_mode) == 0o600
    verify(*free, "--archive", str(archive), mode="damaged", reject="damaged signature")
    assert archive.read_bytes() == b"prior"
    verify(*free, "--archive", str(archive), "--verify-host-selection")
    assert archive.read_bytes() != b"prior" and stat.S_IMODE(archive.stat().st_mode) == 0o600
    archive.unlink()
    verify(*free, "--archive", str(archive), mode="damaged", reject="damaged signature")
    assert not archive.exists()
    target = root / "untouched"
    target.write_bytes(b"keep")
    archive.symlink_to(target)
    verify(*free, "--archive", str(archive), reject="ZIP destination must be a regular file")
    assert archive.is_symlink() and target.read_bytes() == b"keep"
    assert not list(root.glob(".mgt-archive-*"))
    # Explicit legacy interpreter inventory must never reach the archive writer.
    selection["swiftWorkerIDs"] = []
    plan.write_text(json.dumps(selection))
    verify(*free, reject="Every selected module requires a Swift worker")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="mgt-native-verifier-") as directory:
        root = Path(directory)
        run_contract(root, compile_build_tool(root / "build-tool"))
    print("module_build_artifacts_ok")
