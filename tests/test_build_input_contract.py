"""Indexed runtime input validation and declared Lua packaging contracts."""

import json
import os
import plistlib
from pathlib import Path
import shutil
import sys
import subprocess
from tempfile import TemporaryDirectory
import threading
from unittest.mock import patch

import mounted_core_save_build as mounted_save
from reference_module_project import MODULE_ID, create_swift_project, stage_project, tool

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from package_app import app_build_identity, build_swift_workers, build_swiftpm_products
from verify_module_build import _verify_linked_host_modules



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



def test_swiftpm_selected_products():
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
    batch = os.environ["MGT_SWIFTPM_BATCH_SCRATCH_DIR"]
    expected = Path(batch) / minimum if batch else Path(__file__).parent / ".build" / "packaging" / selection
    assert scratch == expected / option("--arch")
    products = scratch / "build output"
    if "--show-bin-path" in sys.argv:
        print(products)
    else:
        products.mkdir(parents=True, exist_ok=True)
        paths = ["Sources/Core"] + [f"Modules/{game}/{part}" for game in selection.split(",")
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
            with patch.dict(os.environ, PATH=str(root) + os.pathsep + os.environ["PATH"],
                            MGT_SWIFTPM_MODULES="unrelated", MGT_SWIFTPM_MINIMUM_MACOS="99.0",
                            MGT_SWIFTPM_BATCH_SCRATCH_DIR=batch_dir):
                build_swiftpm_products(selection, contents, root, str(root / "Mac OS.sdk"))
            helpers = contents / "Helpers"
            assert {p.name for p in helpers.iterdir()} == {f"{game}-worker" for game in ids}
            host = contents / "MacOS/Selected App"
            for path in (host, *helpers.iterdir()):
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

        def plan(selection=None, minimum=None, source_index=None):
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
            assert run.returncode == 0, run.stderr
            package = json.loads(run.stdout)
            return ({p["name"] for p in package["products"]}, package["platforms"][0]["version"],
                    {t["name"]: t.get("path") for t in package["targets"]})

        diagnostic, minimum, _ = plan("standalone_fixture")
        assert {p for p in diagnostic if p.endswith("-worker")} == {"standalone_fixture-worker"}
        assert minimum == "26.0", minimum
        selected, minimum, _ = plan("bundled", "27.0")
        assert {p for p in selected if p.endswith("-worker")} == {"bundled-worker"}
        assert minimum == "27.0", minimum
        defaults, minimum, _ = plan()
        assert {p for p in defaults if p.endswith("-worker")} == {"bundled-worker", "reference_fixture-worker"}
        assert minimum == "27.0", minimum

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


def test_packaged_worker_build_slots():
    selection = {
        "swiftWorkerIDs": ["first", "second"],
        "frontend": {"architectures": ["arm64"], "minimumMacOS": "26.0"},
    }
    with TemporaryDirectory(prefix="mgt-worker-slots-") as temporary:
        root = Path(temporary)

        def check(label, *, enabled, typecheck=False, workers=None, fail=False):
            selected = {**selection, "swiftWorkerIDs": workers or selection["swiftWorkerIDs"]}
            contents = root / label
            (contents / "Helpers").mkdir(parents=True)
            expected_parallel = enabled and not typecheck and len(selected["swiftWorkerIDs"]) > 1
            barrier = threading.Barrier(2, timeout=5) if expected_parallel else None
            calls = []
            lock = threading.Lock()
            main_thread = threading.get_ident()

            def fake_worker(game_id, output, *, target, typecheck, compiler, direct):
                assert direct and target == "arm64-apple-macosx26.0" and compiler == "fixture-swiftc"
                assert output.name == f"{game_id}-worker.arm64"
                with lock:
                    calls.append((game_id, output.parent, threading.get_ident()))
                if barrier:
                    barrier.wait()
                if fail and game_id == "first":
                    raise subprocess.CalledProcessError(23, compiler)
                if not typecheck:
                    output.write_bytes(game_id.encode())

            with patch.dict(os.environ, {"MGT_PARALLEL_SWIFT_WORKERS": "1" if enabled else "0"}), patch(
                "build_swift_worker.build_worker", fake_worker,
            ):
                try:
                    build_swift_workers(selected, contents, "fixture-swiftc", typecheck=typecheck)
                except subprocess.CalledProcessError as error:
                    assert fail and error.returncode == 23
                else:
                    assert not fail, "unexpectedly swallowed a failed worker compile"

            assert sorted(game for game, _, _ in calls) == sorted(selected["swiftWorkerIDs"])
            assert len({folder for _, folder, _ in calls}) == len(calls)
            if expected_parallel:
                assert len({thread for _, _, thread in calls}) == 2
            else:
                assert [game for game, _, _ in calls] == selected["swiftWorkerIDs"]
                assert all(thread == main_thread for _, _, thread in calls)
            return {p.name: p.read_bytes() for p in (contents / "Helpers").iterdir()}

        serial = check("serial", enabled=False)
        assert serial == {"first-worker": b"first", "second-worker": b"second"}
        assert check("parallel", enabled=True) == serial
        assert check("typecheck", enabled=True, typecheck=True) == {}
        assert check("single", enabled=True, workers=["first"]) == {"first-worker": b"first"}
        assert check("failure", enabled=True, fail=True) == {"second-worker": b"second"}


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
        rows = json.loads(metadata.read_text())
        rows[0]["supportsOfflineIntent"] = True  # status is not trusted-target-only.
        metadata.write_text(json.dumps(rows))
        invalid = generate("--check")
        assert invalid.returncode == 2 and "does not require a trusted target" in invalid.stderr, invalid
        metadata.unlink()
        missing = generate("--all")
        assert missing.returncode == 2 and "commands.json" in missing.stderr, missing


if __name__ == "__main__":
    test_swiftpm_selected_products()
    test_mounted_core_save_group_is_private_and_complete()
    test_linked_host_modules()
    test_swiftpm_manifest_standalone_and_deployment()
    test_packaged_worker_build_slots()
    test_app_asset_catalog_reuse()
    test_build_identity_checkout_states()
    test_indexed_file_replaced_by_directory()
    test_declared_lua_is_in_packaging_inventory()
    test_swift_build_data_does_not_require_a_python_package()
    test_command_codegen_without_legacy_backend()
    print("build_input_contract_ok")
