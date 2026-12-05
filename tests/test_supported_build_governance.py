"""Canonical supported-build identity, generated native UUID, and drift rejection.

These are portable fixtures. No installed game, debugger, Save, or CI is used.
"""
import json
import plistlib
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

from module_support import load_manifest, normalized_manifest
from supported_build import native_header, resolved_resource_source, supported_reference_directory, validate_supported_build

manifest_paths = {
    "hades": ROOT / "Modules/hades/module.json",
    "hades2": ROOT / "Modules/hades2/module.json",
}
backend_dirs = {}
for game, path in manifest_paths.items():
    declaration = json.loads(path.read_text(encoding="utf-8"))
    module_root = path.parent
    backend_rel = declaration.get("backend", {}).get("sourceDirectory")
    backend_dir = module_root / backend_rel if backend_rel else module_root
    backend_dirs[game] = backend_dir
    supported = validate_supported_build(path)
    assert supported == declaration["supportedBuild"]
    symbol_data = json.loads((backend_dir / "symbols.json").read_text(encoding="utf-8"))
    assert set(symbol_data).isdisjoint({"uuid", "steamBuildID", "architecture"})
    assert symbol_data["symbols"], game
    assert declaration["steamAppId"].isdigit()
    normalized = normalized_manifest(load_manifest(game))
    assert normalized["supportedBuild"] == supported

hades = json.loads(manifest_paths["hades"].read_text(encoding="utf-8"))["supportedBuild"]
hades2 = json.loads(manifest_paths["hades2"].read_text(encoding="utf-8"))["supportedBuild"]
assert "contentBuildInfo" in hades and "bundleVersion" not in hades
assert "bundleVersion" in hades2 and "contentBuildInfo" not in hades2

assert supported_reference_directory("hades") == ROOT / "Modules/hades/evidence"
assert supported_reference_directory("hades2") == manifest_paths["hades2"].parent / hades2["referenceDirectory"]
with tempfile.TemporaryDirectory() as temporary:
    fixture_module = Path(temporary).resolve() / "Modules/fixture/module.json"
    fixture_module.parent.mkdir(parents=True)
    fixture_module.write_text(json.dumps({"id": "fixture", "supportedBuild": {"referenceDirectory": "evidence/1.2-3"}}))
    assert supported_reference_directory("fixture", root=Path(temporary)) == fixture_module.parent / "evidence/1.2-3"
reference = supported_reference_directory("hades2") / "ui_terminology.json"
terms = json.loads(reference.read_text(encoding="utf-8"))
assert terms["target"]["gameVersion"] == "1." + hades2["bundleVersion"]
assert terms["target"]["steamBuild"] == hades2["steamBuildID"]

hades_catalog = json.loads((backend_dirs["hades"] / "catalog.json").read_text(encoding="utf-8"))
assert hades_catalog["steamBuildID"] == hades["steamBuildID"]

hades_header = manifest_paths["hades"].parent / hades["nativeUUIDHeader"]
assert hades_header.read_text(encoding="utf-8") == native_header(
    hades, game_name=json.loads(manifest_paths["hades"].read_text())["displayName"]
)
hades_mailbox_c = (manifest_paths["hades"].parent / "native/CommandMailbox.c").read_text(encoding="utf-8")
assert '#include "SupportedBuildIdentity.h"' in hades_mailbox_c
assert "MGT_SUPPORTED_GAME_UUID_BYTES" in hades_mailbox_c
assert "0xba,0x8c,0xe5,0x10" not in hades_mailbox_c

header = manifest_paths["hades2"].parent / hades2["nativeUUIDHeader"]
assert header.read_text(encoding="utf-8") == native_header(
    hades2, game_name=json.loads((manifest_paths["hades2"]).read_text())["displayName"]
)
for source in ("EffectBlockQuery.c", "CommandMailbox.c"):
    c = (manifest_paths["hades2"].parent / "native" / source).read_text(encoding="utf-8")
    assert '#include "SupportedBuildIdentity.h"' in c
    assert "MGT_SUPPORTED_GAME_UUID_BYTES" in c
    assert "0x35,0xcd,0x2e,0x50" not in c

preparation = (backend_dirs["hades2"] / "preparation.py").read_text(encoding="utf-8")
for symbol in ("bundleVersion", "steamBuildID", "uuid", "originalExecutableSHA256"):
    assert "SUPPORTED_BUILD[" + repr(symbol) + "]" in preparation
