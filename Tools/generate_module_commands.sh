#!/usr/bin/env bash
# Use the Swift binding generator for standalone Worker command declarations.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
exec bash "$root/Tools/compile_binding_tool.sh" --command-contract "$@"
