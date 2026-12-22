// The WebAssembly namespace and native JS constructors over the existing Wasm store.

nonisolated let justWasmLazyCode: UInt32 = 0x7FFF_0002

nonisolated enum JustWasmKind: Int16, CaseIterable {
    case module, instance, memory, table, global

    var name: StaticString {
        switch self {
        case .module: return "Module"
        case .instance: return "Instance"
        case .memory: return "Memory"
        case .table: return "Table"
        case .global: return "Global"
        }
    }
}

nonisolated private enum JustWasmOp: Int16 {
    case validate, compile, instantiate, compileStreaming, instantiateStreaming, imports, exports, customSections, instanceExports,
         memoryBuffer, memoryGrow, tableLength, tableGet, tableSet, tableGrow, globalGet, globalSet
}

nonisolated func justWasmMaterialize(_ h: JustHeapPtr) -> JustValue {
    let host = JustWasmHost(h)
    justHostState(h.pointee.realm).wasm = host
    let namespace = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
    let object = namespace.objPtr
    _ = justDefineValue(h, object, JA.symToStringTag, justNewStringASCII(h, "WebAssembly"), flags: JP.configurable)

    func method(_ on: UnsafeMutablePointer<JustObject>, _ name: StaticString, _ op: JustWasmOp, _ length: Int) {
        let atom = justStaticAtom(h, name)
        let function = justNewBuiltinFunction(h, justWasmMethod, name: atom, length: length, magic: op.rawValue)
        _ = justDefineValue(h, on, atom, function, flags: JP.wc)
    }
    func accessor(_ on: UnsafeMutablePointer<JustObject>, _ name: StaticString, _ get: JustWasmOp, set: JustWasmOp? = nil) {
        let atom = justStaticAtom(h, name)
        let getter = justNewBuiltinFunction(h, justWasmMethod, name: atom, length: 0, magic: get.rawValue, flags: .getter)
        let setter = set.map {
            justNewBuiltinFunction(h, justWasmMethod, name: atom, length: 1, magic: $0.rawValue, flags: .setter)
        } ?? .undefined
        _ = justDefineAccessor(h, on, atom, getter: getter, setter: setter, flags: JP.configurable | JP.enumerable)
    }
    for kind in JustWasmKind.allCases {
        let name = justStaticAtom(h, kind.name)
        let prototype = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
        host.prototypes[kind] = prototype
        let constructor = justNewBuiltinFunction(h, justWasmConstructor, name: name, length: 1,
                                                 magic: kind.rawValue, flags: .constructor)
        _ = justDefineValue(h, constructor.objPtr, JA.prototype, justDupped(prototype), flags: 0)
        _ = justDefineValue(h, prototype.objPtr, JA.constructor, justDupped(constructor), flags: JP.wc)
        _ = justDefineValue(h, prototype.objPtr, JA.symToStringTag,
                            justNewString(h, "WebAssembly." + kind.name.description), flags: JP.configurable)
        switch kind {
        case .module:
            method(constructor.objPtr, "imports", .imports, 1)
            method(constructor.objPtr, "exports", .exports, 1)
            method(constructor.objPtr, "customSections", .customSections, 2)
        case .instance:
            accessor(prototype.objPtr, "exports", .instanceExports)
        case .memory:
            accessor(prototype.objPtr, "buffer", .memoryBuffer)
            method(prototype.objPtr, "grow", .memoryGrow, 1)
        case .table:
            accessor(prototype.objPtr, "length", .tableLength)
            method(prototype.objPtr, "get", .tableGet, 1)
            method(prototype.objPtr, "set", .tableSet, 1)
            method(prototype.objPtr, "grow", .tableGrow, 1)
        case .global:
            accessor(prototype.objPtr, "value", .globalGet, set: .globalSet)
            method(prototype.objPtr, "valueOf", .globalGet, 0)
        }
        _ = justDefineValue(h, object, name, constructor, flags: JP.wc)
    }

    for text in ["CompileError", "LinkError", "RuntimeError"] {
        let name = justAtom(h, text)
        let constructor = justNewBuiltinFunction(h, justWasmErrorCtor, name: name, length: 1, flags: [.constructor, .ctorOrFunc])
        if let error = justIntrinsicObject(h, .errorCtor) { justSetInitialProto(h, constructor.objPtr, error) }
        let proto = justNewObjectValue(h, proto: justIntrinsicObject(h, .errorProto))
        _ = justDefineValue(h, proto.objPtr, JA.constructor, justDupped(constructor), flags: JP.wc)
        _ = justDefineValue(h, proto.objPtr, JA.name, justNewString(h, text), flags: JP.wc)
        _ = justDefineValue(h, proto.objPtr, JA.message, justEmptyString(h), flags: JP.wc)
        _ = justDefineValue(h, constructor.objPtr, JA.prototype, proto, flags: 0)
        host.errors[text] = justDupped(constructor)
        _ = justDefineValue(h, object, name, constructor, flags: JP.wc)
    }

    method(object, "validate", .validate, 1)
    method(object, "compile", .compile, 1)
    method(object, "instantiate", .instantiate, 1)
    method(object, "compileStreaming", .compileStreaming, 1)
    method(object, "instantiateStreaming", .instantiateStreaming, 1)
    return namespace
}

