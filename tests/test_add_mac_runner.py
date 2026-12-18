"""The extra-runner setup script: its guards, and a full run against stubs.

It only ever runs for real on the CI Mac, with sudo, by the owner. Here it is
checked for syntax and shellcheck, argument validation and its platform and
root guards, and then run end to end on a copy whose system paths point into
a temporary directory, with stub macOS tools (launchctl, plutil, ditto,
DevToolsSecurity, dseditgroup, sudo, ...) that log every call. That covers the
runner's labels, starting by default, the token on stdin (never in argv), the
debugging grant, restarting only an idle runner, and refusing to clobber.

plutil is tests/fixtures/fake_plutil.py, which edits real XML plists and, like
plutil on the CI Mac, INSERTS when -replace names an array index. The plists
the script writes are read back with plistlib, so a ProgramArguments edit that
leaves three items fails here. The --repair path is run on such a broken
install, and launchd's "spawn failed" state must stop the script with the
launchd log and stderr.log tail.
"""
import json
import os
import plistlib
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FAKE_PLUTIL = ROOT / "tests" / "fixtures" / "fake_plutil.py"
SCRIPT = ROOT / "Tools" / "ci_runner" / "add_mac_runner.sh"
TEXT = SCRIPT.read_text(encoding="utf-8")
TOKEN = "AABF3JGZDX3P5PMEXLND6TS6FCWO6"


def clean_env(**extra):
    env = {key: value for key, value in os.environ.items() if not key.startswith("MGT_RUNNER_")}
    env.update(extra)
    return env


def run(*args, path=None, script=SCRIPT, env=None, stdin=None):
    env = env or clean_env()
    if path:
        env = {**env, "PATH": f"{path}:{env['PATH']}"}
    return subprocess.run(["bash", str(script), *args], env=env, capture_output=True, text=True,
                          input=stdin if stdin is not None else "", timeout=60)


subprocess.run(["bash", "-n", str(SCRIPT)], check=True)
if shutil.which("shellcheck"):
    subprocess.run(["shellcheck", "-S", "warning", str(SCRIPT)], check=True)

for bad in ([], ["1"], ["4"], ["live"], ["5"], ["--remove"], ["--start"], ["2", "--token", "x"], ["--remove", "1"],
            ["--start", "1"], ["--stop", "2", "--allow-debugging"], ["--remove", "2", "--no-start"], ["--no-start"],
            ["--restart-idle"], ["--repair"], ["--repair", "1"], ["--repair", "2", "--allow-debugging"],
            ["--repair", "2", "--no-start"]):
    result = run(*bad)
    assert result.returncode == 2 and "usage:" in result.stderr, (bad, result)

if os.uname().sysname != "Darwin":
    result = run("2")
    assert result.returncode == 1 and "run this on the CI Mac" in result.stderr, result

with tempfile.TemporaryDirectory(prefix="mgt-add-runner-") as temporary:
    stubs = Path(temporary)
    (stubs / "uname").write_text("#!/bin/sh\necho Darwin\n")
    (stubs / "id").write_text("#!/bin/sh\n[ \"$1\" = -u ] && echo 501 && exit 0\nexit 1\n")
    for stub in ("uname", "id"):
        (stubs / stub).chmod(0o755)
    for args, again in ((["2", "3", "2"], "add_mac_runner.sh 2 3"), (["--remove", "3"], "add_mac_runner.sh --remove 3"),
                        (["--start", "2"], "add_mac_runner.sh --start 2"), (["--stop", "2"], "add_mac_runner.sh --stop 2"),
                        (["--allow-debugging"], "add_mac_runner.sh --allow-debugging"),
                        (["2", "--allow-debugging"], "add_mac_runner.sh 2 --allow-debugging"),
                        (["--restart-idle", "1"], "add_mac_runner.sh --restart-idle 1"),
                        (["--repair", "2"], "add_mac_runner.sh --repair 2")):
        result = run(*args, path=stubs)
        assert result.returncode == 1 and "run with sudo" in result.stderr and again in result.stderr, result

