#!/usr/bin/env bash
# Emit the actual Xcode build and the Lua inputs consumed by this hosted job.
set -euo pipefail

lua=${MGT_LUA52:?}
[[ "${lua##*/}" == lua ]]
[[ "$("$lua" -v)" == *"Lua 5.2.4"* ]]
dir="${lua%/*}"
[[ "$dir" != "$lua" ]] || dir=.
inputs=()
for name in lua liblua.a lua.h lauxlib.h lualib.h luaconf.h; do
  sum="$(shasum -a 256 < "$dir/$name")"
  inputs+=("$name" "${sum%% *}")
done
canonical="$(jq -cn --args '$ARGS.positional | [range(0; length; 2) as $i | [.[$i], .[$i+1]]]' "${inputs[@]}")"
lua_sum="$(printf '%s' "$canonical" | shasum -a 256)"
xcode="$(xcodebuild -version)"
version_format=$'^Xcode [0-9.]+\nBuild version [A-Z0-9]+$'
[[ "$xcode" =~ $version_format ]]
xcode_json="$(jq -cn --arg version "$xcode" '$version')"
printf 'MGT_MACOS_LUA_TOOLCHAIN_SHA256 %s\nMGT_MACOS_XCODE_ACTUAL %s\n' "${lua_sum%% *}" "$xcode_json"
