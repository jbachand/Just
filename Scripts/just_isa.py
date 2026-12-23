#!/usr/bin/env python3
"""The Just instruction set (ISA) manifest: docs/isa/JUST_ISA.txt.

A .justbc file depends on what its words mean: the op numbers and operand counts (VM/JustOps.swift), the sub-op and
flag vocabularies that ops and code records carry, and the predefined atom table. This script writes all of that,
read from the Swift sources, as one text manifest, and checks it against the manifests of released ISA versions
(docs/isa/released/<major>.<minor>.txt) so that a change to what a file means cannot land without a version bump.

    Scripts/just_isa.py            regenerate docs/isa/JUST_ISA.txt and Sources/Just/Bytecode/ISA.generated.swift
    Scripts/just_isa.py --check    exit 1 if the manifest is stale or the declared version breaks the rules
    Scripts/just_isa.py --freeze   copy the manifest to docs/isa/released/<version>.txt (at a release)

The rules (docs/isa/README.md), against the newest released manifest:
  - an entry that existed changed its number, operand count or value, or is gone  -> the major must go up
  - entries were only added                                                       -> the minor (at least) must go up
  - nothing changed                                                               -> the version must not change
The per-op notes (the trailing comments in JustOps.swift) are reported when they change, but do not decide the
version: the frozen .justbc files from every release (Tests/Fixtures/justbc) are what catch an op whose behavior
changed under the same number and operands.
"""
import os
import re
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
SRC = os.path.join(ROOT, "Sources/Just")
ISA_DIR = os.path.join(ROOT, "docs/isa")
MANIFEST = os.path.join(ISA_DIR, "JUST_ISA.txt")
VERSION_FILE = os.path.join(ISA_DIR, "VERSION")
RELEASED = os.path.join(ISA_DIR, "released")
RECALLED = os.path.join(ISA_DIR, "RECALLED")
SWIFT = os.path.join(SRC, "Bytecode/ISA.generated.swift")

# Files written before the ISA header (container format 2) name the engine build by a source hash. The builds listed
# here were released; their files are read as the ISA version given. Any other format-2 file is refused.
LEGACY_IDENTITIES = [(0x7C9E30EE38E04771, (1, 0), "0.2.0")]

# The sub-op families: the op whose first operand selects an entry of the vocabulary.
SUBOP_FAMILIES = [("pattern", "JustPatSub"), ("classOp", "JustClassSub"), ("asyncOp", "JustAsyncSub"), ("evalOp", "JustEvalSub")]

# Vocabularies a file's words or records carry: (enum, file). Each must exist; add one here when an op or a record
# starts carrying a new one.
VOCABULARIES = [
    ("JustPatSub", "VM/Patterns.swift"),
    ("JustClassSub", "VM/Classes.swift"),
    ("JustClassElem", "VM/Classes.swift"),
    ("JustAsyncSub", "VM/SuspendAsync.swift"),
    ("JustEvalSub", "VM/Eval.swift"),
    ("JustFieldUpd", "VM/Eval.swift"),
    ("JustEvalItemKind", "VM/Eval.swift"),
    ("JustStrChainSub", "VM/Ops16.swift"),
    ("JustRegionKind", "VM/Exceptions.swift"),
    ("JustBCCodeFlag", "Bytecode/BytecodeFormat.swift"),
    ("JustModuleCellKind", "Compiler/EmitModule.swift"),
    ("DynSiteFlag", "Compiler/DynamicScope.swift"),
    ("DynItemFlag", "Compiler/DynamicScope.swift"),
    ("DynRefFlag", "Compiler/DynamicScope.swift"),
]


def die(msg):
    sys.stderr.write("just_isa: " + msg + "\n")
    sys.exit(2)


def read(rel):
    with open(os.path.join(SRC, rel), encoding="utf-8") as f:
        return f.read()


def enum_body(text, name, rel):
    m = re.search(r"\benum\s+" + re.escape(name) + r"\b[^{]*\{", text)
    if not m:
        die("enum %s not found in %s" % (name, rel))
    i, depth = m.end(), 1
    while depth and i < len(text):
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        i += 1
    return text[m.end():i - 1], text[m.start():m.end()]


# ---- ops -----------------------------------------------------------------------------------------------------------

