"""Read Build 2's workflow files as text and run their pieces against fakes.

Shared by tests/test_build2_local_*.py. No PyYAML: the CI test lanes do not
install it, so steps, block scalars and job conditions are read from the text.
"""

from __future__ import annotations

import atexit
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github/workflows/build2-macos.yml"
WORKER = ROOT / ".github/workflows/macos-local-tests.yml"
REPO = "TeaganRicardo/MacGamingTrainer"
OWNER_ID = 38710244

if not shutil.which("jq"):
    raise SystemExit("jq required")


def step_script(path: Path, step_name: str) -> str:
    """Return the literal `run: |` block of the named step."""
    lines = path.read_text(encoding="utf-8").splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() in (f"- name: {step_name}", f"name: {step_name}"))
    run = next(i for i in range(start + 1, len(lines)) if lines[i].strip() == "run: |")
    indent = len(lines[run]) - len(lines[run].lstrip()) + 2
    body = []
    for line in lines[run + 1:]:
        if line.strip() and len(line) - len(line.lstrip()) < indent:
            break
        body.append(line[indent:])
    return "\n".join(body).rstrip("\n") + "\n"


def block_scalar(path: Path, key: str, after: str | None = None) -> str:
    """Return the `key: |` block scalar, the first one after the line `after` if given."""
    lines = path.read_text(encoding="utf-8").splitlines()
    begin = 0 if after is None else next(i for i, line in enumerate(lines) if line.strip() == after)
    at = next(i for i in range(begin, len(lines)) if lines[i].strip() == f"{key}: |")
    indent = len(lines[at]) - len(lines[at].lstrip()) + 2
    body = []
    for line in lines[at + 1:]:
        if line.strip() and len(line) - len(line.lstrip()) < indent:
            break
        body.append(line[indent:])
    return "\n".join(body).rstrip("\n") + "\n"


def python_heredoc(script: str) -> str:
    """The Python program between `python3 -I - <<'PY'` and `PY` in a step script."""
    lines = script.splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == "python3 -I - <<'PY'")
    end = next(i for i in range(start + 1, len(lines)) if lines[i] == "PY")
    return "\n".join(lines[start + 1:end]) + "\n"


def job_block(path: Path, job: str) -> str:
    text = path.read_text(encoding="utf-8")
    start = text.index(f"\n  {job}:\n")
    end = re.search(r"\n  [a-z_0-9]+:\n", text[start + 1:])
    return text[start:start + 1 + end.start()] if end else text[start:]


def job_if(path: Path, job: str) -> str:
    """The job-level `if:` expression of `job`, without its ${{ }} wrapper."""
    lines = path.read_text(encoding="utf-8").splitlines()
    start = lines.index(f"  {job}:")
    at = next(i for i in range(start + 1, len(lines)) if lines[i].startswith("    if:"))
    body = [lines[at].split("if:", 1)[1].strip()]
    if body[0] in (">-", ">", "|"):
        body = []
        for line in lines[at + 1:]:
            if line.strip() and len(line) - len(line.lstrip()) <= 4:
                break
            body.append(line.strip())
    text = " ".join(body).strip()
    if text.startswith("${{"):
        text = text[3:].rsplit("}}", 1)[0]
    return text


# ----------------------------------------------------------- GitHub expressions
class V:
    """A GitHub expression value with loose `==`."""

    def __init__(self, value: object):
        self.value = value

    def __bool__(self) -> bool:
        return self.value not in (None, "", 0, False)

    @staticmethod
    def _number(value: object) -> float:
        if value is None:
            return 0.0
        if isinstance(value, (bool, int, float)):
            return float(value)
        try:
            return float(value) if str(value).strip() else 0.0
        except ValueError:
            return float("nan")

    def __eq__(self, other: object) -> bool:  # type: ignore[override]
        a, b = self.value, other.value  # type: ignore[attr-defined]
        if isinstance(a, str) and isinstance(b, str):
            return a.lower() == b.lower()
        if type(a) is type(b):
            return a == b
        return self._number(a) == self._number(b)

    def __ne__(self, other: object) -> bool:  # type: ignore[override]
        return not self.__eq__(other)


