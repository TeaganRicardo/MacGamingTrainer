#!/usr/bin/env bash
# macOS CI: put the App's pinned Python runtime (Tools/python_runtime.json)
# first on PATH. It is the interpreter build.sh bundles, it downloads in
# seconds where actions/setup-python runs an installer package, and build.sh
# reuses the verified archive through MGT_PYTHON_RUNTIME_CACHE_DIR.
set -euo pipefail
cd "$(dirname "$0")/../.."

[[ "$(uname -s)" == Darwin ]] || { echo "python.sh installs the macOS runtime; use actions/setup-python elsewhere." >&2; exit 1; }
manifest=Tools/python_runtime.json
field() { plutil -extract "$1" raw -o - "$manifest"; }
arch="$(uname -m)"
version="$(field version)"
release="$(field release)"
url="$(field "distributions.$arch.url")"
sha="$(field "distributions.$arch.sha256")"

cache_root="${MGT_PYTHON_RUNTIME_CACHE_DIR:-${RUNNER_TEMP:?}/python-runtime}"
# build.sh looks for the archive under this exact name.
archive="$cache_root/cpython-${version}+${release}-${arch}-apple-darwin-install_only.tar.gz"
mkdir -p "$cache_root"
if [[ ! -f "$archive" ]] || ! printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 -c - >/dev/null 2>&1; then
  curl -fsSL --retry 3 --retry-delay 1 -o "$archive.tmp" "$url"
  printf '%s  %s\n' "$sha" "$archive.tmp" | shasum -a 256 -c - >/dev/null
  mv "$archive.tmp" "$archive"
fi

runtime="$cache_root/$arch"
rm -rf "$runtime"
mkdir -p "$runtime"
tar -xzf "$archive" -C "$runtime"
actual="$("$runtime/python/bin/python3" -c 'import platform; print(platform.python_version())')"
[[ "$actual" == "$version" ]] || { echo "Pinned Python is $actual, expected $version." >&2; exit 1; }
# The archive ships no standard-library bytecode, and the Host starts every
# backend with PYTHONDONTWRITEBYTECODE=1, so each backend start would compile
# its imports from source. That made restart waits in native journeys time out.
"$runtime/python/bin/python3" -m compileall -q -j0 "$("$runtime/python/bin/python3" -c 'import sysconfig; print(sysconfig.get_path("stdlib"))')"
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "$runtime/python/bin" >> "$GITHUB_PATH"
  echo "MGT_PYTHON_RUNTIME_CACHE_DIR=$cache_root" >> "$GITHUB_ENV"
fi
echo "Python $actual: $runtime/python/bin/python3"
