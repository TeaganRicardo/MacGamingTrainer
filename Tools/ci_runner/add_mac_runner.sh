#!/bin/bash
# Add (or remove) an extra GitHub Actions runner instance on the CI Mac.
#
# The Mac already runs mgt-mac-ci from /private/var/mgt-ci/runner-live as the
# LaunchDaemon com.mgt.actions.macos (user _mgtci). This script registers
# mgt-mac-ci-N (N = 2..4) under the SAME label, mgt-local-xcode-27-3, in its
# own directory /private/var/mgt-ci/runner-N, with its own LaunchDaemon
# com.mgt.actions.macos.N copied from the existing plist, so the user, group,
# umask, HOME and session settings stay identical. Only paths, the label and
# TMPDIR differ. The runner binaries are copied from runner-live, so every
# instance runs the same runner version; credentials and work folders are not
# copied.
#
# The owner runs it with sudo on the Mac:
#
#   sudo bash Tools/ci_runner/add_mac_runner.sh 2 3     # add mgt-mac-ci-2 and -3, stopped
#   sudo bash Tools/ci_runner/add_mac_runner.sh --start 2 3
#   sudo bash Tools/ci_runner/add_mac_runner.sh --remove 3
#
# Added instances stay stopped (launchd job disabled, also across reboots)
# until --start, because the routing workflows accept only mgt-mac-ci today:
# a running extra instance would pick up jobs and fail their runner check.
#
# The registration token (Settings > Actions > Runners > New self-hosted
# runner; valid one hour, usable for several runners) is read from a hidden
# prompt, or from MGT_RUNNER_TOKEN if already set in the environment. It is
# never a command-line argument, is passed to config.sh on stdin -> its
# environment, and is never written to disk. --remove asks for a removal
# token; leave it empty to delete the runner on GitHub by hand instead.
#
# The script refuses to touch runner-live, com.mgt.actions.macos itself, or
# any directory or plist that already exists, and prints undo steps.
set -euo pipefail

REPO_URL="https://github.com/TeaganRicardo/MacGamingTrainer"
LABEL="mgt-local-xcode-27-3"
RUNNER_USER="_mgtci"
CI_ROOT="/private/var/mgt-ci"
SOURCE_DIR="$CI_ROOT/runner-live"
SOURCE_PLIST="/Library/LaunchDaemons/com.mgt.actions.macos.plist"
SOURCE_LOG_DIR="/private/var/log/mgt-ci-service"
LOCK_DIR="$CI_ROOT/locks"
SELF="Tools/ci_runner/add_mac_runner.sh"

usage() {
  cat >&2 <<EOF
usage: sudo bash $SELF N [N...]          add mgt-mac-ci-N (stopped) for each N in 2..4
       sudo bash $SELF --start N [N...]   start added instances, now and after reboots
       sudo bash $SELF --stop N [N...]    stop them, now and after reboots
       sudo bash $SELF --remove N [N...]  remove mgt-mac-ci-N
EOF
  exit 2
}

die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "==> $*"; }

mode=add
indices=()
while (($#)); do
  case "$1" in
    --remove) mode=remove ;;
    --start) mode=start ;;
    --stop) mode=stop ;;
    -h|--help) usage ;;
    [2-4]) indices+=("$1") ;;
    *) echo "ERROR: unknown argument or runner number '$1' (use 2, 3 or 4)" >&2; usage ;;
  esac
  shift
