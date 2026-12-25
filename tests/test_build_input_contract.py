"""Indexed runtime input validation and declared Lua packaging contracts."""

import json
import os
import plistlib
from pathlib import Path
import shutil
import sys
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch

import mounted_core_save_build as mounted_save
from reference_module_project import MODULE_ID, create_swift_project, stage_project, tool

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from package_app import app_build_identity
from verify_module_build import _verify_linked_host_modules



def test_core_only_verifier_selectors():
    # The canonical archive identity must resolve the explicit empty selection
    # without game discovery, just as the original :core selector does.
    import contextlib
    import io
    from verify_module_build import main

    with TemporaryDirectory(prefix="mgt-empty-verifier-") as temporary:
        diagnostics = []
        for selector in ("core-only", ":core"):
            stderr = io.StringIO()
            with contextlib.redirect_stderr(stderr):
                assert main([selector, "--dist-dir", temporary]) == 2
            diagnostics.append(stderr.getvalue())
        assert diagnostics[0] == diagnostics[1], diagnostics
        assert "Expected built app is missing or not a real app directory" in diagnostics[0], diagnostics


def test_mounted_core_save_group_is_private_and_complete():
    paths = tuple(mounted_save.MOUNTED_SAVE_PRODUCTS)
    products = tuple(mounted_save.MOUNTED_SAVE_PRODUCTS.values())
    with TemporaryDirectory(prefix="mgt-mounted-core-build-") as temporary:
        work = Path(temporary)
        builds = []

        def build(outputs):
            builds.append(tuple(outputs))
            for name, output in outputs.items():
                output.write_text(name)
                output.chmod(0o755)

        def run(lane, path, name, plan, *, fail=False):
            lane.mkdir(exist_ok=True)
            published = lane / (name + "-private")
            env = dict(os.environ, TMPDIR=str(lane), MGT_MACOS_TEST_PATH=path,
                       MGT_MACOS_TEST_SCOPE="core", MGT_MACOS_TEST_SHARD="1/2")
            with patch.dict(os.environ, env), patch.object(
                mounted_save.subprocess, "check_output", return_value="\n".join(plan),
            ) as discover, patch.object(mounted_save, "_build_products", side_effect=fail or build):
                output = mounted_save.build_mounted_core_save_fixture(name, published)
                if discover.called:
                    assert discover.call_args.args[0][-5:] == ["macos", "--scope", "core", "--shard", "1/2"]
            assert output == published and output.read_text() == name and os.access(output, os.X_OK)

        lane = work / "one-lane"
        for path, name in zip(paths, products):
            run(lane, path, name, paths)
        assert builds == [products], builds

        # An independently scheduled test and an unregistered direct caller
        # never pay for or consume the other mounted fixtures.
        run(work / "one-selected", paths[0], products[0], paths[:1])
        run(work / "standalone", "", products[1], paths)
        assert builds == [products, products[:1], products[1:2]], builds

        another_lane = work / "another-lane"
        run(another_lane, paths[1], products[1], paths)
        assert builds[-1] == products and len(builds) == 4, builds

        def fail_partway(outputs):
            first = next(iter(outputs.values()))
            first.write_text("incomplete")
            raise subprocess.CalledProcessError(1, ["swift", "build"])

        failed = work / "failed"
        try:
            run(failed, paths[0], products[0], paths, fail=fail_partway)
        except subprocess.CalledProcessError:
            pass
        else:
            raise AssertionError("A partially compiled group was accepted")
        assert not (failed / "mounted-core-save-batch").exists()
        assert not (failed / (products[0] + "-private")).exists()
        run(failed, paths[0], products[0], paths)
        assert builds[-1] == products and len(builds) == 5, builds



def test_swiftpm_selected_products(call, native_env):
    with TemporaryDirectory(prefix="mgt package ") as temporary:
        root = Path(temporary).resolve()
        directories = ["Sources/Core", "Modules/a/frontend", "Modules/b/frontend",
                       "Modules/a/worker", "Modules/b/worker"]
        for directory in directories:
            (root / directory / "Nested").mkdir(parents=True)
            (root / directory / "Nested/Input.swift").touch()
        index_project(root)
        for directory in directories:
            (root / directory / "Untracked.swift").touch()
        xcrun = root / "xcrun"
        xcrun.write_text(f"#!{sys.executable}\n" + """
import json
import os
from pathlib import Path
import sys

def option(name):
    return sys.argv[sys.argv.index(name) + 1]

if sys.argv[1] == "lipo":
    Path(sys.argv[-1]).write_bytes(b"".join(Path(p).read_bytes() for p in sys.argv[3:-2]))
else:
    assert sys.argv[1:3] == ["swift", "build"] and option("--configuration") == "release"
    assert Path(option("--package-path")) == Path(__file__).parent
    assert option("--manifest-cache") == "none"
    minimum = os.environ["MGT_SWIFTPM_MINIMUM_MACOS"]
    assert minimum in ("27.0", "27.1")
    assert Path(option("--sdk")) == Path(__file__).parent / "Mac OS.sdk"
    assert sys.argv[sys.argv.index("-Xswiftc"):][:4] == [
        "-Xswiftc", "-Xclang-linker", "-Xswiftc", "-isysroot" + option("--sdk")]
    scratch = Path(option("--scratch-path"))
    selection = os.environ["MGT_SWIFTPM_MODULES"]
    batch = os.environ.get("MGT_SWIFTPM_BATCH_SCRATCH_DIR")
    expected = Path(batch) / minimum if batch else Path(__file__).parent / ".build" / "packaging" / selection
    assert scratch == expected / option("--arch")
    products = scratch / "build output"
    if "--show-bin-path" in sys.argv:
        print(products)
    else:
        products.mkdir(parents=True, exist_ok=True)
        paths = ["Sources/Core"] + [f"Modules/{game}/{part}" for game in filter(None, selection.split(","))
                                    for part in ("frontend", "worker")]
        assert json.loads(os.environ["MGT_SWIFTPM_SOURCES"]) == {path: ["Nested/Input.swift"] for path in paths}
        for name in ("TrainerApp", "a-worker", "b-worker", "unrelated-worker"):
            (products / name).write_text(f"{selection}/{option('--arch')}/{name}\\n")
""")
        xcrun.chmod(0o755)
        batch = str(root / "shared build")
        cases = (
            (["a", "b"], ["arm64", "x86_64"], "27.0", ""),
            (["b"], ["arm64"], "27.0", ""),
            (["a", "b"], ["arm64", "x86_64"], "27.0", batch),
            (["b"], ["arm64"], "27.0", batch),
            (["a"], ["arm64"], "27.1", batch),
            (["a", "b"], ["arm64", "x86_64"], "27.0", batch),
            (["b", "a"], ["arm64"], "27.0", None),
            ([], ["arm64"], "27.0", ""),
        )
        for i, (ids, arches, minimum, batch_dir) in enumerate(cases):
            targets = [{"role": "core", "sources": ["Sources/Core"]}]
            targets.extend({"role": "game", "sources": [f"Modules/{game}/frontend"]} for game in ids)
            targets.append({"role": "app", "sources": ["Sources/App.swift"]})
            selection = {"moduleIDs": ids, "swiftWorkerIDs": ids,
                         "modules": [{"moduleDirectory": f"Modules/{game}"} for game in ids],
                         "frontend": {"architectures": arches, "minimumMacOS": minimum,
                                     "swift": {"modules": targets}},
                         "app": {"executable": "Selected App"}}
            contents = root / f"stage-{i}" / "Contents"
            manifest = root / f"selection-{i}.json"
            manifest.write_text(json.dumps(selection))
            env = {"PATH": str(root) + os.pathsep + native_env["PATH"],
                   "SDKROOT": str(root / "Mac OS.sdk"), "MGT_SWIFTPM_MODULES": "unrelated",
                   "MGT_SWIFTPM_MINIMUM_MACOS": "99.0"}
            if batch_dir is not None:
                env["MGT_SWIFTPM_BATCH_SCRATCH_DIR"] = batch_dir
            call(root, "build-swiftpm-products", manifest, contents, extra_env=env,
                 unset_env=("MGT_SWIFTPM_BATCH_SCRATCH_DIR",) if batch_dir is None else ())
            helpers = contents / "Helpers"
            helper_paths = list(helpers.iterdir()) if helpers.exists() else []
            assert {p.name for p in helper_paths} == {f"{game}-worker" for game in ids}
            host = contents / "MacOS/Selected App"
            for path in (host, *helper_paths):
                product = "TrainerApp" if path == host else path.name
                assert path.read_text() == "".join(f"{','.join(ids)}/{arch}/{product}\n" for arch in arches)
                assert os.access(path, os.X_OK)


