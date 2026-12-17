"""A shared test helper or fixture runs Core and only the module scopes whose files can reach it."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from ci_scope import ci_plan  # noqa: E402

ALL = ["core", "alpha", "beta"]
MAC = 'MGT_PLATFORM = "macos"\n'
HEADER = "from pathlib import Path\nimport sys\nROOT = Path(__file__).resolve().parents[3]\n"


def check(root: Path) -> None:
    def git(*args: str) -> str:
        return subprocess.check_output(["git", "-C", root, *args], text=True).strip()

    def write(path: str, text: str) -> None:
        output = root / path
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(text)

    def commit() -> str:
        git("add", "-A")
        git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
        return git("rev-parse", "HEAD")

    def plan_after(*changes: tuple[str, str], setup: tuple[tuple[str, str], ...] = (), full: str = "0") -> dict:
        """Plan a commit of these edits on the base, after committing any setup there first."""
        git("checkout", "-q", "--detach", base)
        for path, text in setup:
            write(path, text)
        start = commit() if setup else base
        for path, text in changes:
            write(path, text)
        commit()
        with patch.dict(os.environ, {"MGT_CI_FULL": full}):
            return ci_plan(start, root)

    git("init", "-q")
    write("Modules/alpha/module.json", json.dumps({"id": "alpha"}))
    write("Modules/beta/module.json", json.dumps({"id": "beta"}))
    write("app.json", json.dumps({"modules": ["alpha", "beta"]}))
    write("tests/test_core.py", MAC + "from core_helper import value\n")
    write("tests/core_helper.py", "value = 1\n")
    write("tests/alpha_helper.py", "from indirect import value\n")
    write("tests/indirect.py", "value = 1\n")
    write("tests/fixtures/kit/Thing.swift", "struct Thing {}\n")
    write("tests/fixtures/kit/Other.swift", "struct Other {}\n")
    # sys.path entries for tests/ do not reach a file by themselves.
    write("Modules/alpha/tests/test_alpha.py", MAC + HEADER + 'sys.path.insert(0, str(ROOT / "tests"))\n'
          "from alpha_helper import value\n")
    write("Modules/beta/tests/test_beta.py", MAC + HEADER + 'sys.path[:0] = [\n    str(ROOT / "tests"),\n]\n'
          'SOURCES = [ROOT / "tests/fixtures/kit/Thing.swift"]\n'
          'OWN = ROOT / "Modules" / "beta" / "tests"\n')
    write("docs/guide.md", "tests/core_helper.py and alpha_helper are documented here.\n")
    base = commit()

    def scopes(*changes: tuple[str, str], setup: tuple[tuple[str, str], ...] = ()) -> list[str]:
        plan = plan_after(*changes, setup=setup)
        assert [job["scope"] for job in plan["macos_jobs"]] == plan["scopes"], plan
        assert not plan["app"] and not plan["diagnostics"], plan
        return plan["scopes"]

    # A helper only Core uses runs only Core; markdown that names it is not a user.
    assert scopes(("tests/core_helper.py", "value = 2\n")) == ["core"]
    # A helper a module test imports runs that module with Core, also through another helper.
    assert scopes(("tests/alpha_helper.py", "from indirect import value as other\n")) == ["core", "alpha"]
    assert scopes(("tests/indirect.py", "value = 2\n")) == ["core", "alpha"]
    # A fixture named by path runs the module that names it; a sibling it does not name does not.
    assert scopes(("tests/fixtures/kit/Thing.swift", "struct Thing { let x = 1 }\n")) == ["core", "beta"]
    assert scopes(("tests/fixtures/kit/Other.swift", "struct Other { let x = 1 }\n")) == ["core"]
    # A new helper no test names yet runs only Core.
    assert scopes(("tests/fixtures/new_case.py", "value = 1\n")) == ["core"]

    # A directory a module test names reaches every file in it, in any spelling.
    other = ("tests/fixtures/kit/Other.swift", "struct Other { let x = 1 }\n")
    helper = ("tests/core_helper.py", "value = 2\n")
    for listing, change in (
        ('KIT = ROOT / "tests/fixtures/kit"\n', other),
        ('KIT = ROOT / "tests" / "fixtures" / "kit"\n', other),
        ('HELPERS = (ROOT / "tests").glob("*.py")\n', helper),
        ('HELPERS = sorted(Path(__file__).resolve().parents[3].joinpath("tests").iterdir())\n', helper),
        ('subprocess.run(["probe", str(ROOT / "tests")])\n', helper),
    ):
        beta = (("Modules/beta/tests/test_beta.py", MAC + HEADER + listing),)
        assert scopes(change, setup=beta) == ["core", "beta"], listing

    # Anything that cannot be traced to test code runs every scope.
    unresolved = {
        "a workflow names it": ((".github/workflows/ci.yml", "run: python3 tests/core_helper.py\n"), helper),
        "a tool names it": (("Tools/runner.py", "import core_helper\n"), helper),
        "an unknown module folder names it": (("Modules/future/tests/test_future.py", "import core_helper\n"), helper),
        "Python loads it unnamed": ((), ("tests/conftest.py", "value = 1\n")),
        "it has no name to search for": ((), ("tests/fixtures/.marker", "x\n")),
    }
    for case, (setup, change) in unresolved.items():
        plan = plan_after(change, setup=(setup,) if setup else ())
        assert plan["scopes"] == ALL and len(plan["macos_jobs"]) == 3, (case, plan)
        assert "full suite because" in plan["reason"], (case, plan)

    # main pushes and full-ci keep every scope.
    plan = plan_after(("tests/core_helper.py", "value = 2\n"), full="1")
    assert plan["scopes"] == ALL and plan["reason"].startswith("full run"), plan


with tempfile.TemporaryDirectory(prefix="mgt-ci-shared-inputs-") as temporary:
    check(Path(temporary))
print("ci_scope_shared_inputs_ok")
