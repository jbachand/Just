#!/usr/bin/env python3
"""Compare two Just binaries, no-JIT JSC and jitless Node over five calibrated real-world rounds."""
import argparse
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys

from compare import BENCH, JSC, read_rows


# Keep the measured timing loop and Node prelude identical across engines and runs.
REGISTER = """var pendingBench=[];
function bench(name, fn){pendingBench.push([name,fn]);}
"""
RUN_ROWS = r"""
var promiseDone=null;
function afterPromiseBench(){if(promiseDone) promiseDone();}
function runRows(i){
 if(i===pendingBench.length) return;
 var name=pendingBench[i][0], fn=pendingBench[i][1], r, n=0, dur=0, start;
 function report(){out(name+"\t"+(dur/n).toFixed(6)+"\t"+String(r).slice(0,40));}
 if(name==="promise-chain-setup"){
   function measure(){
     if(dur>=250){promiseDone=null;report();runRows(i+1);return;}
     start=now();r=fn();dur+=now()-start;n++;
   }
   promiseDone=measure;fn();return;
 }
 fn();start=now();
 do{r=fn();n++;dur=now()-start;}while(dur<250);
 report();runRows(i+1);
}
runRows(0);
"""
NODE_PRELUDE = "globalThis.print=(...a)=>console.log(...a);\n"


def calibrated_sources(source):
    """Batch synchronous rows and accumulate Promise setup time between chain completions."""
    bench = "function bench("
    data = "// ---- shared data"
    footer = "var __report ="
    callback = 'p.then(function (v) { s = v; }); return "queued"'
    for marker in (bench, data, footer, callback):
        if source.count(marker) != 1:
            raise ValueError(f"real-world benchmark changed, expected one {marker!r}")
    start = source.index(bench)
    middle = source.index(data, start)
    end = source.index(footer, middle)
    measured = source[:start] + REGISTER + source[middle:end]
    measured = measured.replace(callback, 'p.then(function (v) { s = v; afterPromiseBench(); }); return "queued"')
    shell = measured + RUN_ROWS
    return shell, NODE_PRELUDE + shell


def record(stdout, expected, engine, samples, answers):
    for name, (elapsed, answer) in read_rows(stdout, expected).items():
        if elapsed == 0:
            raise ValueError(f"{engine} returned a zero duration after calibration for {name}")
        if answers.setdefault(name, answer) != answer:
            raise ValueError(f"{engine} returned {answer!r} for {name}, expected {answers[name]!r}")
        samples.setdefault(name, {}).setdefault(engine, []).append(elapsed)


def report(samples, answers):
    ratios = {
        engine: statistics.geometric_mean(min(row["candidate"]) / min(row[engine]) for row in samples.values())
        for engine in ("base", "jsc", "node")
    }
    return {"geomeans": ratios, "times": samples, "results": answers}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("base", type=Path, help="baseline Just release binary")
    cli.add_argument("candidate", type=Path, help="candidate Just release binary")
    cli.add_argument("output", type=Path, help="directory for generated scripts, round outputs and report.json")
    cli.add_argument("--jsc", default=JSC, help="JSC shell (defaults to the macOS system JSC)")
    cli.add_argument("--node", default="node", help="Node executable (defaults to node on PATH)")
    args = cli.parse_args()

    source = (BENCH / "realworld.js").read_text()
    names = re.findall(r'^bench\("([^"]+)",', source, re.MULTILINE)
    expected = set(names)
    if len(names) != 38 or len(expected) != 38:
        raise ValueError("real-world workload list changed, expected 38 distinct names")
    shell, node = calibrated_sources(source)
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    js = out / "realworld-long.js"
    cjs = out / "realworld-long.cjs"
    js.write_text(shell)
    cjs.write_text(node)

    commands = {
        "base": [args.base.resolve(), js],
        "candidate": [args.candidate.resolve(), js],
        "jsc": [args.jsc, js],
        "node": [args.node, "--jitless", cjs],
    }
    engines = list(commands)
    samples, answers = {}, {}
    for round_index in range(5):
        offset = round_index % len(engines)
        for engine in engines[offset:] + engines[:offset]:
            env = os.environ.copy()
            if engine == "jsc":
                env["JSC_useJIT"] = "0"
            run = subprocess.run(commands[engine], env=env, capture_output=True, text=True, timeout=160)
            if run.returncode:
                raise ValueError(f"{engine} exited with {run.returncode} in round {round_index + 1}\n{run.stderr}")
            (out / f"{engine}-{round_index + 1}.txt").write_text(run.stdout)
            record(run.stdout, expected, engine, samples, answers)
        print(f"{round_index + 1} of 5 rounds", flush=True)

    results = report(samples, answers)
    (out / "report.json").write_text(json.dumps(results, indent=2, allow_nan=False) + "\n")
    print(results["geomeans"])


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(str(exc))
