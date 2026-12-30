#!/bin/bash
# Build a standalone Worker or typecheck its source.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
usage() {
    echo "Usage: $0 ID --output FILE [--typecheck|--compiler PATH|--target TRIPLE|--debug]" >&2
    exit 2
}
[[ $# -ge 1 && "$1" != -* ]] || usage
id="$1"
shift
output="" compiler=swiftc target="" mode=release
typecheck=0
overrides=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output|--compiler|--target)
            [[ $# -ge 2 && -n "$2" ]] || usage
            case "$1" in
                --output) output="$2" ;;
                --compiler) compiler="$2" ;;
                --target) target="$2" ;;
            esac
            shift 2 ;;
        --typecheck) typecheck=1; shift ;;
        --debug) mode=debug; shift ;;
        --source-override)
            [[ $# -ge 3 && -n "$2" && -n "$3" ]] || usage
            overrides+=(--source-override "$2" "$3")
            shift 3 ;;
        *) usage ;;
    esac
done
[[ -n "$output" ]] || usage

args=(build-swift-worker "$root" "$id" "$output" --compiler "$compiler")
if [[ -n "$target" ]]; then args+=(--target "$target"); fi
if [[ "$typecheck" == 1 ]]; then args+=(--typecheck); fi
if [[ "$mode" == debug ]]; then args+=(--debug); fi
exec bash "$root/Tools/BuildSupport/run.sh" "${args[@]}" ${overrides[@]+"${overrides[@]}"}
