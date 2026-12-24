// The page the program shows in the laptop's own browser. Nothing on it leaves
// the laptop.
#pragma once
static const char kPage[] = R"PAGE(<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Glass rear speaker test</title>
<style>
:root{--bg:#f4f5f7;--card:#fff;--ink:#16181d;--dim:#5d6470;--line:#d9dde3;--go:#1859c9;--goink:#fff;--good:#1b7f3f;--bad:#b3261e;--warn:#8a5a00}
@media(prefers-color-scheme:dark){:root{--bg:#15171c;--card:#1f2229;--ink:#eceef2;--dim:#a3aab6;--line:#363b45;--go:#7eaaff;--goink:#0c1424;--good:#6fd293;--bad:#ff8f86;--warn:#f0bd62}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.45 "Segoe UI",system-ui,sans-serif}
main{max-width:820px;margin:0 auto;padding:24px 20px 60px}
h1{font-size:24px;margin:0 0 4px}
h2{font-size:18px;margin:0 0 10px}
p{margin:6px 0}
.dim{color:var(--dim);font-size:15px}
section{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:18px 20px;margin-top:16px}
#big{font-size:44px;font-weight:600;line-height:1.1;font-variant-numeric:tabular-nums}
#msg{font-size:18px;min-height:27px}
.bad{color:var(--bad)}.good{color:var(--good)}.warn{color:var(--warn)}
.row{display:flex;flex-wrap:wrap;gap:12px;align-items:end}
label{display:block;font-size:15px;color:var(--dim)}
input[type=text],select{font:inherit;color:var(--ink);background:var(--bg);border:1px solid var(--line);border-radius:8px;padding:9px 10px;max-width:100%}
#addr{width:200px}#code{width:120px}select{width:330px}
button{font:inherit;font-weight:600;border:1px solid var(--line);border-radius:8px;padding:10px 16px;background:var(--bg);color:var(--ink);cursor:pointer}
button.go{background:var(--go);border-color:var(--go);color:var(--goink)}
button:disabled{opacity:.45;cursor:default}
button:focus-visible,input:focus-visible,select:focus-visible{outline:3px solid var(--go);outline-offset:2px}
input[type=range]{width:100%;max-width:420px;display:block}
.wrap{overflow-x:auto}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums;font-size:15px}
th,td{text-align:left;padding:7px 10px 7px 0;border-bottom:1px solid var(--line);vertical-align:top}
th{color:var(--dim);font-weight:600}
.out td{color:var(--warn)}
#level{height:8px;background:var(--line);border-radius:4px;max-width:330px;margin-top:12px;overflow:hidden}
#level i{display:block;height:100%;width:0;background:var(--good)}
</style></head><body><main>
<h1>Glass rear speaker test</h1>
<p class="dim">Keep this page and the black window open while you test.</p>
<section aria-live="polite">
<div id="big">&nbsp;</div>
<p id="msg"></p><p id="sub" class="dim"></p><p id="alert" class="warn"></p>
</section>
<section><h2>1. Connect to the Apple TV</h2>
<p class="dim">In Glass 2.0: Settings, Subtitles &amp; Audio, Rear speaker test. Turn it on and copy what it shows.</p>
<div class="row"><div><label for="addr">Apple TV address</label><input id="addr" type="text" placeholder="192.168.1.20" autocomplete="off"></div>
<div><label for="code">Code</label><input id="code" type="text" inputmode="numeric" maxlength="6" autocomplete="off"></div>
<button id="connect" class="go">Connect</button></div>
</section>
<section><h2>2. Check the laptop's speakers and mic</h2>
<p class="dim">Leave the laptop at the main seat, its mic uncovered. Its built-in speakers are fine for this test: you don't need rear speakers. If you do use some, plug them in with a cable, because Bluetooth adds a delay of its own. Pause the film for the chirps. Don't go on until they have worked: nothing counts before that. After playing them again, the Arc is measured again too.</p>
<div class="row"><div><label for="out">Speakers</label><select id="out"></select></div>
<div><label for="in">Microphone</label><select id="in"></select></div>
<button id="refresh">Find new devices</button></div>
<div id="level" aria-hidden="true"><i></i></div><p class="dim">Mic level</p>
<button id="calibrate" class="go">Play the test chirps</button>
</section>
<section><h2>3. Measure the Arc</h2>
<p class="dim">Play a TrueHD Atmos film at a normal volume. The rears stay silent. Wait for a number, then pause, skip and change films several times, waiting each time for a new line that counts. If it says Failed or Not counted, wait for another or do what the top of the page says. This shows whether the delay holds still. Whether the rears are in time with the Arc is a separate question, for the phone check in step 4.</p>
<button id="measure" class="go">Start measuring</button> <button id="stop">Stop</button>
<p id="verdict"></p>
<div class="wrap"><table><thead><tr><th>Time</th><th>After</th><th>Delay</th><th>Change</th><th>Sure</th><th></th></tr></thead><tbody id="rows"></tbody></table></div>
</section>
<section><h2>4. Listen with the rears on</h2>
<p class="dim">The rears go quiet for about ten seconds after each pause, skip or new film while the delay is measured again. If the Arc can't be heard they stay off until it can.</p>
<div class="row"><button id="listen" class="go">Turn the rears on</button><button id="mute">Mute the rears</button></div>
<p class="dim">Phone check: leave the slider below at 0 the first time. Start a voice recording on your phone beside the laptop, wait five seconds, then press this and leave everything alone until it says finished, just over a minute. Then record five more seconds. The rears play the front's sound at a gap that changes every second, so it will echo and jump about. That's meant to happen.</p>
<button id="phone">Start the phone check</button>
<p id="phonenote" aria-live="polite"></p>
<p><label for="trim">Move the rears: <b id="trimv">0 ms</b> (right is later)</label><input id="trim" type="range" min="-100" max="100" step="1" value="0"></p>
<p><label for="vol">Rear volume: <b id="volv">100%</b></label><input id="vol" type="range" min="0" max="200" step="5" value="100"></p>
<p><label><input id="follow" type="checkbox" checked> Follow each new measurement (keep this on)</label></p>
<p id="held" class="dim"></p>
</section>
<section><h2>5. Send back the report</h2>
<p class="dim">It holds the table and the settings. No film names, links or recordings.</p>
<button id="save" class="go">Save report</button> <button id="copy">Copy report</button> <span id="copied" class="dim"></span>
</section>
</main><script>
const K="__TOKEN__",$=i=>document.getElementById(i);
const send=(n,v="")=>fetch("/cmd?k="+K,{method:"POST",body:n+"="+v}).then(poll).catch(()=>{});
const sign=v=>{const n=Math.round(v)||0;return(n>0?"+":"")+n+" ms"};
let devs="",gone=0;
function devices(sel,list,cur){sel.innerHTML="";list.forEach((n,i)=>{const o=document.createElement("option");o.value=i;o.textContent=n;sel.appendChild(o)});sel.value=cur}
function show(s){
  $("big").textContent=s.big;$("msg").textContent=s.message;$("msg").className=s.bad?"bad":"";
  $("sub").textContent=s.sub;$("alert").textContent=s.alert;
  $("connect").textContent=s.wanted?"Disconnect":"Connect";$("connect").dataset.on=s.wanted?1:"";
  $("addr").disabled=$("code").disabled=s.wanted;
  const d=JSON.stringify([s.outs,s.ins,s.out,s.in]);if(d!==devs){devs=d;devices($("out"),s.outs,s.out);devices($("in"),s.ins,s.in)}
  $("level").firstChild.style.width=Math.min(100,Math.max(0,100+32*Math.log10(s.level+1e-6)))+"%";
  $("calibrate").disabled=s.mode==="calibrating";$("measure").disabled=!s.connected||!(s.trip||s.chirpsFailed)||s.mode==="measuring"||s.mode==="calibrating";
  $("stop").disabled=s.mode==="idle";$("listen").disabled=!s.connected||!s.trip||s.mode==="listening"||s.mode==="calibrating";
  $("phone").disabled=s.mode!=="listening"||s.phone;
  $("phonenote").textContent=s.phoneNote;$("phonenote").className=s.phoneBad?"bad":s.phone?"":"good";
  if(document.activeElement!==$("follow"))$("follow").checked=s.follow;
  $("held").textContent=(s.playing===null?"":"Rears lined up with "+s.playing+" ms. Latest measured: "+s.latest+" ms.")+(s.follow?"":" HELD BY HAND: following is off, so new measurements don't move the rears.");$("held").className=s.follow?"dim":"warn";
  $("mute").textContent=s.muted?"Unmute the rears":"Mute the rears";$("mute").dataset.on=s.muted?1:"";
  $("verdict").textContent=s.verdict;$("verdict").className=s.word==="steady"?"good":s.word==="waiting"?"dim":"warn";
  const b=$("rows");b.innerHTML="";
  for(const r of [...s.rows].reverse()){const t=document.createElement("tr");
    for(const c of [r.at,r.event,r.ok?r.delay.toFixed(0)+" ms":"Failed",r.ok&&r.change!==null?sign(r.change):"",r.ok?r.sure+"%":"",r.ok&&!r.counts?"Not counted"+(r.note?": "+r.note:""):r.note]){const d=document.createElement("td");d.textContent=c;t.appendChild(d)}if(!r.counts)t.className="out";b.appendChild(t)}
}
async function poll(){try{const r=await fetch("/state?k="+K);show(await r.json());gone=0}catch(e){if(++gone>4){$("big").textContent="Stopped";$("msg").textContent="The black window was closed. Open the program again to go on.";$("msg").className="bad"}}}
$("connect").onclick=()=>$("connect").dataset.on?send("disconnect"):send("connect",$("addr").value.trim()+"|"+$("code").value.trim());
$("code").onkeydown=$("addr").onkeydown=e=>{if(e.key==="Enter"&&!$("connect").dataset.on)$("connect").click()};
$("out").onchange=e=>send("out",e.target.value);$("in").onchange=e=>send("in",e.target.value);
for(const c of ["refresh","calibrate","measure","listen","stop","phone"])$(c).onclick=()=>send(c);
$("mute").onclick=()=>send("mute",$("mute").dataset.on?0:1);
$("trim").oninput=e=>{$("trimv").textContent=sign(+e.target.value);send("trim",e.target.value)};
$("vol").oninput=e=>{$("volv").textContent=e.target.value+"%";send("volume",e.target.value)};
$("follow").onchange=e=>send("follow",e.target.checked?1:0);
$("save").onclick=()=>{location.href="/report?k="+K};
$("copy").onclick=async()=>{const t=await(await fetch("/report?k="+K)).text();try{await navigator.clipboard.writeText(t);$("copied").textContent="Copied."}catch(e){$("copied").textContent="Couldn't copy. Use Save report."}};
poll();setInterval(poll,300);
</script></body></html>)PAGE";