nonisolated private let justWasmErrorCtor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    let target = justIsConstruct(argc) ? JustValue(bits: this) : .obj(justCallee(callee))
    let args = UnsafeRawPointer(argv).assumingMemoryBound(to: JustValue.self)
    return justConstruct(h, justIntrinsic(h, .errorCtor), newTarget: target, args, justArgc(argc)).bits
}

nonisolated private let justWasmConstructor: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let host = justHostStateIfAny(h.pointee.realm)?.wasm,
          let kind = JustWasmKind(rawValue: justMagic(callee)) else { return justWasmBadReceiver(h).bits }
    guard justIsConstruct(argc) else { return justThrowRequiresNew(h, kind.name).bits }
    let target = JustValue(bits: this)
    let targetProto = justGet(h, target.objPtr, JA.prototype)
    guard !targetProto.isException else { return targetProto.bits }
    defer { justFree(h, targetProto) }
    let proto = targetProto.isObj ? targetProto.objPtr : host.prototypes[kind]?.objPtr
    let first = justArg(argv, argc, 0), second = justArg(argv, argc, 1)
    do {
        switch kind {
        case .module:
            guard let bytes = justWasmBytes(first) else { return justWasmBadBytes(h).bits }
            return host.handle(try WasmModule.compile(bytes), proto: proto).bits
        case .instance:
            guard let module = host.value(first, as: WasmModule.self) else {
                return justThrow(h, .typeError, "WebAssembly.Instance requires a Module").bits
            }
            return try host.instantiate(module, second, proto: proto).bits
        case .memory:
            guard let limits = justWasmReadLimits(h, first, max: WasmDecoder.maxMemoryPages) else { return JustValue.exception.bits }
            let shared = justGet(h, first.objPtr, justStaticAtom(h, "shared"))
            guard !shared.isException else { return shared.bits }
            defer { justFree(h, shared) }
            if justToBoolean(shared) { return justThrow(h, .typeError, "Shared WebAssembly memory is unavailable").bits }
            guard let memory = host.store.makeMemory(pages: limits.min, max: limits.max) else {
                throw WasmError.allocationFailed
            }
            return host.wrap(memory, proto: proto).bits
        case .table:
            guard let type = justWasmDescriptorType(h, first, "element"), type.isRef else {
                if !justHasException(h) { _ = justThrow(h, .typeError, "WebAssembly.Table requires a reference element type") }
                return JustValue.exception.bits
            }
            guard let limits = justWasmReadLimits(h, first, max: .max) else { return JustValue.exception.bits }
            let fill = justArgc(argc) < 2 ? host.defaultValue(type) : try host.wasm(second, type)
            guard let table = host.store.makeTable(type: type, size: limits.min, max: limits.max, fill: fill) else {
                throw WasmError.allocationFailed
            }
            return host.wrap(table, proto: proto).bits
        case .global:
            guard first.isObj else { return justThrow(h, .typeError, "WebAssembly.Global requires a descriptor").bits }
            let mutable = justGet(h, first.objPtr, justStaticAtom(h, "mutable"))
            guard !mutable.isException else { return mutable.bits }
            defer { justFree(h, mutable) }
            guard let type = justWasmDescriptorType(h, first, "value") else { return JustValue.exception.bits }
            let bits = second.isUndefined ? host.defaultValue(type) : try host.wasm(second, type)
            let global = WasmGlobal(type: WasmGlobalType(type: type, mutable: justToBoolean(mutable)), bits: bits)
            return host.wrap(global, proto: proto).bits
        }
    } catch {
        return host.throwError(error).bits
    }
}

