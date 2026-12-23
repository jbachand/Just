# Contributing to Just

Thank you for looking at Just. This page says what a change needs before it can be merged.

## Ground rules

- **No dependencies.** The library imports Foundation and system modules only. Do not add a package dependency.
- **Correctness is measured, not argued.** The references are the ECMAScript specification, test262, and, for
  things a script can observe but the specification leaves open (error message text, `Error.stack` format,
  property order), the behaviour of JavaScriptCore. Matching the internals of any other engine is not a goal.
- **Every behaviour change comes with a test** in `Tests/JustTests`. A bug fix adds the case that failed.
- **One concern per pull request.** A fix and a refactor are two pull requests.
- **Performance claims come with numbers**: the benchmark, the machine, before and after.
- **Match the file you are editing** in naming, layout and comment style. Comment why, not what.

## Build and test

```sh
swift build --build-tests
swift test --skip-build --filter '^JustTests\.'
```

- Requires macOS 15 or later and a recent Swift toolchain (development uses Swift 6.4).
- Some tests compare against the system `jsc` shell, a test262 checkout or other local files, and skip when those
  are missing. A skip is not a failure, but say in the pull request what was skipped.
- Slow sweeps run only with `JUST_SLOW=1`.

## Rules for particular areas

- **Instructions (`VM/JustOps.swift`), sub-op tables or the atom table.** `.justbc` files depend on them. Run
  `Scripts/just_isa.py` and change `docs/isa/VERSION` as it says: adding something needs a new minor version,
  changing or removing something a new major version, which stops every older file from loading. Prefer adding a
  new instruction to changing an existing one. `ISAManifestTests` fails when the manifest is stale, and
  `FrozenBytecodeTests` runs the files earlier releases wrote (`Tests/Fixtures/justbc`), which must give the same
  results as their source. Other compiler and VM changes need nothing.
- **Public API (`Sources/Just/API`).** Update `API.md` and, if the change affects a sample, the sample in both the
  document and `Tests/JustTests/DocSamplesTests.swift`. Every code sample in the documentation must be in that test
  file and pass. State the ownership of every new parameter and result (borrowed, owned or consumed) in the doc
  comment.
- **Generated files** (`*.generated.swift`). Change the generator under `Tools/` and regenerate; do not edit the
  output by hand.
- **Isolation.** Every top-level declaration in the library is marked `nonisolated`, so the sources also compile
  inside an app target whose default isolation is the main actor. Keep that for new declarations.
- **Memory.** Engine records are managed by hand. A change that touches reference counts should be run in a debug
  build with `JUST_POISON=1`, which poisons freed memory so that a use after free crashes at once.

## What needs an issue first

- Changes to the value representation, object layout, instruction set, calling convention or memory management.
- New public API, or changes to existing public API.
- A new subsystem, or support for a new platform.

Open an issue that describes the problem and the proposed change before writing the code.

## What is usually declined

- Refactors with no functional or measured benefit.
- Large changes without tests or without an explanation of how they were verified.
- Generated or bulk patches that the author has not reviewed line by line.

## Pull requests

1. Branch from `main`.
2. Make the change and add tests. Run the test command above.
3. Write a commit message that says what changed and why, in plain words.
4. Open the pull request. Describe how you tested it and list anything that was skipped.

## Security problems

Do not open a public issue for a security problem. Follow [SECURITY.md](SECURITY.md).

## Licence

By contributing you agree that your contribution is licensed under the terms in `LICENSE`.
