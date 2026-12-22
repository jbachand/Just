// Run under jsc: jsc date_diff.js -- corpus.txt   (see date_diff.sh)
var lines = read(arguments[0]).split("\n");
function f(x) { return Object.is(x, NaN) ? "NaN" : String(x); }
for (var i = 0; i < lines.length; i++) {
  var l = lines[i];
  if (!l) continue;
  var k = l[0], a = l.slice(1);
  if (k == "P") print("P" + f(Date.parse(a)));
  else if (k == "T") {
    var d = new Date(Number(a)), iso;
    try { iso = d.toISOString(); } catch (e) { iso = "RangeError:" + e.message; }
    print("T" + d.toString() + "|" + d.toDateString() + "|" + d.toTimeString() + "|" + d.toUTCString() + "|" + iso);
  }
}