nonisolated private let justWasmMethod: JustNativeFn = { hp, this, argv, argc, callee in
    let h = justHeap(hp)
    guard let host = justHostStateIfAny(h.pointee.realm)?.wasm,
          let op = JustWasmOp(rawValue: justMagic(callee)) else { return justWasmBadReceiver(h).bits }
    let selfValue = JustValue(bits: this), first = justArg(argv, argc, 0), second = justArg(argv, argc, 1)
    do {
        switch op {
        case .validate:
            guard let bytes = justWasmBytes(first) else { return justWasmBadBytes(h).bits }
            return JustValue.bool((try? WasmModule.compile(bytes)) != nil).bits
        case .compile, .instantiate:
            return justWasmAsync(h, host, op, first, second).bits
        case .compileStreaming, .instantiateStreaming:
            return justWasmStreaming(h, op == .compileStreaming ? .compile : .instantiate, first, second).bits
        case .imports, .exports, .customSections:
            guard let module = host.value(first, as: WasmModule.self) else { return justWasmBadReceiver(h).bits }
            return justWasmModuleInfo(h, op, module, second, justArgc(argc)).bits
        case .instanceExports:
            guard let record = host.value(selfValue, as: JustWasmInstanceExports.self) else { return justWasmBadReceiver(h).bits }
            return justDupped(record.exports).bits
        case .memoryBuffer, .memoryGrow:
            guard let memory = host.value(selfValue, as: WasmMemory.self) else { return justWasmBadReceiver(h).bits }
            if op == .memoryBuffer { return host.buffer(memory).bits }
            guard let delta = justWasmIndex(h, first) else { return JustValue.exception.bits }
            guard let old = memory.grow(by: delta) else { return justWasmGrowRangeError(h).bits }
            return justNumberFromUInt32(old).bits
        case .tableLength, .tableGet, .tableSet, .tableGrow:
            guard let table = host.value(selfValue, as: WasmTable.self) else { return justWasmBadReceiver(h).bits }
            if op == .tableLength { return justNumberFromInt64(Int64(table.count)).bits }
            guard let index = justWasmIndex(h, first) else { return JustValue.exception.bits }
            if op == .tableGrow {
                let fill = justArgc(argc) < 2 ? host.defaultValue(table.elemType) : try host.wasm(second, table.elemType)
                guard let old = table.grow(by: index, fill: fill) else { return justWasmGrowRangeError(h).bits }
                return justNumberFromUInt32(old).bits
            }
            guard Int(index) < table.count else { return justThrow(h, .rangeError, "WebAssembly table index is out of bounds").bits }
            if op == .tableGet { return host.js(table[Int(index)], table.elemType).bits }
            table[Int(index)] = justArgc(argc) < 2 ? host.defaultValue(table.elemType) : try host.wasm(second, table.elemType)
            return JustValue.undefined.bits
        case .globalGet, .globalSet:
            guard let global = host.value(selfValue, as: WasmGlobal.self) else { return justWasmBadReceiver(h).bits }
            if op == .globalGet { return host.js(global.bits, global.type.type).bits }
            guard global.type.mutable, justArgc(argc) > 0 else {
                return justThrow(h, .typeError, "WebAssembly global cannot be assigned").bits
            }
            global.bits = try host.wasm(first, global.type.type)
            return JustValue.undefined.bits
        }
    } catch {
        return host.throwError(error).bits
    }
}

nonisolated private func justWasmBadReceiver(_ h: JustHeapPtr) -> JustValue {
    justThrow(h, .typeError, "Invalid WebAssembly receiver or argument")
}
nonisolated private func justWasmBadBytes(_ h: JustHeapPtr) -> JustValue {
    justThrow(h, .typeError, "WebAssembly requires an ArrayBuffer or ArrayBuffer view")
}
nonisolated private func justWasmGrowRangeError(_ h: JustHeapPtr) -> JustValue {
    justThrow(h, .rangeError, "WebAssembly growth exceeds the supported size")
}

nonisolated private func justWasmIndex(_ h: JustHeapPtr, _ value: JustValue) -> UInt32? {
    guard let number = justToNumber(h, value) else { return nil }
    let integer = number.rounded(.towardZero)
    guard number >= 0, integer <= Double(UInt32.max) else {
        _ = justThrow(h, .typeError, "WebAssembly size or index is outside the unsigned 32-bit range")
        return nil
    }
    return UInt32(integer)
}

