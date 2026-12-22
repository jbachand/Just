// Values and host calls shared by the WebAssembly JavaScript interface and the interpreter.

import Foundation

nonisolated final class JustWasmMemoryWrapper {
    let memory: WasmMemory
    var buffer: JustValue = .undefined

    init(_ memory: WasmMemory) { self.memory = memory }
}

nonisolated final class JustWasmHost: WasmHostBridge {
    let heap: JustHeapPtr
    let store = WasmStore()
    let handleClass: UInt16
    var prototypes: [JustWasmKind: JustValue] = [:]
    var errors: [String: JustValue] = [:]
    // Host calls can reenter WebAssembly without consuming additional interpreter frames.
    private var hostDepth = 0

    init(_ h: JustHeapPtr) {
        heap = h
        var info = JustClassInfo()
        info.name = justStaticAtom(h, "Object")
        info.flags = [.host, .hasPayload]
        info.finalize = justWasmFinalizeHandle
        info.trace = justWasmTraceHandle
        handleClass = justRegisterHostClass(h, info)
        store.host = self
    }

    func release() {
        store.release()
        let owned = Array(prototypes.values) + Array(errors.values)
        prototypes.removeAll()
        errors.removeAll()
        for value in owned { justFree(heap, value) }
    }

    func handle(_ item: AnyObject, proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
        justNewHostObject(heap, class: handleClass, proto: proto,
                          payload: Unmanaged.passRetained(item).toOpaque(), word: 0)
    }

    func value<T: AnyObject>(_ wrapper: JustValue, as type: T.Type) -> T? {
        guard wrapper.isObj, wrapper.objPtr.pointee.classID == handleClass,
              let pointer = justHostPayload(wrapper.objPtr) else { return nil }
        let object = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        if let direct = object as? T { return direct }
        return (object as? JustWasmMemoryWrapper)?.memory as? T
    }

    func pollInterrupt() throws {
        if heap.pointee.interrupt != 0, justPollInterrupt(heap) { throw WasmError.jsException }
    }

    func reserveStorage(_ bytes: Int) -> Bool {
        // Preserve the existing 1 GiB Wasm memory implementation limit as a runtime-wide cap,
        // including when the embedder gives the JS heap no explicit budget.
        guard bytes <= (1 << 30) - heap.pointee.wasmStorageBytes, justMemoryFits(heap, bytes) else { return false }
        heap.pointee.wasmStorageBytes += bytes
        heap.pointee.bytes += bytes
        heap.pointee.bytesSinceCycle &+= bytes
        justCycleNoteGrowth(heap)
        return true
    }

    func releaseStorage(_ bytes: Int) {
        heap.pointee.wasmStorageBytes -= bytes
        heap.pointee.bytes -= bytes
    }

    func retainHandle(_ bits: UInt64) { justDup(JustValue(bits: bits)) }
    func releaseHandle(_ bits: UInt64) { justFree(heap, JustValue(bits: bits)) }

    func memoryGrew(_ memory: WasmMemory) {
        guard memory.bufferObject != 0 else { return }
        let old = JustValue(bits: memory.bufferObject)
        memory.bufferObject = 0
        // The JS detach key rejects user transfers. Growth can detach this buffer internally.
        justBufferDetach(justBufferRecord(old.objPtr))
        if let wrapper = value(JustValue(bits: memory.jsObject), as: JustWasmMemoryWrapper.self) {
            let retained = wrapper.buffer
            wrapper.buffer = .undefined
            justFree(heap, retained)
        }
    }

    func buffer(_ memory: WasmMemory) -> JustValue {
        if memory.bufferObject != 0 { return justDupped(JustValue(bits: memory.bufferObject)) }
        let value = justNewExternalArrayBuffer(heap, data: memory.bytes, byteLength: memory.byteLength,
                                               release: justWasmReleaseBuffer, opaque: Unmanaged.passRetained(memory).toOpaque(),
                                               detachable: false)
        memory.bufferObject = value.bits
        if let wrapper = self.value(JustValue(bits: memory.jsObject), as: JustWasmMemoryWrapper.self) {
            wrapper.buffer = justDupped(value)
        }
        return value
    }

    func exported(_ function: WasmFunction) -> JustValue {
        if function.jsObject != 0 { return justDupped(JustValue(bits: function.jsObject)) }
        var slot = handle(function)
        let export = withUnsafePointer(to: &slot) {
            justNewNative(heap, justWasmCallExport, name: justAtom(heap, String(function.index)),
                          length: function.type.params.count, magic: justWasmExportMagic, data: $0, nData: 1)
        }
        export.objPtr.pointee.flags |= JustObjFlags.lazyNameLength
        function.jsObject = justDupped(export).bits
        store.wrappedFunctions.append(function)
        return export
    }

    func function(_ value: JustValue) -> WasmFunction? {
        guard value.isObj, value.objPtr.pointee.classID == JustClass.nativeFunction.rawValue else { return nil }
        let meta = justNativeMetaOf(value.objPtr)
        guard meta.magic == justWasmExportMagic, meta.nData == 1,
              let f = self.value(justDataSlot(value.objPtr, 0).pointee, as: WasmFunction.self),
              f.jsObject == value.bits else { return nil }
        return f
    }

    func js(_ bits: UInt64, _ type: WasmValType) -> JustValue {
        switch type {
        case .i32: return .int(Int32(truncatingIfNeeded: bits))
        case .i64: return justNewBigInt(heap, Int64(bitPattern: bits))
        case .f32: return justNumber(Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits))))
        case .f64: return justNumber(Double(bitPattern: bits))
        case .funcref: return store.function(bits).map(exported) ?? .null
        case .externref: return bits == 0 ? .null : justDupped(JustValue(bits: store.externBits(bits)))
        case .v128: return justThrow(heap, .typeError, "Invalid WebAssembly result type")
        }
    }

    func wasm(_ value: JustValue, _ type: WasmValType) throws -> UInt64 {
        switch type {
        case .i32:
            guard let n = justToInt32(heap, value) else { throw WasmError.jsException }
            return UInt64(UInt32(bitPattern: n))
        case .i64:
            let n = justToBigInt(heap, value)
            guard !n.isException else { throw WasmError.jsException }
            defer { justFree(heap, n) }
            return justBigIntToUInt64(n)
        case .f32:
            guard let n = justToNumber(heap, value) else { throw WasmError.jsException }
            return UInt64(Float(n).bitPattern)
        case .f64:
            guard let n = justToNumber(heap, value) else { throw WasmError.jsException }
            return n.bitPattern
        case .funcref:
            if value.isNull { return 0 }
            guard let f = function(value) else {
                _ = justThrow(heap, .typeError, "Funcref must be an exported WebAssembly function")
                throw WasmError.jsException
            }
            return f.refID
        case .externref:
            return value.isNull ? 0 : store.extern(value.bits)
        case .v128:
            _ = justThrow(heap, .typeError, "Invalid WebAssembly argument type")
            throw WasmError.jsException
        }
    }

    func defaultValue(_ type: WasmValType) -> UInt64 {
        type == .externref ? store.extern(JustValue.undefined.bits) : 0
    }

    func callHost(_ function: WasmFunction, args: UnsafeMutablePointer<UInt64>,
                  results: UnsafeMutablePointer<UInt64>) throws {
        guard function.host != 0 else { throw WasmError.trap("WebAssembly host function is unavailable") }
        guard hostDepth < 128 else { throw WasmError.stackOverflow }
        hostDepth += 1
        defer { hostDepth -= 1 }

        var jsArgs: [JustValue] = []
        defer { for argument in jsArgs { justFree(heap, argument) } }
        for (index, type) in function.type.params.enumerated() {
            let value = js(args[index], type)
            guard !value.isException else { throw WasmError.jsException }
            jsArgs.append(value)
        }
        let result = jsArgs.withUnsafeBufferPointer {
            justCall(heap, JustValue(bits: function.host), .undefined, $0.baseAddress, $0.count)
        }
        guard !result.isException else { throw WasmError.jsException }
        defer { justFree(heap, result) }

        let types = function.type.results
        if types.isEmpty { return }
        if types.count == 1 {
            results[0] = try wasm(result, types[0])
            return
        }
        var list = JustValueList(ptr: nil, count: 0, cap: 0)
        defer { justListFree(heap, &list) }
        guard justIterableToList(heap, result, &list) else { throw WasmError.jsException }
        guard list.count == types.count, let elements = list.ptr else {
            _ = justThrow(heap, .typeError, "Incorrect number of WebAssembly results")
            throw WasmError.jsException
        }
        for (index, type) in types.enumerated() { results[index] = try wasm(elements[index], type) }
    }

    func throwError(_ error: Error) -> JustValue {
        switch error {
        case WasmError.jsException: return .exception
        case WasmError.stackOverflow: return justThrow(heap, .rangeError, .stackOverflow)
        case WasmError.allocationFailed: return justThrow(heap, .rangeError, "WebAssembly storage allocation failed")
        case WasmError.compile(let message): return throwError("CompileError", message)
        case WasmError.link(let message): return throwError("LinkError", message)
        case WasmError.trap(let message): return throwError("RuntimeError", message)
        default: return justThrow(heap, .error, String(describing: error))
        }
    }

    func throwError(_ kind: String, _ message: String) -> JustValue {
        guard let constructor = errors[kind] else { return justThrow(heap, .error, message) }
        var text = justNewString(heap, message)
        defer { justFree(heap, text) }
        let error = withUnsafePointer(to: &text) { justConstruct(heap, constructor, newTarget: constructor, $0, 1) }
        return error.isException ? error : justThrowValue(heap, error)
    }
}

