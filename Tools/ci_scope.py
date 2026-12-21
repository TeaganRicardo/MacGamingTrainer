#!/usr/bin/env python3
"""Plan CI: scoped tests for a single-module change, and App builds from build inputs."""

from __future__ import annotations

import argparse
import ast
import json
import os
from pathlib import Path
import re
import subprocess

from module_inventory import ModuleInventoryError, discover_module_ids
import test_platform

ROOT = Path(__file__).resolve().parents[1]
from manifest_contract import ManifestError, _parse_app_resources
MACOS_SINGLE_LANE_THRESHOLD_SECONDS = 600
MACOS_MAX_TEST_LANES = 2


def git(root: Path, *arguments: str) -> str:
    return subprocess.check_output(["git", "-C", root, *arguments], encoding="utf-8")


def path_owner(path: str, modules: set[str]) -> str | None:
    """A path under Modules/<id>/ belongs to that module; anything else is shared."""
    parts = path.split("/")
    if len(parts) > 2 and parts[0] == "Modules" and parts[1] in modules:
        return parts[1]
    return None


def changed_paths(base: str, root: Path) -> list[str]:
    base_sha = git(root, "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").strip()
    # Without rename detection a move lists both paths, so each end is classified.
    changes = git(root, "diff", "--no-ext-diff", "--no-renames", "--raw", "-z", base_sha, "HEAD", "--")
    fields = changes.split("\0")
    paths = []
    for metadata, path in zip(fields[::2], fields[1::2]):
        old_mode, new_mode = metadata[1:].split()[:2]
        # A changed link may redirect a packaged resource from outside its declared path.
        if "120000" in (old_mode, new_mode):
            raise ValueError(f"symbolic link changed at {path}")
        paths.append(path)
    return paths


def isolated_module(paths: list[str], modules: set[str]) -> tuple[str | None, str]:
    """Return the one module that owns every path, or None for shared, mixed or no paths."""
    owners: set[str] = set()
    for path in paths:
        owner = path_owner(path, modules)
        if owner is None:
            return None, f"shared or unknown ownership in {path}"
        owners.add(owner)
    if len(owners) != 1:
        return None, "mixed modules or an empty diff"
    return owners.pop(), ""


def _packaged_resource_sources(module_dir: Path) -> list[str] | None:
    try:
        manifest = json.loads((module_dir / "module.json").read_text(encoding="utf-8"))
        if not isinstance(manifest, dict):
            return None
        resolved_module_dir = module_dir.resolve()
        sources: list[str] = []
        for resource in _parse_app_resources(manifest):
            sources.append(resource.source)
            source_path = (module_dir / resource.source).resolve()
            if not source_path.is_file() or resolved_module_dir not in source_path.parents:
                return None
            resolved_rel = source_path.relative_to(resolved_module_dir).as_posix()
            if resolved_rel != resource.source:
                sources.append(resolved_rel)
        return sources
    except (OSError, ValueError, ManifestError):
        return None


def _may_be_packaged_resource(module_dir: Path, relative_path: str) -> bool:
    sources = _packaged_resource_sources(module_dir)
    if sources is None:
        return True
    module_path = Path(relative_path).as_posix()
    return any(module_path == source or module_path.startswith(source + "/") for source in sources)


def non_build_documentation(path: str, modules: set[str] | None = None, root: Path | None = None) -> bool:
    if path in {"README.md", "AGENTS.md"} or (path.startswith("docs/") and path.endswith(".md")):
        return True
    if not (path.startswith("Modules/") and path.endswith(".md")):
        return False
    parts = path.split("/")
    if len(parts) < 4 or parts[2] != "evidence":
        return False
    if modules is not None and parts[1] not in modules:
        return False
    if root is None:
        return True
    return not _may_be_packaged_resource(root / "Modules" / parts[1], "/".join(parts[2:]))


def build_input(path: str, modules: set[str], root: Path | None = None) -> bool:
    """Exclude ordinary tests and docs while keeping declared package inputs."""
    parts = path.split("/")
    if parts[0] == "tests":
        return False
    module = path_owner(path, modules)
    if module is not None and len(parts) > 3 and parts[2] == "tests":
        return root is not None and _may_be_packaged_resource(root / "Modules" / module, "/".join(parts[2:]))
    return not non_build_documentation(path, modules, root)