TOKEN = re.compile(r"\s+|&&|\|\||==|!=|!|\(|\)|,|'(?:[^']|'')*'|-?\d+(?:\.\d+)?|[A-Za-z_][A-Za-z0-9_\-]*(?:\.[A-Za-z0-9_\-*]+)*")


def evaluate(expression: str, context: dict, *, cancelled: bool = False) -> bool:
    """Evaluate the subset of GitHub expressions that Build 2's job conditions use."""

    def lookup(path: str) -> object:
        value: object = context
        for part in path.split("."):
            if part == "*":
                value = list(value) if isinstance(value, list) else []
            elif isinstance(value, list):
                value = [item.get(part) if isinstance(item, dict) else None for item in value]
            else:
                value = value.get(part) if isinstance(value, dict) else None
        return value

    def contains(haystack: V, needle: V) -> V:
        if isinstance(haystack.value, list):
            return V(any(V(item) == needle for item in haystack.value))
        return V(str(needle.value).lower() in str(haystack.value or "").lower())

    functions = {"cancelled": lambda: V(cancelled), "always": lambda: V(True),
                 "success": lambda: V(True), "contains": contains}
    python, pos, tokens = [], 0, []
    while pos < len(expression):
        match = TOKEN.match(expression, pos)
        assert match and match.end() > pos, expression[pos:]
        tokens.append(match.group())
        pos = match.end()
    tokens = [t for t in tokens if t.strip()]
    for i, token in enumerate(tokens):
        if token == "&&":
            python.append(" and ")
        elif token == "||":
            python.append(" or ")
        elif token == "!":
            python.append(" not ")
        elif token in ("==", "!=", "(", ")", ","):
            python.append(f" {token} ")
        elif token.startswith("'"):
            python.append(f"V({token[1:-1].replace(chr(39) * 2, chr(39))!r})")
        elif re.fullmatch(r"-?\d+(?:\.\d+)?", token):
            python.append(f"V({token})")
        elif i + 1 < len(tokens) and tokens[i + 1] == "(":
            assert token in functions, token
            python.append(f"F[{token!r}]")
        else:
            python.append(f"V(L({token!r}))")
    return bool(eval("".join(python), {"V": V, "L": lookup, "F": functions}))


# ------------------------------------------------------------- jq and fake curl
def jq(program: str, *args: str, data: object = None, null_input: bool = False) -> subprocess.CompletedProcess[str]:
    command = ["jq", "-c", *(["-n"] if null_input else []), *args, program]
    return subprocess.run(command, input=None if null_input else json.dumps(data), text=True, capture_output=True)


TOOLS = Path(tempfile.mkdtemp(prefix="mgt-build2-test-"))
atexit.register(shutil.rmtree, TOOLS, ignore_errors=True)

# A fake `curl` answers GitHub API calls from fixtures and logs each call.
# FAKE_GH maps "<path>" (GET) or "<METHOD> <path>" to an answer, or a list of
# phases of such maps: the phase advances with each read of a key listed in
# FAKE_GH_ADVANCE. A missing answer fails like `curl --fail`.
FAKE_CURL = """#!{python} -I
import json, os, sys
args = sys.argv[1:]
url = next(arg for arg in reversed(args) if arg.startswith("http"))
method = args[args.index("-X") + 1] if "-X" in args else "GET"
data = args[args.index("--data") + 1] if "--data" in args else None
log_path = os.environ["FAKE_GH_LOG"]
with open(log_path, "a") as log:
    log.write(json.dumps({{"method": method, "url": url, "data": data}}) + "\\n")
prefix = os.environ["GITHUB_API_URL"] + "/repos/" + os.environ["GITHUB_REPOSITORY"] + "/"
path = url[len(prefix):] if url.startswith(prefix) else None
fixtures = json.loads(os.environ["FAKE_GH"])
if isinstance(fixtures, list):
    advance = set(json.loads(os.environ.get("FAKE_GH_ADVANCE", "[]")))
    with open(log_path) as log:
        reads = sum(1 for line in log if (json.loads(line)["url"][len(prefix):] in advance))
    fixtures = fixtures[min(max(reads - 1, 0), len(fixtures) - 1)]
key = path if method == "GET" else f"{{method}} {{path}}"
answer = fixtures.get(key) if path is not None else None
if answer is None:
    sys.exit(22)
if isinstance(answer, dict) and set(answer) == {{"raw"}}:
    sys.stdout.write(answer["raw"])
elif "--output" in args:
    out = args[args.index("--output") + 1]
    if out != "/dev/null":
        with open(out, "w") as handle:
            handle.write(json.dumps(answer.get("body")))
    sys.stdout.write(str(answer.get("status", 200)))
else:
    sys.stdout.write(json.dumps(answer))
"""
(TOOLS / "curl").write_text(FAKE_CURL.format(python=sys.executable), encoding="utf-8")
(TOOLS / "curl").chmod(stat.S_IRWXU)