def test_linked_host_modules():
    def check_output(command, *, text, input=None):
        if command[1] == "nm":
            assert command == ["xcrun", "nm", "-arch", command[3], "-gUj", "Host"]
            return command[3]
        assert command == ["xcrun", "swift-demangle", "--compact"] and text
        names = ["ExampleA", "ExampleB"] if input == "x86_64" else ["ExampleA"]
        return "\n".join(f"nominal type descriptor for {name}.{name}GameModuleBinding" for name in names)

    with patch("verify_module_build.subprocess.check_output", side_effect=check_output):
        _verify_linked_host_modules(Path("Host"), ["arm64"], {"ExampleA"})
        _verify_linked_host_modules(Path("Host"), ["x86_64"], {"ExampleA", "ExampleB"})
        for arch, expected in (("x86_64", {"ExampleA"}), ("arm64", {"ExampleA", "ExampleB"})):
            try:
                _verify_linked_host_modules(Path("Host"), [arch], expected)
            except ValueError as error:
                assert f"Host module selection mismatch ({arch})" in str(error)
            else:
                raise AssertionError(f"Accepted an incorrect linked Host selection for {arch}")


def test_swiftpm_manifest_standalone_and_deployment():
    # Evaluate the real Package.swift with synthetic module declarations. No
    # game/worker code needs to run to check the build graph and deployment floor.
    with TemporaryDirectory(prefix="mgt-swiftpm-plans-") as temporary:
        root = Path(temporary)
        shutil.copy2(ROOT / "Package.swift", root)
        for tool in ("BindingGenerator", "BuildSupport"):
            shutil.copytree(ROOT / "Tools" / tool, root / "Tools" / tool)

        (root / "app.json").write_text(json.dumps({"modules": ["bundled"], "minimumMacOS": "27.0"}))
        for directory in ("Sources/Backend/State", "Sources/Core/Runtime", "Sources/Core/Input", "Sources/Core/Host",
                          "Sources/Core/Cheats", "Sources/Core/UI/Primitives", "Sources/Core/Save"):
            (root / directory).mkdir(parents=True)
        for module_id, name, folder in (
            ("standalone_fixture", "StandaloneFixture", "Modules/standalone_fixture"),
            ("bundled", "Bundled", "Modules/bundled"),
            (MODULE_ID, "ReferenceFixture", "ContractFixtures/reference_module"),
        ):
            module = root / folder
            module.mkdir(parents=True)
            (module / "module.json").write_text(json.dumps({
                "id": module_id, "appResources": [],
                "frontend": {"swiftModule": name, "sourceDirectory": "frontend", "minimumMacOS": "26.0"},
            }))

        def plan(selection=None, minimum=None, source_index=None, *, success=True):
            env = {k: v for k, v in os.environ.items() if not k.startswith("MGT_SWIFTPM_")}
            if source_index is not None:
                env["MGT_SWIFTPM_SOURCES"] = json.dumps(source_index)
            if selection is not None:
                env["MGT_SWIFTPM_MODULES"] = selection
            if minimum is not None:
                env["MGT_SWIFTPM_MINIMUM_MACOS"] = minimum
            run = subprocess.run(
                ["swift", "package", "--package-path", str(root), "--manifest-cache", "none", "dump-package"],
                env=env, capture_output=True, text=True,
            )
            assert (run.returncode == 0) == success, run.stderr
            if not success:
                return None
            package = json.loads(run.stdout)
            gate = {"-strict-concurrency=targeted", "-warnings-as-errors"}
            worker_targets = {name + "Worker" for name in ("StandaloneFixture", "Bundled", "ReferenceFixture")}
            for target in package["targets"]:
                if target["name"] in worker_targets | {"TrainerBackendCore"}:
                    flags = {flag for setting in target["settings"] if setting["tool"] == "swift"
                             for flag in setting["kind"].get("unsafeFlags", {}).get("_0", [])}
                    assert gate <= flags, target
            return ({p["name"] for p in package["products"]}, package["platforms"][0]["version"],
                    {t["name"]: t.get("path") for t in package["targets"]})

        diagnostic, minimum, _ = plan("standalone_fixture")
        assert {p for p in diagnostic if p.endswith("-worker")} == {"standalone_fixture-worker"}
        assert minimum == "26.0", minimum
        # A new module can own an offline graph without adding its identity or
        # source filenames to the root package. Owner-qualified selections
        # never read a sibling's declaration, even with duplicate local names.
        fragment = root / "Modules/standalone_fixture/tests/swiftpm-test-contracts.json"
        fragment.parent.mkdir()
        fragment.write_text(json.dumps({"selections": [{
            "name": "contract", "targets": [{"name": "StandaloneContractTests",
            "kind": "test", "path": "Modules/standalone_fixture/tests/SwiftPM", "dependencies": []}],
        }]}))
        sibling = root / "Modules/bundled/tests/swiftpm-test-contracts.json"
        sibling.parent.mkdir()
        sibling.write_text(json.dumps({"selections": [{
            "name": "contract", "targets": [{"name": "BundledContractTests", "kind": "test",
            "path": "Modules/bundled/tests/SwiftPM", "dependencies": []}],
        }]}))
        selector = ":test:standalone_fixture:contract"
        probe, minimum, targets = plan(selector)
        assert not probe and "StandaloneContractTests" in targets and "TrainerApp" not in targets
        assert targets["StandaloneContractTests"] == "Modules/standalone_fixture/tests/SwiftPM"
        assert "BundledContractTests" not in targets
        sibling.write_text("intentionally invalid sibling test declaration")
        assert plan(selector) == (probe, minimum, targets)
        assert plan(":test:standalone_fixture:missing", success=False) is None
        assert plan(":test:absent:contract", success=False) is None
        fragment.write_text("intentionally invalid offline test declaration")
        assert plan(selector, success=False) is None
        unaffected, _, targets = plan("standalone_fixture")
        assert unaffected == diagnostic and "StandaloneContractTests" not in targets
        fragment.unlink()
        sibling.unlink()
        selected, minimum, _ = plan("bundled", "27.0")
        assert {p for p in selected if p.endswith("-worker")} == {"bundled-worker"}
        assert minimum == "27.0", minimum
        defaults, minimum, _ = plan()
        assert {p for p in defaults if p.endswith("-worker")} == {"bundled-worker", "reference_fixture-worker"}
        assert minimum == "27.0", minimum

        # The native packaging wrapper uses an explicitly empty env value
        # for --core-only; unset is the configured product (including the
        # built-in Reference test slice), not the same selection.
        core_only, core_minimum, core_targets = plan("")
        assert core_only == ({"TrainerApp"} if sys.platform == "darwin" else set())
        assert core_minimum == "27.0" and "TrainerCore" in core_targets
        assert not ({"Bundled", "BundledWorker", "StandaloneFixture", "StandaloneFixtureWorker",
                     "ReferenceFixtureWorker", "ReferenceTests", "SaveProbe"} & core_targets.keys())
        assert ("TrainerApp" in core_targets) == (sys.platform == "darwin")
        for malformed in (",", "bundled,", ",bundled", "bundled,,standalone_fixture"):
            assert plan(malformed, success=False) is None

        # The product normalizers reject an emptied app.json. SwiftPM's raw
        # default route must refuse it too, while explicit Core-only remains
        # valid and still does not leak the built-in Reference fixture.
        config = root / "app.json"
        original_config = config.read_text()
        config.write_text(json.dumps({"modules": [], "minimumMacOS": "27.0"}))
        assert plan(success=False) is None
        assert plan("") == (core_only, core_minimum, core_targets)
        config.write_text(original_config)
        assert plan()[0] == defaults

        installed = root / "Modules" / MODULE_ID
        shutil.copytree(root / "ContractFixtures" / "reference_module", installed)
        fixture, minimum, targets = plan(MODULE_ID)
        assert fixture == {"reference_fixture-worker"} and minimum == "27.0"
        assert targets["ReferenceFixtureWorker"] == "ContractFixtures/reference_module/worker"
        assert "ReferenceTests" in targets and "TrainerApp" not in targets

        module_path = f"Modules/{MODULE_ID}"
        product, minimum, targets = plan(MODULE_ID, "26.0", {
            "Sources/Core": [], f"{module_path}/frontend": [], f"{module_path}/worker": [],
        })
        assert minimum == "26.0"
        assert "reference_fixture-worker" in product and "bundled-worker" not in product
        assert ("TrainerApp" in product) == (sys.platform == "darwin")
        assert targets["ReferenceFixtureWorker"] == f"{module_path}/worker"
        assert "ReferenceTests" not in targets

        # A developer opening a checkout with the installed fixture registered
        # in app.json gets its one product target, not a second built-in target.
        (root / "app.json").write_text(json.dumps({"modules": [MODULE_ID], "minimumMacOS": "26.0"}))
        product, minimum, targets = plan()
        assert {"reference_fixture-worker"} <= product and "ReferenceTests" not in targets
        assert targets["ReferenceFixtureWorker"] == f"{module_path}/worker"