# The token reaches config.sh through stdin and the runner's input variable only.
assert "--token" not in TEXT
assert "ACTIONS_RUNNER_INPUT_TOKEN" in TEXT and "read -r -s" in TEXT and '[ ! -t 0 ]' in TEXT
assert not re.search(r"echo[^\n]*\$token", TEXT), "the token must never be echoed"
# One label of its own per instance, no default labels, never the first runner's own files.
assert '--labels "$label" --no-default-labels' in TEXT and 'label="mgt-local-mac-$n"' in TEXT
for line in TEXT.splitlines():
    if re.search(r"\brm\b", line) and not line.lstrip().startswith("#"):
        assert "runner-live" not in line and "SOURCE_" not in line, line
assert '"$CI_ROOT"/runner-[2-3]) rm -rf' in TEXT
# Self-contained: it can run from a copy outside the repository.
assert not re.search(r"^\s*(source|\.)\s", TEXT, re.M) and "$(dirname" not in TEXT


# ------------------------------------------------------ an end-to-end stub Mac
STUBS = {
    "uname": "echo Darwin",
    "id": '[ "$1" = -u ] && { echo 0; exit 0; }; exit 0',
    # sudo -u USER CMD...: run CMD as ourselves.
    "sudo": """log sudo "$@"; [ "$1" = -u ] && [ "$2" = _mgtci ] || exit 9; shift 2
if [[ "${!#}" == "$FAKE_ROOT"/logs/mgt-ci-service-[23] ]]; then
  owner="$(awk -v path="${!#}" '$2 == path { owner = $1 } END { print owner }' "$FAKE_ROOT/state/owners")"
  [ "$owner" = _mgtci:_mgtci ] || exit 1
fi
exec "$@"
""",
    # Ownership is recorded, not applied: "USER:GROUP path" lines in state/owners.
    "chown": 'log chown "$@"; [ "$1" != -R ] || shift; echo "$1 $2" >> "$FAKE_ROOT/state/owners"',
    # install [-d] [-o U] [-g G] [-m M] SRC... DST
    "install": '''log install "$@"; dir=0; args=(); owner=; group=
while (($#)); do case "$1" in -d) dir=1 ;; -o) owner="$2"; shift ;; -g) group="$2"; shift ;; -m) mode="$2"; shift ;;
  *) args+=("$1") ;; esac; shift; done
if [ $dir = 1 ]; then mkdir -p "${args[@]}"; else cp "${args[0]}" "${args[1]}"; fi
chmod "$mode" "${args[@]: -1}"
if [ -n "$owner" ]; then for a in "${args[@]: -1}"; do echo "$owner:$group $a" >> "$FAKE_ROOT/state/owners"; done; fi''',
    "ditto": 'log ditto "$@"; cp -R "$1" "$2"',
    "plutil": f'log plutil "$@"; exec python3 -I {FAKE_PLUTIL} "$@"',
    "launchctl": '''log launchctl "$@"; state="$FAKE_ROOT/state"
case "$1" in
  print) job="${2#system/}"
         if [ -f "$state/print-error-$job" ]; then echo "inspection unavailable"; exit 113; fi
         grep -qx "$job" "$state/loaded" 2>/dev/null || {
           printf 'Could not find service "%s" in domain for system\\n' "$job"; exit 113;
         }
         if [ -f "$state/unknown-$job" ]; then
           printf '\\tstate = waiting\\n'
         elif [ -f "$state/stopped-$job" ]; then
           printf '\\tstate = not running\\n'
         elif [ -f "$state/spawnfail-$job" ]; then
           printf '\\tstate = spawn scheduled\\n\\tjob state = spawn failed\\n\\tlast exit code = 78: EX_CONFIG\\n'
         else
           printf '\\tstate = running\\n\\tpid = 4242\\n\\tlast exit code = (never exited)\\n'
         fi ;;
  bootstrap) [ "$2" = system ] || exit 5; job="$(basename "$3" .plist)"; echo "$job" >> "$state/loaded"
             rm -f "$state/stopped-$job"
             if [ -f "$state/post-start-print-error-$job" ]; then touch "$state/print-error-$job"; fi
             if [ ! -f "$state/forcefail-$job" ] && python3 -I "$FAKE_ROOT/bin/spawn_check.py" "$3" "$state/owners"; then
               rm -f "$state/spawnfail-$job"
             else
               touch "$state/spawnfail-$job"
             fi ;;
  bootout) grep -vx "${2#system/}" "$state/loaded" > "$state/loaded.next" || true; mv "$state/loaded.next" "$state/loaded" ;;
esac''',
    "DevToolsSecurity": '''log DevToolsSecurity "$@"; f="$FAKE_ROOT/state/devtools"
case "$1" in
  -status) if [ -f "$f" ]; then echo "Developer mode is currently enabled."; else echo "Developer mode is currently disabled."; fi ;;
  -enable) touch "$f"; echo "Developer mode is now enabled." ;;
esac''',
    "dseditgroup": '''log dseditgroup "$@"; f="$FAKE_ROOT/state/developer"
case "$2" in checkmember) [ -f "$f" ] ;; edit) [ "$3" = -a ] && touch "$f" ;; esac''',
    "dscacheutil": 'log dscacheutil "$@"',
    "pgrep": '''log pgrep "$@"
[ ! -f "$FAKE_ROOT/state/pgrep-error" ] || exit 2
if [ "$1" = -P ] && [ "$2" = 4242 ]; then echo 4243; fi
if [ "$1" = -P ] && [ "$2" = 4243 ] && [ -f "$FAKE_ROOT/state/busy" ]; then echo 4244; fi
exit 0''',
    "ps": 'case "$4" in 4243) echo /x/bin/Runner.Listener ;; 4244) echo /x/bin/Runner.Worker ;; esac',
    "sleep": "true",
    # macOS unified log: one matching line per job, as `log show --style compact` prints them.
    "log": '''log log "$@"
for n in "" .2 .3; do echo "2026-12-18 02:55:01.000 E  launchd[1]: [system/com.mgt.actions.macos$n:] Service exited with abnormal code: 78"; done''',
}
# What launchd needs to spawn a runner job: ProgramArguments exactly [shell,
# runsvc.sh] with runsvc.sh present, and a log folder the job's user owns
# (launchd opens StandardOutPath/StandardErrorPath as that user).
SPAWN_CHECK = """
import os, plistlib, stat, sys
plist = plistlib.load(open(sys.argv[1], "rb"))
args = plist.get("ProgramArguments", [])
owners = {}
for line in open(sys.argv[2]) if os.path.exists(sys.argv[2]) else []:
    owner, path = line.rstrip("\\n").split(" ", 1)
    owners[os.path.normpath(path)] = owner
user = plist["UserName"]
logs = os.path.dirname(plist["StandardOutPath"])
ok = (len(args) == 2 and os.path.isfile(args[1]) and owners.get(os.path.normpath(logs)) == f"{user}:{user}"
      and stat.S_IMODE(os.stat(logs).st_mode) == 0o700
      and all(stat.S_IMODE(os.stat(plist[key]).st_mode) == 0o600
              for key in ("StandardOutPath", "StandardErrorPath")))
sys.exit(0 if ok else 78)
"""
LOG_FN = 'log() { printf "%s\\n" "$*" >> "$FAKE_ROOT/calls.log"; }\n'


