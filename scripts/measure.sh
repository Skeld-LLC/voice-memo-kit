#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Measures Apple's speech engine on this Mac: an INVENTED memo is spoken by the Mac's own voice, read by the engine, and compared with what was said.
# Clean, even, synthetic speech; a real voice in a real room will do worse. Nothing is recorded and no permission is asked for.
#   scripts/measure.sh                 both of Apple's models on the memo in Tools/Measure/spoken.txt
#   scripts/measure.sh my-text.txt     on another text
set -euo pipefail
cd "$(dirname "$0")/.."
TEXT="${1:-Tools/Measure/spoken.txt}"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
say -v Samantha -r 170 -o "$WORK/memo.aiff" -f "$TEXT"
afconvert -f caff -d LEI16@22050 -c 1 "$WORK/memo.aiff" "$WORK/memo.caf"          # as VoiceRecorder makes it
swift build --package-path Tools/Measure > "$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; echo "the tool does not build"; exit 1; }
for MODEL in newest dictation; do echo "== $MODEL"; "$(swift build --package-path Tools/Measure --show-bin-path)/measure" "$WORK/memo.caf" "$TEXT" "$MODEL"; done