def test_packaged_worker_build_slots(native):
    """Check the real native product worker route with a deterministic compiler peer."""
    workers = json.loads((ROOT / "app.json").read_text())["modules"][:2]
    assert len(workers) == 2
    selection = {
        "swiftWorkerIDs": workers,
        "frontend": {"architectures": ["arm64"], "minimumMacOS": "26.0"},
    }
    with TemporaryDirectory(prefix="mgt-worker-slots-") as temporary:
        root = Path(temporary).resolve()
        compiler = root / "fixture-swiftc"
        compiler.write_text(f"#!{sys.executable}\n" + r'''import fcntl
import json
import os
from pathlib import Path
import sys
import time

args = sys.argv[1:]
modules = Path(os.environ["MGT_BUILD_ROOT"]) / "Modules"
ids = {Path(value).relative_to(modules).parts[0] for value in args
       if Path(value).is_relative_to(modules)}
assert len(ids) == 1, ids
game_id = ids.pop()
binding, = [Path(value) for value in args if value.endswith("/WorkerBinding.swift")]
assert f'gameID: "{game_id}"' in binding.read_text()
assert args[args.index("-target") + 1] == "arm64-apple-macosx26.0"
assert args[args.index("-module-name") + 1] == "MGTWorker"
assert "-parse-as-library" in args
assert "-warnings-as-errors" in args and "-strict-concurrency=targeted" in args

typecheck = "-typecheck" in args
assert typecheck == (os.environ["FIXTURE_TYPECHECK"] == "1")
if typecheck:
    assert "-o" not in args
    output = None
else:
    output = Path(args[args.index("-o") + 1])
    assert output.name == f"{game_id}-worker.arm64"

log = Path(os.environ["FIXTURE_LOG"])
def record(stage):
    with log.open("a+") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        stream.write(json.dumps(dict(stage=stage, game=game_id, binding=str(binding.parent),
                                     output=str(output.parent) if output else None)) + "\n")
        stream.flush()

record("start")
# Both compiler subprocesses must enter the peer before either may finish.
# A sequential implementation cannot pass the parallel scenario by luck.
if os.environ["FIXTURE_PARALLEL"] == "1":
    deadline = time.monotonic() + 5
    while True:
        with log.open() as stream:
            fcntl.flock(stream, fcntl.LOCK_SH)
            started = [row for line in stream if (row := json.loads(line))["stage"] == "start"]
        if len(started) == 2:
            break
        assert time.monotonic() < deadline, "expected two concurrent compiler processes"
        time.sleep(0.01)

if game_id == os.environ["FIXTURE_FAIL_GAME"]:
    record("fail")
    sys.exit(23)
if output:
    output.write_bytes(game_id.encode())
record("finish")
''')
        compiler.chmod(0o755)

        def check(label, *, enabled, typecheck=False, selected=None, fail=False):
            selected = workers if selected is None else selected
            manifest = root / f"{label}.json"
            manifest.write_text(json.dumps({**selection, "swiftWorkerIDs": selected}))
            contents = root / label
            helpers = contents / "Helpers"
            helpers.mkdir(parents=True)
            expected_parallel = enabled and not typecheck and len(selected) > 1
            log = root / f"{label}.jsonl"
            command = [native, "build-swift-workers", manifest, contents, compiler]
            if typecheck:
                command.append("--typecheck")
            result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=30,
                env=dict(os.environ, MGT_BUILD_ROOT=str(ROOT),
                         MGT_PARALLEL_SWIFT_WORKERS="1" if enabled else "0",
                         FIXTURE_LOG=str(log), FIXTURE_PARALLEL="1" if expected_parallel else "0",
                         FIXTURE_TYPECHECK="1" if typecheck else "0",
                         FIXTURE_FAIL_GAME=workers[0] if fail else ""))
            if fail:
                # The native CLI maps a failed compiler to its build-tool
                # status, but must retain the underlying compiler exit code.
                assert result.returncode == 2 and "Command failed (23)" in result.stderr, result
            else:
                assert result.returncode == 0, result.stderr

            events = [json.loads(line) for line in log.read_text().splitlines()]
            starts = [event for event in events if event["stage"] == "start"]
            ends = [event for event in events if event["stage"] in ("finish", "fail")]
            assert sorted(event["game"] for event in starts) == sorted(selected)
            assert sorted(event["game"] for event in ends) == sorted(selected)
            assert [event["game"] for event in ends if event["stage"] == "fail"] == (workers[:1] if fail else [])
            assert len({event["binding"] for event in starts}) == len(starts)
            assert all(not Path(event["binding"]).exists() for event in starts), events
            if typecheck:
                assert all(event["output"] is None for event in starts)
            else:
                assert len({event["output"] for event in starts}) == len(starts)
                assert all(not Path(event["output"]).exists() for event in starts), events
            if expected_parallel:
                assert [event["stage"] for event in events[:2]] == ["start", "start"], events
            else:
                assert [(event["stage"], event["game"]) for event in events] == [
                    (stage, game) for game in selected for stage in ("start", "finish")
                ], events
            artifacts = {path.name: path.read_bytes() for path in helpers.iterdir()}
            assert all(os.access(helpers / name, os.X_OK) for name in artifacts)
            return artifacts

        serial = check("serial", enabled=False)
        expected = {f"{game}-worker": game.encode() for game in workers}
        assert serial == expected
        assert check("parallel", enabled=True) == serial
        assert check("typecheck", enabled=True, typecheck=True) == {}
        assert check("single", enabled=True, selected=workers[:1]) == {f"{workers[0]}-worker": workers[0].encode()}
        assert check("failure", enabled=True, fail=True) == {f"{workers[1]}-worker": workers[1].encode()}
    print("native_worker_build_slots_ok")