_SCOPE_ERRORS = (OSError, ValueError, subprocess.CalledProcessError, ModuleInventoryError)


def documentation_only(base: str, root: Path = ROOT) -> bool:
    """Skip only known documentation paths, never module or build inputs."""
    try:
        modules = set(discover_module_ids(root))
        paths = changed_paths(base, root)
        return bool(paths) and all(non_build_documentation(path, modules, root) for path in paths)
    except _SCOPE_ERRORS:
        return False


# Python runs these from a directory on sys.path without an import that names them.
_IMPLICITLY_LOADED = frozenset({"__init__.py", "__main__.py", "conftest.py", "sitecustomize.py", "usercustomize.py"})
_PATH_PART = re.compile(r"[A-Za-z0-9_-]+")
# tests/ as a quoted literal, or a relative path into it, in any other kind of test file.
_TESTS_PATH = re.compile(
    r"""["'](?:\.{1,2}/)*(tests(?:/[A-Za-z0-9_.-]+)*)/?["']"""
    r"|(?<![A-Za-z0-9_./-])(?:\.{1,2}/)*(tests(?:/[A-Za-z0-9_.-]+)+)"
)


def _named(term: str) -> re.Pattern[str]:
    return re.compile(rf"(?<![A-Za-z0-9_]){re.escape(term)}(?![A-Za-z0-9_])", re.IGNORECASE)


def _directory_named(directory: str) -> re.Pattern[str]:
    """A directory by its last two parts in any path spelling, unless a file inside it is named."""
    parent, name = directory.split("/")[-2:]
    return re.compile(
        rf"(?<![A-Za-z0-9_]){re.escape(parent)}[^A-Za-z0-9_\n]{{1,8}}{re.escape(name)}(?![A-Za-z0-9_]|/[A-Za-z0-9_.-])",
        re.IGNORECASE,
    )


def _head_texts(root: Path) -> dict[str, str]:
    """Every tracked text file at HEAD; a link's text is its target."""
    entries = []
    for row in git(root, "ls-tree", "-r", "-z", "--full-tree", "HEAD").split("\0"):
        if not row:
            continue
        metadata, path = row.split("\t", 1)
        _mode, kind, object_id = metadata.split()
        if kind != "blob":
            raise ValueError(f"{kind} at {path} cannot be searched")
        entries.append((path, object_id))
    output = subprocess.run(
        ["git", "-C", root, "cat-file", "--batch"],
        input="".join(f"{object_id}\n" for _path, object_id in entries).encode(),
        capture_output=True, check=True,
    ).stdout
    texts, offset = {}, 0
    for path, _object_id in entries:
        header_end = output.index(b"\n", offset)
        size = int(output[offset:header_end].split()[2])
        content = output[header_end + 1 : header_end + 1 + size]
        offset = header_end + 2 + size
        if b"\0" not in content:
            texts[path] = content.decode("utf-8", errors="replace")
    return texts


def _shared_directory(literal: str) -> str | None:
    """The tests/ directory a path literal names, or None for a file or another path."""
    path = literal.lstrip("./").rstrip("/")
    if path != "tests" and not path.startswith("tests/"):
        return None
    return None if "." in path.rsplit("/", 1)[-1] else path


def _below_named_directory(node: ast.AST) -> bool:
    """Whether a `/` path expression descends into a named directory, never with `..`."""
    if not (isinstance(node, ast.BinOp) and isinstance(node.op, ast.Div)):
        return False
    parts = []
    while isinstance(node, ast.BinOp) and isinstance(node.op, ast.Div):
        parts.append(node.right)
        node = node.left
    literals = [part.value for part in parts if isinstance(part, ast.Constant) and isinstance(part.value, str)]
    return bool(literals) and not any(".." in literal for literal in literals)


