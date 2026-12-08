"""Diagnostic validation only rejects output conflicts involving its selection."""

import json
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory

from reference_module_project import MODULE_ID, create_project, tool


def test_selected_identity_conflict_scope():
    with TemporaryDirectory(prefix="mgt-diagnostic-identities-") as temporary:
        checkout = Path(temporary).resolve() / "checkout"
        module = create_project(checkout)
        selected = json.loads((module / "module.json").read_text(encoding="utf-8"))
        product = {"schemaVersion": 1, "app": {
            "bundleIdentifier": "com.example.product", "displayName": "Fixture Product",
        }}
        (checkout / "app.json").write_text(json.dumps(product), encoding="utf-8")

        siblings = {}
        for game_id in ("beta", "gamma"):
            sibling = checkout / "Modules" / game_id
            shutil.copytree(module, sibling)
            raw = json.loads((sibling / "module.json").read_text(encoding="utf-8"))
            raw["id"] = game_id
            raw["displayName"] = game_id
            raw["backend"]["adapter"] = raw["backend"]["adapter"].replace(MODULE_ID, game_id)
            raw["commandContract"]["metadata"] = raw["commandContract"]["metadata"].replace(MODULE_ID, game_id)
            raw["app"] = {"bundleIdentifier": f"com.example.{game_id}", "displayName": f"Diagnostic {game_id}"}
            siblings[game_id] = (sibling / "module.json", raw)

        def save_siblings():
            for path, raw in siblings.values():
                path.write_text(json.dumps(raw), encoding="utf-8")

        beta, gamma = siblings["beta"][1], siblings["gamma"][1]
        save_siblings()
        tool(checkout, "validate_game_module.py", "--all")

        for field in ("bundleIdentifier", "displayName"):
            original = gamma["app"][field]
            gamma["app"][field] = beta["app"][field].upper()
            save_siblings()
            tool(checkout, "validate_game_module.py", MODULE_ID)
            for selection in ("beta", "--all"):
                invalid = tool(checkout, "validate_game_module.py", selection, check=False)
                assert invalid.returncode == 2 and f"app.{field}" in invalid.stderr, invalid.stderr

            gamma["app"][field] = selected["app"][field].upper()
            save_siblings()
            invalid = tool(checkout, "validate_game_module.py", MODULE_ID, check=False)
            assert invalid.returncode == 2 and f"app.{field}" in invalid.stderr, invalid.stderr

            gamma["app"][field] = product["app"][field].upper()
            save_siblings()
            tool(checkout, "validate_game_module.py", MODULE_ID)
            for selection in ("gamma", "--all"):
                invalid = tool(checkout, "validate_game_module.py", selection, check=False)
                assert invalid.returncode == 2 and f"app.{field}" in invalid.stderr, invalid.stderr

            gamma["app"][field] = original
            save_siblings()
        tool(checkout, "validate_game_module.py", "--all")


