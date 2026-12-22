#!/bin/bash
# Differential test: DateMath (Just) vs real JavaScriptCore for Date.parse / toString family.
# Usage: bench/just/date_diff.sh [TZ]   (default America/New_York)
set -e
cd "$(dirname "$0")/../.."
TZNAME="${1:-America/New_York}"
JSC=/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc
CORPUS="$PWD/bench/just/date_diff_corpus.txt"
OUT="$(mktemp -d)/expected.txt"
TZ="$TZNAME" "$JSC" bench/just/date_diff.js -- "$CORPUS" > "$OUT"
swift build --target JustTests 2>&1 | tail -1
TZ="$TZNAME" DATE_DIFF_CORPUS="$CORPUS" DATE_DIFF_EXPECTED="$OUT" \
  xcrun xctest -XCTest JustTests.DateMathDiffTests .build/debug/JustTests.xctest 2>&1 | grep -E "MISMATCH|error|Executed|passed|failed" | head -${DATE_DIFF_LINES:-80}
