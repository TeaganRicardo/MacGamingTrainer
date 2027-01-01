"""Generic supported-build governance, UUID header generation, and drift rejection."""

import json
import plistlib
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))

from supported_build import native_header, resolved_resource_source, supported_reference_directory, validate_supported_build

plist = plistlib.loads((ROOT / "Info.plist").read_bytes())
assert "supportedBuild" not in plist
assert "CFBundleShortVersionString" in plist and "CFBundleVersion" in plist

with tempfile.TemporaryDirectory() as temporary:
    fixture_module = Path(temporary).resolve() / "Modules/fixture/module.json"
    fixture_module.parent.mkdir(parents=True)
    fixture_module.write_text(json.dumps({"id": "fixture", "supportedBuild": {"referenceDirectory": "evidence/1.2-3"}}))
    assert supported_reference_directory("fixture", root=Path(temporary)) == fixture_module.parent / "evidence/1.2-3"

sample_supported = {"referenceDirectory": "evidence/sample-1.0"}
assert resolved_resource_source("@supportedBuild/ui_terminology.json", sample_supported) == "evidence/sample-1.0/ui_terminology.json"
for invalid in ("@supportedBuild/../secrets", "@supportedBuild//etc/passwd", "@supportedBuild/"):
    try:
        resolved_resource_source(invalid, sample_supported)
    except ValueError:
        pass
    else:
        raise AssertionError("unsafe supported-build resource reference was accepted: " + invalid)

