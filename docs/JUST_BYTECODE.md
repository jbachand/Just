# Just bytecode files (`.justbc`): the ahead-of-time compiler

Compile a JavaScript file (a web SDK build, an app bundle) to Just bytecode at build time, ship the file, and run it
with no parsing or compiling on the device. Code: `Sources/Just/Bytecode/`. Tests: `Tests/JustTests/BytecodeTests.swift`,
`BytecodeSDKTests.swift`. Proof script: `bench/just/aot/sdk_check.sh`.

## Using it

Build time, command line:

```sh
just --compile sdk.js                         # writes sdk.justbc next to it
just --compile sdk.js -o out/sdk.justbc --name https://cdn.example.com/sdk.js
just --compile sdk.js --strict                # compile as a strict script
just --compile sdk.js --strip-source          # leave the source text out (see "Source text")
just --bc-info sdk.justbc                     # header: script name, engine build, sizes; exit 1 if this build cannot load it
just sdk.justbc                               # run it (told from a script by its first bytes)
```

Build time, Swift (any thread, needs no runtime of yours):

```swift
var o = JustBytecode.CompileOptions(filename: "https://cdn.example.com/sdk.js")
let file: Data = try JustBytecode.compile(source: text, options: o)     // throws JustBytecodeError
```

Run time, in a `JustContext` on its runtime's thread:

```swift
do {
    let v = try ctx.eval(bytecode: file)            // or eval(bytecode: UnsafeRawBufferPointer) for a mapped file
    defer { ctx.release(v) }
    if v.isException { let e = ctx.takeException(); ... }
} catch {                                            // JustBytecodeError: nothing has run
    let v = ctx.eval(source: text, filename: name)   // fall back to the source if you ship it
}
```

`eval(bytecode:filename:)` has `eval(source:filename:)`'s contract: an owned completion value, `.exception` when the
script threw, global declarations instantiated the same way. `filename` (optional) replaces the name the file was
compiled under in stacks and diagnostics. It throws a `JustBytecodeError` only for a file that cannot be loaded, and
always before any of the script has run.

Without a runtime: `JustBytecode.isBytecode(data)`, `JustBytecode.validate(data)` (container, engine build, checksum),
`JustBytecode.info(of: data)` (script name, source hash, function count, `isCompatible`), `JustBytecode.sourceHash(text)`
(compare with `info.sourceHash` to skip recompiling an unchanged script), `JustBytecode.engineIdentity`.

## Rules for a host

1. **One engine build.** A file loads only on the engine build that wrote it. The instruction set and the lowering are
   not a stable ABI: fused and quickened ops are added and reshaped all the time. The header carries the build's
   identity and a load from any other build throws `.engineMismatch`. Compile in the same build step that builds the
   app, and either ship the source as a fallback or treat a mismatch as a build error.
2. **Trusted input.** The VM does not verify instruction streams. A bytecode file is as trusted as native code: load
   only files your own build produced (app bundle resources). Never load one that was downloaded or that a page or
   user supplied. The loader does check the container, the checksum, every count and index and the instruction
   framing, so a damaged file is refused instead of read out of bounds, but that is not a security boundary.
3. **One script or one module.** A file holds one classic script (what a `<script src>` runs: UMD, IIFE and global
   builds) or, with `CompileOptions.module`, one ES module (its functions plus the request / import / export tables).
   `JustBytecode.Info.module` tells them apart. A module file is refused by `eval(bytecode:)`: modules run through the
   module loader, which asks the runtime's `scriptCodeCache` (`bytecode(forModule:url:)`). Imports are linked as usual,
   each dependency from its own file or source.