nonisolated private func justWasmReadLimits(_ h: JustHeapPtr, _ descriptor: JustValue, max: UInt32) -> WasmLimits? {
    guard descriptor.isObj else {
        _ = justThrow(h, .typeError, "WebAssembly requires a descriptor object")
        return nil
    }
    let initial = justGet(h, descriptor.objPtr, justStaticAtom(h, "initial"))
    guard !initial.isException else { return nil }
    defer { justFree(h, initial) }
    guard let minimum = justWasmIndex(h, initial) else { return nil }
    let upper = justGet(h, descriptor.objPtr, justStaticAtom(h, "maximum"))
    guard !upper.isException else { return nil }
    defer { justFree(h, upper) }
    var maximum: UInt32?
    if !upper.isUndefined {
        guard let n = justWasmIndex(h, upper) else { return nil }
        maximum = n
    }
    guard minimum <= max, maximum.map({ minimum <= $0 && $0 <= max }) ?? true else {
        _ = justThrow(h, .rangeError, "Invalid WebAssembly descriptor limits")
        return nil
    }
    return WasmLimits(min: minimum, max: maximum)
}

nonisolated private func justWasmDescriptorType(_ h: JustHeapPtr, _ descriptor: JustValue, _ member: StaticString) -> WasmValType? {
    guard descriptor.isObj else {
        _ = justThrow(h, .typeError, "WebAssembly requires a descriptor object")
        return nil
    }
    let field = justGet(h, descriptor.objPtr, justStaticAtom(h, member))
    guard !field.isException else { return nil }
    defer { justFree(h, field) }
    let text = justToString(h, field)
    guard !text.isException else { return nil }
    defer { justFree(h, text) }
    switch justToSwiftString(h, text) {
    case "i32": return .i32
    case "i64": return .i64
    case "f32": return .f32
    case "f64": return .f64
    case "funcref", "anyfunc": return .funcref
    case "externref": return .externref
    default: _ = justThrow(h, .typeError, "Unknown WebAssembly value type"); return nil
    }
}

nonisolated private func justWasmBytes(_ source: JustValue) -> [UInt8]? {
    guard justIDLIsBuffer(source, .bufferSource, shared: false, resizable: true),
          let bytes = justIDLBufferBytes(source) else { return nil }
    return Array(bytes)
}