def run_step(script: str, env: dict, fixtures: object, *, timeout: float = 60,
             advance: list[str] | None = None) -> tuple[bool, str, list[dict], str]:
    """Run a bash step with the fake curl; return (ok, GITHUB_OUTPUT, call log, stdout+stderr)."""
    work = Path(tempfile.mkdtemp(prefix="mgt-step-", dir=TOOLS))
    (work / "out").write_text("", encoding="utf-8")
    (work / "temp").mkdir()
    full = {**os.environ, "PATH": f"{TOOLS}{os.pathsep}{os.environ['PATH']}",
            "GITHUB_API_URL": "https://api.example.test", "GITHUB_SERVER_URL": "https://github.example.test",
            "GITHUB_REPOSITORY": REPO, "GITHUB_OUTPUT": str(work / "out"),
            "GITHUB_STEP_SUMMARY": str(work / "summary"), "GITHUB_ENV": str(work / "env"),
            "RUNNER_TEMP": str(work / "temp"), "FAKE_GH": json.dumps(fixtures),
            "FAKE_GH_ADVANCE": json.dumps(advance or []), "FAKE_GH_LOG": str(work / "log"),
            "GH_TOKEN": "token", **env}
    result = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script],
                            env=full, text=True, capture_output=True, timeout=timeout)
    log_file = work / "log"
    log = [json.loads(line) for line in log_file.read_text(encoding="utf-8").splitlines()] if log_file.exists() else []
    return result.returncode == 0, (work / "out").read_text(encoding="utf-8"), log, result.stdout + result.stderr


def outputs(text: str) -> dict[str, str]:
    """GITHUB_OUTPUT lines as a dict; a later line wins, as on GitHub."""
    return dict(line.split("=", 1) for line in text.splitlines() if "=" in line)


