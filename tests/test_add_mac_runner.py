"""The extra-runner setup script: its guards, and a full run against stubs.

It only ever runs for real on the CI Mac, with sudo, by the owner. Here it is
checked for syntax and shellcheck, argument validation and its platform and
root guards, and then run end to end on a copy whose system paths point into
a temporary directory, with stub macOS tools (launchctl, plutil, ditto,
DevToolsSecurity, dseditgroup, sudo, ...) that log every call. That covers the
runner's labels, starting by default, the token on stdin (never in argv), the
debugging grant, restarting only an idle runner, and refusing to clobber.
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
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
            ["--restart-idle"]):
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
                        (["--restart-idle", "1"], "add_mac_runner.sh --restart-idle 1")):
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
    "sudo": 'log sudo "$@"; [ "$1" = -u ] || exit 9; shift 2; exec "$@"',
    "chown": 'log chown "$@"',
    "stat": 'case "$2" in %Su|%Sg) echo root ;; %Lp) echo 755 ;; esac',
    # install [-d] [-o U] [-g G] [-m M] SRC... DST
    "install": '''log install "$@"; dir=0; args=()
while (($#)); do case "$1" in -d) dir=1 ;; -o|-g|-m) shift ;; *) args+=("$1") ;; esac; shift; done
if [ $dir = 1 ]; then mkdir -p "${args[@]}"; else cp "${args[0]}" "${args[1]}"; fi''',
    "ditto": 'log ditto "$@"; cp -R "$1" "$2"',
    "plutil": '''log plutil "$@"
if [ "$1" = -extract ]; then case "$2" in
  ProgramArguments.1) echo "$FAKE_ROOT/ci/runner-live/runsvc.sh" ;; UserName) echo _mgtci ;; esac; fi''',
    "launchctl": '''log launchctl "$@"; state="$FAKE_ROOT/state"
case "$1" in
  print) grep -qx "${2#system/}" "$state/loaded" 2>/dev/null || exit 113
         printf '\\tstate = running\\n\\tpid = 4242\\n' ;;
  bootstrap) basename "$2" .plist >> "$state/loaded" ;;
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
if [ "$1" = -P ] && [ "$2" = 4242 ]; then echo 4243; fi
if [ "$1" = -P ] && [ "$2" = 4243 ] && [ -f "$FAKE_ROOT/state/busy" ]; then echo 4244; fi
exit 0''',
    "ps": 'case "$4" in 4243) echo /x/bin/Runner.Listener ;; 4244) echo /x/bin/Runner.Worker ;; esac',
    "sleep": "true",
}
LOG_FN = 'log() { printf "%s\\n" "$*" >> "$FAKE_ROOT/calls.log"; }\n'


def fake_mac(base: Path) -> tuple[Path, dict]:
    """A copy of the script whose system paths live under `base`, plus stub tools."""
    stubs = base / "bin"
    stubs.mkdir()
    for name, body in STUBS.items():
        (stubs / name).write_text("#!/bin/bash\n" + LOG_FN + body + "\n")
        (stubs / name).chmod(0o755)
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
    (base / "daemons" / "com.mgt.actions.macos.plist").write_text("<plist/>\n")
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
    assert "Undo: sudo dseditgroup -o edit -d _mgtci -t user _developer" in result.stdout
    assert "Undo: sudo DevToolsSecurity -disable" in result.stdout
    assert "MGT_LOCAL_RUNNER_2_ID" in result.stdout and "--restart-idle 1" in result.stdout
    # Never touches the first runner: no restart, no bootout, its files unchanged.
    assert not any(line.startswith(("launchctl kickstart", "launchctl bootout")) for line in log), log
    assert (ci / "runner-live" / ".runner").read_text() == ".runner\n"

    # Refuses to clobber: the same slot again changes nothing.
    reset(base)
    result = run("2", script=script, env=env, stdin=TOKEN + "\n")
    assert result.returncode == 1 and "already exists" in result.stderr and "--remove 2" in result.stderr, result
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

print("add_mac_runner_ok")
