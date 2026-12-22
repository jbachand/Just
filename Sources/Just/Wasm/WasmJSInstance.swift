// Module import resolution and instance export construction.

nonisolated final class JustWasmInstanceExports {
    let instance: WasmInstance
    var exports: JustValue

    init(_ instance: WasmInstance, _ exports: JustValue) {
        self.instance = instance
        self.exports = exports
    }
}

nonisolated extension JustWasmHost {
    func instantiate(_ module: WasmModule, _ imports: JustValue,
                     proto: UnsafeMutablePointer<JustObject>?) throws -> JustValue {
        if (!imports.isUndefined && !imports.isObj) || (!module.imports.isEmpty && imports.isUndefined) {
            _ = justThrow(heap, .typeError, "WebAssembly.Instance requires an imports object")
            throw WasmError.jsException
        }

        var functions: [WasmFunction] = []
        var tables: [WasmTable] = []
        var memories: [WasmMemory] = []
        var globals: [WasmGlobal] = []
        var newHostFunctions: [WasmFunction] = []
        var linked = false
        defer {
            if !linked {
                for f in newHostFunctions { releaseHandle(f.host); f.host = 0 }
            }
        }

        for declaration in module.imports {
            let namespace = justGet(heap, imports.objPtr, justAtom(heap, declaration.module))
            guard !namespace.isException else { throw WasmError.jsException }
            defer { justFree(heap, namespace) }
            guard namespace.isObj else {
                _ = justThrow(heap, .typeError, "WebAssembly import module '\(declaration.module)' is not an object")
                throw WasmError.jsException
            }
            let imported = justGet(heap, namespace.objPtr, justAtom(heap, declaration.name))
            guard !imported.isException else { throw WasmError.jsException }
            defer { justFree(heap, imported) }
            let path = "\(declaration.module).\(declaration.name)"
            switch declaration.desc {
            case .function(let typeIndex):
                let signature = module.types[typeIndex]
                if let existing = function(imported) {
                    guard existing.type == signature else { throw WasmError.link("Wrong function type for \(path)") }
                    functions.append(existing)
                } else {
                    guard justIsCallable(heap, imported) else { throw WasmError.link("Import \(path) must be callable") }
                    let created = WasmFunction(type: signature, instance: nil, code: nil, index: functions.count, store: store)
                    created.host = justDupped(imported).bits
                    newHostFunctions.append(created)
                    functions.append(created)
                }
            case .memory(let limits):
                guard let memory = value(imported, as: WasmMemory.self),
                      justWasmMatchesLimits(memory.pages, memory.maxPages, limits) else {
                    throw WasmError.link("Import \(path) must be a compatible WebAssembly.Memory")
                }
                memories.append(memory)
            case .table(let type):
                guard let table = value(imported, as: WasmTable.self), table.elemType == type.elem,
                      justWasmMatchesLimits(UInt32(table.count), table.max, type.limits) else {
                    throw WasmError.link("Import \(path) must be a compatible WebAssembly.Table")
                }
                tables.append(table)
            case .global(let type):
                if let global = value(imported, as: WasmGlobal.self) {
                    guard global.type == type else { throw WasmError.link("Wrong global type for \(path)") }
                    globals.append(global)
                } else {
                    guard !type.mutable else { throw WasmError.link("Mutable import \(path) requires a WebAssembly.Global") }
                    switch type.type {
                    case .i64:
                        guard imported.isBigInt else { throw WasmError.link("Import \(path) must be a BigInt") }
                    case .i32, .f32, .f64:
                        guard imported.isNumber else { throw WasmError.link("Import \(path) must be a Number") }
                    default: break
                    }
                    globals.append(WasmGlobal(type: type, bits: try wasm(imported, type.type)))
                }
            }
        }

        linked = true
        store.hostFunctions.append(contentsOf: newHostFunctions)
        let instance = WasmInstance(module: module, store: store)
        // A failed initializer can leave function references in imported tables.
        store.instances.append(instance)
        do {
            try instance.initialize(importedFunctions: functions, importedTables: tables,
                                    importedMemories: memories, importedGlobals: globals)
        } catch WasmError.allocationFailed {
            // Allocation failed before segments or start could expose this instance.
            store.instances.removeLast()
            store.hostFunctions.removeLast(newHostFunctions.count)
            linked = false
            throw WasmError.allocationFailed
        }

        let exports = justNewObjectValue(heap, proto: nil)
        defer { justFree(heap, exports) }
        for declaration in module.exports {
            let index = declaration.index
            let exportedValue: JustValue
            switch declaration.kind {
            case .function: exportedValue = exported(instance.functions[index])
            case .memory: exportedValue = wrap(instance.memories[index])
            case .table: exportedValue = wrap(instance.tables[index])
            case .global: exportedValue = wrap(instance.globals[index])
            }
            _ = justDefineValue(heap, exports.objPtr, justAtom(heap, declaration.name), exportedValue, flags: JP.enumerable)
        }
        _ = justPreventExtensions(heap, exports.objPtr)
        let record = JustWasmInstanceExports(instance, justDupped(exports))
        return handle(record, proto: proto)
    }

    func wrap(_ memory: WasmMemory, proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
        if memory.jsObject != 0 { return justDupped(JustValue(bits: memory.jsObject)) }
        let record = JustWasmMemoryWrapper(memory)
        if memory.bufferObject != 0 { record.buffer = justDupped(JustValue(bits: memory.bufferObject)) }
        let value = handle(record, proto: proto ?? prototypes[.memory]?.objPtr)
        memory.jsObject = value.bits
        return value
    }

    func wrap(_ table: WasmTable, proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
        if table.jsObject != 0 { return justDupped(JustValue(bits: table.jsObject)) }
        let value = handle(table, proto: proto ?? prototypes[.table]?.objPtr)
        table.jsObject = value.bits
        return value
    }

    func wrap(_ global: WasmGlobal, proto: UnsafeMutablePointer<JustObject>? = nil) -> JustValue {
        if global.jsObject != 0 { return justDupped(JustValue(bits: global.jsObject)) }
        let value = handle(global, proto: proto ?? prototypes[.global]?.objPtr)
        global.jsObject = value.bits
        return value
    }
}

nonisolated private func justWasmMatchesLimits(_ current: UInt32, _ maximum: UInt32?, _ expected: WasmLimits) -> Bool {
    guard current >= expected.min else { return false }
    guard let limit = expected.max else { return true }
    guard let maximum else { return false }
    return maximum <= limit
}
