#!/bin/bash
# run_just.sh — build a standalone test262 runner from the Just module sources
# and run it over test262 (or a path-prefix subset), crash- and hang-tolerant.
#
#   bench/just/test262/run_just.sh <label> [path-prefix...]
#   e.g. run_just.sh lang language/expressions language/statements
#
# Results -> results/<label>.txt, one line per test:
#   PASS|FAIL|SKIP|CRASH|TIMEOUT <TAB> path <TAB> message
# plus results/<label>.summary.txt (per-directory counts). The runner writes a
# RUN marker before each test; if the process dies (Swift trap, stack overflow)
# or the watchdog fires (T262_TIMEOUT seconds, default 5), the marker becomes
# CRASH/TIMEOUT and the run resumes after that test. REBUILD=1 recompiles. RESUME=1 keeps an existing
# results/<label>.txt and continues after its last test (an interrupted full run). skip.txt is the skip list
# (by feature / path prefix). T262_DIR overrides the test262 checkout (default /tmp/test262; never cloned here).
# The checked-in baseline is baseline/just.txt.gz: `diff.sh baseline <label>` exits 1 on a regression.
set -u
cd "$(dirname "$0")"
HERE=$(pwd)
ROOT=$(cd ../../.. && pwd)
LABEL=${1:?usage: run_just.sh <label> [path-prefix...]}; shift
BUILD="$HERE/.build-just-t262"
BIN="$BUILD/just_test262"
OUT="$HERE/results/$LABEL.txt"
mkdir -p "$BUILD" "$HERE/results"

export T262_DIR=${T262_DIR:-/tmp/test262}; T262=$T262_DIR
if [ ! -d "$T262/test" ]; then
  echo "no test262 checkout at $T262 (git clone --depth 1 https://github.com/tc39/test262.git $T262)"; exit 2
fi

if [ "${REBUILD:-0}" = 1 ] || [ ! -x "$BIN" ] || [ -n "$(find "$ROOT/Sources/Just" "$HERE/run_just.swift" -newer "$BIN" -name '*.swift' -print -quit 2>/dev/null)" ]; then
  echo "Compiling Just + test262 runner (-O, whole module)..."
  SOURCES=("$HERE/run_just.swift")
  while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources/Just" -name '*.swift')
  rm -f "$BIN"
  swiftc -o "$BIN" -parse-as-library -O -wmo -enforce-exclusivity=unchecked "${SOURCES[@]}" 2>&1 | grep -E 'error' 
  [ -x "$BIN" ] || { echo "compile failed"; exit 1; }
fi

RARGS=()
if [ "${RESUME:-0}" = 1 ] && [ -s "$OUT" ]; then
  last=$(LC_ALL=C grep -a -v $'^RUN\t' "$OUT" | tail -n 1 | cut -f2)
  LC_ALL=C grep -a -v $'^RUN\t' "$OUT" > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"
  [ -n "$last" ] && RARGS=(--resume-after "$last") && echo "resuming after $last"
else
  : > "$OUT"
fi
while true; do
  "$BIN" --out "$OUT" --skip "$HERE/skip.txt" ${RARGS[@]+"${RARGS[@]}"} "$@" 2>/dev/null
  code=$?
  last=$(tail -n 1 "$OUT")
  case "$last" in
    RUN$'\t'*)
      t=${last#RUN$'\t'}
      kind=CRASH; [ $code = 3 ] && kind=TIMEOUT
      # replace the trailing RUN marker with the verdict
      sed -i '' '$d' "$OUT"; printf '%s\t%s\texit %s\n' "$kind" "$t" "$code" >> "$OUT"
      RARGS=(--resume-after "$t")
      ;;
    *) break ;;
  esac
done
# drop RUN markers that were followed by a verdict
LC_ALL=C grep -a -v $'^RUN\t' "$OUT" > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"

tr -d '\000' < "$OUT" > "$OUT.tmp" && mv "$OUT.tmp" "$OUT"
LC_ALL=C awk -F'\t' '{n=split($2,p,"/"); d=p[1]; if(n>2) d=d"/"p[2]; if(n>3) d=d"/"p[3]; c[d","$1]++; ds[d]=1; t[$1]++}
  END{printf "%-55s %6s %6s %6s %6s\n","directory","PASS","FAIL","SKIP","CRASH";
      for(d in ds) printf "%-55s %6d %6d %6d %6d\n", d, c[d",PASS"], c[d",FAIL"], c[d",SKIP"], c[d",CRASH"]+c[d",TIMEOUT"] | "sort";
      close("sort");
      ran=t["PASS"]+t["FAIL"]+t["CRASH"]+t["TIMEOUT"];
      printf "\nTOTAL pass %d fail %d skip %d crash %d timeout %d  (%.1f%% of %d run)\n", t["PASS"], t["FAIL"], t["SKIP"], t["CRASH"], t["TIMEOUT"], ran? 100*t["PASS"]/ran:0, ran}' "$OUT" > "$HERE/results/$LABEL.summary.txt"
tail -n 1 "$HERE/results/$LABEL.summary.txt"
echo "wrote $OUT and results/$LABEL.summary.txt"