def test_app_asset_catalog_reuse():
    with TemporaryDirectory(prefix="mgt-assets-") as temporary:
        root = Path(temporary)
        count = root / "actool.calls"
        actool = root / "actool"
        actool.write_text(f"#!{sys.executable}\n" + """
import os
from pathlib import Path
import plistlib
import sys

catalog = Path(sys.argv[1])
def arg(option):
    return sys.argv[sys.argv.index(option) + 1]

with Path(os.environ["ACTOOL_CALLS"]).open("a") as stream:
    stream.write("compile\\n")
data = (catalog / "Contents.json").read_bytes()
compiled = Path(arg("--compile"))
(compiled / "Assets.car").write_bytes(data)
(compiled / "additional-resource").write_bytes(b"keep all actool outputs")
Path(arg("--output-partial-info-plist")).write_bytes(plistlib.dumps({
    "NSAccentColorName": arg("--accent-color"),
    "FixtureSDK": os.environ["SDKROOT"],
    "FixtureMinimum": arg("--minimum-deployment-target"),
}))
""")
        actool.chmod(0o755)
        cache = root / "cache"

        def build(name, inputs=b"same inputs", sdk="MacOSX.sdk", minimum="26.0", accent="AccentColor",
                  cached=True, toolchain="xcode-a/sdk-a"):
            staging = root / name
            catalog = staging / "Assets.xcassets"
            catalog.mkdir(parents=True)
            (catalog / "Contents.json").write_bytes(inputs)
            resources = staging / "App.app/Contents/Resources"
            resources.mkdir(parents=True)
            info = staging / "partial.plist"
            env = dict(os.environ, ACTOOL_CALLS=str(count), MGT_BUILD_APP_ASSET_TOOLCHAIN=toolchain)
            env.pop("MGT_BUILD_APP_ASSET_CACHE_DIR", None)
            if cached:
                env["MGT_BUILD_APP_ASSET_CACHE_DIR"] = str(cache)
            run = subprocess.run(
                [sys.executable, ROOT / "Tools/app_asset_catalog.py", actool, catalog,
                 resources, info, root / sdk, minimum, accent],
                env=env, capture_output=True, text=True, check=True,
            )
            assert (resources / "Assets.car").read_bytes() == inputs
            assert (resources / "additional-resource").read_bytes() == b"keep all actool outputs"
            assert plistlib.loads(info.read_bytes()) == {
                "NSAccentColorName": accent, "FixtureSDK": str(root / sdk), "FixtureMinimum": minimum,
            }
            return run.stdout.strip()

        assert build("unified") == "MGT_APP_ASSET_CACHE miss"
        baseline, = cache.iterdir()
        # Simulate an Actions archive restored into a different runner temp path.
        restored = root / "runner-restored-assets"
        shutil.copytree(cache, restored)
        cache = restored
        for diagnostic in ("diagnostic-a", "diagnostic-b", "diagnostic-c"):
            assert build(diagnostic) == "MGT_APP_ASSET_CACHE hit"
        assert count.read_text().splitlines() == ["compile"]

        assert build("new-asset", inputs=b"new bytes") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-sdk", sdk="MacOSX-next.sdk") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-deployment", minimum="27.0") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-accent", accent="Blue") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-xcode-build", toolchain="xcode-b/sdk-a") == "MGT_APP_ASSET_CACHE miss"
        assert build("new-sdk-build", toolchain="xcode-a/sdk-b") == "MGT_APP_ASSET_CACHE miss"
        (cache / baseline.name / "resources/Assets.car").write_bytes(b"corrupt cached output")
        assert build("corrupt-restored", cached=True) == "MGT_APP_ASSET_CACHE miss"
        assert build("repaired-restored") == "MGT_APP_ASSET_CACHE hit"
        actool.write_text(actool.read_text() + "\n# changed compiler at the same path\n")
        assert build("new-actool-at-the-same-path") == "MGT_APP_ASSET_CACHE miss"
        assert build("cold-release", cached=False) == ""
        assert count.read_text().splitlines() == ["compile"] * 10
        assert len(list(cache.iterdir())) == 8


