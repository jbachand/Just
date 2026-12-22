#!/bin/bash
# Differential test of the Intl host (Sources/Just/Intl) against JavaScriptCore.
#   1. jsc runs bench/just/intl_diff/gen.js: a generated corpus + jsc's answers (JSON).
#   2. the IntlFormatTests.testDifferentialAgainstJSC driver replays every case through
#      JustIntlHost and writes the mismatches.
# Usage: bench/just/intl_diff.sh [outdir]   (prints "cases N mismatches M"; exit 1 if M > 0)
set -u
cd "$(dirname "$0")/../.."
JSC=${JSC:-/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc}
OUT=${1:-${TMPDIR:-/tmp}/intl_diff}
mkdir -p "$OUT"
"$JSC" bench/just/intl_diff/gen.js > "$OUT/cases.json" || { echo "jsc failed"; exit 2; }
swift build --target JustTests >/dev/null 2>&1 || { swift build --target JustTests 2>&1 | tail -20; exit 2; }
INTL_DIFF_CASES="$OUT/cases.json" INTL_DIFF_OUT="$OUT/mismatches.txt" \
  xcrun xctest -XCTest JustTests.IntlFormatTests/testDifferentialAgainstJSC .build/debug/JustTests.xctest >"$OUT/xctest.log" 2>&1
tail -n 1 "$OUT/mismatches.txt" 2>/dev/null || { cat "$OUT/xctest.log" | tail -20; exit 2; }
echo "details: $OUT/mismatches.txt"
grep -q "mismatches 0$" "$OUT/mismatches.txt"
