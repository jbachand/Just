// FunctionToString.swift — BLT-03: Function.prototype.toString (ES §20.2.3.5), JavaScriptCore's output.
//
//   * a bytecode function with source (PARSE-21 `justFunctionSourceText`): the text exactly as written (a class: the
//     whole class; a method / accessor from its key; `Function(...)`: the assembled "function anonymous(a\n) {\nb\n}");
//   * anything else callable: NativeFunction text "function <name>() {\n    [native code]\n}" where <name> is
//       - a native: its name atom ("max", "get __proto__", "[Symbol.hasInstance]", "" for Function.prototype),
//       - a bound function: its own `name` minus one "bound " prefix (jsc: f.bind() -> "function f()",
//         f.bind().bind() -> "function bound f()"), read as an own data property (no getter runs),
//       - a callable Proxy: "ProxyObject",
//       - a bytecode function compiled without source: its name;
//   * not callable: TypeError "Type error".

import Foundation

nonisolated func justFunctionToStringValue(_ h: JustHeapPtr, _ v: JustValue) -> JustValue {
    guard justIsCallable(h, v) else { return justThrow(h, .typeError, .genericTypeError) }
    let o = v.objPtr
    var name = ""
    switch o.pointee.classID {
    case JustClass.bytecodeFunction.rawValue:
        let code = justFnCode(o)
        if let source = justFunctionSourceBytes(code), let bytes = source.baseAddress {
            return justNewStringUTF8(h, bytes, source.count)
        }
        let a = o.pointee.u32 != 0 ? o.pointee.u32 : code.pointee.info.nameAtom
        if a != JA.null { name = justAtomToSwiftString(h, a) }
    case JustClass.nativeFunction.rawValue:
        if o.pointee.u32 != JA.null { name = justAtomToSwiftString(h, o.pointee.u32) }
    case JustClass.boundFunction.rawValue:
        let i = justShapeFind(o.pointee.shape, JA.name)
        if i >= 0, UInt32(justShapePropFlags(o.pointee.shape, i)) & JP.kindMask != JP.kindAccessor {
            let s = justSlot(o, Int(i)).pointee
            if s.isString {
                name = justStringCellToSwift(s.strPtr)
                if name.hasPrefix("bound ") { name.removeFirst(6) }
            }
        }
    case JustClass.proxy.rawValue:
        name = "ProxyObject"
    default:
        break
    }
    return justNewString(h, "function " + name + "() {\n    [native code]\n}")
}

nonisolated let justFunctionToString: JustNativeFn = { hp, this, _, _, _ in
    justFunctionToStringValue(justHeap(hp), JustValue(bits: this)).bits
}
