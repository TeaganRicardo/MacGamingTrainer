#!/bin/bash
# Produce one independently verified local release candidate, never publish it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
usage() { echo "Usage: $0 core OUTPUT_DIR | pack MODULE_DIR OUTPUT_DIR" >&2; exit 2; }
case "${1:-}" in
    core) [[ $# == 2 ]] || usage; kind=core; output="$2" ;;
    pack) [[ $# == 3 ]] || usage; kind=pack; module="$(cd "$2" && pwd -P)"; output="$3" ;;
    *) usage ;;
esac
[[ "$(uname -s)" == Darwin ]] || { echo "Release candidates require macOS." >&2; exit 2; }
mkdir -p "$output"
output="$(cd "$output" && pwd -P)"
cd "$ROOT"
export MGT_BUILD_ROOT="$ROOT"
verifier="${MGT_BUILD_TOOL:-}"
if [[ -z "$verifier" ]]; then verifier="$(bash Tools/BuildSupport/run.sh --tool-path)"; fi
[[ -x "$verifier" ]] || { echo "Missing native build tool: $verifier" >&2; exit 2; }
export MGT_BUILD_TOOL="$verifier"
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
sdk="${MGT_PACKAGING_SDK:-$(xcrun --sdk "$sdk_path" --show-sdk-version)}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-release-candidate.XXXXXX")"
stage=""
trap 'rm -rf "$scratch"; [[ -z "$stage" ]] || rm -rf "$stage"' EXIT
scratch="$(cd "$scratch" && pwd -P)"
revision=""
if [[ -e "$ROOT/.git" ]]; then revision="$(git rev-parse --short=8 HEAD)"; fi
suffix="${revision:+-$revision}"
started=$SECONDS
check_destinations() {
    local path
    for path in "$archive" "$archive.sha256"; do
        if [[ -e "$path" || -L "$path" ]]; then
            [[ -f "$path" && ! -L "$path" ]] || { echo "Invalid release candidate destination: $path" >&2; exit 2; }
        fi
    done
}
prepare_destination() {
    check_destinations
    stage="$(mktemp -d "$output/.mgt-candidate.XXXXXX")"
    name="$(basename "$archive")"
    candidate="$stage/$name"
}

if [[ "$kind" == core ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
    build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || {
        echo "Invalid Core version/build in Info.plist." >&2; exit 2;
    }
    id=core
    archive="$output/MacGamingTrainer-Core-$version-b$build$suffix.zip"
    prepare_destination
    MGT_BUILD_OUTPUT_DIR="$scratch/dist" ./build.sh --core-only
    build_seconds=$((SECONDS-started))
    verified=$SECONDS
    "$verifier" verify-module-build core-only --dist-dir "$scratch/dist" --archive "$candidate" \
        --linked-sdk "$sdk" --verify-host-selection --probe-local-swift-workers \
        --require-python-free --require-lldb-free
else
    "$verifier" build-pack --module-dir "$module" --output "$scratch/pack" --sdk "$sdk_path"
    build_seconds=$((SECONDS-started))
    id="$(jq -er '.id' "$scratch/pack/pack.json")"
    version="$(jq -er '.packVersion' "$scratch/pack/pack.json")"
    build=""
    pack="$scratch/$id.pack"
    mv "$scratch/pack" "$pack"
    archive="$output/MacGamingTrainer-$id-$version$suffix.zip"
    prepare_destination
    verified=$SECONDS
    "$verifier" verify-pack "$pack" --module-dir "$module" --archive "$candidate" \
        --linked-sdk "$sdk" --probe-local-worker
fi
verify_seconds=$((SECONDS-verified))
checksum="$(cd "$stage" && shasum -a 256 "$name")"
digest="${checksum%% *}"
printf '%s\n' "$checksum" > "$candidate.sha256"
bytes="$(wc -c < "$candidate" | tr -d '[:space:]')"
# Both candidates and their destinations are ready before replacing either.
check_destinations
mv -f "$candidate" "$archive"
mv -f "$candidate.sha256" "$archive.sha256"
printf 'MGT_ARTIFACT_RESULT %s\n' "$(jq -cn \
    --arg kind "$kind" --arg id "$id" --arg version "$version" --arg build "$build" \
    --arg revision "$revision" --arg archive "$archive" --arg sha256 "$digest" \
    --argjson bytes "$bytes" --argjson buildSeconds "$build_seconds" --argjson verifySeconds "$verify_seconds" \
    '{kind:$kind,id:$id,version:$version,build:$build,revision:$revision,archive:$archive,sha256:$sha256,bytes:$bytes,buildSeconds:$buildSeconds,verifySeconds:$verifySeconds,verification:"local-macos"}')"
