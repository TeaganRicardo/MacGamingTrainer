#!/usr/bin/env bash
# Shared native compiler and runtime-staging entry for disposable Swift Workers.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
compiler="$(command -v swiftc)" || { echo 'swiftc required' >&2; exit 2; }
swift="$(cd "$(dirname "$compiler")" && pwd -P)/swift"
package="$root/Tools/FixtureWorkerCLI"
scratch="$root/.build/fixture-worker-cli"
args=(--package-path "$package" --scratch-path "$scratch" --manifest-cache local --disable-index-store)
if [[ "$(uname -s)" == Darwin ]]; then
  sdk="${SDKROOT:-${MGT_SWIFT_TEST_WORKER_SDK:-}}"
  if [[ -z "$sdk" || "$sdk" == /Library/Developer/CommandLineTools/* ]]; then
    sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
  fi
  export SDKROOT="$sdk"
  args+=(--sdk "$sdk" -Xswiftc -Xclang-linker -Xswiftc "-isysroot$sdk")
fi
"$swift" build "${args[@]}" --product FixtureWorkerCLI >&2
bin="$scratch/debug"
case "${1:-}" in
  build) shift; exec "$bin/FixtureWorkerCLI" build "$swift" "$@" ;;
  *) exec "$bin/FixtureWorkerCLI" "$@" ;;
esac
