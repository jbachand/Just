// Bytecode.swift — `just --compile` / `just --bc-info`: the ahead-of-time compiler's command line
// (Sources/Just/Bytecode/, docs/JUST_BYTECODE.md).

import Foundation
import Just

/// nil: not a bytecode command. Otherwise the exit code.
nonisolated func cliBytecodeMain(_ arguments: [String]) -> Int32? {
    guard let first = arguments.first, first == "--compile" || first == "--bc-info" else { return nil }
    func fail(_ m: String, _ code: Int32 = 2) -> Int32 { FileHandle.standardError.write(Data((m + "\n").utf8)); return code }
    var args = Array(arguments.dropFirst())

    if first == "--bc-info" {
        guard let path = args.first, let d = FileManager.default.contents(atPath: path) else { return fail("usage: just --bc-info <file.justbc>") }
        do {
            let i = try JustBytecode.info(of: d)
            print("file            \(path)")
            print("script name     \(i.filename)")
            print("format version  \(i.formatVersion)")
            print("instruction set \(i.isa)\(i.isCompatible ? " (this build runs \(JustBytecode.isa))" : " (NOT runnable here: \(i.incompatibility.map { "\($0)" } ?? JustBytecode.isa))")")
            print("compiler        \(i.compilerVersion)")
            print("strict          \(i.strict)")
            print("functions       \(i.functionCount)")
            print("names           \(i.nameCount)")
            print("source          \(i.hasSource ? "included" : "stripped") (\(i.sourceLength) bytes, hash \(String(i.sourceHash, radix: 16)))")
            print("passes          borrow=\(i.passes.borrow) fuse=\(i.passes.fuse) escape=\(i.passes.escape) register=\(i.passes.register)")
            print("size            \(i.byteCount) bytes")
            return i.isCompatible ? 0 : 1
        } catch {
            return fail("\(path): \(error)", 1)
        }
    }

    var out: String? = nil
    var options = JustBytecode.CompileOptions()
    var name: String? = nil
    var input: String? = nil
    while let a = args.first {
        args.removeFirst()
        switch a {
        case "-o", "--out": guard let v = args.first else { return fail("-o needs a path") }; out = v; args.removeFirst()
        case "--name": guard let v = args.first else { return fail("--name needs a value") }; name = v; args.removeFirst()
        case "--strict": options.strict = true
        case "--strip-source": options.includeSource = false
        case "--no-verify": options.verify = false
        case "--target-isa": guard let v = args.first else { return fail("--target-isa needs major.minor") }; options.targetISA = v; args.removeFirst()
        default:
            if a.hasPrefix("-") { return fail("unknown flag \(a)") }
            guard input == nil else { return fail("one input file at a time") }
            input = a
        }
    }
    guard let input else { return fail("usage: just --compile <file.js> [-o out.justbc] [--name <url>] [--strict] [--strip-source] [--no-verify] [--target-isa <major.minor>]") }
    guard let source = readSource(input) else { return fail("cannot read \(input)") }
    options.filename = name ?? input
    // The CLI's pass switches (JUST_BORROW / FUSE / ESCAPE / REGISTER) apply to a compile as they do to a run.
    options.passes = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment).passes
    let dest = out ?? ((input as NSString).deletingPathExtension + "." + JustBytecode.fileExtension)
    do {
        let t0 = Date()
        let data = try JustBytecode.compile(source: source, options: options)
        try data.write(to: URL(fileURLWithPath: dest), options: .atomic)
        let i = try JustBytecode.info(of: data)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        FileHandle.standardError.write(Data("\(dest): \(data.count) bytes from \(source.utf8.count) of source, \(i.functionCount) functions, \(i.nameCount) names, \(ms) ms\(options.verify ? ", verified" : "")\n".utf8))
        return 0
    } catch let e as JustBytecodeError {
        if case .syntax(let m, let line, let col) = e { return fail("\(input):\(line):\(col): \(m)", 1) }
        return fail("\(input): \(e)", 1)
    } catch {
        return fail("\(dest): \(error)", 1)
    }
}
