"""Run the real build-manifest validator without the top-level Backend or imports."""

import json
import os
import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from reference_module_project import MODULE_ID, ROOT, create_project, tool

sys.path.insert(0, str(ROOT / "Tools"))
from build_inputs import runtime_source_files

MGT_PLATFORM = "both"


def validate(checkout, *arguments):
    # -I disables the script path and environment; add only our copied tools.
    code = """
from pathlib import Path
import sys
assert not Path("Backend").exists()
sys.path.insert(0, str(Path("Tools").resolve()))
import validate_game_module
result = validate_game_module.main(sys.argv[1:])
assert not any(name.partition(".")[0] in {"core", "games", "debugger"} for name in sys.modules)
raise SystemExit(result)
"""
    return subprocess.run([sys.executable, "-I", "-B", "-S", "-c", code, *arguments],
                          cwd=checkout, capture_output=True, text=True, timeout=20)


with tempfile.TemporaryDirectory(prefix="mgt-passive-validation-") as temporary:
    checkout = Path(temporary)
    (checkout / "Tools").mkdir()
    for name in ("Info.plist", "app.json", "Tools/validate_game_module.py", "Tools/module_support.py",
                 "Tools/module_inventory.py", "Tools/manifest_contract.py", "Tools/supported_build.py",
                 "Tools/swift_module_layout.py", "Tools/build_inputs.py"):
        shutil.copy2(ROOT / name, checkout / name)
    for source in runtime_source_files(ROOT, ROOT / "Modules"):
        destination = checkout / source.relative_to(ROOT)
        destination.parent.mkdir(exist_ok=True, parents=True)
        shutil.copy2(source, destination)

    good = validate(checkout, "--all", "--json")
    assert good.returncode == 0, good.stderr
    manifest = json.loads(good.stdout)
    declarations = {path.parent.name: path for path in (checkout / "Modules").glob("*/module.json")}
    assert [module["id"] for module in manifest] == sorted(declarations)
    assert {module["hostProtocolVersion"] for module in manifest} == {6}
    assert all(row["frontend"]["sourceDirectory"] for row in manifest)
    save_modules = {key for key, path in declarations.items() if json.loads(path.read_bytes()).get("saveManagement")}
    assert save_modules
    assert {row["id"] for row in manifest if row.get("saveManagement", {}).get("supported")} == save_modules

    module_id = min(save_modules)
    path = declarations[module_id]
    invalid = json.loads(path.read_bytes())
    invalid["protocolVersion"] = True
    path.write_text(json.dumps(invalid))
    result = validate(checkout, module_id)
    assert result.returncode == 2 and "protocolVersion must be a positive integer." in result.stderr, result

# The fallback gets the very same declaration; no dependency on a source
# checkout or Tools directory may leak into its packaged Python interpreter.
with tempfile.TemporaryDirectory(prefix="mgt-passive-fallback-") as temporary:
    root = Path(temporary)
    project = root / "source"
    create_project(project)
    plan = root / "plan.json"
    plan.write_text(tool(project, "product_support.py", MODULE_ID).stdout)
    contents = root / "Test.app/Contents"
    resources = contents / "Resources"
    tool(project, "package_app.py", "stage-runtime", plan, project, resources)
    contract = resources / "Backend/manifest_contract.py"
    assert contract.read_bytes() == (project / "Tools/manifest_contract.py").read_bytes()
    shutil.copy2(project / "Info.plist", contents / "Info.plist")
    version = plistlib.loads((contents / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    declaration = project / "Modules" / MODULE_ID / "module.json"
    native = json.loads(declaration.read_bytes())
    native.setdefault("buildRequirements", {})["swiftWorker"] = True
    declaration.write_text(json.dumps(native))
    plan.write_text(tool(project, "product_support.py", MODULE_ID).stdout)
    assert json.loads(plan.read_bytes())["pythonModuleIDs"] == []
    swift_only = root / "Native.app/Contents/Resources"
    tool(project, "package_app.py", "stage-runtime", plan, project, swift_only)
    assert not (swift_only / "Backend/manifest_contract.py").exists()
    shutil.rmtree(project)

    home = root / "home"
    home.mkdir()
    hello = json.dumps({"id": "hello", "command": "hello"}).encode() + b"\n"
    result = subprocess.run(
        [sys.executable, "-I", "-B", "-S", str(resources / "Backend/core/server.py"), "--game", MODULE_ID],
        cwd=home, env=dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH=os.defpath),
        input=hello, capture_output=True, timeout=20,
    )
    assert result.returncode == 0, result.stderr
    reply = json.loads(result.stdout)
    assert reply["id"] == "hello" and reply["ok"] and reply["protocolVersion"] == 6
    assert reply["result"]["game"]["id"] == MODULE_ID and reply["result"]["backendVersion"] == version

print("passive_module_validation_without_backend_ok")
