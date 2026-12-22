# Third-party notices

Just is licensed under the MIT License (see `LICENSE`). Parts of it derive from, are generated from, or were
checked against other projects. This file lists each one: what it is, where it is in this repository, its
licence, and the notice that licence requires. "Not determined" means the origin could not be established from
the repository and has not been guessed.

Licence texts below were taken from the upstream sources on 2026-12-21.

## Summary

| Component | Where in the tree | Licence | Status |
|---|---|---|---|
| QuickJS (Fabrice Bellard, Charlie Gordon) | `Sources/Just/RegExp/` (opcode format, compiler, backtracking VM), `Sources/Just/Util/CUtils.swift`, and logic in `Runtime/Shape.swift`, `Runtime/Cycles.swift`, `Runtime/Free.swift`, `Compiler/` scope resolution, `Parser/Token.swift`, `Parser/Lexer*.swift`, `Runtime/BigInt.swift`, reached through JeffJS | MIT | Derived code. Notice in `LICENSE` and section 1. |
| Unicode Character Database 17.0.0 and emoji 17.0 data | `Sources/Just/Unicode/UnicodeData.generated.swift` | Unicode License v3 | Generated data. Notice in section 2. |
| Unicode CLDR (small hand-entered subsets) | `Sources/Just/Intl/IntlLocaleID.swift` (locale alias subset), `Intl/IntlText.swift` (English list, relative-time and field-name patterns), `Intl/IntlCollate.swift` (plural rules for a few locales) | Unicode License v3 | Data subsets. Covered by the notice in section 2. |
| WHATWG Encoding Standard data | `Tools/brg04/encodings.json`, `Tools/brg04/indexes/index-*.txt` (copies of the published files), `Sources/Just/DOM/EncodingTables.generated.swift` (generated from them) | CC BY 4.0; BSD 3-Clause where incorporated into source code | Copied data. Notice in section 3. |
| WHATWG HTML Standard named character references | `Sources/Just/DOM/HTMLEntities.swift` | CC BY 4.0; BSD 3-Clause where incorporated into source code | Generated data. Notice in section 3. |
| Web IDL definitions (WHATWG and W3C specifications) | `Sources/Just/Bindings/Web.generated.swift`, generated from IDL written for Just | Not determined | The IDL was written for Just following the specifications and WebKit's member order; whether any fragment was copied verbatim from a specification or from WebKit was not checked file by file. |
| test262 (Ecma International) | `Tests/JustTests/RegExpTests.swift` (cases taken from the test262 RegExp directories, rewritten as Swift assertions); `bench/just/test262/baseline/` (result lists that name test262 files) | BSD 3-Clause (test262 licence) | Adapted test cases. No test262 file is in the tree; the runners read a separate checkout. Notice in section 4. |
| web-platform-tests | `Tests/JustTests/URLInterfaceTests.swift`, `EncodingTests.swift`, `StorageTests.swift`, `EventsTests.swift`, `WHATWGURLTests.swift` (cases ported or rewritten as Swift assertions) | BSD 3-Clause | Adapted test cases. No WPT file is in the tree. Notice in section 5. |
| WebKit / JavaScriptCore behaviour captures | `Tests/JustTests/Golden/*.jsc.txt`, `*.webkit.txt`, `Tests/JustTests/JscCapturedTexts.swift`; error message strings in `Sources/Just/Runtime/ErrorText.swift` match JavaScriptCore's wording by design | Not applicable to output; WebKit itself is LGPL 2 / BSD | Output captured by running the macOS system `jsc` and WKWebView, and message strings that match it. No WebKit source file was found in the tree. Whether matching message strings need more than this acknowledgement is a legal question that has not been answered. |
| Number formatting and parsing | `Sources/Just/Util/Dtoa.swift`, `DtoaTables.swift` | MIT (Just's own) | Own implementation of published algorithms (Burger and Dybvig free-format printing, Giulietti's Schubfach, Clinger's fast path, Eisel and Lemire); the power-of-ten table is computed by a script. No third-party code found. No notice required. |
| Punycode | `Sources/Just/Net/WHATWGURL.swift` | MIT (Just's own) | Implements the algorithm of RFC 3492. Whether it was written with the RFC's sample code as a model: not determined. |
| WebAssembly | `Sources/Just/Wasm/` | MIT (Just's own) | Written against the WebAssembly Core 2.0 specification. The official spec test suite is not in the tree. |
| V8, Node.js | none | none | Used as a reference: some expected test answers were checked against Node. No code or test file copied, as far as found. |
| html5lib-tests | none | none | A test reads the corpus from disk when present and skips otherwise. Not in the tree. |
| Benchmark workloads | `bench/realworld.js`, `bench/just/kernels/`, `bench/just/perf/` | MIT (Just's own) | Written in this project (`bench/realworld.js` was first committed 2026-09-05); no third-party header or banner found in them. |
| Third-party JavaScript libraries (lodash, React, axios, jQuery and others) | none | none | `bench/just/aot/drivers/*.driver.js` are small driver scripts written for Just that exercise those libraries; the libraries themselves are not in the tree. |

## 1. QuickJS

Just includes code derived from QuickJS (https://bellard.org/quickjs/) by way of JeffJS, a Swift port of QuickJS
by the author of Just. The regular-expression bytecode format, compiler and matcher, the byte and UTF-8 helpers,
and parts of the object-shape, cycle-collection and scope-resolution logic follow QuickJS.

The licence below is the `LICENSE` file of the QuickJS repository. Individual QuickJS source files carry
copyright years from 2017 up to 2025, depending on the file and the release; which QuickJS release JeffJS was
ported from is not determined.

```
QuickJS Javascript Engine

Copyright (c) 2017-2021 Fabrice Bellard
Copyright (c) 2017-2021 Charlie Gordon

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## 2. Unicode data files (UCD, emoji, CLDR)

`Sources/Just/Unicode/UnicodeData.generated.swift` is generated from the Unicode Character Database 17.0.0
(https://www.unicode.org/Public/17.0.0/ucd/UCD.zip) and the emoji 17.0 sequence files. The Intl files named in
the summary contain small subsets of Unicode CLDR data.

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

## 3. WHATWG standards (Encoding, HTML)

`Tools/brg04/encodings.json` and `Tools/brg04/indexes/index-*.txt` are the data files published with the
Encoding Standard (https://encoding.spec.whatwg.org/); `Sources/Just/DOM/EncodingTables.generated.swift` is
generated from them. `Sources/Just/DOM/HTMLEntities.swift` is generated from the named character reference table
of the HTML Standard (https://html.spec.whatwg.org/multipage/named-characters.html).

```
Copyright © WHATWG (Apple, Google, Mozilla, Microsoft).

This work is licensed under a Creative Commons Attribution 4.0 International
License. To the extent portions of it are incorporated into source code,
such portions in the source code are licensed under the BSD 3-Clause License instead.
```

Creative Commons Attribution 4.0 International: https://creativecommons.org/licenses/by/4.0/legalcode

```
BSD 3-Clause License

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## 4. test262

Some regular-expression test cases in `Tests/JustTests/RegExpTests.swift` were taken from test262
(https://github.com/tc39/test262) and rewritten as Swift assertions.

```
Test262: ECMAScript Test Suite ("Software") is protected by copyright and is being
made available under the  "BSD License", included below. This Software may be subject to third party rights (rights
from parties other than Ecma International), including patent rights, and no licenses under such third party rights
are granted under this license even if the third party concerned is a member of Ecma International.  SEE THE ECMA
CODE OF CONDUCT IN PATENT MATTERS AVAILABLE AT https://www.ecma-international.org/ipr FOR
INFORMATION REGARDING THE LICENSING OF PATENT CLAIMS THAT ARE REQUIRED TO IMPLEMENT ECMA INTERNATIONAL STANDARDS*.

Copyright (C) 2012 Ecma International
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the
following conditions are met:
1.   Redistributions of source code must retain the above copyright notice, this list of conditions and the following
     disclaimer.
2.   Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the
     following disclaimer in the documentation and/or other materials provided with the distribution.
3.   Neither the name of the authors nor Ecma International may be used to endorse or promote products derived from
     this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE ECMA INTERNATIONAL "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT
SHALL ECMA INTERNATIONAL BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH
DAMAGE.

* Ecma International Standards hereafter means Ecma International Standards as well as Ecma Technical Reports
```

## 5. web-platform-tests

Some test cases in the files named in the summary were ported from web-platform-tests
(https://github.com/web-platform-tests/wpt) and rewritten as Swift assertions.

```
Copyright © web-platform-tests contributors

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
