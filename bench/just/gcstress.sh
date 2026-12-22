#!/bin/bash
# bench/just/gcstress.sh — TEST-13: Tests/gcstress/*.js on the standalone `just` (debug build: JUST_POISON only
# exists there) under the normal heap and JUST_POISON=1 (freed records poisoned and quarantined, CORE-25). The
# scripts print counts and readbacks only (no addresses, no timings), so the two outputs must be identical, end
# in DONE, and carry no "THREW". Prints ok / DIFF per file; exit 1 on any difference.
#
#   bench/just/gcstress.sh                      # builds .build/debug/just if missing
#   JUST=path bench/just/gcstress.sh [file.js ...]
set -u
cd "$(dirname "$0")/../.."
JUST=${JUST:-.build/debug/just}
FILES=${@:-$(ls Tests/gcstress/*.js)}
[ -x "$JUST" ] || swift build --product just >/dev/null || exit 1
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
bad=0
for f in $FILES; do
  b=$(basename "$f" .js)
  "$JUST" "$f" > "$TMP/$b.normal" 2>&1; sa=$?
  JUST_POISON=1 "$JUST" "$f" > "$TMP/$b.poison" 2>&1; sb=$?
  if ! cmp -s "$TMP/$b.normal" "$TMP/$b.poison" || [ $sa != $sb ]; then
    echo "DIFF  $f (exit $sa / $sb)"; diff "$TMP/$b.normal" "$TMP/$b.poison" | head -20; bad=1
  elif [ $sa != 0 ] || ! tail -1 "$TMP/$b.normal" | grep -qx DONE || grep -q THREW "$TMP/$b.normal"; then
    echo "FAIL  $f (exit $sa)"; grep -E "THREW|false|Error" "$TMP/$b.normal" | head -10; tail -3 "$TMP/$b.normal"; bad=1
  else
    echo "ok    $f ($(wc -l < "$TMP/$b.normal" | tr -d ' ') lines)"
  fi
done
exit $bad