def test_unified_product_frontend_collision_in_diagnostic_selection():
    with TemporaryDirectory(prefix="mgt-product-frontend-identities-") as temporary:
        checkout = Path(temporary).resolve() / "checkout"
        module = create_project(checkout)
        siblings = {}
        for game_id, title, module_type, swift_module in (
            ("beta", "Beta", "BetaModule", "Beta"),
            ("gamma", "Gamma", "GammaModule", "Gamma"),
        ):
            sibling = checkout / "Modules" / game_id
            shutil.copytree(module, sibling)
            raw = json.loads((sibling / "module.json").read_text(encoding="utf-8"))
            raw["id"] = game_id
            raw["displayName"] = title
            raw["backend"]["adapter"] = raw["backend"]["adapter"].replace(MODULE_ID, game_id)
            raw["commandContract"]["metadata"] = raw["commandContract"]["metadata"].replace(MODULE_ID, game_id)
            raw["app"] = {"bundleIdentifier": f"com.example.{game_id}", "displayName": f"Diagnostic {title}"}
            raw["frontend"]["moduleType"] = module_type
            raw["frontend"]["swiftModule"] = swift_module
            siblings[game_id] = (sibling / "module.json", raw)

        def save_siblings():
            for path, raw in siblings.values():
                path.write_text(json.dumps(raw), encoding="utf-8")

        product = {
            "schemaVersion": 1,
            "modules": [MODULE_ID, "beta", "gamma"],
            "app": {"bundleIdentifier": "com.example.product", "displayName": "Fixture Product"},
        }
        (checkout / "app.json").write_text(json.dumps(product), encoding="utf-8")
        save_siblings()
        tool(checkout, "validate_game_module.py", "--all")

        beta, gamma = siblings["beta"][1], siblings["gamma"][1]
        original_type = gamma["frontend"]["moduleType"]
        gamma["frontend"]["moduleType"] = beta["frontend"]["moduleType"]
        save_siblings()
        tool(checkout, "validate_game_module.py", MODULE_ID)
        invalid_type = tool(checkout, "validate_game_module.py", "gamma", check=False)
        assert invalid_type.returncode == 2 and "distinct frontend types and directories" in invalid_type.stderr
        gamma["frontend"]["moduleType"] = original_type

        original_swift = gamma["frontend"]["swiftModule"]
        gamma["frontend"]["swiftModule"] = beta["frontend"]["swiftModule"].lower()
        save_siblings()
        tool(checkout, "validate_game_module.py", MODULE_ID)
        invalid_swift = tool(checkout, "validate_game_module.py", "gamma", check=False)
        assert invalid_swift.returncode == 2 and "Duplicate Swift module name" in invalid_swift.stderr
        gamma["frontend"]["swiftModule"] = original_swift
        original_dir = gamma["frontend"]["sourceDirectory"]
        gamma["frontend"]["sourceDirectory"] = "../beta/frontend"
        save_siblings()
        tool(checkout, "validate_game_module.py", MODULE_ID)
        invalid_dir = tool(checkout, "validate_game_module.py", "beta", check=False)
        assert invalid_dir.returncode == 2 and "distinct frontend types and directories" in invalid_dir.stderr, invalid_dir.stderr
        gamma["frontend"]["sourceDirectory"] = original_dir

        # Malformed unselected product manifests do not break selected-module validation.
        (checkout / "Modules/broken").mkdir()
        (checkout / "Modules/broken/module.json").write_text("{", encoding="utf-8")
        product["modules"].append("broken")
        (checkout / "app.json").write_text(json.dumps(product), encoding="utf-8")
        save_siblings()
        tool(checkout, "validate_game_module.py", MODULE_ID)
        product["modules"].remove("broken")
        (checkout / "app.json").write_text(json.dumps(product), encoding="utf-8")
        shutil.rmtree(checkout / "Modules/broken")

        # Non-product sibling modules are exempt from unified frontend collision checks.
        extra = checkout / "Modules/non_product"
        shutil.copytree(checkout / "Modules/beta", extra)
        extra_raw = json.loads((extra / "module.json").read_text(encoding="utf-8"))
        extra_raw["id"] = "non_product"
        extra_raw["displayName"] = "Non Product"
        extra_raw["backend"]["adapter"] = extra_raw["backend"]["adapter"].replace("beta", "non_product")
        extra_raw["commandContract"]["metadata"] = extra_raw["commandContract"]["metadata"].replace("beta", "non_product")
        extra_raw["app"] = {"bundleIdentifier": "com.example.nonproduct", "displayName": "Diagnostic NonProduct"}
        (extra / "module.json").write_text(json.dumps(extra_raw), encoding="utf-8")
        save_siblings()
        tool(checkout, "validate_game_module.py", "gamma")
        tool(checkout, "validate_game_module.py", "non_product")
        shutil.rmtree(extra)
        tool(checkout, "validate_game_module.py", "--all")


if __name__ == "__main__":
    test_selected_identity_conflict_scope()
    test_unified_product_frontend_collision_in_diagnostic_selection()
    print("diagnostic_app_identities_ok")