assert hades2["originalExecutableSHA256"] not in preparation
assert hades2["uuid"] not in preparation
hades_transport = (backend_dirs["hades"] / "transport.py").read_text(encoding="utf-8")
assert "self.supported_build['uuid']" in hades_transport

plist = plistlib.loads((ROOT / "Info.plist").read_bytes())
assert "supportedBuild" not in plist
assert "CFBundleShortVersionString" in plist and "CFBundleVersion" in plist
assert resolved_resource_source("@supportedBuild/ui_terminology.json", hades2) == (
    hades2["referenceDirectory"] + "/ui_terminology.json"
)
for invalid in ("@supportedBuild/../secrets", "@supportedBuild//etc/passwd", "@supportedBuild/"):
    try:
        resolved_resource_source(invalid, hades2)
    except ValueError:
        pass
    else:
        raise AssertionError("unsafe supported-build resource reference was accepted: " + invalid)

with tempfile.TemporaryDirectory(prefix="mgt-supported-build-") as name:
    root = Path(name)
    module_dir = root / "Modules/example"
    backend_dir = module_dir / "backend"
    reference_dir = module_dir / "evidence/1.42-123"
    backend_dir.mkdir(parents=True)
    (backend_dir / "__init__.py").touch()
    reference_dir.mkdir(parents=True)
    build = {
        "architecture": "arm64", "bundleVersion": "42",
        "steamBuildID": "123",
        "uuid": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
        "originalExecutableSHA256": "a" * 64,
        "referenceDirectory": "evidence/1.42-123",
        "nativeUUIDHeader": "native/SupportedBuildIdentity.h",
    }
    module = module_dir / "module.json"
    symbols = backend_dir / "symbols.json"
    generated = module_dir / "native/SupportedBuildIdentity.h"
    generated.parent.mkdir()
    terms_path = reference_dir / "ui_terminology.json"
    hashes_path = reference_dir / "installed_source_hashes.json"
    catalog_path = backend_dir / "catalog.json"
    valid_hashes = {"target": {"gameVersion": "1.42", "steamBuild": "123"},
                    "owners": {"reset": {"files": {"Reset.lua": "b" * 64}}}}
    packaged_hashes = [{"source": "@supportedBuild/installed_source_hashes.json", "destination": "example.hashes.json"}]

    def write(build_value=None, symbol_data=None, terms_value=None, header_value=None, catalog_value=None,
              hashes_value=None, resources_value=None):
        value = build if build_value is None else build_value
        module.write_text(json.dumps({"id": "example", "displayName": "Example", "backend": {}, "supportedBuild": value,
                                      "appResources": packaged_hashes if resources_value is None else resources_value}),
                          encoding="utf-8")
        hashes_path.write_text(json.dumps(valid_hashes if hashes_value is None else hashes_value), encoding="utf-8")
        symbols.write_text(json.dumps({"symbols": {"lua_gettop": {"rva": 1}}} if symbol_data is None
                                      else symbol_data), encoding="utf-8")
        terms_path.write_text(json.dumps({"target": {"gameVersion": "1.42", "steamBuild": "123"}}
                                        if terms_value is None else terms_value), encoding="utf-8")
        generated.write_text(native_header(build, game_name="Example") if header_value is None else header_value, encoding="utf-8")
        catalog_path.write_text(json.dumps(
            {"schemaVersion": 1, "game": "example", "steamBuildID": "123",
             "sourceEvidence": {"files": {}}, "entries": []}
            if catalog_value is None else catalog_value
        ), encoding="utf-8")

    def should_reject(**values):
        write(**values)
        try:
            validate_supported_build(module)
        except ValueError:
            pass
        else:
            raise AssertionError("supported-build drift was accepted: " + repr(values))

    write()
    assert validate_supported_build(module) == build
    should_reject(build_value={**build, "uuid": "BAD"})
    should_reject(build_value={**build, "bundleVersion": "43"})
    should_reject(build_value={**build, "contentBuildInfo": "38284"})
    should_reject(build_value={**build, "referenceDirectory": "../other"})
    should_reject(symbol_data={"uuid": build["uuid"], "symbols": {}})
    should_reject(terms_value={"target": {"gameVersion": "1.43", "steamBuild": "123"}})
    should_reject(terms_value={"target": {"gameVersion": "1.42", "steamBuild": "456"}})
    # Trusted installed-source digests belong to the declared image. Their
    # owner/file/digest shape is validated by the runtime consumer and tested
    # in test_hades2_installed_source_hashes.py.
    should_reject(hashes_value={**valid_hashes, "target": {"gameVersion": "1.42", "steamBuild": "456"}})
    should_reject(hashes_value={**valid_hashes, "target": {"gameVersion": "1.43", "steamBuild": "123"}})
    # A packaged supportedBuild resource must exist in the declared snapshot.
    should_reject(resources_value=[{"source": "@supportedBuild/absent.json", "destination": "absent.json"}])
    should_reject(catalog_value={
        "game": "example", "steamBuildID": "456", "sourceEvidence": {"files": {}}
    })
    should_reject(catalog_value={
        "game": "example", "sourceEvidence": {"files": {}}
    })
    # An unrelated static catalog does not claim a native game build.
    write(catalog_value={"schemaVersion": 1, "game": "example", "entries": []})
    assert validate_supported_build(module) == build
    should_reject(header_value="#define MGT_SUPPORTED_GAME_UUID_BYTES 0x00\n")
    write()
    assert validate_supported_build(module) == build