def _tests_directories(path: str, text: str) -> set[str]:
    """Directories under tests/ that test code names, other than to put them on sys.path.

    Such code may list or pass a directory and so reach any file in it. A path
    joined below another one, as in Modules/<id>/tests, is not under tests/.
    """
    if not path.endswith(".py"):
        return {
            directory for match in _TESTS_PATH.finditer(text)
            if (directory := _shared_directory(match.group(1) or match.group(2))) is not None
        }
    if "tests" not in text:
        return set()
    try:
        tree = ast.parse(text)
    except SyntaxError:
        return {"tests"}
    lines = text.splitlines()
    nested_names: dict[str, bool] = {}
    import_path_lines: set[int] = set()
    parents: dict[ast.AST, ast.AST] = {}
    for node in ast.walk(tree):
        for child in ast.iter_child_nodes(node):
            parents[child] = node
        if isinstance(node, ast.Assign):
            nested = _below_named_directory(node.value)
            for target in node.targets:
                if isinstance(target, ast.Name):
                    nested_names[target.id] = nested_names.get(target.id, True) and nested
        if isinstance(node, ast.stmt) and not hasattr(node, "body"):
            span = range(node.lineno, (node.end_lineno or node.lineno) + 1)
            if any("sys.path" in lines[line - 1] for line in span):
                import_path_lines.update(span)
    directories = set()
    for node, parent in parents.items():
        if not (isinstance(node, ast.Constant) and isinstance(node.value, str)) or node.lineno in import_path_lines:
            continue
        directory = _shared_directory(node.value)
        if directory is None:
            continue
        if isinstance(parent, ast.BinOp) and isinstance(parent.op, ast.Div) and parent.right is node:
            base = parent.left
            if _below_named_directory(base) or (isinstance(base, ast.Name) and nested_names.get(base.id, False)):
                continue
        directories.add(directory)
    return directories


def shared_test_input_scopes(paths: list[str], modules: set[str], root: Path) -> tuple[set[str] | None, str]:
    """Return the scopes whose files can reach these shared test inputs at HEAD, or None with the reason.

    A test reaches a file under tests/ by naming it, naming a directory that holds
    it, or using tests/ itself other than on sys.path. A shared file that does so
    passes the question on to its own users. Core always runs, because Core tests
    read every shared test file. A user outside tests and module folders, such as
    a workflow, a tool or a product source, means the full suite.
    """
    texts = _head_texts(root)
    test_code_directories = {
        path: _tests_directories(path, text) for path, text in texts.items() if path.startswith(("tests/", "Modules/"))
    }
    folded = {path: text.lower() for path, text in texts.items()}
    scopes, pending, seen = {"core"}, list(paths), set()
    while pending:
        path = pending.pop()
        if path in seen:
            continue
        seen.add(path)
        *directories, name = path.split("/")
        stem = name.split(".", 1)[0]
        if name in _IMPLICITLY_LOADED or name.endswith(".pth") or not all(
            _PATH_PART.fullmatch(part) for part in (*directories, stem)
        ):
            return None, f"{path} may be loaded without being named"
        # Python test code is read for the tests/ directories it uses; elsewhere any spelling counts.
        named = [(stem.lower(), _named(stem))]
        nested = [
            (directories[depth].lower(), _directory_named("/".join(directories[: depth + 1])))
            for depth in range(1, len(directories))
        ]
        for user, text in folded.items():
            # Markdown can describe a test input, but it cannot load one.
            if user == path or user.endswith(".md"):
                continue
            used = test_code_directories.get(user)
            searched = named + (nested[1:] if user.endswith(".py") and used is not None else nested)
            if not any(word in text and pattern.search(text) for word, pattern in searched) and not (
                used and any(path.startswith(directory + "/") for directory in used)
            ):
                continue
            owner = path_owner(user, modules)
            if owner is not None:
                scopes.add(owner)
            elif user.startswith("tests/"):
                parts = user.split("/")
                if not (len(parts) == 2 and parts[1].startswith("test_") and parts[1].endswith(".py")):
                    pending.append(user)
            else:
                return None, f"{user} refers to {path}"
    return scopes, ""