def ops():
    text = read("VM/JustOps.swift")
    body, _ = enum_body(text, "JOp", "VM/JustOps.swift")
    names, notes, n = [], {}, 0
    for line in body.splitlines():
        code, _, comment = line.partition("//")
        code = code.strip()
        if not code.startswith("case "):
            continue
        for part in code[5:].split(","):
            part = part.strip()
            if not part:
                continue
            nm, _, raw = part.partition("=")
            nm = nm.strip()
            if raw.strip():
                if int(raw.strip()) != n:
                    die("JOp.%s: explicit raw value %s out of sequence" % (nm, raw.strip()))
            names.append(nm)
            notes[nm] = " ".join(comment.split())
            n += 1
    # operand counts: the arms of justOperandCount
    fm = re.search(r"func justOperandCount\(_ op: JOp\) -> Int \{(.*?)\n\}", text, re.S)
    if not fm:
        die("justOperandCount not found")
    counts = {}
    for arm in re.finditer(r"case\s+((?:\.\w+\s*,\s*)*\.\w+)\s*:[^\n]*\n\s*return\s+(\d+)", fm.group(1)):
        for nm in re.findall(r"\.(\w+)", arm.group(1)):
            if nm in counts:
                die("JOp.%s appears in two arms of justOperandCount" % nm)
            counts[nm] = int(arm.group(2))
    unknown = set(counts) - set(names)
    if unknown:
        die("justOperandCount names unknown ops: " + ", ".join(sorted(unknown)))
    if len(names) > 256:
        die("JOp has more than 256 cases")
    return [(i, nm, counts.get(nm, 0), notes[nm]) for i, nm in enumerate(names)]


# ---- vocabularies --------------------------------------------------------------------------------------------------

def vocabulary(name, rel):
    body, head = enum_body(read(rel), name, rel)
    out = []
    raw_enum = re.search(r":\s*(U?Int\d*)\s*\{", head)
    n = 0
    for line in body.splitlines():
        code = line.partition("//")[0].strip()
        if code.startswith("static let ") or code.startswith("static var "):
            for nm, val in re.findall(r"(\w+)\s*:\s*[\w.]+\s*=\s*([^,]+?)(?=,\s*\w+\s*:|$)", code[11:]):
                out.append((nm, " ".join(val.split())))
        elif raw_enum and code.startswith("case "):
            for part in code[5:].split(","):
                nm, _, raw = part.strip().partition("=")
                if raw.strip():
                    n = int(raw.strip(), 0)
                out.append((nm.strip(), str(n)))
                n += 1
    if not out:
        die("enum %s (%s) has no constants" % (name, rel))
    return out


# ---- atoms ---------------------------------------------------------------------------------------------------------

def atoms():
    path = os.path.join(ROOT, "Tools/just-atoms/atoms.txt")
    out, nid = [], 1
    for line in open(path, encoding="utf-8"):
        s = line.rstrip("\n")
        if not s.strip() or s.lstrip().startswith("#"):
            continue
        f = s.split(None, 2)
        kind, ident = f[0], f[1]
        rest = f[2] if len(f) > 2 else ""
        if kind == "=":
            out.append(("alias", ident, rest))
        else:
            out.append((str(nid), kind + " " + ident, rest))
            nid += 1
    return out, nid


# ---- the manifest --------------------------------------------------------------------------------------------------
#
# Every entry is one line `section|key|value|note`. key identifies it across versions; value is what a file depends
# on (a change is breaking); note is documentation only.

def entries():
    e = []
    for i, nm, cnt, note in ops():
        e.append(("ops", nm, "%d operands=%d" % (i, cnt), note))
    for name, rel in VOCABULARIES:
        for nm, val in vocabulary(name, rel):
            e.append((name, nm, val, ""))
    atom_list, count = atoms()
    for key, ident, rest in atom_list:
        if key == "alias":
            e.append(("atoms", "=" + ident, rest, ""))
        else:
            e.append(("atoms", key, ident + (" " + rest if rest else ""), ""))
    e.append(("atoms", "count", str(count), "predefined atom count, JA.null included"))
    return e


def parse_version(s):
    m = re.fullmatch(r"(\d+)\.(\d+)", s.strip())
    if not m:
        die("bad ISA version %r" % s)
    return int(m.group(1)), int(m.group(2))