done
((${#indices[@]})) || usage
# De-duplicate while keeping order.
unique=()
for n in "${indices[@]}"; do
  case " ${unique[*]-} " in *" $n "*) ;; *) unique+=("$n") ;; esac
done
indices=("${unique[@]}")

[ "$(uname -s)" = Darwin ] || die "run this on the CI Mac (macOS), not $(uname -s)"
if [ "$mode" = add ]; then again="${indices[*]}"; else again="--$mode ${indices[*]}"; fi
[ "$(id -u)" -eq 0 ] || die "run with sudo: sudo bash $SELF $again"
id "$RUNNER_USER" >/dev/null 2>&1 || die "user $RUNNER_USER does not exist; the first runner is not set up as expected"

paths_for() {
  local n="$1"
  name="mgt-mac-ci-$n"
  job="com.mgt.actions.macos.$n"
  dir="$CI_ROOT/runner-$n"
  plist="/Library/LaunchDaemons/$job.plist"
  logs="/private/var/log/mgt-ci-service-$n"
}

loaded() { launchctl print "system/$1" >/dev/null 2>&1; }

read_token() {
  local prompt="$1" variable="$2"
  if [ -n "${!variable:-}" ]; then
    token="${!variable}"
    return
  fi
  [ -r /dev/tty ] || die "no terminal for the token prompt; export $variable first"
  IFS= read -r -s -p "$prompt" token < /dev/tty
  echo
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

  say "Copying runner binaries from $SOURCE_DIR (no credentials, work or log folders)"
  install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0700 "$dir" "$dir/tmp"
  local entry base
  while IFS= read -r -d '' entry; do
    base="${entry##*/}"
    case "$base" in
      .*|_work|_diag|tmp|*.log) continue ;;
    esac
    ditto "$entry" "$dir/$base"
  done < <(find "$SOURCE_DIR" -mindepth 1 -maxdepth 1 -print0)
  chown -R "$RUNNER_USER:$RUNNER_USER" "$dir"
  for leftover in .runner .credentials .credentials_rsaparams; do
    [ ! -e "$dir/$leftover" ] || die "unexpected $leftover copied into $dir"
  done
  [ -x "$dir/config.sh" ] && [ -f "$dir/runsvc.sh" ] || die "$dir is missing config.sh or runsvc.sh after the copy"

  say "Registering $name with label $LABEL only"
  config_as_runner \
    --unattended --url "$REPO_URL" --name "$name" --labels "$LABEL" --no-default-labels --work _work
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

  # Installed but stopped; RunAtLoad would otherwise start it at the next boot.
  launchctl disable "system/$job"
  partial=
  echo "Added $name, stopped. Start it with: sudo bash $SELF --start $n"
  echo "Its launchd job: $job; logs: $logs; runner diagnostics: $dir/_diag"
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
    read_token "Removal token for $name (empty: skip and delete it on GitHub by hand): " MGT_RUNNER_REMOVE_TOKEN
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
  case "$dir" in "$CI_ROOT"/runner-[2-4]) rm -rf -- "$dir" ;; *) die "refusing to delete $dir" ;; esac
  case "$logs" in /private/var/log/mgt-ci-service-[2-4]) rm -rf -- "$logs" ;; *) die "refusing to delete $logs" ;; esac
  echo "Removed $name locally."
}

partial=
on_exit() {
  local status=$?
  if [ "$status" -ne 0 ] && [ -n "$partial" ]; then
    echo "ERROR: adding $partial stopped part way." >&2
    print_undo "$partial" >&2
  fi
}
trap on_exit EXIT

if [ "$mode" = add ]; then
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
  done
  # Shared by all instances for the window lock (Tools/ci_runner/window_lock.py).
  if [ ! -d "$LOCK_DIR" ]; then
    install -d -o "$RUNNER_USER" -g "$RUNNER_USER" -m 0700 "$LOCK_DIR"
  fi
  read_token "Registration token (hidden): " MGT_RUNNER_TOKEN
  [ -n "$token" ] || die "empty registration token"
  for n in "${indices[@]}"; do add_one "$n"; done
  unset token
  cat <<EOF

Next:
  1. Check the runners: Settings > Actions > Runners shows each mgt-mac-ci-N (Offline
     until started) with only the label $LABEL. Note their ids.
  2. Start them only after the CI workflows accept them (the routing checks pin runner
     names and ids; see docs/development/local-macos-ci.md, "More runners on the same Mac"):
     sudo bash $SELF --start ${indices[*]}
To undo everything: sudo bash $SELF --remove ${indices[*]}
EOF
elif [ "$mode" = start ]; then
  for n in "${indices[@]}"; do start_one "$n"; done
elif [ "$mode" = stop ]; then
  for n in "${indices[@]}"; do stop_one "$n"; done
else
  for n in "${indices[@]}"; do remove_one "$n"; done
  unset token
fi
