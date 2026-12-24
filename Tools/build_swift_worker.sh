#!/bin/bash
# Route the standalone Worker CLI to the native package, direct or development builder.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
usage() {
    echo "Usage: $0 ID --output FILE [--direct|--typecheck|--compiler PATH|--target TRIPLE|--debug]" >&2
    echo "       $0 ID --output FILE --development [--clean] [--snapshot-runtime]" >&2
    exit 2
}
[[ $# -ge 1 && "$1" != -* ]] || usage
id="$1"
shift
output="" compiler=swiftc target="" mode=release
direct=0 typecheck=0 development=0 clean=0 snapshot=0 override_count=0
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
        --direct) direct=1; shift ;;
        --typecheck) typecheck=1; shift ;;
        --debug) mode=debug; shift ;;
        --development) development=1; shift ;;
        --clean) clean=1; shift ;;
        --snapshot-runtime) snapshot=1; shift ;;
        --source-override)
            [[ $# -ge 3 && -n "$2" && -n "$3" ]] || usage
            overrides+=(--source-override "$2" "$3")
            override_count=$((override_count + 1))
            shift 3 ;;
        *) usage ;;
    esac
done
[[ -n "$output" ]] || usage

if [[ "$development" == 1 ]]; then
    [[ "$direct" == 0 && "$typecheck" == 0 && "$compiler" == swiftc && -z "$target" &&
       "$mode" == release && "$override_count" -eq 0 ]] || usage
    args=(build-development-worker "$root" "$id" "$output")
    if [[ "$clean" == 1 ]]; then args+=(--clean); fi
    if [[ "$snapshot" == 1 ]]; then args+=(--snapshot-runtime); fi
    exec bash "$root/Tools/BuildSupport/run.sh" "${args[@]}"
fi
[[ "$clean" == 0 && "$snapshot" == 0 ]] || usage
if [[ "$direct" == 1 || "$typecheck" == 1 || "$compiler" != swiftc || -n "$target" ||
      "$override_count" -ne 0 || ( ! -f "$root/Package.swift" && ! -f "$root/app.json" ) ]]; then
    args=(build-swift-worker "$root" "$id" "$output" --compiler "$compiler")
    if [[ -n "$target" ]]; then args+=(--target "$target"); fi
    if [[ "$typecheck" == 1 ]]; then args+=(--typecheck); fi
    if [[ "$mode" == debug ]]; then args+=(--debug); fi
    exec bash "$root/Tools/BuildSupport/run.sh" "${args[@]}" ${overrides[@]+"${overrides[@]}"}
fi
exec bash "$root/Tools/fixture_worker.sh" build "$root" --declared "$id" "$output" "$mode"