def fmt(v):
    return "%d.%d" % v


def released():
    out = []
    if os.path.isdir(RELEASED):
        for f in os.listdir(RELEASED):
            if f.endswith(".txt"):
                out.append((parse_version(f[:-4]), os.path.join(RELEASED, f)))
    return sorted(out)


def load(path):
    version, rows = None, {}
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n")
        if line.startswith("isa "):
            version = parse_version(line[4:])
        elif "|" in line and not line.startswith("#"):
            sec, key, val, since, note = (line.split("|", 4) + [""] * 5)[:5]
            rows[(sec, key)] = (val, note)
    return version, rows


def since_of(sec, key, val, version, history):
    for v, rows in history:
        r = rows.get((sec, key))
        if r and r[0] == val:
            return v
    return version


def recalled():
    out = []
    if os.path.exists(RECALLED):
        for line in open(RECALLED, encoding="utf-8"):
            line = line.split("#", 1)[0].strip()
            if line:
                ver, _, why = line.partition(" ")
                m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", ver)
                if not m:
                    die("RECALLED: bad version %r" % ver)
                out.append(((int(m.group(1)) << 16) | (int(m.group(2)) << 8) | int(m.group(3)), ver, why.strip()))
    return out


def render_swift(version, ents, history):
    def minor(sec, key, val):
        v = since_of(sec, key, val, version, history)
        return v[1] if v[0] == version[0] else 0
    op_minor = []
    for sec, key, val, _ in ents:
        if sec == "ops":
            op_minor.append(minor(sec, key, val))
    families = []
    for op, enum in SUBOP_FAMILIES:
        table = {}
        for sec, key, val, _ in ents:
            if sec == enum and re.fullmatch(r"\d+", val):
                n = int(val)
                table[n] = min(table.get(n, 255), minor(sec, key, val))
        families.append([table.get(i, 0) for i in range(max(table) + 1 if table else 0)])
    atom_minors = [minor(sec, key, val) for sec, key, val, _ in ents if sec == "atoms" and key.isdigit()]
    counts = [1 + sum(1 for m in atom_minors if m <= k) for k in range(version[1] + 1)]
    def arr(xs):
        rows, line = [], []
        for x in xs:
            line.append(str(x))
            if len(line) == 32:
                rows.append("    " + ", ".join(line) + ","); line = []
        if line:
            rows.append("    " + ", ".join(line) + ",")
        return "[\n" + "\n".join(rows) + "\n]" if rows else "[]"
    rec = recalled()
    out = [
        "// ISA.generated.swift — GENERATED by Scripts/just_isa.py from docs/isa/VERSION, docs/isa/released/ and the",
        "// sources. DO NOT EDIT. The ISA a .justbc file is written for (docs/isa/README.md).",
        "",
        "nonisolated let justISAMajor: UInt16 = %d" % version[0],
        "nonisolated let justISAMinor: UInt16 = %d" % version[1],
        "",
        "/// The minor of this major each op arrived in, by `JOp` raw value.",
        "nonisolated let justISAOpMinor: [UInt8] = " + arr(op_minor),
        "",
        "/// The minor each sub-op arrived in, by sub value: " + ", ".join(op for op, _ in SUBOP_FAMILIES) + ".",
        "nonisolated let justISASubOpMinor: [[UInt8]] = [",
    ]
    for (op, _), t in zip(SUBOP_FAMILIES, families):
        out.append("    " + arr(t).replace("\n", "\n    ") + ",  // " + op)
    out += [
        "]",
        "",
        "/// The predefined atom count at each minor of this major (JA.null included).",
        "nonisolated let justISAAtomCountAtMinor: [UInt32] = [" + ", ".join(map(str, counts)) + "]",
        "",
        "/// Format-2 files (before the ISA header): released engine builds and the ISA their files are read as.",
        "nonisolated let justISALegacyIdentities: [(identity: UInt64, major: UInt16, minor: UInt16, release: String)] = [",
    ]
    for ident, (ma, mi), rel_ in LEGACY_IDENTITIES:
        out.append("    (0x%016x, %d, %d, \"%s\")," % (ident, ma, mi, rel_))
    out += [
        "]",
        "",
        "/// Compiler releases whose files are refused (docs/isa/RECALLED): major << 16 | minor << 8 | patch, and why.",
        "nonisolated let justISARecalledCompilers: [(version: UInt32, why: String)] = [",
    ]
    for code, ver, why in rec:
        out.append("    (0x%06x, \"%s: %s\")," % (code, ver, why.replace("\\", "\\\\").replace('"', '\\"')))
    out += ["]", ""]
    return "\n".join(out)