def source_plist(base: Path) -> dict:
    """The first runner's LaunchDaemon, as installed on the CI Mac."""
    live = f"{base}/ci/runner-live"
    return {
        "Label": "com.mgt.actions.macos",
        "ProgramArguments": ["/bin/bash", f"{live}/runsvc.sh"],
        "UserName": "_mgtci",
        "GroupName": "_mgtci",
        "WorkingDirectory": live,
        "EnvironmentVariables": {"HOME": f"{base}/ci", "TMPDIR": f"{live}/tmp", "LANG": "en_US.UTF-8"},
        "StandardOutPath": f"{base}/logs/mgt-ci-service/stdout.log",
        "StandardErrorPath": f"{base}/logs/mgt-ci-service/stderr.log",
        "RunAtLoad": True,
        "KeepAlive": True,
        "SessionCreate": True,
        "Umask": 18,
    }


def expected_plist(base: Path, n: int) -> dict:
    """What runner N's LaunchDaemon must be: the first one with only its own label and paths."""
    plist = source_plist(base)
    runner = f"{base}/ci/runner-{n}"
    logs = f"{base}/logs/mgt-ci-service-{n}"
    plist.update(Label=f"com.mgt.actions.macos.{n}", ProgramArguments=["/bin/bash", f"{runner}/runsvc.sh"],
                 WorkingDirectory=runner, StandardOutPath=f"{logs}/stdout.log", StandardErrorPath=f"{logs}/stderr.log")
    plist["EnvironmentVariables"] = {**plist["EnvironmentVariables"], "TMPDIR": f"{runner}/tmp"}
    return plist