def classify_scopes(paths: list[str], modules: set[str], root: Path | None = None) -> tuple[list[str], str]:
    """Classify changed paths into strict CI scopes: `core`, `<module_id>`, or all scopes."""
    all_scopes = ["core", *sorted(modules)]
    if not paths:
        return all_scopes, "full suite for an empty diff"
    touched: set[str] = set()
    shared_test_inputs = []
    for path in paths:
        if non_build_documentation(path, modules, root):
            continue
        owner = path_owner(path, modules)
        if owner is not None:
            touched.add(owner)
            continue
        parts = path.split("/")
        if len(parts) == 2 and parts[0] == "tests" and parts[1].startswith("test_") and parts[1].endswith(".py"):
            touched.add("core")
            continue
        if parts[0] == "tests" and len(parts) > 1 and root is not None:
            shared_test_inputs.append(path)
            continue
        return all_scopes, f"full suite for shared or unknown ownership in {path}"
    if shared_test_inputs:
        users, unknown = shared_test_input_scopes(shared_test_inputs, modules, root)
        if users is None:
            return all_scopes, f"full suite because {unknown}"
        touched |= users
    if not touched:
        return [], "documentation-only change"
    selected = [scope for scope in all_scopes if scope in touched]
    return selected, f"isolated scopes ({', '.join(selected)})"


def _test_scope(path: str, modules: set[str]) -> str | None:
    owner = path_owner(path, modules)
    if owner is not None:
        return owner
    if path.startswith("tests/"):
        return "core"
    return None


def proposed_tests(base: str, full: list[str], root: Path = ROOT) -> tuple[list[str], str]:
    """Return strict per-scope tests or the full list for shared/uncertain changes."""
    try:
        modules = set(discover_module_ids(root))
        all_scopes = ["core", *sorted(modules)]
        scopes, reason = classify_scopes(changed_paths(base, root), modules, root)
        if scopes == all_scopes:
            return full, reason
        selected_scopes = set(scopes)
        proposed = [test for test in full if _test_scope(test, modules) in selected_scopes]
    except _SCOPE_ERRORS as error:
        return full, f"full suite because scope could not be determined ({error})"
    return proposed, reason


def artifact_plan(base: str, root: Path = ROOT, *, paths: list[str] | None = None) -> dict:
    """Decide App builds from build inputs only; single-module changes build only their diagnostic App."""
    modules = set(discover_module_ids(root))
    product = json.loads((root / "app.json").read_text(encoding="utf-8"))
    selected = product.get("modules") if isinstance(product, dict) else None
    if (
        not isinstance(selected, list) or not selected
        or any(not isinstance(module, str) or module not in modules for module in selected)
        or len(set(selected)) != len(selected)
    ):
        raise ValueError("app.json must declare unique, discoverable product modules")
    full = {"app": True, "diagnostics": selected}
    if os.environ.get("MGT_CI_FULL") == "1":
        return {**full, "reason": "full run"}
    try:
        if paths is None:
            paths = changed_paths(base, root)
        inputs = [path for path in paths if build_input(path, modules, root)]
    except _SCOPE_ERRORS as error:
        return {**full, "reason": f"build inputs could not be determined ({error})"}
    if paths and not inputs:
        return {"app": False, "diagnostics": [], "reason": "only tests or non-build documentation changed"}
    owner, reason = isolated_module(inputs, modules)
    if owner is None or owner not in selected:
        return {**full, "reason": reason or f"{owner} is not a product module"}
    return {"app": False, "diagnostics": [owner], "reason": f"build inputs only in {owner}"}


def _is_test_entrypoint(path: str, modules: set[str]) -> bool:
    parts = path.split("/")
    if len(parts) == 2 and parts[0] == "tests":
        return parts[1].startswith("test_") and parts[1].endswith(".py")
    return (
        len(parts) == 4
        and parts[0] == "Modules"
        and parts[1] in modules
        and parts[2] == "tests"
        and parts[3].startswith("test_")
        and parts[3].endswith(".py")
    )


def _git_regular_blob_text(root: Path, ref: str, path: str) -> tuple[bool, str | None]:
    row = git(root, "ls-tree", "-z", ref, "--", path).rstrip("\0")
    if not row:
        return True, None
    if "\0" in row:
        return False, None
    mode, kind, _object_id = row.split("\t", 1)[0].split()
    if kind != "blob" or mode not in {"100644", "100755"}:
        return False, None
    return True, git(root, "show", f"{ref}:{path}")


