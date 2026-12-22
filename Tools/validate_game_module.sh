#!/usr/bin/env bash
# Validate source module and command metadata using the same Swift code as packaging.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mgt-module-validator.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
tool="$scratch/module-validator"
swiftc -module-name MGTModuleValidator "$root"/Tools/BindingGenerator/*.swift \
  "$root"/Tools/BuildSupport/{Manifest,MetadataJSON,SupportedBuild,BuildManifest}.swift -o "$tool"
"$tool" --validate-source "$root" "$@"