nonisolated private func justWasmModuleInfo(_ h: JustHeapPtr, _ operation: JustWasmOp,
                                           _ module: WasmModule, _ argument: JustValue, _ count: Int) -> JustValue {
    func object(_ name: String, _ kind: String, from host: String? = nil) -> JustValue {
        let value = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
        if let host {
            _ = justDefineValue(h, value.objPtr, justStaticAtom(h, "module"), justNewString(h, host), flags: JP.wc | JP.enumerable)
        }
        _ = justDefineValue(h, value.objPtr, JA.name, justNewString(h, name), flags: JP.wc | JP.enumerable)
        _ = justDefineValue(h, value.objPtr, justStaticAtom(h, "kind"), justNewString(h, kind), flags: JP.wc | JP.enumerable)
        return value
    }
    if operation == .imports {
        return justWasmArray(h, module.imports.map { object($0.name, $0.kindName, from: $0.module) })
    }
    if operation == .exports {
        return justWasmArray(h, module.exports.map { object($0.name, $0.kind.name) })
    }
    guard count >= 2 else { return justThrow(h, .typeError, "WebAssembly.Module.customSections requires a name") }
    let name = justToString(h, argument)
    guard !name.isException else { return name }
    defer { justFree(h, name) }
    guard let target = justToSwiftString(h, name) else { return justWasmArray(h, []) }

    var result: [JustValue] = []
    for section in module.customSections where section.name.unicodeScalars.elementsEqual(target.unicodeScalars) {
        let buffer = justNewArrayBuffer(h, byteLength: section.bytes.count)
        if buffer.isException {
            for previous in result { justFree(h, previous) }
            return buffer
        }
        if let storage = justBufferBytes(buffer.objPtr)?.baseAddress, !section.bytes.isEmpty {
            section.bytes.withUnsafeBytes { storage.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        }
        result.append(buffer)
    }
    return justWasmArray(h, result)
}

nonisolated private final class JustWasmAsyncWork {
    let operation: JustWasmOp
    let bytes: [UInt8]
    let module: WasmModule?

    init(_ operation: JustWasmOp, bytes: [UInt8], module: WasmModule? = nil) {
        self.operation = operation
        self.bytes = bytes
        self.module = module
    }
}

nonisolated private func justWasmAsync(_ h: JustHeapPtr, _ host: JustWasmHost, _ op: JustWasmOp,
                                      _ source: JustValue, _ imports: JustValue) -> JustValue {
    let module = op == .instantiate ? host.value(source, as: WasmModule.self) : nil
    let bytes = module == nil ? justWasmBytes(source) : []
    guard let bytes else {
        let promise = justNewPromiseValue(h)
        justWasmSettle(h, promise, justWasmBadBytes(h))
        return promise
    }
    return justWasmQueue(h, host, op, bytes, imports, module: module)
}

nonisolated private func justWasmQueue(_ h: JustHeapPtr, _ host: JustWasmHost, _ op: JustWasmOp,
                                      _ bytes: [UInt8], _ imports: JustValue, module: WasmModule? = nil) -> JustValue {
    let promise = justNewPromiseValue(h)
    let work = host.handle(JustWasmAsyncWork(op, bytes: bytes, module: module))
    justEnqueueHostJob(h, justWasmRunAsync, justDupped(promise), work, justDupped(imports))
    return promise
}

nonisolated private func justWasmStreaming(_ h: JustHeapPtr, _ operation: JustWasmOp,
                                          _ response: JustValue, _ imports: JustValue) -> JustValue {
    let source = justPromiseResolve(h, response)
    if source.isException {
        let promise = justNewPromiseValue(h)
        justWasmSettle(h, promise, source)
        return promise
    }
    defer { justFree(h, source) }
    return justStreamThen(h, source, keep: [imports], { h, response in
        guard let host = justHostStateIfAny(h.pointee.realm)?.wasm, response.isObj,
              let id = justIDLInterfaceId(h, "Response"), justIDLImplements(h, response, id) else {
            return justThrow(h, .typeError, "WebAssembly streaming requires a Response")
        }
        let record = justFetchResponseOf(response.objPtr)
        guard (200...299).contains(record.status),
              record.headers.getString("content-type")?.lowercased() == "application/wasm",
              !justFetchBodyUnavailable(record) else {
            return justThrow(h, .typeError, "Invalid WebAssembly response status, MIME type or body")
        }
        if record.streamBody {
            return justFetchReadStreamBody(h, record, keep: [imports], { h, bytes in
                guard let host = justHostStateIfAny(h.pointee.realm)?.wasm else { return justWasmBadReceiver(h) }
                return justWasmQueue(h, host, operation, bytes, imports)
            }, failed: { h, e in justStreamTypeError(h, justToSwiftString(h, e) ?? "") })
        }
        let bytes = record.body ?? []
        if record.body != nil { justFetchMarkBodyConsumed(h, record) }
        return justWasmQueue(h, host, operation, bytes, imports)
    })
}

nonisolated private let justWasmRunAsync: JustHostJobFn = { hp, promiseBits, workBits, importsBits in
    let h = justHeap(hp), promise = JustValue(bits: promiseBits)
    guard let host = justHostStateIfAny(h.pointee.realm)?.wasm,
          let work = host.value(JustValue(bits: workBits), as: JustWasmAsyncWork.self) else {
        justWasmSettle(h, promise, justWasmBadReceiver(h))
        return
    }
    do {
        let module = try work.module ?? WasmModule.compile(work.bytes)
        let prototype = host.prototypes[.module]?.objPtr
        if work.operation == .compile {
            justWasmSettle(h, promise, host.handle(module, proto: prototype))
            return
        }
        let instance = try host.instantiate(module, JustValue(bits: importsBits), proto: host.prototypes[.instance]?.objPtr)
        if work.module != nil {
            justWasmSettle(h, promise, instance)
            return
        }
        let result = justNewObjectValue(h, proto: justIntrinsicObject(h, .objectProto))
        _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "module"), host.handle(module, proto: prototype), flags: JP.wc | JP.enumerable)
        _ = justDefineValue(h, result.objPtr, justStaticAtom(h, "instance"), instance, flags: JP.wc | JP.enumerable)
        justWasmSettle(h, promise, result)
    } catch {
        justWasmSettle(h, promise, host.throwError(error))
    }
}

/// Settles the promise and consumes the result.
nonisolated private func justWasmSettle(_ h: JustHeapPtr, _ promise: JustValue, _ result: JustValue) {
    if result.isException {
        if let error = justTakeCatchableException(h) {
            justPromiseSettleAndTrigger(h, promise.objPtr, rejected: true, value: error)
        }
    } else {
        justPromiseResolveWith(h, promise.objPtr, result)
        justFree(h, result)
    }
}
