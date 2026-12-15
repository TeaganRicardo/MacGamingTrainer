#!/bin/sh
# Build upstream HashLink 1.10 (the release inside the commit range whose
# launcher exports match Dead Cells), the stand-in program, its overlay and
# the helper, then run the three modes. Nothing here touches a game install.
#   usage: build.sh <scratch-dir>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SCRATCH=${1:?scratch dir}
HL_COMMIT=bcbaaddc7433341b1e4813e2c6b8d913db2a02b1 # tag 1.10, 2019-07-07
HL=$SCRATCH/src/hashlink-1.10
OUT=$SCRATCH/build
mkdir -p "$SCRATCH/src" "$OUT"
if [ ! -d "$HL" ]; then
	git clone -q https://github.com/HaxeFoundation/hashlink "$SCRATCH/src/hashlink"
	git -C "$SCRATCH/src/hashlink" worktree add -q "$HL" "$HL_COMMIT"
fi
make -C "$HL" -s libhl hl >/dev/null
haxe -cp "$HERE" -main Main -hl "$OUT/v1.hl" -dce full -D hl-ver=1.10.0
python3 -I "$HERE/make_overlay.py" "$OUT/v1.hl" "$OUT/v2.hl"
cc -O1 -g -Wall -fPIC -shared -I "$HL/src" -o "$OUT/spike_helper.so" "$HERE/spike_helper.c" -ldl
run() {
	echo "=== SPIKE_MODE=$1"
	env LD_LIBRARY_PATH="$HL" LD_PRELOAD="$OUT/spike_helper.so" SPIKE_MODE="$1" \
		SPIKE_OVERLAY="$OUT/v2.hl" SPIKE_ORIGINAL="$OUT/v1.hl" SPIKE_FINDEXES=29 \
		SPIKE_PATCH_AT=4 SPIKE_REVERT_AT="${2:--1}" "$HL/hl" "$OUT/v1.hl" 2>&1 || echo "exit status $?"
}
run stock-raw
run stock
run own 10