def test_build_identity_checkout_states():
    selection = {"id": MODULE_ID, "moduleIDs": [MODULE_ID]}
    with TemporaryDirectory(prefix="mgt-build-identity-") as temporary:
        base = Path(temporary).resolve()
        unknown = app_build_identity(base, selection)
        assert unknown["sourceRevision"] == unknown["sourceState"] == unknown["origin"] == "unknown"
        source = base / "source"
        source.mkdir()
        index_project(source)
        nested = source / "not-the-checkout-root"
        nested.mkdir()
        assert app_build_identity(nested, selection)["sourceRevision"] == "unknown"
        tracked = source / "tracked"
        tracked.write_text("one")
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        subprocess.run(["git", "-C", str(source), "-c", "user.name=fixture",
                        "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
                        "commit", "-qm", "fixture"], check=True)
        clean = app_build_identity(source, selection)
        assert clean["sourceState"] == "clean" and len(clean["sourceRevision"]) in [40, 64]
        assert app_build_identity(source, selection) == clean
        tracked.write_text("two")
        dirty = app_build_identity(source, selection)
        assert dirty["sourceState"] == "dirty" and dirty["sourceRevision"] == clean["sourceRevision"]
        assert set(dirty) == {"sourceRevision", "sourceState", "origin", "productSelection", "moduleIDs"}
        subprocess.run(["git", "-C", str(source), "add", "tracked"], check=True)
        assert app_build_identity(source, selection)["sourceState"] == "dirty"
        subprocess.run(["git", "-C", str(source), "restore", "--source=HEAD", "--staged", "--worktree", "tracked"],
                       check=True)
        (source / "new-source").write_text("untracked")
        assert app_build_identity(source, selection)["sourceState"] == "dirty"


def index_project(checkout):
    subprocess.run(["git", "init", "-q", str(checkout)], check=True)
    subprocess.run(["git", "-C", str(checkout), "add", "-A"], check=True)


def declare_data(module, *names):
    path = module / "module.json"
    raw = json.loads(path.read_bytes())
    raw["appResources"].extend({"source": name, "destination": name} for name in names)
    path.write_text(json.dumps(raw))
    return raw


