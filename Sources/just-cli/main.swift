// just — the Just engine command-line driver.
//
//   just <file.js>            run a script
//   just -e '<source>'        run a snippet
//   just --result <file.js>   run and print the completion value
//   just --parse [--module] <file.js>   parse only (the new front end) and report the top-level statement count;
//                             a syntax error prints name:line:column: SyntaxError: message and exits 1
//   just --dump <file.js>     print every function's compiled Just code
//   just --stats <file.js>    borrow / fusion / escape / register-form counts
//   just --heap-report [--json] <file.js>   run, then print the heap census (text, or JSON with --json) on stdout
//   just --unminify <file.js> [--out P] [--map] [--at L:C] [--check] ...   pretty-print a script (MISC-11, Unminify.swift);
//   just --unminify-stack <file.js> --stack "<Error.stack>"                 map stack frames into the formatted text
//   just --compile <file.js> [-o out.justbc] [--name <url>] [--strict] [--strip-source] [--no-verify]
//                             ahead-of-time compile a script to a bytecode file (docs/JUST_BYTECODE.md); default output
//                             is <file>.justbc next to the source. `--name` is the script's name in stacks.
//   just --bc-info <file.justbc>   print a bytecode file's header
//   just <file.justbc>        run a bytecode file (told from a script by its first bytes); every run flag applies
//   just --no-loop <file.js>  do not run the event loop after the script (default: run it until no task or timer is
//                             left, so `setTimeout(() => print(1), 10)` prints; BRG-02). The shell global has jsc's
//                             `print` and setTimeout / clearTimeout / setInterval / clearInterval / queueMicrotask.
//
// Everything runs on module Just alone: Just's parser, Just's compiler (AST →
// register-form Just code) and the ownership-first VM (docs/JUST.md,
// docs/JUST_ENGINE.md). `jeffjs-cli --just` (JeffJS's front end + the prototype
// lowering) is the reference it is measured against (bench/just/compare.sh).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Just

nonisolated func readSource(_ path: String) -> String? {
    try? String(contentsOfFile: path, encoding: .utf8)
}

nonisolated func runMain() -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    guard !args.isEmpty else {
        FileHandle.standardError.write(Data("usage: just [--version] [--result|--stats|--parse|--dump|--no-loop|-e] <file.js|source>\n".utf8))
        return 2
    }
    if args == ["--version"] { print("just \(JustVersion.string)"); return 0 }
    // --unminify / --unminify-stack (Unminify.swift) take space-separated values.
    if let code = cliUnminifyMain(args) { return code }
    if let code = cliBytecodeMain(args) { return code }

    var showResult = false, stats = false, inline = false, parseOnly = false, dumpOnly = false, asModule = false, heapReport = false, heapJSON = false, noLoop = false
    while let first = args.first, first.hasPrefix("-") {
        switch first {
        case "--result": showResult = true
        case "--stats": stats = true
        case "--parse": parseOnly = true
        case "--dump": dumpOnly = true
        case "--module": asModule = true
        case "--heap-report": heapReport = true
        case "--heap-report=json": heapReport = true; heapJSON = true
        case "--json": heapJSON = true
        case "--no-loop": noLoop = true
        case "-e": inline = true
        default: FileHandle.standardError.write(Data("unknown flag \(first)\n".utf8)); return 2
        }
        args.removeFirst()
    }
    guard let target = args.first else { return 2 }
    let source: String
    var bytecode: Data? = nil
    if !inline, let d = FileManager.default.contents(atPath: target), JustBytecode.isBytecode(d) { bytecode = d }
    if inline {
        source = target
    } else if bytecode != nil {
        source = ""
    } else if let s = readSource(target) {
        source = s
    } else {
        FileHandle.standardError.write(Data("cannot read \(target)\n".utf8)); return 2
    }
    let name = inline ? "<-e>" : target

    if parseOnly {
        do {
            let program = try JustParser.parse(source: source, name: name, module: asModule)
            print("parsed \(JustParser.nodeCount(program)) AST nodes")
            return 0
        } catch let e as JustParser.Failure {
            FileHandle.standardError.write(Data("\(e)\n".utf8))
            return 1
        } catch {
            FileHandle.standardError.write(Data("parse error: \(error)\n".utf8))
            return 1
        }
    }

    // JUST_* environment overrides (MISC-12, incl. the pass switches JUST_BORROW/FUSE/ESCAPE/REGISTER) apply to the
    // CLI only; the engine itself never reads them.
    // BRG-01/03: the shell is a Window-like global (DOMException, console -> stdout); JUST_GLOBAL_SCOPE=none for jsc's.
    var base = JustOptions()
    base.globalScope = .window
    JustEngine.baseOptions = base.applyingEnvironment(ProcessInfo.processInfo.environment)
    JustEngine.consoleSink = justConsoleStdoutSink
    JustWebStorageHost.default.defaultOrigin = "file://"   // BRG-12b: localStorage / sessionStorage for the shell
    JustNetworkHosts.webSocket = JustURLSessionWebSocketHost()      // BRG-14: real WebSocket / EventSource
    JustNetworkHosts.eventSource = JustURLSessionEventSourceHost()
    JustFetchSettings.defaultHost = JustURLSessionFetchHost()   // BRG-10b: fetch() over URLSession

    if dumpOnly { print(JustEngine.dump(source: source), terminator: ""); return 0 }

    if heapReport {
        let (err, report) = JustDiagnostics.heapReport(source: source, filename: name, json: heapJSON, options: JustEngine.baseOptions)
        if let err { FileHandle.standardError.write(Data((err + "\n").utf8)) }
        print(report)
        return err == nil ? 0 : 1
    }

    // Execute on the Just engine.
    let (result, err, statLine) = bytecode.map { JustEngine.run(bytecode: $0, filename: nil, shell: true, loop: !noLoop) }
        ?? JustEngine.run(source: source, filename: name, shell: true, loop: !noLoop)
    if let err {
        if !err.isEmpty { FileHandle.standardError.write(Data((err + "\n").utf8)) }
        if showResult, let result, err.isEmpty { print(result) }
        return 1
    }
    if showResult, let result { print(result) }
    if stats { FileHandle.standardError.write(Data((statLine + "\n").utf8)) }
    return 0
}

exit(runMain())
