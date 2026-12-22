#!/usr/bin/env python3
"""Compare Just with no-JIT JSC and jitless Node on the 38 real-world and 16 H2H workloads."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile

BENCH = Path(__file__).resolve().parents[2]
JSC = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc"
GC_ROWS = {"gc-5K", "gc-20K"}  # The shells expose different explicit-GC APIs.


def long_h2h(source):
    # Change only the two timing loops. Check the matches so harness changes fail visibly.
    for old, new, count in (
        ("q < REP;", "(q === 0 || q % 10 !== 0 || now() - t < 250);", 1),
        ("++q < REP ?", "(++q % 10 !== 0 || now() - t < 250) ?", 1),
        ("(now() - t) / REP", "(now() - t) / q", 2),
        ("toFixed(2)", "toFixed(5)", 2),
    ):
        if source.count(old) != count:
            raise ValueError(f"H2H timing harness changed, expected {count} occurrences of {old!r}")
        source = source.replace(old, new)
    return source


def read_rows(stdout, expected):
    rows = {}
    for line in stdout.splitlines():
        if line == f"done {len(expected)} kernels":
            continue
        fields = line.split("\t", 2)
        if len(fields) != 3:
            raise ValueError(f"unrecognized output {line!r}")
        name, elapsed, answer = fields
        if name not in expected or name in rows or elapsed == "ERR":
            raise ValueError(f"unexpected, duplicate or failed workload {line!r}")
        ms = float(elapsed)
        if not math.isfinite(ms) or ms < 0:
            raise ValueError(f"invalid timing {line!r}")
        rows[name] = (ms, answer)
    if expected != rows.keys():
        raise ValueError(f"missing rows {sorted(expected - rows.keys())}")
    return rows


def run_suite(source, expected_count, args, binaries, temp):
    suite = source.stem
    program = source.read_text()
    names = re.findall(r'^bench(?:Async)?\("([^"]+)",', program, re.MULTILINE)
    expected = set(names)
    skipped = GC_ROWS if suite == "h2h" else set()
    if len(names) != len(expected) or len(expected - skipped) != expected_count or not skipped <= expected:
        raise ValueError(f"{suite} workload list changed; check the comparison set")
    if suite == "h2h" and args.long_h2h:
        program = long_h2h(program)
    shell_file = temp / source.name
    shell_file.write_text(program)
    node_file = temp / (suite + ".cjs")
    node_file.write_text("globalThis.print=(...a)=>console.log(...a);\n" + program)
    engines = list(binaries)
    samples = {name: {engine: [] for engine in engines} for name in names if name not in skipped}
    answers = {}
    for i in range(args.rounds):
        offset = i % len(engines)
        order = engines[offset:] + engines[:offset]
        print(f"{suite} round {i+1}/{args.rounds} ({', '.join(order)})", flush=True)
        for engine in order:
            cmd = [binaries[engine], "--jitless", node_file] if engine == "node" else [binaries[engine], shell_file]
            env = {**os.environ, "JSC_useJIT": "0"} if engine == "jsc" else None
            proc = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=300)
            if proc.returncode:
                raise ValueError(f"{suite} round {i+1} {engine} exited {proc.returncode}: {proc.stderr.strip()}")
            try:
                rows = read_rows(proc.stdout, expected)
                for name, (ms, answer) in rows.items():
                    if name in skipped:
                        continue
                    if answers.setdefault(name, answer) != answer:
                        raise ValueError(f"{name} returned {answer!r}, expected {answers[name]!r}")
                    samples[name][engine].append(ms)
            except ValueError as exc:
                raise ValueError(f"{suite} round {i+1} {engine}: {exc}") from exc
    best = {name: {engine: min(vals) for engine, vals in data.items()} for name, data in samples.items()}
    zero = {engine: [name for name, row in best.items() if row[engine] == 0] for engine in engines}
    ratios = {}
    for engine in ("jsc", "node"):
        missed = sorted(set(zero["just"] + zero[engine]))
        ratio = None if missed else statistics.geometric_mean(row["just"] / row[engine] for row in best.values())
        ratios[engine] = ratio
        value = f"{ratio:.4f}x" if ratio is not None else f"unavailable (below resolution: {', '.join(missed)})"
        print(f"{suite} ({expected_count} verified rows) Just/{engine} best-time geomean {value}")
    return {"geomeanJustOver": ratios, "belowResolution": zero, "answers": answers, "samplesMs": samples}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("just", type=Path, help="path to a release Just binary")
    cli.add_argument("--jsc", default=JSC, help="JSC shell path (defaults to the macOS system JSC)")
    cli.add_argument("--node", default="node", help="Node executable or path")
    cli.add_argument("--rounds", type=int, default=5, help="rotated rounds per suite (default 5)")
    cli.add_argument("--long-h2h", action="store_true", help="time each H2H row for at least 250 ms, including async rows")
    cli.add_argument("--json", type=Path, help="also write per-round millisecond samples, answers and geomeans")
    args = cli.parse_args()
    if args.rounds < 1:
        cli.error("--rounds must be positive")
    binaries = {"just": str(args.just.resolve()), "jsc": args.jsc, "node": args.node}
    for engine, command in binaries.items():
        binaries[engine] = shutil.which(command)
        if binaries[engine] is None:
            cli.error(f"missing {engine} executable: {command}")
    report = {"executables": binaries, "justSha256": hashlib.sha256(args.just.read_bytes()).hexdigest(),
              "rounds": args.rounds, "longH2H": args.long_h2h, "suites": {}}
    with tempfile.TemporaryDirectory() as temp:
        for source, count in [(BENCH / "realworld.js", 38), (BENCH / "just/perf/h2h.js", 16)]:
            report["suites"][source.stem] = run_suite(source, count, args, binaries, Path(temp))
    if args.json:
        args.json.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(str(exc))
