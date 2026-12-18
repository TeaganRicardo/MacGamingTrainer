#!/bin/bash
# Add (or remove) an extra GitHub Actions runner instance on the CI Mac.
#
# The Mac already runs mgt-mac-ci from /private/var/mgt-ci/runner-live as the
# LaunchDaemon com.mgt.actions.macos (user _mgtci), label mgt-local-xcode-27-3.
# This script registers mgt-mac-ci-N (N = 2 or 3) with exactly ONE label of its
# own, mgt-local-mac-N, and no default labels (no self-hosted, macOS or ARM64),
# in its own directory /private/var/mgt-ci/runner-N, with its own LaunchDaemon
# com.mgt.actions.macos.N copied from the existing plist, so the user, group,
# umask, HOME and session settings stay identical. Only paths, the label and
# TMPDIR differ. The runner binaries are copied from runner-live, so every
# instance runs the same runner version; credentials and work folders are not
# copied.
#
# The new instance is started at once and idles safely: only Build 2's race
# (macos-local-tests.yml on main) ever targets an mgt-local-mac-N label, and it
# does so only once the repository variable MGT_LOCAL_RUNNER_N_ID holds this
# runner's id and the code under test has the window lock
# (Tools/ci_runner/window_lock.py) that keeps two instances from opening
# windows at once. No other workflow targets these labels.
#
# The owner runs it with sudo on the Mac. It is self-contained (it reads no
# other repository file), so it also runs from a copy, for example in /tmp:
#
#   sudo bash add_mac_runner.sh 2                    # add and start mgt-mac-ci-2
#   sudo bash add_mac_runner.sh 2 --allow-debugging  # same, and let _mgtci use LLDB
#   sudo bash add_mac_runner.sh --stop 2             # stop it (also across reboots)
#   sudo bash add_mac_runner.sh --start 2            # start it again
#   sudo bash add_mac_runner.sh --remove 2           # unregister and delete it
#   sudo bash add_mac_runner.sh --restart-idle 1     # restart mgt-mac-ci only if no job runs
#
# The registration token (Settings > Actions > Runners > New self-hosted
# runner, or `gh api -X POST repos/OWNER/REPO/actions/runners/registration-token
# --jq .token`; valid one hour, usable for several runners) is read from
# MGT_RUNNER_TOKEN if set, else from standard input when that is not a terminal
# (one line: `gh ... --jq .token | sudo bash add_mac_runner.sh 2`), else from a
# hidden prompt. It is never a command-line argument, is passed to config.sh on
# stdin -> its environment, and is never written to disk. --remove reads a
# removal token the same way; leave it empty to delete the runner on GitHub by
# hand instead.
#
# The script refuses to touch runner-live, com.mgt.actions.macos itself, or
# any directory or plist that already exists, and prints undo steps.
set -euo pipefail

REPO="TeaganRicardo/MacGamingTrainer"
REPO_URL="https://github.com/$REPO"
RUNNER_USER="_mgtci"
DEBUG_GROUP="_developer"
CI_ROOT="/private/var/mgt-ci"
SOURCE_DIR="$CI_ROOT/runner-live"
SOURCE_JOB="com.mgt.actions.macos"
SOURCE_PLIST="/Library/LaunchDaemons/$SOURCE_JOB.plist"
SOURCE_LOG_DIR="/private/var/log/mgt-ci-service"
LOCK_DIR="$CI_ROOT/locks"
SELF="${BASH_SOURCE[0]:-add_mac_runner.sh}"

usage() {
  cat >&2 <<EOF
usage: sudo bash $SELF N [N...] [--allow-debugging] [--no-start]
                                           add mgt-mac-ci-N (N = 2 or 3) and start it
       sudo bash $SELF --allow-debugging   only let $RUNNER_USER debug its own processes
       sudo bash $SELF --start N [N...]    start added instances, now and after reboots
       sudo bash $SELF --stop N [N...]     stop them, now and after reboots
       sudo bash $SELF --remove N [N...]   remove mgt-mac-ci-N
       sudo bash $SELF --restart-idle N... restart runner N (1 = mgt-mac-ci) only if it runs no job
EOF
  exit 2
}

die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "==> $*"; }

mode=add
allow_debugging=false
start_added=true
indices=()
while (($#)); do
  case "$1" in
    --remove) mode=remove ;;
    --start) mode=start ;;
    --stop) mode=stop ;;
    --restart-idle) mode=restart-idle ;;
    --allow-debugging) allow_debugging=true ;;
    --no-start) start_added=false ;;
    -h|--help) usage ;;
    [1-3]) indices+=("$1") ;;
    *) echo "ERROR: unknown argument or runner number '$1' (use 2 or 3)" >&2; usage ;;
  esac
  shift
