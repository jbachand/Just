# Security policy

## Reporting a vulnerability

Report security problems privately. Do not open a public issue, pull request or discussion for them.

Use GitHub's private vulnerability reporting on this repository, <https://github.com/jbachand/Just>: open the
**Security** tab and choose **Report a vulnerability**. The report is visible only to you and the maintainer,
Jeff Bachand. There is no e-mail address for reports.

Please include:

- the commit or version you tested, the platform and the Swift version;
- a script or program that reproduces the problem, as small as you can make it;
- what happens (crash log, sanitizer output) and what you expected;
- whether the problem is already public anywhere.

You will get an acknowledgement, and then updates as the report is investigated. Please allow time for a fix to be
released before you publish details. Reporters are credited in the changelog unless they ask not to be.

## Supported versions

Just has no tagged release yet. Fixes are made on the `main` branch only.

## What counts as a vulnerability

Just is written in Swift but manages the memory of JavaScript values by hand, so memory-safety bugs are possible.
The following are treated as security problems when JavaScript source text given to `eval(source:)` or
`evaluateModule(source:url:)` can cause them:

- memory corruption: use after free, out-of-bounds read or write, type confusion;
- reading memory that does not belong to the script's own values;
- escaping `JustOptions.memoryLimit` or the interrupt hook in a way that the embedder cannot stop.

## What does not

- **Bytecode files.** A `.justbc` file is trusted input, like native code. The loader checks the container, the
  checksum and the instruction framing, but it does not verify that the instructions are safe. Loading a file that
  your own build did not produce is not supported, and a crash caused by a crafted file is not a vulnerability.
- **Misuse of the embedding API.** Releasing a value twice, using a value after `teardown()`, or calling a runtime
  from the wrong thread is undefined behaviour in a release build. These are bugs in the embedding program.
- **Denial of service that the limits cover.** A script that loops forever or allocates until the memory limit is
  expected behaviour; use `interruptHook` and `memoryLimit`. A script that hangs or exhausts memory despite those
  limits is worth reporting.
- **What native functions do.** Anything you expose with `registerNativeFunction` runs with your program's rights.
- **Assertion failures in debug builds** that cannot be reached in a release build.

## Running untrusted scripts

Just has not had an independent security review. It is an interpreter, not a sandbox. If you run scripts you do
not trust:

- set `JustOptions.memoryLimit` and an `interruptHook`;
- expose as few native functions as possible, and validate every argument in them;
- leave `JustOptions.globalScope` at `.none` unless the script needs the web-style surface (with `.window`, a
  script can reach whatever network and storage hosts the program has installed);
- consider running the interpreter in a separate process with reduced rights.