def read_plist(path: Path) -> dict:
    with open(path, "rb") as handle:
        return plistlib.load(handle)


def fake_mac(base: Path) -> tuple[Path, dict]:
    """A copy of the script whose system paths live under `base`, plus stub tools."""
    stubs = base / "bin"
    stubs.mkdir()
    for name, body in STUBS.items():
        (stubs / name).write_text("#!/bin/bash\n" + LOG_FN + body + "\n")
        (stubs / name).chmod(0o755)
    (stubs / "spawn_check.py").write_text(SPAWN_CHECK)
    (base / "state").mkdir()
    live = base / "ci" / "runner-live"
    for sub in ("bin", "externals", "_work", "_diag", "bin.2.320.0", "externals.2.320.0"):
        (live / sub).mkdir(parents=True)
    (live / "bin" / "Runner.Listener").write_text("#!/bin/sh\n")
    (live / "bin" / "Runner.Listener").chmod(0o755)
    for name in (".runner", ".credentials", ".credentials_rsaparams", ".path", ".env", "run.sh", "runsvc.sh", "x.log"):
        (live / name).write_text(name + "\n")
    # The runner's config.sh: records its arguments and environment, and registers.
    (live / "config.sh").write_text(
        "#!/bin/bash\nprintf '%s\\n' \"$*\" >> \"$FAKE_ROOT/config.args\"\n"
        "printf 'token=%s home=%s cwd=%s\\n' \"$ACTIONS_RUNNER_INPUT_TOKEN\" \"$HOME\" \"$PWD\" >> \"$FAKE_ROOT/config.env\"\n"
        "if [ \"$1\" = remove ]; then rm -f .runner; else echo '{}' > .runner; fi\n")
    (live / "config.sh").chmod(0o755)
    (base / "daemons").mkdir()
    (base / "daemons" / "com.mgt.actions.macos.plist").write_bytes(plistlib.dumps(source_plist(base)))
    (base / "logs" / "mgt-ci-service").mkdir(parents=True)
    (base / "state" / "loaded").write_text("com.mgt.actions.macos\n")
    text = TEXT
    for old, new in (('CI_ROOT="/private/var/mgt-ci"', f'CI_ROOT="{base}/ci"'),
                     ("/Library/LaunchDaemons", f"{base}/daemons"),
                     ("/private/var/log/mgt-ci-service", f"{base}/logs/mgt-ci-service"),
                     ("/tmp/mgt-runner-plist.XXXXXX", f"{base}/plist.XXXXXX")):
        assert old in text, old
        text = text.replace(old, new)
    script = base / "add_mac_runner.sh"
    script.write_text(text)
    return script, clean_env(FAKE_ROOT=str(base), PATH=f"{stubs}:{os.environ['PATH']}")


def calls(base: Path) -> list[str]:
    log = base / "calls.log"
    return log.read_text().splitlines() if log.exists() else []


def reset(base: Path) -> None:
    (base / "calls.log").unlink(missing_ok=True)


