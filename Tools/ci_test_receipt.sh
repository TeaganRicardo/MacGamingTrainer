# Report-only hooks, sourced only when a lane has an artifact destination.
# Test exit status remains authoritative; capture errors only omit evidence.
receipt_begin() {
  receipt_tool="${MGT_CI_EVIDENCE:-$LANE_TMP/mgt-ci-evidence}"
  if [ -z "${MGT_CI_EVIDENCE:-}" ]; then
    bash Tools/CIEvidence/compile.sh "$receipt_tool" || { receipt_checkout=; return; }
  fi
  receipt_checkout="$("$receipt_tool" checkout)" || receipt_checkout=
  if [ -n "$receipt_checkout" ]; then
    mkdir "$LANE_TMP/markers" && : > "$LANE_TMP/receipt-started" || receipt_checkout=
  fi
}

receipt_capture() {
  local marker="$LANE_TMP/markers/$1"
  shift
  if mkdir -p "${marker%/*}" && : > "$marker"; then
    # A test can exercise the lane scripts in a nested checkout: only the
    # real, top-level job may publish scope receipts.
    MGT_TEST_WATCHDOG_RECEIPT="$marker" "$@"
  else
    MGT_TEST_WATCHDOG_RECEIPT= "$@"
  fi
}

receipt_started() {
  if [ -n "$receipt_checkout" ]; then
    printf '%s\n' "$1" >> "${2:-"$LANE_TMP/receipt-started"}" || true
  fi
}

receipt_finish() {
  if [ -n "$receipt_checkout" ]; then
    "$receipt_tool" scope "$1" "$scope" "$2" "$receipt_checkout" "$LANE_TMP" "$receipt_destination" ||
      echo "::warning::No CI test receipt for $scope." >&2
  fi
}
