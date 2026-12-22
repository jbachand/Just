#!/bin/bash
# Compare two test262 result files from run.sh / run_just.sh (default: off vs on).
#   bench/just/test262/diff.sh [off] [on]
#   bench/just/test262/diff.sh baseline <label>   # TEST-06 ratchet: Just's checked-in baseline/just.txt.gz vs results/<label>.txt
# A name is results/<name>.txt, `baseline` (baseline/just.txt.gz), or a path (.gz is read compressed).
# Prints the pass counts and every test that passes in A but not in B (regressions) and the
# reverse (fixes). Exit 1 when there is a regression.
cd "$(dirname "$0")/results" || exit 2
A=${1:-off}; B=${2:-on}
res() {
  case "$1" in
    baseline) echo ../baseline/just.txt.gz ;;
    */*|*.txt|*.gz) case "$1" in /*) echo "$1" ;; *) echo "$OLDPWD/$1" ;; esac ;;
    *) echo "$1.txt" ;;
  esac
}
python3 - "$(res "$A")" "$(res "$B")" <<'PY'
import sys, gzip
def load(p):
    d = {}
    f = gzip.open(p, "rt", errors="replace") if p.endswith(".gz") else open(p, errors="replace")
    for line in f:
        f = line.rstrip("\n").split("\t")
        if len(f) >= 2: d[f[1]] = (f[0], f[2] if len(f) > 2 else "")
    return d
a, b = load(sys.argv[1]), load(sys.argv[2])
for n, d in ((sys.argv[1], a), (sys.argv[2], b)):
    c = {}
    for t, _ in d.values(): c[t] = c.get(t, 0) + 1
    print("%-10s %s" % (n, " ".join("%s=%d" % kv for kv in sorted(c.items()))))
reg = sorted(k for k in a if a[k][0] == "PASS" and k in b and b[k][0] != "PASS")
fix = sorted(k for k in b if b[k][0] == "PASS" and k in a and a[k][0] != "PASS")
missing = sorted(k for k in a if k not in b)
print("regressions (%s pass, %s not): %d" % (sys.argv[1], sys.argv[2], len(reg)))
for k in reg: print("  -", k, b[k][0], b[k][1][:100])
print("fixes: %d" % len(fix))
for k in fix: print("  +", k)
if missing: print("in %s only (not run in %s): %d" % (sys.argv[1], sys.argv[2], len(missing)))
sys.exit(1 if reg else 0)
PY