with tempfile.TemporaryDirectory(prefix="mgt-fake-mac-") as temporary:
    base = Path(temporary)
    script, env = fake_mac(base)
    ci = base / "ci"

    # No token at all (empty stdin) or junk: nothing changes.
    result = run("2", script=script, env=env, stdin="")
    assert result.returncode == 1 and "empty registration token" in result.stderr, result
    result = run("2", script=script, env=env, stdin='{"message": "Bad credentials"}\n')
    assert result.returncode == 1 and "not a runner token" in result.stderr, result
    assert not (ci / "runner-2").exists() and not (ci / "locks").exists() and not (base / "config.args").exists()

    # Add runner 2 with the token piped in, granting debugging: registered with
    # one label of its own and no defaults, started, and the token only in env.
    result = run("2", "--allow-debugging", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 0, result
    assert (base / "config.args").read_text().splitlines() == [
        "--unattended --url https://github.com/TeaganRicardo/MacGamingTrainer --name mgt-mac-ci-2 "
        "--labels mgt-local-mac-2 --no-default-labels --work _work"]
    assert (base / "config.env").read_text() == f"token={TOKEN} home={ci} cwd={ci}/runner-2\n"
    log = calls(base)
    assert not any(TOKEN in line for line in log), "the token must never be an argument"
    assert TOKEN not in result.stdout + result.stderr
    # Copied binaries without credentials, work, logs or self-update backups; the first runner's .path/.env.
    copied = sorted(p.name for p in (ci / "runner-2").iterdir())
    assert copied == sorted([".env", ".path", ".runner", "bin", "config.sh", "externals", "run.sh", "runsvc.sh",
                             "tmp"]), copied
    assert (ci / "runner-2" / ".path").read_text() == ".path\n"
    assert (ci / "locks").is_dir()
    # Debugging granted before the new daemon starts, and it starts by default.
    member = "dseditgroup -o edit -a _mgtci -t user _developer"
    start = log.index("launchctl bootstrap system " + str(base / "daemons" / "com.mgt.actions.macos.2.plist"))
    assert log.index("DevToolsSecurity -enable") < log.index(member) < start
    assert log.index("launchctl disable system/com.mgt.actions.macos.2") < log.index(
        "launchctl enable system/com.mgt.actions.macos.2") < start
    assert "plutil -replace Label -string com.mgt.actions.macos.2" in "\n".join(log)
    # The LaunchDaemon is the first one with only its label, paths and TMPDIR changed:
    # exactly two ProgramArguments (plutil's insert-at-index made it three once).
    assert read_plist(base / "daemons" / "com.mgt.actions.macos.2.plist") == expected_plist(base, 2)
    assert not any(line.startswith("plutil -replace ProgramArguments.") for line in log), log
    # Its log folder and files belong to the runner user, so launchd can spawn it.
    logs2 = base / "logs" / "mgt-ci-service-2"
    assert f"install -d -o _mgtci -g _mgtci -m 0700 {logs2}" in log, log
    assert stat.S_IMODE(logs2.stat().st_mode) == 0o700
    assert any(line.startswith("sudo -u _mgtci /bin/bash -c") for line in log), log
    for name in ("stdout.log", "stderr.log"):
        assert stat.S_IMODE((logs2 / name).stat().st_mode) == 0o600
        assert not any(line.startswith("chown ") and str(logs2 / name) in line for line in log), log
    assert not (base / "state" / "spawnfail-com.mgt.actions.macos.2").exists()
    assert "state = running" in result.stdout, result.stdout
    assert "Undo: sudo dseditgroup -o edit -d _mgtci -t user _developer" in result.stdout
    assert "Undo: sudo DevToolsSecurity -disable" in result.stdout
    assert "MGT_LOCAL_RUNNER_2_ID" in result.stdout and "--restart-idle 1" in result.stdout
    # Never touches the first runner: no restart, no bootout, its files unchanged.
    assert not any(line.startswith(("launchctl kickstart", "launchctl bootout")) for line in log), log
    assert (ci / "runner-live" / ".runner").read_text() == ".runner\n"

    # Refuses to clobber: the same slot again changes nothing.
    reset(base)
    result = run("2", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 1 and "already registered" in result.stderr, result
    assert "--repair 2" in result.stderr and "--remove 2" in result.stderr, result
    assert all(line.startswith(("launchctl print", "plutil -extract")) for line in calls(base)), calls(base)
    # One taken slot stops the whole run before any change (3 is free, 2 is not).
    result = run("3", "2", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 1 and not (ci / "runner-3").exists(), result

    # Granting again is a no-op that says so.
    reset(base)
    result = run("--allow-debugging", script=script, env=env)
    assert result.returncode == 0, result
    assert "already on; unchanged" in result.stdout and "already in _developer" in result.stdout
    assert "DevToolsSecurity -enable" not in calls(base) and member not in calls(base)

    # --no-start installs it disabled and not loaded.
    reset(base)
    result = run("3", "--no-start", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 0, result
    assert not any(line.startswith("launchctl bootstrap") for line in calls(base))
    assert "Start it with:" in result.stdout
    assert "com.mgt.actions.macos.3" not in (base / "state" / "loaded").read_text()

    # Restart only an idle runner: busy (a Runner.Worker under its process tree) is left alone.
    (base / "state" / "busy").touch()
    reset(base)
    result = run("--restart-idle", "1", script=script, env=env)
    assert result.returncode == 0 and "running a job" in result.stdout, result
    assert not any(line.startswith("launchctl kickstart") for line in calls(base))
    (base / "state" / "busy").unlink()
    reset(base)
    result = run("--restart-idle", "1", script=script, env=env)
    assert result.returncode == 0 and "Restarted mgt-mac-ci" in result.stdout, result
    assert "launchctl kickstart -k system/com.mgt.actions.macos" in calls(base)
    result = run("--restart-idle", "3", script=script, env=env)
    assert result.returncode == 0 and "not running" in result.stdout, result

    # --repair on runner 3 as the CI Mac had runner 2: the old plist edit left three
    # ProgramArguments, the log folder belongs to root, and the job crash-loops.
    plist3 = base / "daemons" / "com.mgt.actions.macos.3.plist"
    logs3 = base / "logs" / "mgt-ci-service-3"
    broken = expected_plist(base, 3)
    broken["ProgramArguments"] = ["/bin/bash", f"{ci}/runner-3/runsvc.sh", f"{ci}/runner-live/runsvc.sh"]
    plist3.write_bytes(plistlib.dumps(broken))
    with open(base / "state" / "owners", "a") as owners:
        owners.write(f"root:wheel {logs3}\nroot:wheel {logs3}/stderr.log\n")
    (logs3 / "stderr.log").write_text("earlier runner output\n")
    (base / "state" / "loaded").write_text((base / "state" / "loaded").read_text() + "com.mgt.actions.macos.3\n")
    (base / "state" / "spawnfail-com.mgt.actions.macos.3").touch()
    registrations = (base / "config.args").read_text()
    reset(base)
    result = run("--repair", "3", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 0, result
    log = calls(base)
    assert read_plist(plist3) == expected_plist(base, 3)
    assert log.index("launchctl bootout system/com.mgt.actions.macos.3") < log.index(
        "launchctl enable system/com.mgt.actions.macos.3") < log.index(f"launchctl bootstrap system {plist3}")
    assert not any(line.startswith("chown ") for line in log), log
    archive, = logs3.parent.glob("mgt-ci-service-3.previous.*")
    assert stat.S_IMODE(archive.stat().st_mode) == 0o700
    assert (archive / "logs" / "stderr.log").read_text() == "earlier runner output\n"
    assert not (base / "state" / "spawnfail-com.mgt.actions.macos.3").exists()
    # No registration, no token read, the old log kept.
    assert (base / "config.args").read_text() == registrations
    assert TOKEN not in result.stdout + result.stderr
    assert (logs3 / "stderr.log").read_text() == ""
    (logs3 / "stderr.log").write_text("current runner output\n")
    # Repeating it is harmless.
    result = run("--repair", "3", script=script, env=env)
    assert result.returncode == 0 and read_plist(plist3) == expected_plist(base, 3), result
    # If the job still cannot spawn, the launchd log and stderr.log are shown and it fails.
    (base / "state" / "forcefail-com.mgt.actions.macos.3").touch()
    result = run("--repair", "3", script=script, env=env)
    assert result.returncode == 1 and "launchd could not start mgt-mac-ci-3" in result.stderr, result
    assert "[system/com.mgt.actions.macos.3:] Service exited with abnormal code: 78" in result.stderr
    assert "macos.2:]" not in result.stderr and "current runner output" in result.stderr
    assert "job state = spawn failed" in result.stdout and "--repair 3" in result.stderr
    assert any(line.startswith("log show --last 10m --style compact") for line in calls(base))
    (base / "state" / "forcefail-com.mgt.actions.macos.3").unlink()
    assert run("--repair", "3", script=script, env=env).returncode == 0
    # A runner in the middle of a job is left alone; an unregistered slot is not repaired.
    (base / "state" / "busy").touch()
    reset(base)
    result = run("--repair", "3", script=script, env=env)
    assert result.returncode == 1 and "running a job" in result.stderr, result
    assert not any(line.startswith("launchctl bootout") for line in calls(base))
    (base / "state" / "busy").unlink()
    (base / "state" / "pgrep-error").touch()
    reset(base)
    result = run("--repair", "3", script=script, env=env)
    assert result.returncode == 1 and "its state is unknown" in result.stderr, result
    assert not any(line.startswith("launchctl bootout") for line in calls(base))
    (base / "state" / "pgrep-error").unlink()
    for marker, error in (("unknown", "no confirmed stopped or spawn-failed state"),
                          ("print-error", "cannot inspect")):
        flag = base / "state" / f"{marker}-com.mgt.actions.macos.3"
        flag.touch()
        reset(base)
        result = run("--repair", "3", script=script, env=env)
        assert result.returncode == 1 and error in result.stderr, result
        assert not any(line.startswith(("launchctl bootout", "launchctl enable", "install ")) for line in calls(base))
        flag.unlink()
    (base / "state" / "stopped-com.mgt.actions.macos.3").touch()
    assert run("--repair", "3", script=script, env=env).returncode == 0
    assert run("--stop", "3", script=script, env=env).returncode == 0
    flag = base / "state" / "post-start-print-error-com.mgt.actions.macos.3"
    flag.touch()
    result = run("--start", "3", script=script, env=env)
    assert result.returncode == 1 and "cannot verify that" in result.stderr and "Started" not in result.stdout, result
    flag.unlink()
    (base / "state" / "print-error-com.mgt.actions.macos.3").unlink()
    (base / "state" / "unknown-com.mgt.actions.macos.3").touch()
    result = run("--start", "3", script=script, env=env)
    assert result.returncode == 1 and "did not report a running process" in result.stderr
    assert "Started" not in result.stdout, result
    (base / "state" / "unknown-com.mgt.actions.macos.3").unlink()
    # Repair never follows a runner-created log link, and preserves the old names.
    untouched = base / "unrelated.txt"
    untouched.write_text("outside logs\n")
    stderr_log = logs3 / "stderr.log"
    stderr_log.unlink()
    stderr_log.symlink_to(untouched)
    assert run("--repair", "3", script=script, env=env).returncode == 0
    assert untouched.read_text() == "outside logs\n" and not stderr_log.is_symlink()
    assert sum((previous / "logs" / "stderr.log").is_symlink()
               for previous in logs3.parent.glob("mgt-ci-service-3.previous.*")) == 1
    (ci / "runner-3" / ".runner").rename(ci / "runner-3" / ".runner.kept")
    result = run("--repair", "3", script=script, env=env)
    assert result.returncode == 1 and "not registered" in result.stderr, result
    (ci / "runner-3" / ".runner.kept").rename(ci / "runner-3" / ".runner")

    # Stop, start and remove; remove unregisters with a piped removal token.
    assert run("--stop", "2", script=script, env=env).returncode == 0
    assert "com.mgt.actions.macos.2" not in (base / "state" / "loaded").read_text()
    assert run("--start", "2", script=script, env=env).returncode == 0
    reset(base)
    result = run("--remove", "2", "3", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 0, result
    assert (base / "config.args").read_text().splitlines()[-2:] == ["remove", "remove"]
    assert not (ci / "runner-2").exists() and not (ci / "runner-3").exists()
    assert (ci / "runner-live" / "config.sh").exists() and (base / "daemons" / "com.mgt.actions.macos.plist").exists()
    assert not any(TOKEN in line for line in calls(base))
    assert "gh variable delete MGT_LOCAL_RUNNER_2_ID" in result.stdout

# When bin and externals are links into versioned folders, those folders are copied too.
with tempfile.TemporaryDirectory(prefix="mgt-fake-mac-") as temporary:
    base = Path(temporary)
    script, env = fake_mac(base)
    live = base / "ci" / "runner-live"
    for name in ("bin", "externals"):
        shutil.rmtree(live / name)
        (live / name).symlink_to(f"{name}.2.320.0")
    (live / "bin.2.320.0" / "Runner.Listener").write_text("#!/bin/sh\n")
    (live / "bin.2.320.0" / "Runner.Listener").chmod(0o755)
    result = run("2", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 0, result
    copied = base / "ci" / "runner-2"
    assert (copied / "bin.2.320.0").is_dir() and (copied / "bin" / "Runner.Listener").exists()
    # A copy without the listener stops before registering.
    (live / "bin.2.320.0" / "Runner.Listener").unlink()
    (live / "bin.2.320.0" / "Runner.Listener").write_text("x")
    result = run("3", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 1 and "Runner.Listener is missing" in result.stderr and "--remove 3" in result.stderr, result
    assert (base / "config.args").read_text().count("--name") == 1

# The fake plutil inserts at an array index on -replace, as plutil did on the CI
# Mac, so the old `-replace ProgramArguments.1` edit would fail the checks above.
with tempfile.TemporaryDirectory(prefix="mgt-fake-plutil-") as temporary:
    base = Path(temporary)
    path = base / "x.plist"
    path.write_bytes(plistlib.dumps(source_plist(base)))
    plutil = ["python3", "-I", str(FAKE_PLUTIL)]
    subprocess.run([*plutil, "-replace", "ProgramArguments.1", "-string", "/new/runsvc.sh", str(path)], check=True)
    assert read_plist(path)["ProgramArguments"] == [
        "/bin/bash", "/new/runsvc.sh", f"{base}/ci/runner-live/runsvc.sh"], read_plist(path)
    subprocess.run([*plutil, "-replace", "ProgramArguments", "-json", '["/bin/bash","/new/runsvc.sh"]', str(path)],
                   check=True)
    out = subprocess.run([*plutil, "-extract", "ProgramArguments", "json", "-o", "-", str(path)],
                         check=True, capture_output=True, text=True).stdout
    assert out.strip() == '["\\/bin\\/bash","\\/new\\/runsvc.sh"]' and json.loads(out) == ["/bin/bash", "/new/runsvc.sh"]
    missing = subprocess.run([*plutil, "-extract", "ProgramArguments.2", "raw", "-o", "-", str(path)],
                             capture_output=True, text=True)
    assert missing.returncode == 1, missing

# A new runner that launchd cannot spawn stops the add with the launchd log, and says how to repair.
with tempfile.TemporaryDirectory(prefix="mgt-fake-mac-") as temporary:
    base = Path(temporary)
    script, env = fake_mac(base)
    (base / "state" / "forcefail-com.mgt.actions.macos.2").touch()
    result = run("2", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 1 and "launchd could not start mgt-mac-ci-2" in result.stderr, result
    assert "[system/com.mgt.actions.macos.2:] Service exited with abnormal code: 78" in result.stderr, result
    assert "--repair 2" in result.stderr and "stopped part way" not in result.stderr, result
    # An unexpected first-runner layout is refused before anything changes.
    weird = source_plist(base)
    weird["ProgramArguments"].append("--extra")
    (base / "daemons" / "com.mgt.actions.macos.plist").write_bytes(plistlib.dumps(weird))
    result = run("3", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 1 and "more than two ProgramArguments" in result.stderr, result
    assert not (base / "ci" / "runner-3").exists()
    result = run("--repair", "2", script=script, env=env)
    assert result.returncode == 1 and "more than two ProgramArguments" in result.stderr, result

print("add_mac_runner_ok")