def test_indexed_file_replaced_by_directory():
    with TemporaryDirectory(prefix="mgt-input-file-type-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        name = "data/nested/fixture.json"
        declare_data(module, name)
        paths = (module / name, checkout / "Resources/Extra/nested/fixture.json")
        for path in paths:
            path.parent.mkdir(parents=True)
            path.write_text('{"fixture": true}\n', encoding="utf-8")

        resources = base / "Export.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / name).is_file()
        assert not (resources / "Backend").exists()

        index_project(checkout)
        paths[0].unlink()
        paths[0].mkdir()
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr and name in invalid.stderr, invalid.stderr

        paths[0].rmdir()
        paths[0].write_text('{"fixture": true}\n', encoding="utf-8")
        paths[1].unlink()
        paths[1].mkdir()
        invalid = tool(checkout, "package_app.py", "stage-source-tree", checkout,
                       checkout / "Resources/Extra", base / "export", check=False)
        assert invalid.returncode == 1 and "regular file" in invalid.stderr, invalid.stderr
        assert "nested/fixture.json" in invalid.stderr, invalid.stderr


def test_declared_lua_is_in_packaging_inventory():
    with TemporaryDirectory(prefix="mgt-input-declared-lua-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        manifest = module / "module.json"
        script = module / "scripts/fixture.lua"
        raw = declare_data(module, "scripts/fixture.lua")
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest.write_text(json.dumps(raw))
        index_project(checkout)
        script.parent.mkdir()
        script.write_text("-- inert fixture\n", encoding="utf-8")
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "tracked Lua build input" in invalid.stderr, invalid.stderr
        assert "scripts/fixture.lua" in invalid.stderr
        subprocess.run(["git", "-C", str(checkout), "add", str(script)], check=True)
        tool(checkout, "validate_game_module.py", MODULE_ID)
        resources = base / "Indexed.app/Contents/Resources"
        stage_project(checkout, resources)
        assert (resources / "Modules" / MODULE_ID / "scripts/fixture.lua").read_bytes() == script.read_bytes()

        raw["buildRequirements"]["luaScripts"] = ["other.lua"]
        manifest.write_text(json.dumps(raw))
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "appResources destination" in invalid.stderr, invalid.stderr

        excluded = module / "__pycache__/fixture.lua"
        excluded.parent.mkdir()
        excluded.write_text("-- excluded fixture\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(checkout), "add", "-f", str(excluded)], check=True)
        raw["appResources"][-1]["source"] = "__pycache__/fixture.lua"
        raw["buildRequirements"]["luaScripts"] = ["scripts/fixture.lua"]
        manifest.write_text(json.dumps(raw))
        invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "tracked Lua build input" in invalid.stderr, invalid.stderr


def test_swift_build_data_does_not_require_a_python_package():
    with TemporaryDirectory(prefix="mgt-input-swift-data-") as temporary:
        base = Path(temporary).resolve()
        checkout = base / "checkout"
        module = create_swift_project(checkout)
        payload = module / "data/fixture.json"
        payload.parent.mkdir()
        payload.write_bytes(b'{"fixture": true}\n')
        lua = module / "runtime/resident.lua"
        lua.parent.mkdir()
        lua.write_bytes(b"-- inert fixture\n")
        raw = declare_data(module, "data/fixture.json", "runtime/resident.lua")
        raw["buildRequirements"]["luaScripts"] = ["runtime/resident.lua"]
        manifest = module / "module.json"
        manifest.write_text(json.dumps(raw))
        index_project(checkout)

        for key, value, reason in (("lldbPython", True, "lldbPython is no longer supported"),
                                   ("swiftWorker", False, "swiftWorker must be true")):
            changed = {**raw, "buildRequirements": {**raw["buildRequirements"], key: value}}
            manifest.write_text(json.dumps(changed))
            rejected = tool(checkout, "product_support.py", MODULE_ID, check=False)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected.stderr
        for change, reason in (({"backend": {"sourceDirectory": "backend", "adapter": "games.fake:Adapter"}}, "backend is retired"),
                               ({"saveManagement": {**raw["saveManagement"], "provider": None}}, "saveManagement.provider")):
            manifest.write_text(json.dumps({**raw, **change}))
            rejected = tool(checkout, "product_support.py", MODULE_ID, check=False)
            assert rejected.returncode == 2 and reason in rejected.stderr, rejected.stderr

        manifest.write_text(json.dumps(raw))
        plan = json.loads(tool(checkout, "product_support.py", MODULE_ID).stdout)
        assert plan["pythonModuleIDs"] == [] and plan["swiftWorkerIDs"] == [MODULE_ID]
        assert "backend" not in plan["modules"][0]
        resources = base / "Swift.app/Contents/Resources"
        assert not stage_project(checkout, resources).exists()
        shipped = resources / "Modules" / MODULE_ID
        for path in (payload, lua):
            assert (shipped / path.relative_to(module)).read_bytes() == path.read_bytes()
        payload.unlink()
        invalid = tool(checkout, "product_support.py", MODULE_ID, check=False)
        assert invalid.returncode == 2 and "regular file" in invalid.stderr and payload.name in invalid.stderr, invalid.stderr


def test_command_codegen_without_legacy_backend() -> None:
    """Run the generator with no Backend and no module adapter Python packages."""
    with TemporaryDirectory(prefix="mgt-cmd-json-") as tmp:
        bare = Path(tmp)
        tools = bare / "Tools"
        tools.mkdir()
        for name in ("generate_module_commands.py", "module_inventory.py", "command_metadata.py", "numeric_control.py"):
            shutil.copyfile(ROOT / "Tools" / name, tools / name)
        modules = bare / "Modules"
        sources = [*sorted((ROOT / "Modules").glob("*/module.json")),
                   ROOT / "ContractFixtures/reference_module/module.json"]
        checked_in = {}
        for manifest in sources:
            raw = json.loads(manifest.read_text())
            module = modules / raw["id"]
            frontend = Path(raw["frontend"]["sourceDirectory"])
            filename = raw["commandContract"]["enumName"] + ".generated.swift"
            target = module / frontend / "Generated" / filename
            target.parent.mkdir(parents=True)
            checked_in[target] = (manifest.parent / frontend / "Generated" / filename).read_bytes()
            shutil.copyfile(manifest, module / "module.json")
            shutil.copyfile(manifest.with_name("commands.json"), module / "commands.json")
            locale_files = {f'{raw["id"]}.{language}.json' for language in ("zh-CN", "en")}
            for asset in raw.get("appResources", ()):
                if asset["destination"] in locale_files:
                    locale = Path(asset["source"])
                    (module / locale).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(manifest.parent / locale, module / locale)
        assert not (bare / "Backend").exists() and not list(modules.rglob("*.py"))

        def generate(*args):
            return subprocess.run([sys.executable, "-I", "-B", tools / "generate_module_commands.py", *args],
                                  cwd=bare, capture_output=True, text=True)

        result = generate("--all")
        assert result.returncode == 0, result.stderr
        assert {path: path.read_bytes() for path in checked_in} == checked_in
        assert generate("--check").returncode == 0

        # Reject obsolete executable metadata in every module, including shipping ones.
        other = next(path for path in modules.glob("*/module.json") if path.parent.name != MODULE_ID)
        original = other.read_bytes()
        raw = json.loads(original)
        raw["commandContract"]["metadata"] = f"games.{other.parent.name}.contract:commands"
        other.write_text(json.dumps(raw), encoding="utf-8")
        rejected = generate("--check")
        assert rejected.returncode == 2 and "metadata must be commands.json" in rejected.stderr, rejected
        other.write_bytes(original)

        metadata = modules / MODULE_ID / "commands.json"
        command_manifest = metadata.with_name("module.json")
        original_rows = metadata.read_bytes()
        original_manifest = command_manifest.read_bytes()
        for timeout in (1e-12, 86_400.1, 1e30):
            rows = json.loads(original_rows)
            rows[0]["timeoutSeconds"] = timeout
            metadata.write_text(json.dumps(rows))
            invalid = generate("--check")
            assert invalid.returncode == 2 and "invalid timeoutSeconds" in invalid.stderr, invalid
        metadata.write_bytes(original_rows)
        for timeout in (1e-12, 86_400.1, 1e30):
            raw = json.loads(original_manifest)
            raw["commandContract"]["defaultTimeoutSeconds"] = timeout
            command_manifest.write_text(json.dumps(raw))
            invalid = generate("--check")
            assert invalid.returncode == 2 and "defaultTimeoutSeconds" in invalid.stderr, invalid
        command_manifest.write_bytes(original_manifest)
        rows = json.loads(original_rows)
        rows[0].update(requiresTrustedTarget=True, requiresTargetOwnership=False, supportsOfflineIntent=True)
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require target ownership" in invalid.stderr, invalid
        rows = json.loads(original_rows)
        rows[0]["supportsOfflineIntent"] = True  # status is not trusted-target-only.
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require a trusted target" in invalid.stderr, invalid
        metadata.unlink()
        missing = generate("--all")
        assert missing.returncode == 2 and "commands.json" in missing.stderr, missing


def test_native_direct_inputs_and_worker_routes():
    """Exercise the production portable planning and direct Worker handlers.

    Retain the independent Python planning/command renderer as the oracle. This
    needs one small native compiler bootstrap, not a macOS application build.
    """
    with TemporaryDirectory(prefix="mgt-native-direct-") as temporary:
        work = Path(temporary).resolve()
        native = work / "native-direct"
        subprocess.run(["bash", ROOT / "Tools/BuildSupport/compile.sh", native], check=True, timeout=180)
        # Catch interpreter routing through PATH on Linux. The opt-in macOS
        # acceptance script additionally denies absolute interpreter execution.
        deny = work / "deny-python"
        deny.mkdir()
        for name in ("python", "python3", f"python{sys.version_info.major}.{sys.version_info.minor}"):
            tool_path = deny / name
            tool_path.write_text('#!/bin/sh\nprintf denied > "$PYTHON_DENIAL_RECEIPT"\nexit 97\n')
            tool_path.chmod(0o755)
        denial = work / "python-denied"
        native_env = dict(os.environ, PATH=str(deny) + os.pathsep + os.environ["PATH"],
                          PYTHON_DENIAL_RECEIPT=str(denial))
        control = subprocess.run(["python3", "-c", "print('unexpected')"], env=native_env, capture_output=True)
        assert control.returncode == 97 and denial.read_text() == "denied"
        denial.unlink()

        def call(root, *args, success=True, extra_env=None, unset_env=()):
            env = {**native_env, "MGT_BUILD_ROOT": str(root), **(extra_env or {})}
            for name in unset_env:
                env.pop(name, None)
            result = subprocess.run([native, *args], cwd=root, capture_output=True, text=True,
                                    env=env, timeout=120)
            assert not denial.exists(), "native entry point attempted to execute Python"
            assert (result.returncode == 0) == success, result.stderr + result.stdout
            return result.stdout

        test_swiftpm_selected_products(call, native_env)
        test_packaged_worker_build_slots(native)

        def oracle(root, tool_name, *args):
            return subprocess.check_output([sys.executable, "-B", root / "Tools" / tool_name, *args],
                                           cwd=root, text=True, timeout=90)

        def plan(root, selection, path, *options):
            actual = call(root, "product-selection", selection, *options)
            expected = oracle(root, "product_support.py", selection, *options)
            actual_json, expected_json = json.loads(actual), json.loads(expected)
            assert actual_json == expected_json, (selection, actual_json, expected_json)
            path.write_text(actual)
            return actual_json

        def files(folder):
            return {p.relative_to(folder): p.read_bytes() for p in folder.rglob("*.swift")}

        def lists(folder, generated):
            return {p.name: [str(Path(line).relative_to(generated)) if Path(line).is_relative_to(generated) else line
                            for line in p.read_text().splitlines()] for p in folder.glob("*.txt")}

        exported = work / "module-only export"
        reference = create_swift_project(exported)
        assert not (exported / "Package.swift").exists() and not (exported / "app.json").exists()
        games = json.loads((ROOT / "app.json").read_text())["modules"]
        cases = [(ROOT, selection, ()) for selection in ("all", *games, ":core", ",".join(reversed(games)))]
        cases += [(ROOT, "all", ("--swift-worker", games[0])), (exported, MODULE_ID, ())]
        for index, (root, selection, options) in enumerate(cases):
            case = work / str(index)
            case.mkdir()
            manifest = case / "plan.json"
            selected = plan(root, selection, manifest, *options)
            old_gen, old_lists = case / "old-generated", case / "old-lists"
            generated, source_lists = case / "generated", case / "source-lists"
            oracle(root, "generate_game_binding.py", ",".join(selected["moduleIDs"]), "--module-sources", old_gen)
            expected = oracle(root, "package_app.py", "prepare-swift-inputs", manifest, root, old_gen, old_lists)
            actual = call(root, "prepare-swift-inputs", manifest, root, generated, source_lists)
            assert actual == expected, (selection, actual, expected)
            assert files(generated) == files(old_gen), selection
            assert lists(source_lists, generated) == lists(old_lists, old_gen), selection
            if selection == ":core":
                assert set(files(generated)) == {Path("TrainerApp/TrainerGameCatalog.generated.swift")}
                assert set(source_lists.iterdir()) == {source_lists / "TrainerApp.txt", source_lists / "TrainerCore.txt"}
            if options:
                assert selected["swiftWorkerIDs"] == games

        for selection in (":core", games[0]):
            call(ROOT, "product-selection", selection, "--swift-worker", games[1], success=False)
        # Index discovery is real, even on an exported module later put under Git.
        frontend = reference / "frontend"
        indexed = frontend / "IndexedFixture.swift"
        indexed.write_text("let indexedFixture = 1\n")
        index_project(exported)
        indexed.write_text("let indexedFixture = 2\n")
        untracked = frontend / "UntrackedFixture.swift"
        untracked.write_text("this must never be a compiler input\n")
        manifest = work / "indexed-plan.json"
        selected = plan(exported, MODULE_ID, manifest)

        def indexed_plan(name, *, success=True):
            case = work / name
            return call(exported, "prepare-swift-inputs", manifest, exported, case / "generated", case / "lists", success=success)

        indexed_plan("indexed")
        game_list = (work / "indexed/lists/ReferenceFixture.txt").read_text().splitlines()
        assert str(indexed) in game_list and str(untracked) not in game_list
        indexed.unlink()
        indexed.mkdir()
        indexed_plan("missing-indexed-file", success=False)
        indexed.rmdir()
        indexed.write_text("let indexedFixture = 2\n")
        outside = work / "Outside.swift"
        outside.write_text("outside\n")
        escape = frontend / "Escape.swift"
        escape.symlink_to(outside)
        subprocess.run(["git", "-C", exported, "add", str(escape.relative_to(exported))], check=True)
        indexed_plan("escaping-file", success=False)
        subprocess.run(["git", "-C", exported, "rm", "--cached", str(escape.relative_to(exported))], check=True, stdout=subprocess.DEVNULL)
        escape.unlink()
        layout = selected["frontend"]["swift"]["modules"]
        layout[-1]["dependencies"].append("NotYetBuilt")
        manifest.write_text(json.dumps(selected))
        indexed_plan("incorrect-order", success=False)

        # A real direct-worker CLI invocation uses an isolated fake compiler to
        # preserve flags/override rules without compiling unrelated game workers.
        compiler = work / "explicit-swiftc"
        capture = work / "capture"
        capture.mkdir()
        compiler.write_text('''#!/bin/sh
printf '%s\\n' "$@" > "$CAPTURE/args"
for arg do
    case "$arg" in
        */WorkerBinding.swift) cp "$arg" "$CAPTURE/binding.swift";;
        */OverrideProbe.swift) cp "$arg" "$CAPTURE/override.swift";;
    esac
done
if [ "${COMPILER_RESULT:-0}" != 0 ]; then exit "$COMPILER_RESULT"; fi
while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then shift; printf compiled > "$1"; fi
    shift
done
''')
        compiler.chmod(0o755)
        probe = reference / "worker/OverrideProbe.swift"
        probe.write_text("let overrideProbe = 1\n")
        subprocess.run(["git", "-C", exported, "add", str(probe.relative_to(exported))], check=True)
        replacement = work / "replacement.swift"
        replacement.write_text("let overrideProbe = 2\n")
        output = work / "worker"

        def worker(*args, success=True, fail=False):
            (capture / "args").unlink(missing_ok=True)
            call(exported, "build-swift-worker", exported, MODULE_ID, output, "--compiler", compiler, *args,
                 success=success, extra_env={"CAPTURE": str(capture), "COMPILER_RESULT": "23" if fail else "0"})
            return (capture / "args").read_text().splitlines() if (capture / "args").exists() else []

        release = worker()
        for flag in ("-O", "-whole-module-optimization", "-package-name", "MacGamingTrainer", "-parse-as-library", "-module-name", "MGTWorker"):
            assert flag in release, release
        gate = {"-strict-concurrency=targeted", "-warnings-as-errors"}
        assert gate <= set(release)
        assert output.read_bytes() == b"compiled"
        # Old direct route is an independent source-list and binding oracle.
        receipt = subprocess.check_output([sys.executable, "-B", "-c", '''import json
from pathlib import Path
import sys
sys.path.insert(0, 'Tools')
from swift_worker_sources import shared_worker_sources, worker_binding
from build_inputs import runtime_source_files
from module_support import ROOT, load_manifest
from generate_module_commands import render_commands
m=load_manifest('reference_fixture')
files=shared_worker_sources()+[p for p in runtime_source_files(ROOT, ROOT/m.module_directory/'worker') if p.suffix=='.swift']
print(json.dumps({'sources': list(map(str,files)), 'binding': worker_binding(m.runtime, m.command_contract.enum_name, render_commands(m.id, worker=True))}))
'''], cwd=exported, text=True)
        expected_worker = json.loads(receipt)
        assert [arg for arg in release if arg.endswith(".swift") and not arg.endswith("/WorkerBinding.swift")] == expected_worker["sources"]
        # Public metadata JSON may be serialized in a different key order; the
        # command declarations and remaining WorkerConfiguration are exact.
        def split_binding(text):
            prefix, _, tail = text.partition("    static let gameJSON = ")
            metadata, _, suffix = tail.partition("\n")
            return prefix, json.loads(json.loads(metadata)), suffix

        assert split_binding((capture / "binding.swift").read_text()) == split_binding(expected_worker["binding"])
        debug = worker("--debug")
        assert "-O" not in debug and debug[debug.index("-num-threads") + 1] == "4"
        assert gate <= set(debug)
        checked = worker("--target", "arm64-apple-macosx26.0", "--typecheck", "--source-override", probe.name, replacement)
        assert "-typecheck" in checked and "-o" not in checked and "-target" in checked and "arm64-apple-macosx26.0" in checked
        assert gate <= set(checked)
        assert (capture / "override.swift").read_bytes() == replacement.read_bytes()
        assert probe.read_text() == "let overrideProbe = 1\n" and output.read_bytes() == b"compiled"
        assert not worker("--source-override", "Absent.swift", replacement, success=False)
        duplicate = probe.parent / "Nested" / probe.name
        duplicate.parent.mkdir()
        duplicate.write_text("let anotherProbe = 3\n")
        subprocess.run(["git", "-C", exported, "add", str(duplicate.relative_to(exported))], check=True)
        assert not worker("--source-override", probe.name, replacement, success=False)
        worker(success=False, fail=True)
        assert output.read_bytes() == b"compiled"

        # The product route must assemble selected Worker helpers, but a
        # typecheck invocation must neither link nor stage any helper.
        product_plan = work / "reference-plan.json"
        plan(exported, MODULE_ID, product_plan)
        contents = work / "Reference.app/Contents"
        env = {"CAPTURE": str(capture)}
        call(exported, "build-swift-workers", product_plan, contents, compiler, "--typecheck", extra_env=env)
        assert not contents.exists() and "-typecheck" in (capture / "args").read_text().splitlines()
        call(exported, "build-swift-workers", product_plan, contents, compiler, extra_env=env)
        helper = contents / "Helpers" / f"{MODULE_ID}-worker"
        assert helper.read_bytes() == b"compiled" and os.access(helper, os.X_OK)
        assert set(helper.parent.iterdir()) == {helper}
        core_plan = work / "core-plan.json"
        plan(ROOT, ":core", core_plan)
        (capture / "args").unlink()
        call(ROOT, "build-swift-workers", core_plan, work / "core-contents", compiler, extra_env=env)
        assert not (capture / "args").exists() and not (work / "core-contents").exists()

        # Build the real Reference worker through the same native direct route,
        # with no app.json or SwiftPM package. The fixture never targets a game.
        subprocess.run(["git", "-C", exported, "rm", "-f", str(probe.relative_to(exported)),
                        str(duplicate.relative_to(exported))], check=True, stdout=subprocess.DEVNULL)
        real = work / "reference-direct-worker"
        call(exported, "build-swift-worker", exported, MODULE_ID, real, "--debug")
        good = real.read_bytes()
        adapter = reference / "worker/ReferenceWorker.swift"
        warning = work / "warning.swift"
        warning.write_text(adapter.read_text() + '\n#warning("Worker diagnostic gate probe")\n')
        refused = subprocess.run(
            [native, "build-swift-worker", exported, MODULE_ID, real, "--typecheck",
             "--source-override", adapter.name, warning], cwd=exported, capture_output=True, text=True,
            env=native_env, timeout=120,
        )
        assert not denial.exists() and refused.returncode
        assert "error: Worker diagnostic gate probe" in refused.stderr, refused.stderr
        assert real.read_bytes() == good
        from portable_worker_fixture import worker_exchange
        hello, connected, updated, status = worker_exchange(real, reference / "module.json", work / "home", [
            {"id": "hello", "command": "hello"}, {"id": "connect", "command": "connect"},
            {"id": "edit", "command": "set_gold", "params": {"value": 47}}, {"id": "status", "command": "status"},
        ])
        assert all(reply["ok"] is True for reply in (hello, connected, updated, status))
        assert hello["gameID"] == MODULE_ID and hello["protocolVersion"] == 6 and hello["moduleProtocolVersion"] == 1
        assert updated["result"]["gold"] == status["result"]["gold"] == 47
        print("native_direct_mode_acceptance_ok")


if __name__ == "__main__":
    test_core_only_verifier_selectors()
    test_native_direct_inputs_and_worker_routes()
    test_mounted_core_save_group_is_private_and_complete()
    test_linked_host_modules()
    test_swiftpm_manifest_standalone_and_deployment()
    test_app_asset_catalog_reuse()
    test_build_identity_checkout_states()
    test_indexed_file_replaced_by_directory()
    test_declared_lua_is_in_packaging_inventory()
    test_swift_build_data_does_not_require_a_python_package()
    test_command_codegen_without_legacy_backend()
    print("build_input_contract_ok")
