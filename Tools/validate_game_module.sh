#!/usr/bin/env bash
# Validate source module and command metadata using the same Swift code as packaging.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
exec bash "$root/Tools/compile_binding_tool.sh" --validate-source "$@"