with tempfile.TemporaryDirectory(prefix="mgt-supported-build-") as name:
    root = Path(name)
    module_dir = root / "Modules/example"
    reference_dir = module_dir / "evidence/1.42-123"
    reference_dir.mkdir(parents=True)
    build = {
        "architecture": "arm64",
        "bundleVersion": "42",
        "steamBuildID": "123",
        "uuid": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
        "originalExecutableSHA256": "a" * 64,
        "referenceDirectory": "evidence/1.42-123",
        "nativeUUIDHeader": "native/SupportedBuildIdentity.h",
    }
    module = module_dir / "module.json"
    symbols = module_dir / "symbols.json"
    generated = module_dir / "native/SupportedBuildIdentity.h"
    generated.parent.mkdir()
    terms_path = reference_dir / "ui_terminology.json"
    hashes_path = reference_dir / "installed_source_hashes.json"
    catalog_path = module_dir / "data/catalog.json"
    catalog_path.parent.mkdir()
    valid_hashes = {
        "target": {"gameVersion": "1.42", "steamBuild": "123"},
        "owners": {"reset": {"files": {"Reset.lua": "b" * 64}}},
    }
    packaged_hashes = [{"source": "@supportedBuild/installed_source_hashes.json", "destination": "example.hashes.json"}]

    def write(
        build_value=None,
        symbol_data=None,
        terms_value=None,
        header_value=None,
        catalog_value=None,
        hashes_value=None,
        resources_value=None,
    ):
        value = build if build_value is None else build_value
        module.write_text(
            json.dumps(
                {
                    "id": "example",
                    "displayName": "Example",
                    "supportedBuild": value,
                    "appResources": packaged_hashes if resources_value is None else resources_value,
                }
            ),
            encoding="utf-8",
        )
        hashes_path.write_text(json.dumps(valid_hashes if hashes_value is None else hashes_value), encoding="utf-8")
        symbols.write_text(
            json.dumps({"symbols": {"lua_gettop": {"rva": 1}}} if symbol_data is None else symbol_data),
            encoding="utf-8",
        )
        terms_path.write_text(
            json.dumps({"target": {"gameVersion": "1.42", "steamBuild": "123"}} if terms_value is None else terms_value),
            encoding="utf-8",
        )
        generated.write_text(
            native_header(build, game_name="Example") if header_value is None else header_value,
            encoding="utf-8",
        )
        catalog_path.write_text(
            json.dumps(
                {"schemaVersion": 1, "game": "example", "steamBuildID": "123", "sourceEvidence": {"files": {}}, "entries": []}
                if catalog_value is None
                else catalog_value
            ),
            encoding="utf-8",
        )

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
    resource_symbols = module_dir / "runtime/symbols.json"
    resource_symbols.parent.mkdir()
    resource_row = {"source": "runtime/symbols.json", "destination": "backend/symbols.json"}
    write(resources_value=[resource_row])
    resource_symbols.write_text('{"symbols":{}}', encoding="utf-8")
    assert validate_supported_build(module) == build
    resource_symbols.write_text(json.dumps({"uuid": build["uuid"], "symbols": {}}), encoding="utf-8")
    should_reject(resources_value=[resource_row])
    should_reject(resources_value=[{**resource_row, "source": "../symbols.json"}])
    resource_symbols.unlink()
    should_reject(resources_value=[resource_row])
    should_reject(terms_value={"target": {"gameVersion": "1.43", "steamBuild": "123"}})
    should_reject(terms_value={"target": {"gameVersion": "1.42", "steamBuild": "456"}})
    should_reject(hashes_value={**valid_hashes, "target": {"gameVersion": "1.42", "steamBuild": "456"}})
    should_reject(hashes_value={**valid_hashes, "target": {"gameVersion": "1.43", "steamBuild": "123"}})
    should_reject(resources_value=[{"source": "@supportedBuild/absent.json", "destination": "absent.json"}])
    should_reject(catalog_value={"game": "example", "steamBuildID": "456", "sourceEvidence": {"files": {}}})
    should_reject(catalog_value={"game": "example", "sourceEvidence": {"files": {}}})
    write(catalog_value={"schemaVersion": 1, "game": "example", "entries": []})
    assert validate_supported_build(module) == build
    should_reject(header_value="#define MGT_SUPPORTED_GAME_UUID_BYTES 0x00\n")
    write()
    # The native owner permits regeneration when just the header is missing,
    # but still rejects any other build mismatch before writing a header.
    generated.unlink()
    assert validate_supported_build(module, verify_generated=False) == build
    try:
        validate_supported_build(module)
    except ValueError:
        pass
    else:
        raise AssertionError("missing generated native header was accepted")
    write(build_value={**build, "uuid": "BAD"})
    try:
        validate_supported_build(module, verify_generated=False)
    except ValueError:
        pass
    else:
        raise AssertionError("invalid supported-build was accepted during generation")
    write()
    assert validate_supported_build(module) == build

with tempfile.TemporaryDirectory(prefix="mgt-nonsteam-build-") as nonsteam_tmp:
    root = Path(nonsteam_tmp)
    module_dir = root / "Modules/standalone"
    reference_dir = module_dir / "evidence/2.4.1-gog"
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
        json.dumps({"id": "standalone", "displayName": "Standalone", "supportedBuild": nonsteam_build}),
        encoding="utf-8",
    )
    assert validate_supported_build(module) == nonsteam_build
    assert "Standalone 2.4.1-gog arm64" in native_header(nonsteam_build, game_name="Standalone")

    version = nonsteam_build["buildVersion"]
    (module_dir / "data").mkdir()
    reference_payloads = (
        (module_dir / "data/catalog.json", {"sourceEvidence": {"files": {}}}, "buildVersion"),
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
        {"id": "standalone", "displayName": "Standalone", "supportedBuild": {**nonsteam_build, "bundleVersion": "241"}},
        {"id": "standalone", "displayName": "Standalone", "steamAppId": "123456", "supportedBuild": nonsteam_build},
    ):
        module.write_text(json.dumps(invalid_payload), encoding="utf-8")
        try:
            validate_supported_build(module)
        except ValueError:
            pass
        else:
            raise AssertionError("invalid non-Steam/Steam supportedBuild was accepted: " + repr(invalid_payload))

print("supported_build_governance_ok")
