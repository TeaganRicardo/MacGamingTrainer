# Report-only hooks, sourced only when a lane has an artifact destination.
# Test exit status remains authoritative; capture errors only omit evidence.
receipt_begin() {
  receipt_checkout="$(python3 Tools/ci_test_receipt.py checkout)" || receipt_checkout=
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
    MGT_TEST_RECEIPT_DIR= MGT_TEST_WATCHDOG_RECEIPT="$marker" "$@"
  else
    MGT_TEST_RECEIPT_DIR= MGT_TEST_WATCHDOG_RECEIPT= "$@"
  fi
}

receipt_started() {
  if [ -n "$receipt_checkout" ]; then
    printf '%s\n' "$1" >> "${2:-"$LANE_TMP/receipt-started"}" || true
  fi
}

receipt_finish() {
  if [ -n "$receipt_checkout" ]; then
    python3 Tools/ci_test_receipt.py scope "$1" "$scope" "$2" "$receipt_checkout" "$LANE_TMP" "$MGT_TEST_RECEIPT_DIR" ||
      echo "::warning::No CI test receipt for $scope." >&2
  fi
}