def _analyze_macos_test_paths(
    base: str, paths: list[str], modules: set[str], root: Path
) -> tuple[set[str], set[str], str | None]:
    """Identify Linux-only test entrypoints with no macOS or external consumers."""
    candidates = [
        path for path in paths
        if _is_test_entrypoint(path, modules) and not build_input(path, modules, root)
    ]
    if not candidates:
        return set(), set(), None

    base_sha = git(root, "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}").strip()
    texts = _head_texts(root)
    folded = {path: text.lower() for path, text in texts.items()}
    test_code_directories = {
        path: _tests_directories(path, text) for path, text in texts.items() if path.startswith(("tests/", "Modules/"))
    }
    platforms: dict[str, str] = {}

    def entry_platform(entry: str) -> str:
        if entry not in platforms:
            try:
                platforms[entry] = test_platform.platform_for_source(texts[entry], entry)
            except (KeyError, SyntaxError, ValueError):
                platforms[entry] = "both"
        return platforms[entry]

    excluded: set[str] = set()
    extra_scopes: set[str] = set()
    for candidate in candidates:
        linux_both_sides = True
        for ref in (base_sha, "HEAD"):
            ok, source = _git_regular_blob_text(root, ref, candidate)
            if not ok:
                linux_both_sides = False
                break
            if source is not None:
                try:
                    if test_platform.platform_for_source(source, candidate) != "linux":
                        linux_both_sides = False
                        break
                except (SyntaxError, ValueError):
                    linux_both_sides = False
                    break
        if not linux_both_sides:
            continue

        pending, seen = [candidate], set()
        candidate_excluded = True
        consumer_scopes: set[str] = set()
        while pending:
            cur = pending.pop()
            if cur in seen:
                continue
            seen.add(cur)
            *directories, name = cur.split("/")
            stem = name.split(".", 1)[0]
            if name in _IMPLICITLY_LOADED or name.endswith(".pth") or not all(
                _PATH_PART.fullmatch(part) for part in (*directories, stem)
            ):
                return set(), set(), f"{cur} may be loaded without being named"
            word = stem.lower()
            pattern = _named(stem)
            for user, text in folded.items():
                if user == cur or user.endswith(".md"):
                    continue
                used = test_code_directories.get(user)
                named_hit = word in text and pattern.search(text)
                dir_hit = (
                    cur.startswith("tests/")
                    and used is not None
                    and any(cur.startswith(directory + "/") for directory in used)
                )
                if not named_hit and not dir_hit:
                    continue
                if _is_test_entrypoint(user, modules):
                    if entry_platform(user) == "linux":
                        pending.append(user)
                    else:
                        candidate_excluded = False
                        owner = _test_scope(user, modules)
                        if owner is not None:
                            consumer_scopes.add(owner)
                elif user.startswith("tests/") or (
                    path_owner(user, modules) is not None
                    and len(user.split("/")) > 3
                    and user.split("/")[2] == "tests"
                ):
                    pending.append(user)
                else:
                    return set(), set(), f"{user} refers to {cur}"
        if candidate_excluded:
            excluded.add(candidate)
        else:
            extra_scopes |= consumer_scopes
    return excluded, extra_scopes, None


# These tools are consumed only by linux-contracts.yml, not by macOS builds.
_LINUX_ONLY_CI_INPUTS = {
    ".github/workflows/linux-contracts.yml",
    "Tools/run_linux_checks.sh",
    "Tools/python_static_checks.py",
    "Tools/python_static_requirements.txt",
}


def _macos_test_lanes(scopes: list[str], root: Path) -> list[dict]:
    active = []
    for scope in scopes:
        tests = test_platform.select_tests("macos", root, scope=scope)
        if tests:
            active.append((scope, test_platform.estimated_seconds(tests)))
    if not active:
        return []
    if len(active) == 1 or sum(seconds for _, seconds in active) <= MACOS_SINGLE_LANE_THRESHOLD_SECONDS:
        lane_scopes = [scope for scope, _ in active]
        return [{"name": "+".join(lane_scopes), "scopes": lane_scopes, "shard": "1/1"}]
    order = {scope: index for index, (scope, _) in enumerate(active)}
    loads = [0] * MACOS_MAX_TEST_LANES
    bins: list[list[str]] = [[] for _ in range(MACOS_MAX_TEST_LANES)]
    for scope, seconds in sorted(active, key=lambda item: (-item[1], item[0])):
        lightest = loads.index(min(loads))
        loads[lightest] += seconds
        bins[lightest].append(scope)
    lanes = []
    for bin_scopes in bins:
        if not bin_scopes:
            continue
        ordered = sorted(bin_scopes, key=order.__getitem__)
        lanes.append({"name": "+".join(ordered), "scopes": ordered, "shard": "1/1"})
    lanes.sort(key=lambda lane: order[lane["scopes"][0]])
    return lanes