done
if [ "$mode" = add ] && ((${#indices[@]} == 0)) && [ "$allow_debugging" = true ] && [ "$start_added" = true ]; then
  mode=debugging
fi
((${#indices[@]})) || [ "$mode" = debugging ] || usage
if [ "$mode" != add ] && [ "$mode" != debugging ] && { [ "$allow_debugging" = true ] || [ "$start_added" = false ]; }; then
  echo "ERROR: --allow-debugging and --no-start go with adding runners" >&2
  usage
fi
# macOS ships bash 3.2, where "${a[@]}" of an empty array trips set -u: every
# loop below runs only with at least one index (or not at all).
# Runner 1 (mgt-mac-ci) may only be restarted; everything else is about 2 and 3.
for n in ${indices[@]+"${indices[@]}"}; do
  if [ "$n" = 1 ] && [ "$mode" != restart-idle ]; then
    echo "ERROR: runner 1 is mgt-mac-ci itself; this script only adds 2 or 3 (or --restart-idle 1)" >&2
    usage
  fi
done
# De-duplicate while keeping order.
unique=()
for n in ${indices[@]+"${indices[@]}"}; do
  case " ${unique[*]-} " in *" $n "*) ;; *) unique+=("$n") ;; esac
done
indices=(${unique[@]+"${unique[@]}"})

[ "$(uname -s)" = Darwin ] || die "run this on the CI Mac (macOS), not $(uname -s)"
case "$mode" in
  add) again="${indices[*]-}"; [ "$allow_debugging" = false ] || again="$again --allow-debugging" ;;
  debugging) again="--allow-debugging" ;;
  *) again="--$mode ${indices[*]-}" ;;
esac
[ "$(id -u)" -eq 0 ] || die "run with sudo: sudo bash $SELF $again"
id "$RUNNER_USER" >/dev/null 2>&1 || die "user $RUNNER_USER does not exist; the first runner is not set up as expected"

paths_for() {
  local n="$1"
  if [ "$n" = 1 ]; then
    name="mgt-mac-ci" label="mgt-local-xcode-27-3" job="$SOURCE_JOB" dir="$SOURCE_DIR"
    plist="$SOURCE_PLIST" logs="$SOURCE_LOG_DIR"
    return
  fi
  name="mgt-mac-ci-$n"
  label="mgt-local-mac-$n"
  job="$SOURCE_JOB.$n"
  dir="$CI_ROOT/runner-$n"
  plist="/Library/LaunchDaemons/$job.plist"
  logs="$SOURCE_LOG_DIR-$n"
}

loaded() { launchctl print "system/$1" >/dev/null 2>&1; }

# Sets $token: from the named variable, else one line of a non-terminal stdin,
# else a hidden prompt on the terminal. Never echoed, never on disk.
read_token() {
  local prompt="$1" variable="$2"
  token=""
  if [ -n "${!variable:-}" ]; then
    token="${!variable}"
  elif [ ! -t 0 ]; then
    IFS= read -r token || true
  else
    [ -r /dev/tty ] || die "no terminal for the token prompt; export $variable or pipe the token in"
    IFS= read -r -s -p "$prompt" token < /dev/tty
    echo
  fi
  token="${token%$'\r'}"
  if [ -n "$token" ] && [[ ! "$token" =~ ^[A-Za-z0-9_-]{20,255}$ ]]; then
    token=""
    die "that is not a runner token (expected 20 or more letters and digits); nothing was changed"
  fi
}

# Runs ./config.sh as the runner user in $dir with the token on stdin, so it
# never appears in argv (ps) or shell history; printf is a shell builtin. The
# Actions runner reads ACTIONS_RUNNER_INPUT_<NAME> environment variables as its
# --<name> inputs. HOME and TMPDIR match the LaunchDaemon's.
config_as_runner() {
  printf '%s\n' "$token" | sudo -u "$RUNNER_USER" /bin/bash -c '
    umask 077
    cd "$1" || exit 1
    export HOME="$2" TMPDIR="$3"
    shift 3
    IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN || exit 1
    export ACTIONS_RUNNER_INPUT_TOKEN
    exec ./config.sh "$@" < /dev/null
  ' _ "$dir" "$CI_ROOT" "$dir/tmp" "$@"
}

print_undo() {
  echo
  echo "Undo for ${1}: sudo bash $SELF --remove ${1#mgt-mac-ci-}"
}

# The Hades II tests run LLDB on their own fixture processes. A LaunchDaemon
# job has no login session in which to ask for permission ("non-interactive
# debug session, cannot get permission to debug processes"): developer mode
# must be on and the runner user in the _developer group (DevToolsSecurity(8)).
# Both changes are machine-wide and idempotent; each is printed with its undo.
# A runner gets the group when its daemon (re)starts.
grant_debugging() {
  say "Letting $RUNNER_USER debug its own processes (LLDB in the Hades II tests)"
  if grep -qi 'currently enabled' <<< "$(DevToolsSecurity -status 2>&1 || true)"; then
    echo "Developer mode (DevToolsSecurity) was already on; unchanged."
  else
    DevToolsSecurity -enable
    echo "Turned developer mode on. Undo: sudo DevToolsSecurity -disable"
  fi
  if dseditgroup -o checkmember -m "$RUNNER_USER" "$DEBUG_GROUP" >/dev/null 2>&1; then
    echo "$RUNNER_USER was already in $DEBUG_GROUP; unchanged."
  else
    dseditgroup -o edit -a "$RUNNER_USER" -t user "$DEBUG_GROUP"
    echo "Added $RUNNER_USER to $DEBUG_GROUP. Undo: sudo dseditgroup -o edit -d $RUNNER_USER -t user $DEBUG_GROUP"
  fi
  dscacheutil -flushcache || true
  dseditgroup -o checkmember -m "$RUNNER_USER" "$DEBUG_GROUP" >/dev/null 2>&1 ||
    die "$RUNNER_USER is still not in $DEBUG_GROUP"
}

# True when a Runner.Worker (a job) runs under the process tree of launchd
# job $1. Unknown (no pid) counts as busy.
runs_a_job() {
  local root queue next=0 pid child
  root="$(launchctl print "system/$1" 2>/dev/null | awk '/^[[:space:]]*pid = [0-9]+/ {print $3; exit}' || true)"
  [[ "$root" =~ ^[0-9]+$ ]] || return 0
  queue=("$root")
  while [ "$next" -lt "${#queue[@]}" ]; do
    pid="${queue[$next]}"
    next=$((next + 1))
    for child in $(pgrep -P "$pid" 2>/dev/null || true); do
      case "$(ps -o comm= -p "$child" 2>/dev/null || true)" in *Runner.Worker*) return 0 ;; esac
      queue+=("$child")
    done
  done
  return 1
}

