// AST.swift — the abstract syntax tree node set.
//
// Just's parser produces an AST, which the compiler lowers to register
// bytecode. The node set below is PRE-ALLOCATED IN FULL: every JavaScript
// construct has a case, so wave-1/2 agents add parsing and compilation for a
// construct without changing this enum (the one shared AST hotspot — see the
// work breakdown). The parser emits only the constructs it supports today;
// the compiler throws "not implemented: <node>" for the rest.
//
// Nodes are stored by value in an indirect enum. The design target (spec §2) is
// a flat arena of fixed-size nodes addressed by index, with a cheap pre-parser
// that skips function bodies so lazy functions are not fully parsed twice; the
// skeleton uses this indirect enum for clarity and records the arena plan in
// the spec. `Node` carries a source position for diagnostics via `Spanned`.

import Foundation

nonisolated struct SrcPos { var line: Int; var col: Int; var offset: Int }

nonisolated indirect enum Node {
    // --- Literals ---
    case numberLit(Double)
    case intLit(Int32)
    case stringLit(String)
    case boolLit(Bool)
    case nullLit
    case undefinedLit
    case bigintLit(String)           // wave 2
    case regexpLit(pattern: String, flags: String)   // wave 2

    // --- Names & access ---
    case identifier(String)
    case thisExpr
    case superExpr                   // wave 2
    case newTarget                   // wave 2
    case member(object: Node, property: String, optional: Bool)
    case index(object: Node, key: Node, optional: Bool)

    // --- Operators ---
    case unary(op: String, operand: Node, prefix: Bool)
    case update(op: String, operand: Node, prefix: Bool)   // ++ --
    case binary(op: String, lhs: Node, rhs: Node)
    case logical(op: String, lhs: Node, rhs: Node)         // && || ??
    case assign(op: String, target: Node, value: Node)
    case conditional(test: Node, cons: Node, alt: Node)
    case sequence([Node])
    case spread(Node)                // wave 2

    // --- Calls & construction ---
    case call(callee: Node, args: [Node], optional: Bool)
    case newExpr(callee: Node, args: [Node])
    case taggedTemplate(tag: Node, quasi: Node)            // wave 2
    case templateLit(quasis: [String], exprs: [Node])      // wave 2

    // --- Object & array literals ---
    case objectLit([ObjectProp])
    case arrayLit([Node?])           // nil = elision (hole)

    // --- Functions ---
    case functionExpr(Func)
    case arrowFunction(Func)
    case classExpr(Class)            // wave 2

    // --- Statements ---
    case program([Node])
    case exprStmt(Node)
    case varDecl(kind: String, decls: [(target: Node, initializer: Node?)])
    case functionDecl(Func)
    case classDecl(Class)            // wave 2
    case blockStmt([Node])
    case emptyStmt
    case ifStmt(test: Node, cons: Node, alt: Node?)
    case forStmt(initializer: Node?, test: Node?, update: Node?, body: Node)
    case forInStmt(left: Node, right: Node, body: Node)    // wave 2 compile
    case forOfStmt(left: Node, right: Node, body: Node)    // wave 2 compile
    case whileStmt(test: Node, body: Node)
    case doWhileStmt(body: Node, test: Node)
    case returnStmt(Node?)
    case breakStmt(label: String?)
    case continueStmt(label: String?)
    case throwStmt(Node)
    case tryStmt(block: Node, catchParam: Node?, catchBody: Node?, finallyBody: Node?)
    case switchStmt(disc: Node, cases: [SwitchCase])
    case labeledStmt(label: String, body: Node)
    case withStmt(object: Node, body: Node)                // sloppy only; wave 2
    case debuggerStmt

    // --- Modules (wave 3) ---
    case importDecl(ImportDecl)
    case exportNamed([String])
    case exportDefault(Node)
}

nonisolated struct ObjectProp {
    enum Kind { case initField, getter, setter, method, spread, shorthand }
    var kind: Kind
    var key: Node          // identifier / stringLit / computed expr
    var computed: Bool
    var value: Node
}

nonisolated struct Func {
    var name: String?
    var params: [Node]         // identifiers, patterns, defaults, rest
    var body: Node             // blockStmt (or an expression for a concise arrow)
    var isArrow: Bool
    var isAsync: Bool
    var isGenerator: Bool
    var isExpressionBody: Bool // concise arrow `x => x+1`
}

nonisolated struct Class {
    var name: String?
    var superclass: Node?
    var members: [ClassMember]
}

nonisolated struct ClassMember {
    enum Kind { case method, getter, setter, field, staticMethod, staticField, constructor }
    var kind: Kind
    var key: Node
    var value: Node?
    var isStatic: Bool
}

nonisolated struct SwitchCase { var test: Node?; var body: [Node] }   // test nil = default

nonisolated struct ImportDecl { var source: String; var defaultName: String?; var named: [(String, String)]; var namespace: String? }
