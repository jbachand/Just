#!/usr/bin/env python3
"""Six-engine speed + peak memory on bench/realworld.js (38) and bench/just/perf/h2h.js (16).
Each run is wrapped in /usr/bin/time -l (max RSS, peak memory footprint). Rotated rounds; best time per workload."""
import json, math, os, re, statistics, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(sys.argv[1]); ROUNDS = int(sys.argv[2]); OUT = Path(sys.argv[3])
JSC = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc"
NODE = "/opt/homebrew/bin/node"; QJS = "/opt/homebrew/bin/qjs"; JUST = str(ROOT / ".build/release/just")
GC_ROWS = {"gc-5K", "gc-20K"}

def cmd(engine, shell_file, node_file):
    return {
        "just": ([JUST, shell_file], {}),
        "jsc-nojit": ([JSC, shell_file], {"JSC_useJIT": "0"}),
        "jsc-jit": ([JSC, shell_file], {}),
        "v8-jitless": ([NODE, "--jitless", node_file], {}),
        "v8-jit": ([NODE, node_file], {}),
        "qjs": ([QJS, shell_file], {}),
    }[engine]

ENGINES = ["just", "jsc-nojit", "jsc-jit", "v8-jitless", "v8-jit", "qjs"]
report = {}
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    for src, count in [(ROOT / "bench/realworld.js", 38), (ROOT / "bench/just/perf/h2h.js", 16)]:
        prog = src.read_text(); suite = src.stem
        names = re.findall(r'^bench(?:Async)?\("([^"]+)",', prog, re.M)
        keep = [n for n in names if not (suite == "h2h" and n in GC_ROWS)]
        assert len(keep) == count, (suite, len(keep))
        sf = tmp / src.name; sf.write_text(prog)
        nf = tmp / (suite + ".cjs"); nf.write_text("globalThis.print=(...a)=>console.log(...a);\n" + prog)
        samples = {e: {n: [] for n in keep} for e in ENGINES}
        mem = {e: {"maxrss": [], "footprint": []} for e in ENGINES}
        answers = {e: {} for e in ENGINES}
        for r in range(ROUNDS):
            k = r % len(ENGINES); order = ENGINES[k:] + ENGINES[:k]
            print(f"{suite} round {r+1}/{ROUNDS}", flush=True)
            for e in order:
                c, env = cmd(e, str(sf), str(nf))
                p = subprocess.run(["/usr/bin/time", "-l"] + c, env={**os.environ, **env}, capture_output=True, text=True, timeout=900)
                if p.returncode:
                    print(f"  {e} exit {p.returncode}: {p.stderr[-300:]}"); continue
                m1 = re.search(r"(\d+)\s+maximum resident set size", p.stderr)
                m2 = re.search(r"(\d+)\s+peak memory footprint", p.stderr)
                mem[e]["maxrss"].append(int(m1.group(1))); mem[e]["footprint"].append(int(m2.group(1)))
                for line in p.stdout.splitlines():
                    f = line.split("\t", 2)
                    if len(f) == 3 and f[0] in samples[e] and f[1] != "ERR":
                        samples[e][f[0]].append(float(f[1])); answers[e][f[0]] = f[2]
        best = {e: {n: min(v) for n, v in samples[e].items() if v} for e in ENGINES}
        res = {"geomean_just_over": {}, "excluded": {}, "answer_mismatch": {}, "mem_mb_median": {}, "best_ms": best}
        for e in ENGINES:
            mis = [n for n in keep if answers[e].get(n) != answers["just"].get(n)]
            res["answer_mismatch"][e] = mis
            mm = mem[e]
            res["mem_mb_median"][e] = {k: (statistics.median(v) / 1048576 if v else None) for k, v in mm.items()}
            if e == "just": continue
            rows = [n for n in keep if n in best[e] and n in best["just"] and best[e][n] > 0 and best["just"][n] > 0]
            res["excluded"][e] = sorted(set(keep) - set(rows))
            res["geomean_just_over"][e] = statistics.geometric_mean(best["just"][n] / best[e][n] for n in rows) if rows else None
        report[suite] = res
        print(json.dumps({k: res[k] for k in ("geomean_just_over", "excluded", "answer_mismatch", "mem_mb_median")}, indent=1), flush=True)
OUT.write_text(json.dumps(report, indent=1))