with tempfile.TemporaryDirectory(prefix="mgt-nonsteam-build-") as nonsteam_tmp:
    root = Path(nonsteam_tmp)
    module_dir = root / "Modules/standalone"
    backend_dir = module_dir / "backend"
    reference_dir = module_dir / "evidence/2.4.1-gog"
    backend_dir.mkdir(parents=True)
    (backend_dir / "__init__.py").touch()
    reference_dir.mkdir(parents=True)
    nonsteam_build = {
        "architecture": "arm64",
        "buildVersion": "2.4.1-gog",
        "uuid": "11111111-2222-3333-4444-555555555555",
        "originalExecutableSHA256": "c" * 64,
        "referenceDirectory": "evidence/2.4.1-gog",
    }
    module = module_dir / "module.json"
    module.write_text(
        json.dumps({"id": "standalone", "displayName": "Standalone", "backend": {}, "supportedBuild": nonsteam_build}),
        encoding="utf-8",
    )
    assert validate_supported_build(module) == nonsteam_build
    assert "Standalone 2.4.1-gog arm64" in native_header(nonsteam_build, game_name="Standalone")

    version = nonsteam_build["buildVersion"]
    reference_payloads = (
        (backend_dir / "catalog.json", {"sourceEvidence": {"files": {}}}, "buildVersion"),
        (reference_dir / "installed_source_hashes.json", {}, "gameVersion"),
        (reference_dir / "ui_terminology.json", {}, "gameVersion"),
    )
    for path, payload, identity_field in reference_payloads:
        for fields in ({identity_field: "2.4.0-gog"}, {"steamBuildID": "123", "steamBuild": "123"}):
            document = {**payload, **fields} if identity_field == "buildVersion" else {"target": fields}
            path.write_text(json.dumps(document), encoding="utf-8")
            try:
                validate_supported_build(module)
            except ValueError as error:
                assert "supportedBuild" in str(error), error
            else:
                raise AssertionError(f"non-Steam build accepted mismatched or absent version in {path.name}")
        current_identity = {identity_field: version}
        valid = {**payload, **current_identity} if identity_field == "buildVersion" else {"target": current_identity}
        path.write_text(json.dumps(valid), encoding="utf-8")
        assert validate_supported_build(module) == nonsteam_build

    for invalid_payload in (
        {
            "id": "standalone",
            "displayName": "Standalone",
            "backend": {},
            "supportedBuild": {**nonsteam_build, "bundleVersion": "241"},
        },
        {
            "id": "standalone",
            "displayName": "Standalone",
            "backend": {},
            "steamAppId": "123456",
            "supportedBuild": nonsteam_build,
        },
    ):
        module.write_text(json.dumps(invalid_payload), encoding="utf-8")
        try:
            validate_supported_build(module)
        except ValueError:
            pass
        else:
            raise AssertionError("invalid non-Steam/Steam supportedBuild was accepted: " + repr(invalid_payload))

print("supported_build_governance_ok")
