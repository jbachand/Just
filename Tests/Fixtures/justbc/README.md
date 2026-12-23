# Frozen bytecode corpus

`.justbc` files compiled by each Just release, in `<release>/`, from the scripts in `src/`. Every later build must
run each file itself and get the same transcript as running its source (`FrozenBytecodeTests`), which is what
catches an op whose behavior changed without a new instruction set version (`docs/isa/README.md`).

- `src/` are our own scripts: the `kernel-*` and `closure-*` files are copies of `bench/just/kernels` and
  `bench/just/closures` (copied so a bench edit cannot change a frozen file's source), `features.js` (strict) and
  `sloppy.js` reach as many ops as a script can. They `print`; the test defines `print`.
- At a release, compile every script with that release's CLI into a new folder:
  `for f in src/*.js; do just --compile $f -o <release>/$(basename $f .js).justbc --name $(basename $f); done`.
  Never edit or recompile a folder after its release.
- `uncovered-ops.txt` lists the ops no file of the newest release uses: quickened forms that only exist in memory
  (the VM rewrites a generic op into them at run time), IR-only ops, and ops the corpus does not reach yet.
  `testOpCoverage` fails when a new op is neither reached nor listed, and when a listed op becomes reached.
