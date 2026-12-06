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


if __name__ == "__main__":
    test_selected_identity_conflict_scope()
    print("diagnostic_app_identities_ok")
