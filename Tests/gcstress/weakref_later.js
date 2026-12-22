// GC stress: WeakRef targets are kept alive until the end of the job that made or deref'd them (ECMA-262
// AddToKeptObjects / ClearKeptObjects; JSC agrees). So the "dead" target is checked from a later task, after the
// kept list is cleared, and FinalizationRegistry callbacks have had their turn. Deterministic text only.
function report(tag, f) { var v; try { v = String(f()); } catch (e) { v = "THREW " + e.message; } console.log(tag + " = " + v); }
var cleaned = [];
var reg = new FinalizationRegistry(function (held) { cleaned.push(held); });
var kept = { tag: "kept" }; kept.self = kept; reg.register(kept, "kept");
var keptRef = new WeakRef(kept);
var deadRefs = [];
for (var i = 0; i < 50; i++) (function (i) { var d = { i: i }; d.self = d; reg.register(d, "dead" + i); deadRefs.push(new WeakRef(d)); })(i);
__gc();
report("sync.kept", function () { return keptRef.deref() === kept; });
report("sync.deadStillKept", function () { return deadRefs[0].deref() !== undefined; });
setTimeout(function () {
  __gc(); __gc();
  report("later.kept", function () { return keptRef.deref() === kept && keptRef.deref().tag; });
  report("later.deadCleared", function () { return deadRefs.filter(function (r) { return r.deref() === undefined; }).length; });
  setTimeout(function () {
    report("later.cleanups", function () { return cleaned.length + "/" + (cleaned.indexOf("kept") < 0); });
    console.log("DONE");
  }, 0);
}, 0);