# Restart a runner daemon so it picks up new group membership, but only while
# it runs no job: a busy runner is left alone (run this again later). A job
# assigned in the second between the check and the restart can still be lost;
# GitHub then fails or re-queues it.
restart_idle_one() {
  paths_for "$1"
  [ -f "$plist" ] || die "$plist not found"
  if ! loaded "$job"; then
    echo "$name is not running; it picks up changes when started."
    return
  fi
  if runs_a_job "$job"; then
    echo "$name is running a job (or its state is unknown); left alone. Run again later: sudo bash $SELF --restart-idle $1"
    return
  fi
  launchctl kickstart -k "system/$job"
  echo "Restarted $name ($job)."
}

add_one() {
  local n="$1"
  paths_for "$n"
  say "Adding $name ($job) in $dir"
  # Refuse to clobber anything, before changing anything.
  [ ! -e "$dir" ] && [ ! -L "$dir" ] || die "$dir already exists; remove it first: sudo bash $SELF --remove $n"
  [ ! -e "$plist" ] || die "$plist already exists; remove it first: sudo bash $SELF --remove $n"
  [ ! -e "$logs" ] || die "$logs already exists; remove it first: sudo bash $SELF --remove $n"
  ! loaded "$job" || die "launchd job $job is already loaded; remove it first: sudo bash $SELF --remove $n"

  # From here on a failure leaves a partial install: say how to undo it.
  partial="$name"

  say "Copying runner binaries from $SOURCE_DIR (no credentials, work, log or update folders)"
  install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0700 "$dir" "$dir/tmp"
  local entry base backups=skip
  # bin.<version> and externals.<version> are self-update backups, skipped
  # only while bin and externals are real folders (not links to them).
  if [ -L "$SOURCE_DIR/bin" ] || [ -L "$SOURCE_DIR/externals" ]; then backups=copy; fi
  while IFS= read -r -d '' entry; do
    base="${entry##*/}"
    case "$base" in
      .*|_work|_diag|_update|tmp|*.log) continue ;;
      bin.*|externals.*) [ "$backups" = copy ] || continue ;;
    esac
    ditto "$entry" "$dir/$base"
  done < <(find "$SOURCE_DIR" -mindepth 1 -maxdepth 1 -print0)
  chown -R "$RUNNER_USER:$RUNNER_USER" "$dir"
  for leftover in .runner .credentials .credentials_rsaparams; do
    [ ! -e "$dir/$leftover" ] || die "unexpected $leftover copied into $dir"
  done
  [ -x "$dir/config.sh" ] && [ -f "$dir/runsvc.sh" ] || die "$dir is missing config.sh or runsvc.sh after the copy"
  [ -d "$dir/bin" ] && [ -d "$dir/externals" ] || die "$dir is missing the runner's bin or externals folder after the copy"
  if [ -e "$SOURCE_DIR/bin/Runner.Listener" ]; then
    [ -x "$dir/bin/Runner.Listener" ] || die "$dir/bin/Runner.Listener is missing after the copy"
  fi

  say "Registering $name with the single label $label (no default labels)"
  config_as_runner \
    --unattended --url "$REPO_URL" --name "$name" --labels "$label" --no-default-labels --work _work
  [ -f "$dir/.runner" ] || die "config.sh did not register $name"
  # config.sh records the PATH and locale of its own (sudo) environment; use the
  # first runner's instead so jobs see the same tools on every instance.
  for file in .path .env; do
    if [ -f "$SOURCE_DIR/$file" ]; then
      install -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0600 "$SOURCE_DIR/$file" "$dir/$file"
    fi
  done

  say "Writing $plist from $SOURCE_PLIST"
  local staged
  staged="$(mktemp /tmp/mgt-runner-plist.XXXXXX)"
  cp "$SOURCE_PLIST" "$staged"
  plutil -replace Label -string "$job" "$staged"
  plutil -replace ProgramArguments.1 -string "$dir/runsvc.sh" "$staged"
  plutil -replace WorkingDirectory -string "$dir" "$staged"
  plutil -replace EnvironmentVariables.TMPDIR -string "$dir/tmp" "$staged"
  plutil -replace StandardOutPath -string "$logs/stdout.log" "$staged"
  plutil -replace StandardErrorPath -string "$logs/stderr.log" "$staged"
  plutil -lint "$staged" >/dev/null
  install -o root -g wheel -m 0644 "$staged" "$plist"
  rm -f "$staged"

  # Mirror the first runner's log folder owner and mode.
  install -d -o "$(stat -f %Su "$SOURCE_LOG_DIR")" -g "$(stat -f %Sg "$SOURCE_LOG_DIR")" \
    -m "$(stat -f %Lp "$SOURCE_LOG_DIR")" "$logs"

  # Installed disabled; start_one (unless --no-start) enables and loads it.
  launchctl disable "system/$job"
  partial=
  echo "Added $name; its launchd job: $job; logs: $logs; runner diagnostics: $dir/_diag"
  print_undo "$name"
}

