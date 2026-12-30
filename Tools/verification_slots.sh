# Shared by run_linux_checks.sh and run_macos_checks.sh. The caller owns
# discovery, offline eligibility and the platform-specific run function.
LANE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/mgt-lane-XXXXXX")" || exit 2
# Foundation (URL.resolvingSymlinksInPath) spells /private/var/... and
# /private/tmp/... without "/private". A TMPDIR that starts with /private would
# otherwise give Python and the Swift workers two spellings of one fixture path.
# Use the short spelling whenever it names the same directory.
case "$LANE_TMP" in
  /private/*) [ "${LANE_TMP#/private}" -ef "$LANE_TMP" ] && LANE_TMP="${LANE_TMP#/private}" ;;
esac

offline_pid=
foreground_pid=
cleanup() {
  trap '' INT TERM
  local pid attempt
  # A dead leader disappears from the shell job table while its test can
  # still be running. Keep each group until we observe a successful wait.
  for pid in "$offline_pid" "$foreground_pid"; do
    [ -n "$pid" ] || continue
    kill -TERM -- "-$pid" 2>/dev/null || true
  done
  # A test may need its private home during shutdown. Wait for each
  # owned group, not just the shell we can reap. Bound the grace period
  # even if a child ignores TERM and outlives its coordinator.
  for ((attempt = 0; attempt < 10; attempt++)); do
    if [ -n "$offline_pid" ] && ! kill -0 -- "-$offline_pid" 2>/dev/null; then offline_pid=; fi
    if [ -n "$foreground_pid" ] && ! kill -0 -- "-$foreground_pid" 2>/dev/null; then foreground_pid=; fi
    [ -n "$offline_pid$foreground_pid" ] || break
    sleep 0.05
  done
  for pid in "$offline_pid" "$foreground_pid"; do
    [ -n "$pid" ] || continue
    kill -KILL -- "-$pid" 2>/dev/null || true
  done
  wait || true
  rm -rf -- "$LANE_TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TMPDIR="$LANE_TMP" HOME="$LANE_TMP/home"
mkdir -p "$HOME" || exit 2

# Each slot writes a separate ledger. An ordinary failed test still reports
# its outcome and lets the next one run. A lost slot fails the entire lane.
run_test_slot() {
  local slot="$1" test work status
  while IFS= read -r test; do
    # The driver waits for the foreground first. Stop dispatching if the
    # other coordinator died without finishing its results.
    if [ -n "$offline_pid" ] && ! kill -0 "$offline_pid" 2>/dev/null && [ ! -f "$LANE_TMP/offline-complete" ]; then
      return 2
    fi
    set -- python3 "$test"
    if [ "$slot" = offline ]; then
      work="$(mktemp -d "$LANE_TMP/offline.XXXXXX")" || return 2
      mkdir "$work/home" || return 2
      set -- env HOME="$work/home" TMPDIR="$work" PYTHONDONTWRITEBYTECODE=1 "$@"
    fi
    if run "$test" "$@" </dev/null; then status=pass; else status=fail; fi
    printf '%s\t%s\n' "$status" "$test" >> "$LANE_TMP/$slot-results" || return 2
  done < "$LANE_TMP/$slot" || return 2
  if [ "$slot" = offline ]; then : > "$LANE_TMP/offline-complete" || return 2; fi
}

run_scheduled_tests() {
  local platform="$1" scope="$2" overlap_offline="$3" tests="$4"
  local file test slot interrupted scheduled_count executed_count passed_count failed_count
  for file in scheduled-tests foreground offline foreground-results offline-results; do
    : > "$LANE_TMP/$file" || exit 2
  done
  if [ -n "$tests" ]; then
    while IFS= read -r test; do
      printf '%s\n' "$test" >> "$LANE_TMP/scheduled-tests" || exit 2
      slot=foreground
      if [ "$overlap_offline" = 1 ] && offline_eligible "$test"; then
        slot=offline
      fi
      printf '%s\n' "$test" >> "$LANE_TMP/$slot" || exit 2
    done <<< "$tests"
  fi
  # Use a child group even for serial runs. Bash defers traps while
  # running a synchronous command. A signal can interrupt wait instead.
  interrupted=0
  trap 'interrupted=130' INT
  trap 'interrupted=143' TERM
  set -m
  if [ -s "$LANE_TMP/offline" ]; then
    echo "$platform offline slot ($scope): $(wc -l < "$LANE_TMP/offline" | tr -d ' ') isolated test(s)."
    run_test_slot offline > "$LANE_TMP/offline.log" 2>&1 &
    offline_pid=$!
  fi
  run_test_slot foreground &
  foreground_pid=$!
  set +m
  trap 'exit 130' INT
  trap 'exit 143' TERM
  [ "$interrupted" = 0 ] || exit "$interrupted"
  wait "$foreground_pid" || { echo "ERROR: foreground tests interrupted ($scope)" >&2; exit 2; }
  foreground_pid=
  if [ -n "$offline_pid" ]; then
    if ! wait "$offline_pid"; then
      cat "$LANE_TMP/offline.log" >&2
      echo "ERROR: isolated tests interrupted ($scope)" >&2
      exit 2
    fi
    offline_pid=
    cat "$LANE_TMP/offline.log" || exit 2
  fi
  cat "$LANE_TMP/foreground-results" "$LANE_TMP/offline-results" > "$LANE_TMP/test-results" || exit 2
  scheduled_count="$(wc -l < "$LANE_TMP/scheduled-tests" | tr -d ' ')"
  executed_count="$(wc -l < "$LANE_TMP/test-results" | tr -d ' ')"
  passed_count="$(awk -F'\t' '$1 == "pass" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
  failed_count="$(awk -F'\t' '$1 == "fail" { n++ } END { print n + 0 }' "$LANE_TMP/test-results")"
  echo "$platform checks ($scope): executed $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed)."
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "- $platform lane (\`$scope\`): ran $executed_count of $scheduled_count scheduled ($passed_count passed, $failed_count failed)." >> "$GITHUB_STEP_SUMMARY"
  fi
  cut -f2- "$LANE_TMP/test-results" | LC_ALL=C sort > "$LANE_TMP/reported" || exit 2
  if [ "$scheduled_count" -ne "$executed_count" ] || [ "$executed_count" -ne "$((passed_count + failed_count))" ] ||
     ! LC_ALL=C sort "$LANE_TMP/scheduled-tests" | cmp -s - "$LANE_TMP/reported"; then
    echo "ERROR: missing $platform results for $scope" >&2
    exit 2
  fi
  if [ "$failed_count" -ne 0 ]; then
    awk -F '\t' '$1 == "fail" { print "FAILED: " $2 }' "$LANE_TMP/test-results" >&2
    exit 1
  fi
}
