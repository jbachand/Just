// MISC-02 base64 / hex corpus: Tools/misc02/capture.sh runs it under the system jsc -> Golden/base64.jsc.txt.
// Edge cases (option order, texts, whitespace, alphabets, detach / resize) then a slice of the black-box sweep.
function t(s){ try { var r = (0,eval)(s); print(s, " => ", typeof r === "object" && r !== null ? JSON.stringify(r) + (r instanceof Uint8Array ? "U8["+Array.from(r)+"]" : "") : String(r)); } catch(e) { print(s, " => THROW", e.name + ": " + e.message); } }
t("Uint8Array.fromBase64(1)");
t("Uint8Array.fromBase64('AA', 1)");
t("Uint8Array.fromBase64('AA', {alphabet:'x'})");
t("Uint8Array.fromBase64('AA', {alphabet:1})");
t("Uint8Array.fromBase64('AA', {lastChunkHandling:'x'})");
t("Uint8Array.fromBase64('A')");
t("Uint8Array.fromBase64('A$')");
t("Uint8Array.fromBase64('AAA=A')");
t("Uint8Array.fromBase64('AB', {lastChunkHandling:'strict'})");
t("Uint8Array.fromBase64('AB==', {lastChunkHandling:'strict'})");
t("Uint8Array.fromBase64('AA==', {lastChunkHandling:'strict'})");
t("Uint8Array.fromBase64('AQ==')");
t("Uint8Array.fromBase64('AAA', {lastChunkHandling:'stop-before-partial'})");
t("Uint8Array.fromBase64('-_', {alphabet:'base64url'})");
t("Uint8Array.fromBase64('+/', {alphabet:'base64url'})");
t("Uint8Array.fromBase64('=')");
t("Uint8Array.fromBase64('A=')");
t("Uint8Array.fromBase64('AA=')");
t("Uint8Array.fromBase64('AA=', {lastChunkHandling:'stop-before-partial'})");
t("Uint8Array.fromBase64(' A A\\nA A\\t\\f\\r ')");
t("Uint8Array.fromBase64('AAAA\\u00a0')");
t("Uint8Array.fromHex(1)");
t("Uint8Array.fromHex('abc')");
t("Uint8Array.fromHex('zz')");
t("Uint8Array.fromHex('AbCd')");
t("Uint8Array.prototype.toHex.call([])");
t("Uint8Array.prototype.toHex.call(new Int8Array(1))");
t("Uint8Array.prototype.toBase64.call(1)");
t("new Uint8Array([1]).toBase64(1)");
t("new Uint8Array([1]).toBase64({alphabet:'y'})");
t("new Uint8Array([251,255]).toBase64({alphabet:'base64url', omitPadding:1})");
t("var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); u.toBase64()");
t("var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); u.toHex()");
t("var u=new Uint8Array(4); [u.setFromBase64('AQID'), u]");
t("var u=new Uint8Array(4); [u.setFromBase64('AQIDBAUG'), u]");
t("var u=new Uint8Array(4); try{u.setFromBase64('AQID$')}catch(e){}; u");
t("var u=new Uint8Array(4); [u.setFromHex('0102zz'), u]");
t("var u=new Uint8Array(4); try{u.setFromHex('0102zz')}catch(e){}; u");
t("var u=new Uint8Array(1); u.setFromHex('010')");
t("var u=new Uint8Array(1); u.setFromHex(1)");
t("Uint8Array.prototype.setFromHex.call(1, 'aa')");
t("var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); u.setFromHex('aa')");
t("var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); u.setFromBase64('aa')");
t("var log=[]; Uint8Array.fromBase64('AA', {get alphabet(){log.push('a'); return undefined}, get lastChunkHandling(){log.push('l')}}); log");
t("var log=[]; try{Uint8Array.fromBase64(1, {get alphabet(){log.push('a'); return undefined}, get lastChunkHandling(){log.push('l')}})}catch(e){log.push(e.name)}; log");
t("var log=[]; new Uint8Array(1).toBase64({get alphabet(){log.push('a'); return undefined}, get omitPadding(){log.push('o')}}); log");
t("var log=[]; var b=new ArrayBuffer(2); var u=new Uint8Array(b); try{u.toBase64({get alphabet(){log.push('a'); b.transfer(); return undefined}})}catch(e){log.push(e.name+e.message)}; log");
function t2(s){ try { var r = (0,eval)(s); print(s, " => ", typeof r === "object" && r !== null ? JSON.stringify(r) : String(r)); } catch(e) { print(s, " => THROW", e.name + ": " + e.message); } }
t2("var log=[]; try{Uint8Array.fromBase64('AA', {get alphabet(){log.push('a'); return 'q'}, get lastChunkHandling(){log.push('l')}})}catch(e){log.push(e.name)}; log");
t2("var log=[]; try{new Uint8Array(1).toBase64({get alphabet(){log.push('a'); return 'q'}, get omitPadding(){log.push('o')}})}catch(e){log.push(e.name)}; log");
t2("var log=[]; var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); try{u.setFromBase64(1)}catch(e){log.push(e.message)}; log");
t2("var log=[]; var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); try{u.setFromBase64('AA', 3)}catch(e){log.push(e.message)}; log");
t2("var log=[]; var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); try{u.setFromBase64('AA', {get alphabet(){log.push('a')}, get lastChunkHandling(){log.push('l')}})}catch(e){log.push(e.message)}; log");
t2("var log=[]; var b=new ArrayBuffer(2); var u=new Uint8Array(b); try{u.setFromBase64('AA', {get alphabet(){log.push('a')}, get lastChunkHandling(){log.push('l'); b.transfer()}})}catch(e){log.push(e.message)}; log");
t2("var b=new ArrayBuffer(2); var u=new Uint8Array(b); b.transfer(); try{u.setFromHex(1)}catch(e){e.message}");
t2("new Uint8Array(1).setFromBase64(1)");
t2("new Uint8Array(1).setFromBase64('A', 1)");
t2("new Uint8Array(1).setFromBase64('A', {alphabet:2})");
t2("new Uint8Array(1).setFromBase64('A', {lastChunkHandling:2})");
t2("new Uint8Array(1).setFromBase64('A$')");
t2("new Uint8Array(1).setFromBase64('A')");
t2("Uint8Array.prototype.setFromBase64.call({}, 'A')");
t2("new Uint8Array(0).setFromBase64('$$$')");
t2("new Uint8Array(0).setFromHex('$$')");
t2("new Uint8Array(0).setFromHex('$')");
t2("new Uint8Array(1).setFromBase64('AAAA', {lastChunkHandling:'strict'})");
t2("new Uint8Array(1).setFromBase64('AAAA=')");
t2("new Uint8Array(2).setFromBase64('AAAA')");
t2("new Uint8Array(2).setFromBase64('AA AA')");
t2("new Uint8Array(3).setFromBase64(' AA AA ')");
t2("new Uint8Array(3).setFromBase64('AA==  ')");
t2("new Uint8Array(3).setFromBase64('AA= =  ')");
t2("new Uint8Array(3).setFromBase64('AAA=  ')");
t2("new Uint8Array(3).setFromBase64('AAA', {lastChunkHandling:'stop-before-partial'})");
t2("new Uint8Array(3).setFromBase64('AAAAAA=', {lastChunkHandling:'stop-before-partial'})");
t2("new Uint8Array(3).setFromBase64('AAAAA', {lastChunkHandling:'loose'})");
t2("Array.from(Uint8Array.fromBase64('AAB', {lastChunkHandling:'loose'}))");
t2("Uint8Array.fromBase64('AAB', {lastChunkHandling:'strict'})");
t2("Uint8Array.fromBase64('AAB=', {lastChunkHandling:'strict'})");
t2("Array.from(Uint8Array.fromBase64('AAB='))");
t2("Uint8Array.fromBase64('\\u0100AAA')");
t2("Uint8Array.fromBase64('AAAA\\u000b')");
t2("new Uint8Array(1).toBase64({omitPadding:true})");
t2("new Uint8Array([1,2,3,4,5]).toBase64()");
t2("new Uint8Array([1,2,3,4,5]).toHex()");
t2("new Uint8Array(new ArrayBuffer(8,{maxByteLength:16}), 2).toHex()");
t2("var b=new ArrayBuffer(8,{maxByteLength:16}); var u=new Uint8Array(b, 4, 2); b.resize(5); u.toHex()");
t2("Uint8Array.fromBase64.length + ',' + Uint8Array.prototype.toBase64.length + ',' + Uint8Array.prototype.setFromHex.name");
t2("var C=function(){}; Object.setPrototypeOf(C, Uint8Array); C.fromHex('ab') instanceof C");
t2("class D extends Uint8Array {}; D.fromHex('ab').constructor === Uint8Array");
t2("new (class D extends Uint8Array {})(2).toHex()");
t2("new Uint8Array([1]).toBase64(null)");
t2("new Uint8Array([1]).toBase64(undefined)");
t2("new Uint8Array([1]).toBase64(function(){})");
t2("Uint8Array.fromBase64(new String('AA'))");
(function(){ var C=["", "  A=A=$=A=", " $-", " + QQ", " +_Q=_=$A", " -AA+_=$-_=", " //B=_$=$_/", " /A_-AQ=", " =+=/= Q", " ===BA-", " =ABA_ =", " =_A =B", " A+/A+_A=", " A= ", " A=BA=AAQ-", " AAA", " AQ=/  =", " B=QQA", " Q/=", " QBB=", " _A_AQ", "$ /", "$ _AA=", "$$AA-AAA_AA", "$+=", "$-/_BA=$=/", "$-B/AA$Q", "$/A=A- =-", "$=+Q+", "$=A+=A", "$=ABAA=", "$A +B B/AQA", "$A-B=--=", "$A=AA", "$AA=BQQ=", "$ABA =/A", "$A_BAQAQ", "$BA=$B_", "$Q=/=+ /B=A", "$QQ-+= A=B_", "$_A+", "+ $===$", "+$ =A=", "+$ABB A", "++$= _+", "+-", "+-AQ", "+/AAB", "+=-=", "+===A=", "+=ABA===_", "+=_A/", "+A+A$/A ", "+A=--A", "+AA+A=Q", "+AA_B=+", "+B+=_AQ", "+Q -QA _$A", "+QQA+-_ +B/", "+_A_+$/= =", "- A", "-$-=_$=+", "-$AA_-A$=/_", "-+A+ Q=-", "--=", "-/-_Q=-AB ", "-/AQA=", "-=$A=BBB-= ", "-==/$B$=", "-=A==$= =$=", "-=QAAA", "-A$=", "-A= +", "-A=A_Q=B", "-AA==$A", "-AQ++$AA_+", "-B+ ", "-BQ=BA", "-QA$", "-_$_", "-_B", "/ ==$AAAQ", "/$-$ ", "/$B-_=B$AA_", "/+=$==  B=A", "/-$+", "/-B=A+", "//=B /", "/=$ =+A", "/==A=-$BA$B", "/=B AAA=Q", "/A /A /=AA$", "/A/", "/A===ABAB", "/AA$A B$B", "/AAAQA=", "/AQA-=", "/B/-AA", "/Q$A=A", "/QAAAA-QA$A", "/_-A/==", "/_Q", "= $$/=BA-", "= /=B   Q$", "= ==_", "= A_A$+A=", "=$ A", "=$=$A", "=$A-", "=$BA- AQB= ", "=+$-+-=+-AA", "=+=", "=+A=/A/A", "=+Q/B/BAAA_", "=-$A =+__", "=-=-Q+A$==A", "=-AA", "=-Q_A $=-", "=/+=/A_/=A", "=/=$", "=/A/", "=/Q+", "== =/A", "==$AB=+=QB", "==+B+", "==/A-Q=", "====", "===AQ-A-$A+", "==A/=$+", "==AAA A=", "==BA== -=/", "==QB", "=A $Q A$AA", "=A$=", "=A+/++/", "=A-/==/=AA", "=A/==", "=A=+_A=", "=A==QA_/", "=A=Q= = A-", "=AA$A/Q=A=B", "=AAA", "=AAB-=+A$=", "=AB= $QQQ ", "=AQ-AB$ ", "=A_A=_ +=-", "=B++Q$", "=BA$=_= ", "=BA_B_=", "=Q ", "=Q= ", "=QA+AA", "=QBA", "=_ AA_==/ _", "=_/=+A-/=A-", "=_=BAA=AQB", "=_AA =", "=_QB", "A $Q", "A /", "A A ABB", "A B__ A=", "A$ =$ ==+", "A$+= ", "A$= __=++/=", "A$A+", "A$B=Q$$", "A+ A", "A+-AA-", "A+===BA- ", "A+AAQB_-==", "A+_A _", "A-+ A__Q", "A-= _", "A-A", "A-ABA", "A-_= $=B", "A/+A/$", "A/===$_/BA$", "A/A= ", "A/A_/A=-=-", "A/_=AA", "A= A", "A=$/A=Q=/_", "A=+-=/A=", "A=- A=BA$", "A=-BQAA + ", "A=/AB- Q_A", "A===", "A==AA", "A=A =A", "A=A==", "A=AAAABA_", "A=B-+", "A=QA AAQ", "AA", "AA A - ", "AA$/A+", "AA+/ A=BBA$", "AA+Q-A", "AA-_==", "AA/A=", "AA=+A+", "AA== A_-_ ", "AA=AA", "AA=_-_+ BA", "AAA- A A", "AAA=/Q", "AAAA=A$/+AQ", "AAABA=/A$", "AAB A+QQ+B=", "AAB_", "AAQQ/--B$$=", "AA_A=AQ", "AB A=AAAA", "AB- B", "AB=$=_A", "ABA-A/AAA=", "ABB--AAA A", "AQ ", "AQ+A-===", "AQ=", "AQ=_ -", "AQAAA=A =", "AQ_", "A_+/=", "A_/=A_/", "A_=A+-===-", "A_A/A/BA+-Q", "A_B", "B  ", "B AA", "B$=Q=-=", "B+/-A+A", "B- =A__=Q", "B-AA=A=QA", "B/A", "B=+$QAA", "B==A_== B-", "B=A=B=AA", "B=QA", "BA AB==AA", "BA-_A", "BA=A- Q", "BAA/_", "BABAQ=/$A", "BB/+$A+A=A", "BQ/A =$", "B_ = ", "B__B/", "Q B$A=AB", "Q$=B_=AQ$", "Q+=_=+", "Q-/==/=A_$", "Q//BB+/==", "Q= Q$A", "Q=/$-=A", "Q=A/", "Q=B+=AB==", "QA$=B$", "QA= B", "QA=B$", "QAAQ", "QA_ ==Q", "QBA=$AA=A", "QQA$B==$_+=", "Q_=A_$", "_ -$", "_ QB/", "_$A_B _=$A$", "_+AA A/ A+", "_-A=QA A+_", "_/=-=A A=", "_= -BA=$", "_=-BA==", "_==AAA", "_=ABAA$", "_=_", "_A+A$A/= Q", "_A=", "_AA+$+ ", "_AB=A==", "_B$BA", "_BB ", "_QA=A==/B", "__===A "];
var M=['loose','strict','stop-before-partial'], A=['base64','base64url'];
for (var i=0;i<C.length;i++) for (var n=-1;n<5;n++) for (var m=0;m<3;m++) for (var a=0;a<2;a++) {
  var out;
  try { if (n<0) { out = Array.from(Uint8Array.fromBase64(C[i], {alphabet:A[a], lastChunkHandling:M[m]})).join('.'); }
        else { var u=new Uint8Array(n); var r=u.setFromBase64(C[i], {alphabet:A[a], lastChunkHandling:M[m]}); out=r.read+','+r.written+','+Array.from(u).join('.'); } }
  catch(e) { out='E'+(n<0?'':(','+Array.from(u).join('.'))); }
  print(JSON.stringify([C[i],n,m,a,out]));
}
})();
(function(){ var C=["", "  $", "  00", "  F$", "  aa", " $ a", " $0$", " $F ", " $aF", " 0 $", " 0$F", " 07$dAg$9B", " 0a", " 196F6", " 35A$65g$cF", " 4bC8cab9", " 652", " 73DGC", " 865", " 9B", " AGD0d$B23f", " CAfE 95", " EcGe$e8AF", " F a", " F0$", " FFF", " FcEgFG", " a ", " a$0", " aF", " aa$", " c4", " dC7$$CB", " f94", " gFD6D", "$  a", "$ 0$", "$ F ", "$ a0", "$$ F", "$$$a", "$$71GG1BEF5", "$$a$", "$0 F", "$00", "$0F ", "$0a0", "$2", "$2F8e", "$42a7$", "$6227a 2G8", "$7Ge329", "$9cdD$e3", "$BbDfBfD", "$Cdb$b$Cg", "$E9C889", "$F $", "$F$a", "$F5C5B", "$FF0", "$Fbba", "$GEG", "$a  5A 86", "$a$0", "$a2 5D2g6", "$aFa", "$ag0", "$beC", "$ce", "$dG70", "$f", "$g67", "0  F", "0 0 ", "0 7D5143A c", "0 a ", "0$ $", "0$$a", "0$Bba", "0$a", "00  ", "00$F", "00DF", "00a ", "019", "03", "04acabG42", "064F9c8$aD", "079$4cD", "08cgCag9 ", "09Agc6D3", "0AAAFBAe8b", "0BbFFAgAA", "0D", "0E ", "0F $", "0F$a", "0FF", "0Fa$", "0GABCd5", "0a 0", "0a0", "0aD0E3g7e88", "0aa", "0b8d", "0c96bCB", "0de5A8fC9GE", "0f", "0gC 4", "1 4Fa", "10Bf6aE", "11CFbGa", "12C", "144cG7", "16 5E60 F", "18Ccd", "19EDEDAd93 9", "1B5a$7b ", "1D6cfgCB", "1EBAbEe642f", "1G0D3g6C7D2", "1aC3C", "1c37A9d$41D", "1e", "1fC", "1g7Af", "2 DG", "20E BDDaEEC4", "22ac", "241", "2686E$FD ", "28F", "2AcG9", "2C2aAe0G", "2E", "2FB5gA4DcC2", "2Ga2F44A2", "2c0a4A388A5D", "2dA$CEA82b", "2f617E2 deg", "2ge8D", "3 d2FG46", "30BDbg9cF gE", "319bc", "328", "339EgA$5", "36179ed", "3A c4E0e", "3C57g31", "3EA0886$$6", "3G94d233Fbc", "3aB3dE", "3c$e$17eg", "3ed3", "3gA9C", "4 f022", "4$d20FfAA2", "419e2ecg", "42bc 11CdB6", "43afaa", "44a949CDD$9", "478EB3FAg4a", "4934d9g3", "4AA8g3", "4C f190b2da", "4D", "4Ea", "4F62d", "4GE6", "4b", "4dGc", "4e93f4F9", "4fEC51gF4g", "4gc8 a2d", "5$1ab7", "5022cee$e", "51a7E7c", "53", "53ffF5$6cc", "54F", "557ad", "56aD52bg2", "58Dc", "59bgAfCFa", "5Ab3c F14", "5C48f9", "5D", "5EB2fg", "5FGcc3Ed", "5aG166GBeAa4", "5cf 6", "5dFbgE86D3G", "5eb9A5cea0", "5gA4E$64", "6 8455E8gf ", "6$FDcA9D4 0c", "60Ga2CA9$", "631G", "64A$EG", "65aG", "66CBg0G92fe", "67eB6", "6963dAe81", "6C8Fa779b", "6D9EA58e", "6E2dA", "6G9cc4", "6bd", "6dc5GF6eEebC", "6f 4", "6g", "7 3462B1a5b", "70$21 EG$4Ge", "713839c", "7360g", "74B", "76$B5G79", "77d72210", "792e42g3F47", "7A8ac2f2E$01", "7BFB0f", "7CcCe", "7D87G71E80Ed", "7Ee7d60GgD7", "7G3F$89 Gg", "7a3G fcB4", "7b34G31b0gbc", "7cC3Af8ee1", "7eCbEDB0F0", "7g81e86aB6G4", "8$14Fe03", "813C", "829d93d2", "83F3CAa", "84GgA Fc5", "86AAbB7", "87f$bDF4A4", "89aFD", "8B00E", "8Cd0$fDF8", "8E$ 7$", "8Eee347c", "8G4 f gbaDA", "8afeAfcB", "8ca1", "8dC91Ffb19Bf", "8f83AGdfAG", "9 $17ABb", "90", "916", "92FaaGc", "941 F DF", "94eD25aGf$bF", "970A5B", "986E", "99ec72f", "9BBBDbfC832", "9D05cA5Fc", "9EcDbBf59", "9Fg", "9bEEG0e0b", "9cG2EfEa", "9dG", "9efFf000d", "A B", "A0F8", "A1eb5GbGb", "A374BGafC93", "A56", "A6f 31C", "A7bAF", "A93a4f", "A9gFf6", "AAfgc1E", "ABb8224", "AD2C", "AFFG", "Aa3582bc", "Aab", "Ac0A6", "Ae062B3b5f1", "Ag3b4CfC", "B G72f9F4B3g", "B$Dd1G26a77e", "B0g5a24Ce54", "B29", "B2gDd$E", "B49F5C$b", "B5e3ec909D8", "B72D$g9aB5", "B9", "BA49e$fD", "BBbga", "BCFgE b", "BE73A8", "BG9", "Bag83dB5fdb", "Bc9cbe$", "Be$2", "Bf9G67", "BgC", "C GB1", "C$Ea$561Ff30", "C10BDa", "C1f", "C3814", "C54D$Bgdb87", "C6b9c0$E$G5", "C7e7g6dF", "C9b", "CC$dcEC", "CD95aEa", "CEfa4A9", "CG5a7Gb", "Ca4Dg04$f14f", "Cbd14478B", "CcEbD8", "Ce211", "Cf03", "CgFbd71Ba F7", "D$24729", "D0ac8dfE0dcG", "D1gb", "D35f$ggeC", "D4a68gD9 5b", "D5e840", "D86c", "D9gdBg7f7fC8", "DAe38e8ceB1a", "DC$afF", "DDec48$", "DEc4g3e$8e", "DG$35bFCEGDf", "DaE774CC", "Dbfg", "Dce", "De0c209a2eGe", "DfF28edA24e", "Dgge$", "E$", "E1aB5fg", "E3Bc92988dCf", "E4A7c0", "E5AB", "E698", "E72G a89ab", "E8Db5", "E9Fd9Ga", "EB46f95", "ED6ADafFGG", "EE35a21", "EF49A7212CB", "EG$226CgFA", "EaG$D", "Ec$D", "Ed2ACBAA", "EeD1 GEE", "Eg$88Cda99E", "F ", "F $$", "F 0a", "F a ", "F$ $", "F$$a", "F$5Febf6baD", "F$a$", "F0 F", "F00", "F0Bd3C8fdG$", "F0a ", "F1", "F342e8 Fa67", "F4e68A", "F7E FD$4F", "F83BBCd7$", "F9DC9B0 cda", "FBAB", "FDf67G", "FF ", "FF$0", "FF0F", "FFFF", "FG", "FGg88c", "Fa$", "Fa00", "FaF$", "Faaa", "Fe", "Ff3f", "Fge", "G$BcD35E0", "G1Ba4gace1$", "G29EE4eF", "G339", "G4g930", "G730acCafa8", "G8Fbf", "G935", "GAA9d", "GBFBC5d", "GC9Fa", "GD6333a1F38f", "GED", "GG940cf", "Ga78e13", "Gc2438", "Gcg8", "Ge Fg31B8a", "Gf$ F8 dd", "Gg398f0ada", "a  ", "a $$", "a 0a", "a F$", "a aa", "a$ a", "a$0$", "a$F", "a$a$", "a0 F", "a00 ", "a0F ", "a0aF", "a2CedGbAB", "a3G5", "a4Add ", "a7  8B8", "a8", "a92B", "aAGFDEeE8", "aBG24a80", "aCEEC62B93eG", "aE", "aEdf b03aB", "aF a", "aF0 ", "aF5f1cfb67c", "aFa", "aa  ", "aa$F", "aa6", "aaa", "ab8 7$1eA5", "ad", "af", "ageb E", "b$0DBecb1", "b06Bf5", "b27e5gce", "b3833de7", "b5eGFFcc", "b7f83", "bA", "bBCAf 22 FG5", "bCF4", "bEcAf6aG 5E7", "bGB3", "bc8d9A8b3b50", "be4531", "bf4a5e", "bgEefBd$Dd", "c A$28", "c1E", "c3110F", "c4CCbe", "c6$", "c714b3", "c7g5dB7BA", "c8fb03 5G341", "cA9EFcd06F76", "cBga9b2$Fe", "cE0AeFA5", "cG17", "ca5AC63fDb9", "cb46b3C", "cc15dfBfb", "ce", "cfgD$a$A", "cgc5E dAE6F", "d 37C6E7B", "d$b", "d06d07b1FE20", "d1C8DB925Ae5", "d3  88E36$5e", "d4Bae", "d63", "d7dF$", "d8e3 A6D", "dA6E ", "dB3G1a91a25c", "dCF", "dE", "dF2dFC3C", "dGe7cD", "dad$5A", "dba 44", "ddD", "df", "dffd", "e", "e$6cec9G1 D", "e0AgbAdG", "e1c fG ad8", "e5", "e6fd7", "e8Aa99CF8", "e9B", "eAe157aB96C", "eC471A", "eDBfC1", "eEDE1AFAAC0", "eG 8F17", "eb", "ec25GD0", "ed9b1", "eec7A$0", "efgC9e3CG", "egff1cC", "f$38DFeE0", "f02d7C", "f1CbC$8g", "f28d9", "f3B38$", "f5$0cE", "f6B3b$5", "f7d", "f8aFff77083f", "f9e1d2a3Ge", "fBF", "fCf8acEd", "fE54Ca3", "fG$5", "faC", "fbca3F", "fdg3D3d0Dfb6", "ff6 5gD93F4", "g", "g$", "g0aa", "g1GFadf", "g3", "g4", "g6", "g7DC64", "g8d06c8", "gA8E ac", "gB5eGgF", "gCbB794", "gE$fEFFc$", "gF761E", "ga", "gbFc74D", "gdCb88f5FgG", "gf", "gg0110B"];
for (var i=0;i<C.length;i++) for (var n=-1;n<5;n++) { var out, u;
  try { if (n<0) out=Array.from(Uint8Array.fromHex(C[i])).join('.'); else { u=new Uint8Array(n); var r=u.setFromHex(C[i]); out=r.read+','+r.written+','+Array.from(u).join('.'); } }
  catch(e) { out='E'+(n<0?'':(','+Array.from(u).join('.'))); }
  print(JSON.stringify([C[i],n,out])); }
})();
