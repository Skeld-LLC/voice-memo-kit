#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Tries Apple's speech engine on this Mac with invented sound made here by the Mac's own voice: pauses, silence, damaged files, one language too many, canceling.
# Nothing is recorded and no permission is asked for.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
caf() { afconvert -f caff -d LEI16@22050 -c 1 "$1" "$2"; }                         # as VoiceRecorder makes it
speak() { say -v Samantha -o "$WORK/$1.aiff" "$2"; caf "$WORK/$1.aiff" "$WORK/$1.caf"; }
speak word "The lamp is dark."
speak pauses "Tobias keeps the second ledger under the stairs. [[slnc 3000]] The harbour is quiet, and the fog has not come in tonight."
speak silence "[[slnc 6000]]"
say -v Samantha -o "$WORK/long.aiff" -f Tools/Measure/spoken.txt; caf "$WORK/long.aiff" "$WORK/one.caf"
afconvert -f m4af -d aac "$WORK/pauses.aiff" "$WORK/pauses.m4a"
head -c 2000 /dev/urandom > "$WORK/damaged.caf"
speak hole "Tobias keeps the second ledger under the stairs. The harbour is quiet, and the lamps on the row are lit. Ines has counted them twice. The fog has not come in tonight."
afconvert -f m4af -d aac "$WORK/hole.aiff" "$WORK/hole.m4a"
dd if=/dev/urandom of="$WORK/hole.m4a" bs=1 count=3000 seek=$(($(stat -f %z "$WORK/hole.m4a") / 2)) conv=notrunc 2>/dev/null       # noise in the middle of the sound
swift build --package-path Tools/Measure > "$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; echo "the tool does not build"; exit 1; }
grep -E "warning:" "$WORK/build.log" || true
BIN="$(swift build --package-path Tools/Measure --show-bin-path)"
"$BIN/try-engine" --join "$WORK/one.caf" 8 "$WORK/long.caf"
"$BIN/try-engine" "$WORK"
