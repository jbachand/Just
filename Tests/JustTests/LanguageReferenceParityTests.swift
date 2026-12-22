import XCTest
@testable import Just

final class LanguageReferenceParityTests: XCTestCase {
    func testComputedSuperCapturesBaseAndConvertsKeyOnce() {
        check("""
            const calls = [];
            const first = { get x() { calls.push('first get'); return 4; },
                            set x(v) { calls.push('first set ' + v); } };
            const second = { get x() { calls.push('second get'); return 7; },
                             set x(v) { calls.push('second set ' + v); } };
            const third = { get x() { throw new Error('wrong base'); } };
            const object = { __proto__: first,
                add() { return super[keyExpression()] += (calls.push('rhs'), 3); },
                assign() { super.x = (Object.setPrototypeOf(this, second), 8); }
            };
            function keyExpression() {
                calls.push('expression');
                Object.setPrototypeOf(object, second);
                return { toString() { calls.push('key'); Object.setPrototypeOf(object, third); return 'x'; } };
            }
            const result = object.add();
            Object.setPrototypeOf(object, first);
            object.assign();
            result === 10 && calls.join(',') === 'expression,key,second get,rhs,second set 10,first set 8'
            """)
    }

    func testDeleteSuperEvaluatesTheReferenceWithoutCoercingItsKey() {
        check("""
            const calls = [];
            const key = { toString() { calls.push('conversion'); return 'x'; } };
            const object = { __proto__: null, run() { return delete super[(calls.push('expression'), key)]; } };
            class Parent {}
            class Child extends Parent {
                constructor() { delete super[(calls.push('uninitialized'), key)]; }
            }
            for (const operation of [() => object.run(), () => new Child()]) {
                try { operation(); calls.push('did not throw'); }
                catch (error) { calls.push(error.name); }
            }
            calls.join(',') === 'expression,ReferenceError,ReferenceError'
            """)
    }

    func testDerivedReturnValidationFollowsCatchAndFinally() {
        check("""
            const calls = [];
            class Parent { constructor() { calls.push('super'); } }
            class Primitive extends Parent {
                constructor() {
                    try { return 0; } catch (e) { calls.push('caught return'); super(); }
                    finally { calls.push('finally'); }
                }
            }
            class PlainPrimitive extends Parent {
                constructor() {
                    super();
                    try { return 0; } catch (e) { calls.push('caught plain return'); }
                }
            }
            class InitializedInFinally extends Parent {
                constructor() { try { return; } finally { super(); } }
            }
            class Override extends Parent {
                constructor() { try { return 0; } finally { return { replaced: true }; } }
            }
            try { new Primitive(); calls.push('did not throw'); }
            catch (error) { calls.push(error.name); }
            try { new PlainPrimitive(); calls.push('did not throw'); }
            catch (error) { calls.push(error.name); }
            const value = new InitializedInFinally();
            const replacement = new Override();
            value instanceof InitializedInFinally && replacement.replaced &&
                calls.join(',') === 'finally,TypeError,super,TypeError,super'
            """)
    }

    func testPostfixReturnsTheConvertedNumberOrBigInt() {
        check("""
            let numericConversions = 0;
            const object = { named: { valueOf() { numericConversions++; return 6n; } }, text: '10' };
            const key = Symbol('counter');
            object[key] = 11n;
            const named = object.named++;
            const text = object.text--;
            const computed = object[key]--;
            class Parent { get value() { return 14n; } set value(v) { this.stored = v; } }
            class Derived extends Parent {
                #counter = 17n;
                run() { return [super.value++, this.#counter--, this.#counter]; }
            }
            const receiver = new Derived();
            const [superValue, privateValue, finalPrivate] = receiver.run();
            named === 6n && object.named === 7n && numericConversions === 1 && text === 10 && object.text === 9 &&
                computed === 11n && object[key] === 10n && superValue === 14n && receiver.stored === 15n &&
                privateValue === 17n && finalPrivate === 16n
            """)
    }

    func testOwnKeysUseArrayIndexRangeAndFunctionPropertyCreationOrder() {
        check("""
            function assign(receiver) { receiver.user = true; }
            const plain = Object.create(Function.prototype);
            assign(plain);  // warm the add transition for the same prototype
            const f = function named(a, b) {};
            assign(f);
            Object.defineProperty(f, 'length', { enumerable: true });
            Object.defineProperty(f, 'name', { enumerable: true });
            const preserved = Reflect.ownKeys(f).join(',') === 'length,name,prototype,user' &&
                Object.keys(f).join(',') === 'length,name,user';
            delete f.name;
            Object.defineProperty(f, 'name', { value: 'replace', enumerable: true });
            const symbol = Symbol('last');
            const object = { 4294967295: true, other: true, 2147483647: true, [symbol]: true,
                             4294967294: true, 1: true, '01': true };
            const expected = '1,2147483647,4294967294,4294967295,other,01';
            const iteration = [];
            for (const key in object) iteration.push(key);
            const asArray = Reflect.ownKeys(object);
            preserved && Object.keys(f).join(',') === 'length,user,name' &&
                asArray.pop() === symbol && asArray.join(',') === expected &&
                Object.keys(object).join(',') === expected && iteration.join(',') === expected &&
                Object.entries(object).map(([key]) => key).join(',') === expected
            """)
    }

