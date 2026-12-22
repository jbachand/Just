// JustParser — public entry to the Just engine's front end for tools (`just --parse`).
//
// PARSE-22: this parses with the real front end (Parser/: the PARSE-01..10 lexer, parser and early errors), the same
// one `JustDriver` compiles from. The parse allocates a throwaway heap only to intern names.

import Foundation

nonisolated extension JustParser {
    /// A syntax / early error with its 1-based position (columns in UTF-16 units).
    public struct Failure: Error, CustomStringConvertible {
        public let message: String
        public let line: Int
        public let column: Int
        public var description: String { "\(name):\(line):\(column): SyntaxError: \(message)" }
        let name: String
    }

    /// A parsed source: the AST and the buffer it borrows.
    public final class Program {
        let buffer: UnsafeMutableBufferPointer<UInt8>
        let ast: JustAST
        let atoms: JustParserAtoms
        let heap: JustHeapPtr
        init(buffer: UnsafeMutableBufferPointer<UInt8>, ast: JustAST, atoms: JustParserAtoms, heap: JustHeapPtr) {
            self.buffer = buffer; self.ast = ast; self.atoms = atoms; self.heap = heap
        }
        deinit { buffer.baseAddress?.deallocate(); justHeapDestroy(heap) }
    }

    /// Parse a whole script (`module`: as a module). Throws `Failure` on a lexer, parser or early error.
    public static func parse(source: String, name: String = "<input>", module: Bool = false) throws -> Program {
        var o = JustOptions()
        let h = withUnsafePointer(to: &o) { justHeapCreate($0) }
        let buf = JustDriver.makeBuffer(source)
        let atoms = JustParserAtoms(sink: JustAtomSink(heap: h))
        do {
            let ast = try JustDriver.parse(UnsafeBufferPointer(buf), atoms: atoms,
                                           options: JustDriverOptions(goal: module ? .module : .script, filename: name))
            return Program(buffer: buf, ast: ast, atoms: atoms, heap: h)
        } catch let e as JustDriverError {
            buf.baseAddress?.deallocate(); justHeapDestroy(h)
            throw Failure(message: e.message, line: e.line, column: e.column, name: name)
        }
    }

    /// Number of top-level statements parsed.
    public static func nodeCount(_ program: Program) -> Int {
        program.ast.items(program.ast.funcs[0].body).count
    }
}