nonisolated private let justWasmFinalizeHandle: JustFinalizeFn = { heap, object in
    let wrapper = justObjOf(object)
    if let pointer = justHostPayload(wrapper) {
        wrapper.pointee.a = 0
        let value = Unmanaged<AnyObject>.fromOpaque(pointer).takeRetainedValue()
        if let instance = value as? JustWasmInstanceExports {
            let exports = instance.exports
            instance.exports = .undefined
            justFree(justHeap(heap), exports)
        } else if let memory = value as? JustWasmMemoryWrapper {
            let buffer = memory.buffer
            memory.buffer = .undefined
            memory.memory.jsObject = 0
            justFree(justHeap(heap), buffer)
        } else if let table = value as? WasmTable {
            table.jsObject = 0
        } else if let global = value as? WasmGlobal {
            global.jsObject = 0
        }
    }
}

nonisolated private let justWasmTraceHandle: JustTraceFn = { _, object, visit, context in
    guard let pointer = justHostPayload(justObjOf(object)) else { return }
    let record = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
    if let instance = record as? JustWasmInstanceExports {
        justVisitValue(visit, context, instance.exports)
    } else if let memory = record as? JustWasmMemoryWrapper {
        justVisitValue(visit, context, memory.buffer)
    }
}

nonisolated private let justWasmReleaseBuffer: JustBufferDealloc = { _, _, opaque in
    if let opaque {
        let memory = Unmanaged<WasmMemory>.fromOpaque(opaque).takeRetainedValue()
        memory.bufferObject = 0
    }
}

