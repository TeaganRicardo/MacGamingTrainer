#!/usr/bin/env bash
# Linux CI: install CPython of the version Xcode's LLDB runs (pyproject.toml's
# Ruff target-version), so Tools/python_static_checks.py compiles every runtime
# source with it. macOS uses /usr/bin/xcrun python3, LLDB's own interpreter.
set -euo pipefail

[[ "$(uname -s)-$(uname -m)" == Linux-x86_64 ]] || {
  echo "lldb_python.sh installs the Linux x86_64 interpreter; macOS uses /usr/bin/xcrun python3." >&2
  exit 1
}
url="https://github.com/astral-sh/python-build-standalone/releases/download/20251031/cpython-3.9.25%2B20251031-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz"
sha="fe04e8b27bd69ca2144fc542428f8b9b5287b6a2e45516a4acfe2c2bc3102773"

root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lldb-python"
python="$root/python/bin/python3"
if [[ -x "$python" ]] && [[ -f "$root/.sha256" ]] \
  && [[ "$(cat "$root/.sha256" 2>/dev/null || true)" == "$sha" ]] \
  && "$python" -I -c 'import sys' >/dev/null 2>&1; then
  "$python" -I -c 'import sys; print("Python", sys.version.split()[0], sys.executable)'
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    echo "MGT_LLDB_PYTHON=$python" >> "$GITHUB_ENV"
  fi
  exit 0
fi
rm -rf "$root"
mkdir -p "$root"
curl -fsSL --retry 3 --retry-delay 1 -o "$root/python.tar.gz" "$url"
printf '%s  %s\n' "$sha" "$root/python.tar.gz" | sha256sum -c - >/dev/null
tar -xzf "$root/python.tar.gz" -C "$root"
rm "$root/python.tar.gz"
printf '%s\n' "$sha" > "$root/.sha256"
"$python" -I -c 'import sys; print("Python", sys.version.split()[0], sys.executable)'
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "MGT_LLDB_PYTHON=$python" >> "$GITHUB_ENV"
fi