    func testEvalSharesDerivedConstructorThisAndSuper() {
        check("""
            class Base {
                constructor(value) { this.value = value; }
                get receiver() { return this; }
            }
            const errors = [];
            const Child = class extends Base {
                field = 7;
                constructor() {
                    const read = eval("() => this");
                    if (eval("6") !== 6) throw Error("eval before super");
                    try { this; } catch (error) { errors.push(error.name); }
                    try { eval("eval('this')"); } catch (error) { errors.push(error.name); }
                    try { (() => eval("this"))(); } catch (error) { errors.push(error.name); }
                    if (eval("new.target") !== Child) throw Error("lost new.target");
                    const initialize = eval("() => super(12)");
                    if (initialize() !== this || read() !== this || eval("super.receiver") !== this)
                        throw Error("lost derived receiver");
                    if (eval("(function(){return eval('this')})()") !== undefined)
                        throw Error("leaked receiver into ordinary function");
                }
            };
            const object = new Child;
            const direct = new class extends Base { constructor() { eval("super(8)"); } }();
            object.value === 12 && object.field === 7 && direct.value === 8 &&
                errors.join() === "ReferenceError,ReferenceError,ReferenceError"
            """)
    }

    func testAnonymousClassAndBigIntFieldNames() {
        check("""
            const object = new class {
                128 = class {};
                0x81n = class {};
                9007199254740993n = class {};
                static 0x82n = class {};
            }();
            const noArguments = new class { value = 2 };
            noArguments.value === 2 && object[128].name === "128" &&
                object[129].name === "129" && object["9007199254740993"].name === "9007199254740993" &&
                object.constructor[130].name === "130"
            """)
    }

    func testSuperCallSelectsItsConstructorBeforeEvaluatingArguments() {
        check("""
            function observed(create) {
                try { return create().result; }
                catch (error) { return error.name; }
            }
            class First { constructor(value) { this.result = "first:" + value; } }
            class Second { constructor(value) { this.result = "second:" + value; } }
            class Ordinary extends First {
                ownField = true;
                constructor() {
                    super((Object.setPrototypeOf(Ordinary, Second), 3));
                }
            }
            class Spread extends First {
                constructor() {
                    const args = { *[Symbol.iterator]() { Object.setPrototypeOf(Spread, Second); yield 4; } };
                    super(...args);
                }
            }
            class InitiallyInvalid extends First {
                constructor() { super((Object.setPrototypeOf(InitiallyInvalid, First), 5)); }
            }
            Object.setPrototypeOf(InitiallyInvalid, null);
            class ThrowingArguments extends First {
                constructor() { super((() => { throw new RangeError("argument expression"); })()); }
            }
            Object.setPrototypeOf(ThrowingArguments, Math.sin);
            const first = new Ordinary();
            const results = [first.result, new Ordinary().result, new Spread().result,
                new Spread().result, observed(() => new InitiallyInvalid()),
                observed(() => new ThrowingArguments())];
            first.ownField && results.join() === "first:3,second:3,first:4,second:4,TypeError,RangeError"
            """)
    }

    func testDiscardedCapturedBindingReadsStillCheckInitialization() {
        check("""
            function observed(read) {
                try { return read(); }
                catch (error) { return error.name; }
            }
            const block = observed(() => {
                { let value = read(); function read() { value; } }
                return "missed";
            });
            const cases = observed(() => {
                switch (1) {
                case 0: let value;
                case 1: (function() { value; })();
                }
                return "missed";
            });
            const parameters = observed(() => {
                ((read = () => { value; }, value = read()) => {})();
                return "missed";
            });
            const initialized = observed(() => {
                const read = () => { value; C; return "ready"; };
                let value = 2;
                class C {}
                return read();
            });
            [block, cases, parameters, initialized].join() === "ReferenceError,ReferenceError,ReferenceError,ready"
            """)
    }

    private func check(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let options = JustOptions().applyingEnvironment(ProcessInfo.processInfo.environment)
        let runtime = JustRuntime(options: options)
        defer { runtime.teardown() }
        let context = runtime.newContext()
        let result = context.eval(source: source, filename: "reference-parity.js")
        defer { context.release(result) }
        if result.isException {
            let error = context.takeException()
            defer { context.release(error) }
            XCTFail(context.errorText(error) ?? "Reference parity fixture threw", file: file, line: line)
        } else {
            XCTAssertTrue(context.toBool(result), file: file, line: line)
        }
    }
}