# ------------------------------------------------------- fake GitHub git server
class FakeGitHub:
    """Just enough of GitHub's git refs, commits and runs API to race claims for real.

    Ref creation is atomic under a lock, as on GitHub. Hooks inject faults:
    `on_request(method, path)` may return (status, body) to answer instead.
    """

    def __init__(self, merge_sha: str):
        self.lock = threading.Lock()
        self.refs: dict[str, str] = {}
        self.commits: dict[str, dict[str, Any]] = {merge_sha: {"sha": merge_sha, "tree": {"sha": "e" * 40}, "message": "merge"}}
        self.runs: dict[str, dict[str, Any]] = {}
        self.calls: list[tuple[str, str]] = []
        self.on_request: Callable[[str, str], tuple[int, object] | None] | None = None
        self.after_ref_create: Callable[[str], tuple[int, object] | None] | None = None
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args: object) -> None:
                pass

            def _answer(self, status: int, body: object) -> None:
                data = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def _handle(self, method: str) -> None:
                prefix = f"/repos/{REPO}/"
                assert self.headers.get("Authorization") == "Bearer secret-token", self.headers.get("Authorization")
                path = self.path[len(prefix):] if self.path.startswith(prefix) else self.path
                length = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(length)) if length else None
                with fake.lock:
                    fake.calls.append((method, path))
                hook = fake.on_request(method, path) if fake.on_request else None
                if hook is not None:
                    self._answer(*hook)
                    return
                self._answer(*fake.route(method, path, body))

            def do_GET(self) -> None:
                self._handle("GET")

            def do_POST(self) -> None:
                self._handle("POST")

            def do_DELETE(self) -> None:
                self._handle("DELETE")

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def route(self, method: str, path: str, body: Any) -> tuple[int, object]:
        with self.lock:
            if method == "POST" and path == "git/commits":
                if not isinstance(body, dict) or body.get("tree") not in {c["tree"]["sha"] for c in self.commits.values()}:
                    return 422, {"message": "Tree SHA does not exist"}
                sha = hashlib.sha1(f"{body['message']}{len(self.commits)}".encode()).hexdigest()
                self.commits[sha] = {"sha": sha, "tree": {"sha": body["tree"]}, "message": body["message"]}
                return 201, {"sha": sha}
            if method == "GET" and path.startswith("git/commits/"):
                commit = self.commits.get(path.split("/", 2)[2])
                return (200, commit) if commit else (404, {"message": "Not Found"})
            if method == "POST" and path == "git/refs":
                ref, sha = body["ref"], body["sha"]
                if not ref.startswith("refs/") or ref.count("/") < 2 or sha not in self.commits:
                    return 422, {"message": "Invalid request"}
                if ref in self.refs:
                    return 422, {"message": "Reference already exists"}
                self.refs[ref] = sha
                created = (201, {"ref": ref, "object": {"sha": sha}})
            elif method == "GET" and path.startswith("git/ref/"):
                ref = "refs/" + path[len("git/ref/"):]
                return (200, {"ref": ref, "object": {"sha": self.refs[ref], "type": "commit"}}) if ref in self.refs \
                    else (404, {"message": "Not Found"})
            elif method == "GET" and path.startswith("git/matching-refs/"):
                prefix = "refs/" + path[len("git/matching-refs/"):]
                return 200, [{"ref": r, "object": {"sha": s}} for r, s in sorted(self.refs.items()) if r.startswith(prefix)]
            elif method == "DELETE" and path.startswith("git/refs/"):
                ref = "refs/" + path[len("git/refs/"):]
                return (204, None) if self.refs.pop(ref, None) else (422, {"message": "Reference does not exist"})
            elif method == "GET" and path.startswith("actions/runs/"):
                run = self.runs.get(path)
                return (200, run) if run else (404, {"message": "Not Found"})
            else:
                return 404, {"message": f"Not Found: {method} {path}"}
        if self.after_ref_create is not None:
            injected = self.after_ref_create(body["ref"])
            if injected is not None:
                return injected
        return created


def no_proxy_env() -> dict[str, str]:
    """Environment for code that talks to the local fake server."""
    env = {key: value for key, value in os.environ.items() if key.lower() not in ("http_proxy", "https_proxy", "all_proxy")}
    env["NO_PROXY"] = env["no_proxy"] = "127.0.0.1,localhost"
    return env


# ------------------------------------------------- the window lock, as data
WINDOW_LOCK_CALL = "window_lock=(python3 Tools/ci_runner/window_lock.py run)"


def contents(text: str) -> dict:
    """A contents API answer for a file, base64 wrapped at 60 columns as GitHub does."""
    import base64
    encoded = base64.b64encode(text.encode()).decode()
    return {"type": "file", "encoding": "base64", "content": "\n".join(encoded[i:i + 60] for i in range(0, len(encoded), 60))}


def window_lock_fixtures(sha: str, *, lock: bool = True, wired: bool = True) -> dict:
    """The merge commit's window lock files for the contents API (absent: no answer, like a 404)."""
    fixtures: dict = {}
    if lock:
        fixtures[f"contents/Tools/ci_runner/window_lock.py?ref={sha}"] = contents(
            "import fcntl\n\ndef hold(fd):\n    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)\n")
    fixtures[f"contents/Tools/run_macos_checks.sh?ref={sha}"] = contents(
        "#!/bin/bash\nwindow_lock=()\n" + (f"  {WINDOW_LOCK_CALL}\n" if wired else "") + "python3 \"$test\"\n")
    return fixtures