start_one() {
  paths_for "$1"
  [ -f "$plist" ] && [ -f "$dir/.runner" ] || die "$name is not installed; add it first: sudo bash $SELF $1"
  launchctl enable "system/$job"
  if ! loaded "$job"; then
    launchctl bootstrap system "$plist"
  fi
  sleep 3
  launchctl print "system/$job" | grep -E '^[[:space:]]*(state|pid) =' || true
  echo "Started $name. Stop it with: sudo bash $SELF --stop $1"
}

stop_one() {
  paths_for "$1"
  [ -f "$plist" ] || die "$plist not found"
  if loaded "$job"; then
    launchctl bootout "system/$job"
  fi
  launchctl disable "system/$job"
  echo "Stopped $name; it stays stopped after reboots. Start it with: sudo bash $SELF --start $1"
}

remove_one() {
  local n="$1"
  paths_for "$n"
  say "Removing $name ($job)"
  if loaded "$job"; then
    launchctl bootout "system/$job" || die "could not stop $job"
  fi
  if [ -L "$dir" ]; then
    die "$dir is a symlink; not following it. Remove it by hand after checking where it points."
  fi
  if [ -f "$dir/.runner" ]; then
    if [ -n "$token" ]; then
      config_as_runner remove ||
        echo "WARNING: config.sh remove failed; delete $name in Settings > Actions > Runners." >&2
    else
      echo "Skipped unregistering; delete $name in Settings > Actions > Runners."
    fi
  fi
  rm -f "$plist"
  launchctl enable "system/$job" 2>/dev/null || true
  # Only these exact, validated paths; never runner-live or the first plist.
  case "$dir" in "$CI_ROOT"/runner-[2-3]) rm -rf -- "$dir" ;; *) die "refusing to delete $dir" ;; esac
  case "$logs" in /private/var/log/mgt-ci-service-[2-3]) rm -rf -- "$logs" ;; *) die "refusing to delete $logs" ;; esac
  echo "Removed $name locally. Also clear its variable: gh variable delete MGT_LOCAL_RUNNER_${n}_ID -R $REPO"
}