def ci_plan(base: str, root: Path = ROOT, *, macos: bool = False) -> dict:
    """Compute the full CI plan (scopes, App builds, and macOS test lanes) for base..HEAD."""
    modules = set(discover_module_ids(root))
    if not macos:
        for module in sorted(modules):
            reference = Path("docs/reference") / module
            if (root / reference).exists():
                raise ModuleInventoryError(f"{reference}: game-specific reference belongs under Modules/{module}/")
    all_scopes = ["core", *sorted(modules)]
    full_run = os.environ.get("MGT_CI_FULL") == "1"
    paths: list[str] = []
    artifacts_paths = None
    if full_run:
        scopes, reason = all_scopes, "full run"
    else:
        try:
            changed = changed_paths(base, root)
            paths = [path for path in changed if not (
                non_build_documentation(path, modules, root)
                or (macos and (path.startswith("docs/") or path in _LINUX_ONLY_CI_INPUTS))
            )]
            excluded: set[str] = set()
            extra_scopes: set[str] = set()
            force_full_reason: str | None = None
            if macos and paths:
                excluded, extra_scopes, force_full_reason = _analyze_macos_test_paths(base, paths, modules, root)
            if force_full_reason is not None:
                artifacts_paths = paths
                scopes, reason = all_scopes, f"full suite because {force_full_reason}"
            else:
                if excluded:
                    paths = [path for path in paths if path not in excluded]
                if changed and not paths:
                    return {
                        "run": False, "scopes": [], "macos_jobs": [], "app": False, "diagnostics": [],
                        "reason": "no macOS inputs" if macos else "documentation-only change",
                    }
                artifacts_paths = paths
                scopes, reason = classify_scopes(paths, modules, root)
                if extra_scopes:
                    merged = set(scopes) | extra_scopes
                    scopes = [scope for scope in all_scopes if scope in merged]
                    reason = f"isolated scopes ({', '.join(scopes)})"
                if excluded:
                    reason += f"; excluded {len(excluded)} Linux-only test(s)"
        except _SCOPE_ERRORS as error:
            scopes, reason = all_scopes, f"full suite because scope could not be determined ({error})"
    artifacts = artifact_plan(base, root, paths=artifacts_paths)
    # Wrapper changes can affect every product selection. Verify the unified
    # and diagnostic invocations together, without requiring a full-ci upload.
    if (macos and not full_run and os.environ.get("GITHUB_EVENT_NAME") == "pull_request"
            and artifacts["app"] and "build.sh" not in paths):
        artifacts["diagnostics"] = []
    macos_jobs = _macos_test_lanes(scopes, root)
    return {
        "run": True,
        "scopes": scopes,
        "macos_jobs": macos_jobs,
        "app": artifacts["app"],
        "diagnostics": artifacts["diagnostics"],
        "reason": f"{reason}; {artifacts['reason']}",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--artifacts", action="store_true")
    mode.add_argument("--documentation-only", action="store_true")
    mode.add_argument("--plan", action="store_true")
    mode.add_argument("--macos-plan", action="store_true")
    args = parser.parse_args()
    if args.documentation_only:
        raise SystemExit(0 if documentation_only(args.base) else 1)
    if args.artifacts:
        print(json.dumps(artifact_plan(args.base)))
        return
    try:
        plan = ci_plan(args.base, macos=args.macos_plan)
    except ModuleInventoryError as error:
        parser.exit(2, f"{error}\n")
    print(json.dumps(plan))


if __name__ == "__main__":
    main()
