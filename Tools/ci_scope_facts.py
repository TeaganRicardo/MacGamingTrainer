#!/usr/bin/env python3
"""Python-source facts for the native CI router, not a routing-policy entry point."""

import json
from pathlib import Path
import sys

from ci_scope import (
    _SCOPE_ERRORS,
    _analyze_macos_test_paths,
    _is_test_entrypoint,
    path_owner,
    shared_test_input_scopes,
)


def source_facts(request):
    root = Path(request["root"])
    modules, paths = set(request["modules"]), request["paths"]
    result = {"excluded": [], "extraScopes": []}
    try:
        excluded, extras, uncertainty = (
            _analyze_macos_test_paths(request["base"], paths, modules, root)
            if request["macos"] and paths else (set(), set(), None)
        )
        result.update(excluded=sorted(excluded), extraScopes=sorted(extras), macosUncertainty=uncertainty)
        remaining = [path for path in paths if path not in excluded]
        if not uncertainty and all(path_owner(path, modules) is not None or path.startswith("tests/") for path in remaining):
            shared = [path for path in remaining if path.startswith("tests/") and not _is_test_entrypoint(path, modules)]
            if shared:
                users, reason = shared_test_input_scopes(shared, modules, root)
                result.update(sharedScopes=sorted(users) if users is not None else None,
                              sharedUncertainty=reason if users is None else None)
    except _SCOPE_ERRORS as error:
        result["scopeError"] = str(error)
    return result


if __name__ == "__main__":
    print(json.dumps(source_facts(json.load(sys.stdin))))