nonisolated private let justWasmExportMagic: Int16 = 29002

nonisolated private let justWasmCallExport: JustNativeFn = { hp, _, argv, argc, callee in
    let h = justHeap(hp)
    guard let host = justHostStateIfAny(h.pointee.realm)?.wasm,
          let function = host.value(justData(callee, 0).pointee, as: WasmFunction.self) else {
        return justThrow(h, .typeError, "WebAssembly function is no longer available").bits
    }
    do {
        let args = try function.type.params.enumerated().map { try host.wasm(justArg(argv, argc, $0.offset), $0.element) }
        let results = try WasmInterpreter.invoke(function, args: args)
        var values: [JustValue] = []
        for (bits, type) in zip(results, function.type.results) {
            let value = host.js(bits, type)
            if value.isException {
                for previous in values { justFree(h, previous) }
                return value.bits
            }
            values.append(value)
        }
        if values.count < 2 { return (values.first ?? .undefined).bits }
        return justWasmArray(h, values).bits
    } catch {
        return host.throwError(error).bits
    }
}

/// Consumes the array's values.
nonisolated func justWasmArray(_ h: JustHeapPtr, _ values: [JustValue]) -> JustValue {
    if values.isEmpty { return justNewArray(h, capacity: 0) }
    return values.withUnsafeBufferPointer { justNewArrayFrom(h, $0.baseAddress!, $0.count, consume: true) }
}