def render(version, ents, history):
    lines = [
        "# Just ISA manifest. Generated by Scripts/just_isa.py from the Swift sources; do not edit.",
        "# section|key|value|since|note. A .justbc file depends on every value here (docs/isa/README.md).",
        "isa " + fmt(version),
        "",
    ]
    for sec, key, val, note in ents:
        since = version
        for v, rows in history:          # the first released version that has this entry with this value
            r = rows.get((sec, key))
            if r and r[0] == val:
                since = v
                break
        lines.append("|".join([sec, key, val, fmt(since), note]))
    return "\n".join(lines) + "\n"


def main(argv):
    if not os.path.exists(VERSION_FILE):
        die("missing " + os.path.relpath(VERSION_FILE, ROOT))
    version = parse_version(open(VERSION_FILE).read())
    rel = released()
    history = [(v, load(p)[1]) for v, p in rel]
    ents = entries()
    text = render(version, ents, history)
    swift = render_swift(version, ents, history)

    if "--freeze" in argv:
        os.makedirs(RELEASED, exist_ok=True)
        dest = os.path.join(RELEASED, fmt(version) + ".txt")
        if os.path.exists(dest):
            die(os.path.relpath(dest, ROOT) + " already exists")
        open(dest, "w").write(text)
        print("froze ISA " + fmt(version))
        return 0

    problems, notes = [], []
    if rel:
        last_v, last_rows = history[-1]
        now = {(s, k): (v, n) for s, k, v, n in ents}
        changed = sorted(k for k, r in last_rows.items() if k in now and now[k][0] != r[0])
        removed = sorted(k for k in last_rows if k not in now)
        added = sorted(k for k in now if k not in last_rows)
        notes = sorted(k for k, r in last_rows.items() if k in now and now[k][0] == r[0] and now[k][1] != r[1])
        breaking = changed + removed
        if breaking and version[0] <= last_v[0]:
            problems.append("breaking change against ISA %s needs a new major in docs/isa/VERSION: %s" % (
                fmt(last_v), ", ".join("%s.%s" % k for k in breaking[:12]) + (" ..." if len(breaking) > 12 else "")))
        elif added and not breaking and version <= last_v:
            problems.append("new entries since ISA %s need a new minor in docs/isa/VERSION: %s" % (
                fmt(last_v), ", ".join("%s.%s" % k for k in added[:12]) + (" ..." if len(added) > 12 else "")))
        elif not added and not breaking and version != last_v:
            problems.append("docs/isa/VERSION is %s but nothing changed since ISA %s" % (fmt(version), fmt(last_v)))
        if version < last_v:
            problems.append("docs/isa/VERSION %s is older than released %s" % (fmt(version), fmt(last_v)))
        if version[0] > last_v[0] and version[1] != 0:
            problems.append("a new major starts at minor 0 (%d.0)" % version[0])

    if "--check" in argv:
        old = open(MANIFEST).read() if os.path.exists(MANIFEST) else ""
        if old != text:
            problems.append("docs/isa/JUST_ISA.txt is stale: run Scripts/just_isa.py")
        old_swift = open(SWIFT).read() if os.path.exists(SWIFT) else ""
        if old_swift != swift:
            problems.append("Sources/Just/Bytecode/ISA.generated.swift is stale: run Scripts/just_isa.py")
        for k in notes:
            print("note changed: %s.%s" % k)
        for p in problems:
            print("ISA: " + p)
        print(("ok " if not problems else "FAIL ") + "ISA " + fmt(version))
        return 1 if problems else 0

    os.makedirs(ISA_DIR, exist_ok=True)
    open(MANIFEST, "w").write(text)
    open(SWIFT, "w").write(swift)
    for p in problems:
        print("ISA: " + p)
    print("wrote docs/isa/JUST_ISA.txt (ISA %s, %d entries)" % (fmt(version), len(ents)))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