partial=
token=""
on_exit() {
  local status=$?
  if [ "$status" -ne 0 ] && [ -n "$partial" ]; then
    echo "ERROR: adding $partial stopped part way." >&2
    print_undo "$partial" >&2
  fi
}
trap on_exit EXIT

case "$mode" in
  add)
    [ -f "$SOURCE_PLIST" ] || die "$SOURCE_PLIST is missing; set up the first runner first"
    [ "$(plutil -extract ProgramArguments.1 raw -o - "$SOURCE_PLIST")" = "$SOURCE_DIR/runsvc.sh" ] ||
      die "$SOURCE_PLIST does not start $SOURCE_DIR/runsvc.sh; not copying an unexpected layout"
    [ "$(plutil -extract UserName raw -o - "$SOURCE_PLIST")" = "$RUNNER_USER" ] ||
      die "$SOURCE_PLIST does not run as $RUNNER_USER"
    [ -x "$SOURCE_DIR/config.sh" ] || die "$SOURCE_DIR/config.sh not found"
    [ -d "$SOURCE_LOG_DIR" ] || die "$SOURCE_LOG_DIR not found"
    # Check every requested slot is free before registering any.
    for n in "${indices[@]}"; do
      paths_for "$n"
      for existing in "$dir" "$plist" "$logs"; do
        [ ! -e "$existing" ] && [ ! -L "$existing" ] || die "$existing already exists; remove it first: sudo bash $SELF --remove $n"
      done
      ! loaded "$job" || die "launchd job $job is already loaded; remove it first: sudo bash $SELF --remove $n"
    done
    read_token "Registration token (hidden): " MGT_RUNNER_TOKEN
    [ -n "$token" ] || die "empty registration token; nothing was changed"
    # Shared by all instances for the window lock (Tools/ci_runner/window_lock.py).
    if [ ! -d "$LOCK_DIR" ]; then
      install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0700 "$LOCK_DIR"
    fi
    # Before any new daemon starts, so that it starts with the group.
    [ "$allow_debugging" = false ] || grant_debugging
    for n in "${indices[@]}"; do add_one "$n"; done
    token=""
    if [ "$start_added" = true ]; then
      for n in "${indices[@]}"; do start_one "$n"; done
    fi
    echo
    echo "Next:"
    for n in "${indices[@]}"; do
      paths_for "$n"
      echo "  - Settings > Actions > Runners shows $name with only the label $label. Give Build 2 its id"
      echo "    (as yourself, not root):"
      echo "      gh variable set MGT_LOCAL_RUNNER_${n}_ID -R $REPO --body \"\$(gh api repos/$REPO/actions/runners --jq '.runners[] | select(.name == \"$name\") | .id')\""
    done
    echo "  It takes work only once main's Build 2 race and window lock accept it (docs/development/local-macos-ci.md)."
    [ "$start_added" = true ] || echo "  Start it with: sudo bash $SELF --start ${indices[*]}"
    if [ "$allow_debugging" = true ]; then
      echo "  mgt-mac-ci gets the debugging group at its next restart; when it runs no job: sudo bash $SELF --restart-idle 1"
    fi
    echo "To undo: sudo bash $SELF --remove ${indices[*]}"
    ;;
  debugging)
    grant_debugging
    echo "Running runners get the group at their next restart, e.g. when idle: sudo bash $SELF --restart-idle 1"
    ;;
  start) for n in "${indices[@]}"; do start_one "$n"; done ;;
  stop) for n in "${indices[@]}"; do stop_one "$n"; done ;;
  restart-idle) for n in "${indices[@]}"; do restart_idle_one "$n"; done ;;
  remove)
    for n in "${indices[@]}"; do
      paths_for "$n"
      if [ -f "$dir/.runner" ]; then
        read_token "Removal token (empty: skip and delete the runners on GitHub by hand): " MGT_RUNNER_REMOVE_TOKEN
        break
      fi
    done
    for n in "${indices[@]}"; do remove_one "$n"; done
    token=""
    ;;
esac
