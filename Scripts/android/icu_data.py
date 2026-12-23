#!/usr/bin/env python3
"""ICU data for the Android build (ANDROID.md, "Size").

Swift's Foundation on Android links ICU with its whole data table (icudt76_dat, 34 MB: every locale's names, formats,
collation and break dictionaries, plus 200+ legacy charset converters). Just's Intl needs only a few locales by default,
so the Android library links a trimmed table instead: Sources/JustICUData defines the same symbol, which keeps the
linker from pulling ICU's own data object out of lib_FoundationICU.a.

    icu_data.py extract LIB_FoundationICU.a OUT.dat     # the full table, from the archive the Swift SDK ships
    icu_data.py trim FULL.dat OUT.dat [--locales en,fr] # keep only what the listed locales need (default: en)
    icu_data.py list FULL.dat                           # sizes by tree

What a trimmed table keeps: everything that is not per-locale (Unicode properties, normalization, time zone rules and
metadata, plural / day-period / numbering rules, supplemental data, the root collation, word and line break rules), the
converters for the legacy encodings TextDecoder supports off Darwin (EUC-JP, ISO-2022-JP, Shift_JIS), and, in every tree,
root plus the listed locales with their regional variants and parents. Dropped: other locales, CJK / Southeast Asian
break dictionaries, transliterators, other converters, character names.
"""
import os, re, struct, subprocess, sys, tempfile

ALIGN = 16

def read_items(path):
    d = open(path, 'rb').read()
    hsize = struct.unpack_from('<H', d, 0)[0]
    n = struct.unpack_from('<I', d, hsize)[0]
    ents = [struct.unpack_from('<II', d, hsize + 4 + 8 * i) for i in range(n)]
    names = []
    for no, do in ents:
        e = d.index(b'\0', hsize + no)
        names.append((d[hsize + no:e].decode(), hsize + do))
    items = []
    for i, (nm, off) in enumerate(names):
        end = names[i + 1][1] if i + 1 < n else len(d)
        items.append((nm, d[off:end]))
    return d[:hsize], items

def write_items(path, header, items):
    # Common data: header, then [count, (nameOffset, dataOffset) * count], names, padding, items (16-aligned).
    # Offsets are relative to the table start (just after the header). Names must stay sorted (binary search).
    items = sorted(items, key=lambda x: x[0])
    n = len(items)
    toc = 4 + 8 * n
    names = b''
    name_offs = []
    for nm, _ in items:
        name_offs.append(toc + len(names))
        names += nm.encode() + b'\0'
    pos = toc + len(names)
    pos += (-(len(header) + pos)) % ALIGN
    body = bytearray()
    data_offs = []
    for _, blob in items:
        pad = (-(len(header) + pos + len(body))) % ALIGN
        body += b'\0' * pad
        data_offs.append(pos + len(body))
        body += blob
    out = bytearray(header)
    out += struct.pack('<I', n)
    for a, b in zip(name_offs, data_offs):
        out += struct.pack('<II', a, b)
    out += names
    out += b'\0' * ((-len(out)) % ALIGN)
    assert len(out) - len(header) == pos, (len(out), pos)
    out += body
    out += b'\0' * ((-len(out)) % ALIGN)
    open(path, 'wb').write(out)

LOCALE_RE = re.compile(r'^([a-z]{2,3})(_[A-Za-z0-9]*)*$')
TREES_DROP_ALL = {'translit'}
CONVERTERS_KEEP = re.compile(r'^(euc-jp-2007|ibm-943_|ibm-954_|ibm-33722_|jisx-|ibm-5478_|ibm-1390_|ibm-16684_|ibm-942_)')

def keep_locale(base, locales):
    if base in ('root', 'pool', 'res_index'):
        return True
    m = LOCALE_RE.match(base)
    if not m:
        return None               # not a locale name: decided by the caller
    return m.group(1) in locales

def keep(name, locales):
    parts = name.split('/')[1:]   # drop the icudt76l/ prefix
    leaf = parts[-1]
    base, ext = os.path.splitext(leaf)
    if len(parts) == 1:           # top-level item
        if ext == '.cnv':
            return bool(CONVERTERS_KEEP.match(leaf))
        if leaf in ('unames.icu', 'confusables.cfu', 'confusablesWholeScript.cfu'):
            return False
        if ext == '.res':
            k = keep_locale(base, locales)
            return True if k is None else k
        return True
    tree = parts[0]
    if tree in TREES_DROP_ALL:
        return False
    if tree == 'brkitr':
        if ext == '.dict':
            return False
        if ext == '.res':
            k = keep_locale(base, locales)
            return True if k is None else k
        return True               # the .brk rule files
    if tree == 'coll':
        if leaf == 'ucadata.icu':
            return True
        k = keep_locale(base, locales)
        return True if k is None else k
    k = keep_locale(base, locales)
    return True if k is None else k

def main():
    if len(sys.argv) < 3:
        print(__doc__); sys.exit(2)
    cmd = sys.argv[1]
    if cmd == 'extract':
        lib, out = sys.argv[2], sys.argv[3]
        tools = os.environ.get('LLVM_BIN', '')
        ar = os.path.join(tools, 'llvm-ar') if tools else 'llvm-ar'
        objcopy = os.path.join(tools, 'llvm-objcopy') if tools else 'llvm-objcopy'
        with tempfile.TemporaryDirectory() as t:
            subprocess.check_call([ar, 'x', os.path.abspath(lib), 'icu_packaged_data.cpp.o'], cwd=t)
            subprocess.check_call([objcopy, '-O', 'binary', '--only-section=.rodata.icudt76_dat',
                                   os.path.join(t, 'icu_packaged_data.cpp.o'), os.path.abspath(out)])
        print(f'{out}: {os.path.getsize(out)} bytes')
    elif cmd == 'trim':
        full, out = sys.argv[2], sys.argv[3]
        locales = {'en'}
        if '--locales' in sys.argv:
            locales = set(x.strip().split('_')[0].split('-')[0] for x in sys.argv[sys.argv.index('--locales') + 1].split(',') if x.strip())
            locales.add('en')
        header, items = read_items(full)
        kept = [(nm, b) for nm, b in items if keep(nm, locales)]
        write_items(out, header, kept)
        print(f'{out}: {len(kept)} of {len(items)} items, {os.path.getsize(out)} bytes (locales: {",".join(sorted(locales))})')
    elif cmd == 'list':
        _, items = read_items(sys.argv[2])
        by = {}
        for nm, b in items:
            p = nm.split('/')
            g = p[1] if len(p) > 2 else '(top)'
            by[g] = by.get(g, 0) + len(b)
        for g, s in sorted(by.items(), key=lambda x: -x[1]):
            print(f'{s / 1e6:8.2f} MB  {g}')
    else:
        print(__doc__); sys.exit(2)

if __name__ == '__main__':
    main()