4. **One load per realm.** A load belongs to the realm it was made in (object-literal templates are born on that
   realm's `Object.prototype`). To run the same file in another realm, call `eval(bytecode:)` there too.
5. **Function bodies are compiled eagerly.** That is the point: nothing is left to parse at run time. The file holds
   every function of the script.

## Source text

By default the file contains the script's source text, because three things read it at run time:
`Function.prototype.toString`, the quoted expression in error messages (`undefined is not an object (evaluating
'a.b')`), and line and column numbers in `Error.stack`. With the source in the file, all three are identical to a
source run. `--strip-source` (`CompileOptions.includeSource = false`) leaves it out: the file is smaller and holds no
readable JavaScript, the script still runs, but those three have nothing to read. Strip only a script that does not
depend on them (some libraries inspect `fn.toString()`).

## What the file holds

Header (64 bytes, little-endian):

| Offset | Size | Field |
|---|---|---|
| 0 | 8 | magic `JUSTBC\r\n` |
| 8 | 4 | container format version (1) |
| 12 | 4 | flags: bit 0 strict script, bit 1 source text present |
| 16 | 8 | engine identity |
| 24 | 4 | lowering passes used: bit 0 borrow, 1 fuse, 2 escape, 3 register |
| 28 | 4 | predefined atom count of the writing build |
| 32 | 8 | FNV-1a 64 of the source text |
| 40 | 4 | source byte length |
| 44 | 4 | number of functions; the entry script is the last |
| 48 | 4 | number of names |
| 52 | 4 | total file length |
| 56 | 8 | checksum of bytes 64 to the end |

Then, in order:

- the script's name (u32 length, UTF-8, padded to 4 bytes);
- the names: for each, u32 `length | wide << 31`, then Latin-1 bytes or UTF-16LE units, padded to 4;
- the source text (if present), padded to 4;
- one record per function, children before parents, the script last. Record layout: the comment at the top of
  `Bytecode/BytecodeWrite.swift`. Numbers in a record are LEB128, signed ones zigzag.

A function record is the engine's `JustCode` as the compiler leaves it: the register-form instruction words after
every lowering pass, the frame facts (argument, local and stack counts), closure variables, child functions, the
source position table, try regions and borrow marks, tagged-template sites, the script's global declarations, and the
shape of each object-literal template. Inline caches are stored empty (they fill at run time, as after a compile).

### Names and relocation

Property and variable names are atoms: 32-bit ids of one heap. Predefined atoms (the engine's own table) and integer
atoms mean the same in every heap of one build. Every other name gets its id when it is first interned, so the ids
in compiled words are private to the heap that compiled them.

In a file, such a name is `predefinedAtomCount + row`, where `row` is its row in the names section. Loading interns
each name in the loading heap and patches every word that holds one. A word can hold an atom whole or packed with
flag bits (`atom << 2 | sub`), so each relocation says which word, at which bit, which name.

The compiler does not keep a table of "which operand of which op is an atom": the emitter, the fusion pass and the
sub-op families decide that in many places, and a table would silently miss the next fused op. It finds the atoms by
construction instead. The source is compiled twice, on two scratch heaps whose dynamic atom ids differ by a fixed
amount (three dead ids are put ahead of the first dynamic one in the second heap). A word that is equal in both
compiles holds no dynamic atom. A word that differs by exactly `3 << s` holds one at bit `s`. Any other difference
means the compiled code depends on atom values in a way the file cannot express, and the compile fails with
`.notRelocatable` instead of writing a wrong file.

Every compile is then proved (`CompileOptions.verify`, on by default): the file is loaded into a third heap with yet
another numbering, the source is compiled directly on that heap, and the two results are compared record by record,
word by word. A file that `compile` returns is therefore known to load to exactly the code a source compile makes.

### Engine identity

`justBytecodeIdentity` mixes the container version and the predefined atom count with `justBytecodeSourceHash`, a hash
of the sources that decide what a compile emits and what the VM does with it (`Parser/`, `Compiler/`, `Lower/`, `VM/`,
`Bytecode/`, and the code, atom-table, script-binding and template records in `Runtime/`).

**After editing any of those, run `Scripts/update_just_bytecode_identity.sh`** (it rewrites
`Bytecode/BytecodeIdentity.generated.swift`). `BytecodeTests.testIdentityIsCurrent` fails when the hash is stale. Every
`.justbc` built before the change is then refused and must be recompiled, which is the intent.

## Proof on real SDKs

`bench/just/aot/sdk_check.sh <folder>` compiles every `*.js` in a folder and, for each, loads it twice in fresh
window-scoped runtimes, once from source and once from the bytecode file, and requires identical transcripts: the
completion value or exception (with its stack), the shape of everything the script put on the global (names, types,
arities and the text of every function, four levels deep), the output of a driver script that uses the library
(`bench/just/aot/drivers/<name>.driver.js`, with virtual time for timers), and the console. Third-party bundles are
not kept in this repository; copy them from `node_modules`.

Measured 2026-12-15 on the development Mac (release build, best of 7 fresh runtimes; "load" is the whole
`eval` call, so it includes running the SDK's own top-level code, which is the same work on both sides):

| SDK | source | bytecode | functions | load from source | load from bytecode | speedup | same results |
|---|---|---|---|---|---|---|---|
| axios.min.js | 54311 | 150804 | 416 | 8.89 ms | 0.97 ms | 9.2x | yes |
| dayjs.min.js | 7160 | 22370 | 58 | 1.34 ms | 0.13 ms | 10.1x | yes |
| immutable.min.js | 65332 | 185809 | 695 | 11.39 ms | 0.97 ms | 11.7x | yes |
| jquery.min.js | 89476 | 263774 | 607 | 15.32 ms | 1.29 ms | 11.9x | yes |
| lodash.js | 544098 | 692476 | 692 | 15.69 ms | 2.07 ms | 7.6x | yes |
| lodash.min.js | 73015 | 217254 | 692 | 15.15 ms | 1.96 ms | 7.7x | yes |
| posthog.array.full.js | 674879 | 1875456 | 3939 | 104.26 ms | 15.91 ms | 6.6x | yes |
| posthog.array.js | 334426 | 955751 | 2056 | 57.23 ms | 10.47 ms | 5.5x | yes |
| react-dom.production.min.js | 131882 | 339502 | 494 | 19.90 ms | 1.96 ms | 10.2x | yes |
| react.production.min.js | 10737 | 29394 | 88 | 1.74 ms | 0.17 ms | 10.4x | yes |
| rxjs.umd.min.js | 88037 | 257917 | 1020 | 15.76 ms | 1.27 ms | 12.4x | yes |

Sizes are bytes. All eleven builds give the same transcript from bytecode as from source.

The PostHog driver initialises the SDK headless, captures events, identifies a user, sets groups and super
properties, overrides feature flags, opts out and in, resets, and lets the request queue flush against stubbed
`fetch` / `sendBeacon`; the events and request shapes are the same from source and from bytecode.

## Size

A bytecode file is larger than the minified source it came from (about 2.8x to 3.1x for minified builds, 1.3x for unminified lodash; PostHog `array.full.js` is 675 KB of source and a 1.88 MB file, or 1.20 MB with the source stripped). Minified JavaScript is a dense
encoding of a program; register-form words with position tables are not. Where size matters more than keeping
`toString` and error excerpts, strip the source. The files compress well in an app archive.

## Limits and next steps

- `just --compile` writes classic scripts only; module files are made through `CompileOptions.module`.
- A module file always keeps its source.
- Lazy function bodies are not stored: a file is always fully compiled.
- A symbol or private-name atom in compiled code, a heap constant, or a filled inline cache would be refused with
  `.unsupported`; the compiler produces none of them today.
- No cross-build compatibility, by design (see "One engine build").
