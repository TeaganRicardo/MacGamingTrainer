#!/usr/bin/env bash
# Bootstrap the same BindingGenerator source graph for the source and numeric gates.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
compile() {
  local output="$1" module="$2"
  swiftc -whole-module-optimization -num-threads 4 -package-name MacGamingTrainer -module-name "$module" \
    "$root"/Tools/BindingGenerator/*.swift \
    "$root"/Tools/BuildSupport/{Manifest,ModuleManifestContract,MetadataJSON,SupportedBuild,BuildManifest,TrainerJSON}.swift -o "$output"
}

entry="${1:-}"
case "$entry" in
  --compile)
    [[ $# -eq 3 ]] || { echo "Usage: $0 --compile OUTPUT MODULE" >&2; exit 2; }
    compile "$2" "$3"
    exit ;;
  --command-contract) module=MGTCommandContract ;;
  --validate-source) module=MGTModuleValidator ;;
  *) echo "Unknown BindingGenerator entry: $entry" >&2; exit 2 ;;
esac
shift

tool="${MGT_BINDING_TOOL:-}"
if [[ -z "$tool" ]]; then
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-binding-tool.XXXXXX")"
  trap 'rm -rf "$scratch"' EXIT
  tool="$scratch/binding-tool"
fi
if [[ ! -x "$tool" ]]; then compile "$tool" "$module"; fi
"$tool" "$entry" "$root" "$@"
