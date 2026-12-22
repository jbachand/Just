#!/usr/bin/env python3
# Calibrated (>=250 ms per workload) six-engine speed on bench/realworld.js, reusing realworld_long.calibrated_sources.
import json, os, re, statistics, subprocess, sys
from pathlib import Path
ROOT = Path(sys.argv[1]); OUT = Path(sys.argv[2]); OUT.mkdir(parents=True, exist_ok=True)
sys.path.insert(0, str(ROOT / "bench/just/perf"))
from realworld_long import calibrated_sources
from compare import read_rows, JSC
src = (ROOT / "bench/realworld.js").read_text()
names = set(re.findall(r'^bench\("([^"]+)",', src, re.M)); assert len(names) == 38
shell, node = calibrated_sources(src)
js = OUT / "rw.js"; cjs = OUT / "rw.cjs"; js.write_text(shell); cjs.write_text(node)
NODE = "/opt/homebrew/bin/node"
C = {"just": ([str(ROOT / ".build/release/just"), js], {}), "jsc-nojit": ([JSC, js], {"JSC_useJIT": "0"}),
     "jsc-jit": ([JSC, js], {}), "v8-jitless": ([NODE, "--jitless", cjs], {}), "v8-jit": ([NODE, cjs], {}),
     "qjs": (["/opt/homebrew/bin/qjs", js], {})}
E = list(C); samples = {e: {} for e in E}; answers = {}
for r in range(5):
    k = r % len(E)
    for e in E[k:] + E[:k]:
        c, env = C[e]
        p = subprocess.run(c, env={**os.environ, **env}, capture_output=True, text=True, timeout=900)
        if p.returncode: sys.exit(f"{e} exit {p.returncode} {p.stderr[-400:]}")
        for n, (ms, a) in read_rows(p.stdout, names).items():
            assert ms > 0, (e, n)
            if answers.setdefault(n, a) != a: sys.exit(f"{e} {n} answer {a!r} != {answers[n]!r}")
            samples[e].setdefault(n, []).append(ms)
    print(f"round {r+1}/5", flush=True)
best = {e: {n: min(v) for n, v in samples[e].items()} for e in E}
geo = {e: statistics.geometric_mean(best["just"][n] / best[e][n] for n in names) for e in E if e != "just"}
wins = {e: sum(best["just"][n] < best[e][n] for n in names) for e in E if e != "just"}
(OUT / "report.json").write_text(json.dumps({"geomean_just_over": geo, "just_wins_of_38": wins, "best_ms": best}, indent=1))
print(json.dumps({"geomean_just_over": geo, "just_wins_of_38": wins}, indent=1))
