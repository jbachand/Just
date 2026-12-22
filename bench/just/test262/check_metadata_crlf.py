"""Run the Test262 harness against a CRLF fixture, preserving its JavaScript source."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {Path(sys.argv[0]).name} path/to/just_test262")
    runner = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="just-t262-crlf-") as temp:
        root = Path(temp)
        harness = root / "harness"
        tests = root / "test"
        harness.mkdir()
        tests.mkdir()
        (harness / "assert.js").touch()
        (harness / "sta.js").touch()
        (harness / "crlf-include.js").write_text("var reachedInclude = true;\n", encoding="utf-8")
        lines = [
            "/*---",
            "flags: [noStrict]",
            "includes: [crlf-include.js]",
            "---*/",
            "with ({}) { if (!reachedInclude) throw new Error('missing include'); }",
            "function preserveSource() {",
            "  return true;",
            "}",
            r"if (preserveSource.toString() !== 'function preserveSource() {\r\n  return true;\r\n}')",
            "  throw new Error('source line endings changed');",
            "",
        ]
        (tests / "metadata-crlf.js").write_bytes("\r\n".join(lines).encode("utf-8"))
        results = root / "results.txt"
        subprocess.run(
            [str(runner), "--out", str(results)],
            env={**os.environ, "T262_DIR": str(root)},
            check=True,
        )
        verdict = results.read_text(encoding="utf-8").splitlines()[-1]
        if not verdict.startswith("PASS\tmetadata-crlf.js\t"):
            raise SystemExit(verdict)
        print("PASS CRLF metadata flags, includes, and source line endings")


if __name__ == "__main__":
    main()
