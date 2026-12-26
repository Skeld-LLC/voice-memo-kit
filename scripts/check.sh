#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Everything that has to pass before a version is tagged. Run it on a Mac with Xcode 26 or later. (.github/workflows/check.yml runs the text check alone, on Linux.)
set -euo pipefail
cd "$(dirname "$0")/.."
echo "== tests"; swift test 2>&1 | grep -E "✘|error:|warning:|Test run with"
echo "== iPhone build"; xcodebuild -scheme VoiceMemoKit-Package -destination 'generic/platform=iOS' -derivedDataPath .build/ios build CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)" | sort -u
echo "== Apple's engine on real sound"; scripts/try-engine.sh
echo "all passed"
