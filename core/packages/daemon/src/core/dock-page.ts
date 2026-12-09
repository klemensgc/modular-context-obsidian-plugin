/** Self-contained desk agent board (v14, 19.10.2026): 720x720 stage for the moduleONE display. Lanes band on top, 88 px bottom tabs
 *  Agents (the home screen: the lanes overview with every agent of the time window named — working or waiting always, the rest only
 *  with a sign of life in the last 3 h or today, Settings › Timeline; the band takes the same set; a LIST chip or a lane opens the classic list with rows,
 *  decision cards and the network card; the Agents tab or a tap on the band brings the home screen back, and the board folds back
 *  home after a minute without a touch; a supervisor countdown or the "back online" card brings the list up once, since only the
 *  list carries them) / Supervisor (chat with the supervisor via /api/commander, or — with a pet chosen under
 *  Settings › Interface — the pet large and centred over a write pill, one speech bubble per exchange) / settings. The Master tab is the
 *  pet medallion raised in the middle of the bar (#med: a tap opens the tab, a hold talks to the pet or the supervisor at once).
 *  A decision (question, permission, plan) opens the moment it arrives as a full card over everything (#ask), with the whole text,
 *  Dictate for a typed answer and a queue for the ones behind it; an answer or the cross leaves the board where it was (the next
 *  waiting card follows after the toast), the waiting agent's lane on the home screen and the clamped text of its card in the list
 *  open a closed card again. Ambient engines: ribbons (default), wing, staff, tide, and the
 *  optional Flux ones (currents, wells, sectors) that load the embedded Flux bundle from /assets/flux/. In ambient the canvas
 *  carries no names and no signet: the shared watermark (#wm) and the big clock (#aclock, one of six faces — minimal, flip, blocks,
 *  particles, braun, word — Settings › Appearance › Clock, drawn by ClockFace) sit over the engine; the saver wakes to
 *  the home screen; behind the engines the stage is one flat colour (v15: no haze, wash, vignette or grain, which the module's
 *  compressed USB picture turns into rings). Live timestamps only; decisions require an active hook request.
 *  Two surfaces (K0-29): moduleONE.app injects window.__mo = {surface: "module" | "window", lang, build}; the page keys its styles on
 *  html[data-surface] and its language on __mo.lang. Without __mo the page is the module board as before (?surface= only for browser tests).
 *  Embedded in String.raw: the page must never contain a backtick or a dollar-brace. */
export const DOCK_PAGE_HTML = String.raw`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Agents</title>
<link rel="icon" href="data:,">
<script id="tel-errors">
/* Board errors for the local service: error class, own file from a closed list, line and column. Never the message,
   never the file address (it can carry an access parameter): the address is mapped here, before anything is sent.
   Only on an app surface (html[data-surface], set once by the surface block of the main script); at most 20 reports
   per page load. */
(function () {
  var FILES = { "/": "board.html" };
  var sent = 0;
  function fileOf(u) {
    if (!u) return "other";
    try {
      var x = new URL(String(u || ""), location.href);
      if (x.origin !== location.origin) return "other";
      return Object.prototype.hasOwnProperty.call(FILES, x.pathname) ? FILES[x.pathname] : "other";
    } catch (e) { return "other"; }
  }
  function classOf(err) {
    var n = "";
    try { n = err && typeof err.name === "string" ? err.name : ""; } catch (e) { n = ""; }
    return /^[A-Za-z][A-Za-z0-9_]{0,40}$/.test(n) ? n : "other";
  }
  function num(v, max) { return typeof v === "number" && v >= 0 && v <= max && Math.floor(v) === v ? v : 0; }
  function report(err, file, line, col) {
    var root = document.documentElement;
    if (!root || !root.getAttribute("data-surface") || sent >= 20) return;
    sent++;
    var body = JSON.stringify({ error_class: classOf(err), file: fileOf(file), line: num(line, 1000000), col: num(col, 100000) });
    try {
      fetch("/api/telemetry/board-error", { method: "POST", headers: { "content-type": "application/json", "X-MC-Dock": "1" }, body: body, keepalive: true })
        .catch(function () {});
    } catch (e) {}
  }
  window.addEventListener("error", function (ev) { report(ev && ev.error, ev && ev.filename, ev && ev.lineno, ev && ev.colno); });
  window.addEventListener("unhandledrejection", function (ev) { report(ev && ev.reason, "", 0, 0); });
})();
</script>
<style>
:root{
  --bg:#141312;--stage:#1b1a18;--line:#2a2825;--press:#2f2c28;--here:#211f1c;--sheet:#201e1b;
  --tx:#f2ece5;--tx2:#b9b1a8;--dim:#948e86;--faint:#46423d;
  --glass:rgba(255,255,255,.06);--glassbd:rgba(255,255,255,.14);--glassin:inset 0 1px 0 rgba(255,255,255,.22);--blur:blur(24px) saturate(1.3);--sheetg:rgba(32,30,27,.8);
  --btn:rgba(255,255,255,.08);--btnbd:rgba(255,255,255,.14);--code:#1b1917;--cdot:#2a2724;--cdotbd:rgba(255,255,255,.32);--archbg:#151413;--toast:#2c2926;--onacc:#24211d;--micfg:#fff1e6;--clockbg:rgba(27,26,24,.78);--hi:#fff6ec;
  --tneed:#c99b48;--tstuck:#c46b60;--tdone:#6aa475;--twarn:#e9c070;--tok:#8fd29a;--ph:#6d665e;--swoff:#3b3632;--rowsep:rgba(255,255,255,.09);
  --glassfill:#201e1b;--cname:#9d968d;--ambbg:#141312;--cu:#eb670f;--accf:#eb670f;--cu2:#ff9d6b;--cream:#ffe8d9;--ambcream:#ffe8d9;--cu-rgb:235,103,15;--cu2-rgb:255,157,107;--cream-rgb:255,232,217;--cu3:#d7a777;--wk:#c47a4c;
  --card:#262422;--card2:#221f1b;--tint:rgba(var(--cu-rgb),.16);--tintbd:rgba(var(--cu-rgb),.42);
  --spin:#f2874a;--amber:#f3bb52;--green:#78c985;--red:#f26b5e;--idle:#8b857e;
  --sans:"Inter Tight","Inter",system-ui,-apple-system,sans-serif;
  --mono:"JetBrains Mono",ui-monospace,"SF Mono",Menlo,monospace;
}
*{box-sizing:border-box;margin:0;padding:0}
html,body{width:100%;height:100%;background:var(--bg);overflow:hidden;cursor:none;-webkit-user-select:none;user-select:none;-webkit-tap-highlight-color:transparent;touch-action:none}
#stage{position:absolute;left:0;top:0;width:720px;height:720px;transform-origin:0 0;background:var(--stage);color:var(--tx);font-family:var(--sans);overflow:hidden;transition:background-color .4s ease}

/* lanes band — 720 x 120 from the very top (no bar); the clock sits in its top-right corner. Full stage in ambient mode */
#anim{position:absolute;left:0;top:0;width:720px;height:120px;display:block;z-index:1;opacity:1;transition:opacity .22s}
#anim.full{top:0;height:720px;z-index:3}
#anim{--bg:var(--ambbg);--anim-bg:var(--ambbg)}
#anim.fade{opacity:0}
#fluxhost{position:absolute;left:0;top:0;width:720px;height:720px;z-index:3;background:#000;overflow:hidden}
#bandsep{position:absolute;left:0;top:120px;width:720px;height:1px;background:var(--line);z-index:1}
#clock{position:absolute;right:12px;top:8px;height:24px;padding:0 8px;border-radius:6px;background:var(--clockbg);display:flex;align-items:center;gap:8px;font:500 14px/1 var(--mono);letter-spacing:.06em;font-variant-numeric:tabular-nums;color:var(--dim);z-index:4;pointer-events:none;transition:opacity .35s,background .35s}
#stage.ambient #clock{background:transparent}
#stage.ambient{background:var(--ambbg)}
#clock i{display:none;width:7px;height:7px;border-radius:50%;background:var(--red);box-shadow:0 0 8px rgba(242,107,94,.6);animation:pulse 1.4s ease-in-out infinite}
#clock.off i{display:block}
/* ambient clock — the corner clock crossfades into big light numerals centred in the upper third of the stage (numerals to y 200,
   the date line to y 230; the engines keep their bands below and the watermark drops below the date) with a quiet mono date line
   under them; the offline dot moves in front of the date. Cream of the dark palette: the ambient stage is dark on both themes
   (applyCfg sets --ambbg and --ambcream) */
#stage.ambient #clock{opacity:0}
/* clock faces (Settings › Appearance › Clock, the ClockFace module): .s-minimal keeps the DOM numerals; the other five draw on #aclockc
   (720 x 300, stage coordinates) — flip and blocks keep the date line under them, the dials and the word grid carry no date line
   (braun has its own date window), only the offline dot. The whole #aclock drifts a few px over minutes (a transform set by ClockFace) */
#aclock{position:absolute;left:0;top:0;width:720px;height:300px;z-index:4;pointer-events:none;opacity:0;color:var(--ambcream);transition:opacity .5s}
#aclock b{position:absolute;left:0;top:64px;width:720px;text-align:center;font:300 136px/1 var(--sans);letter-spacing:-.03em;font-variant-numeric:tabular-nums;opacity:.82}
#aclock .d{position:absolute;left:0;top:210px;width:720px;display:flex;justify-content:center;align-items:center;gap:10px;padding-left:.22em;font:400 16px/1 var(--mono);letter-spacing:.22em;text-transform:uppercase}
#aclockc{position:absolute;left:0;top:0;width:720px;height:300px;display:none}
#aclock:not(.s-minimal) b{display:none}
#aclock:not(.s-minimal) #aclockc{display:block}
#aclock.s-flip .d{top:230px}
#aclock.s-blocks .d{top:214px}
#aclock.s-particles .d,#aclock.s-braun .d,#aclock.s-word .d{top:248px}
#aclock.s-particles #aclock-d,#aclock.s-braun #aclock-d,#aclock.s-word #aclock-d{display:none}
#aclock-d{opacity:.42}
#aclock i{display:none;width:7px;height:7px;border-radius:50%;background:var(--red);box-shadow:0 0 8px rgba(242,107,94,.6);animation:pulse 1.4s ease-in-out infinite}
#clock.off ~ #aclock i{display:block}
#stage.ambient #aclock{opacity:1}
@media (prefers-reduced-motion:reduce){#clock,#aclock{transition:none}#aclock i{animation:none}}
#stage.ambient .view{opacity:0;pointer-events:none}
#stage.ambient #bandsep{opacity:0}
/* the home screen (.overview — the Agents tab at rest): the lanes grow over the stage above the tab bar with every agent named;
   the tabs and the clock stay, the list and the band separator hide under the full canvas. A LIST chip in the clock's row opens the list */
#stage.overview .view{opacity:0;pointer-events:none;transition:opacity .18s}
#stage.overview #bandsep{opacity:0}
#stage.overview #clock{opacity:1}
.view,#tabs,#bandsep{transition:opacity .35s}
#ovlist{position:absolute;right:96px;top:2px;height:36px;padding:0 14px;border-radius:10px;border:1px solid var(--glassbd);background:var(--glass);box-shadow:var(--glassin);display:flex;align-items:center;gap:8px;font:600 16px/1 var(--mono);letter-spacing:.1em;text-transform:uppercase;color:var(--tx2);z-index:4;opacity:0;pointer-events:none;transition:opacity .18s,background .2s}
#ovlist::before{content:"";position:absolute;left:-12px;right:-12px;top:-3px;bottom:-27px}   /* a 64 px tap zone, y 0..64 (the pseudo box starts inside the 1 px border) */
#ovlist em{font-style:normal;color:var(--cu2)}
#ovlist.press{background:var(--press)}
#stage.overview #ovlist{opacity:1;pointer-events:auto}
/* demo (?demo=1, Settings → Demo): the board looks like the real one (recordings), so no chip while it runs — it ends from
   Settings, after 10 min without a touch, or by holding the clock for 2 s. The chip comes up only when a request slipped past the stand-in
   (red "Demo · error", a tap ends the demo). Top centre, far from the corners; in the saver it dims with the rest */
#demochip{position:absolute;left:50%;top:2px;height:36px;padding:0 10px 0 14px;transform:translateX(-50%);border-radius:10px;border:1px solid var(--tintbd);background:var(--tint);display:none;align-items:center;gap:6px;font:600 15px/1 var(--mono);letter-spacing:.1em;text-transform:uppercase;color:var(--tx);z-index:4;transition:opacity .2s,background .2s}
#demochip::before{content:"";position:absolute;left:-8px;right:-8px;top:-2px;bottom:-12px}   /* a 48 px tap zone, y 0..48 */
#demochip.on{display:flex}
#demochip svg{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:2.2;stroke-linecap:round}
#demochip.press{background:var(--press)}
#demochip.leak{border-color:rgba(242,107,94,.6);color:var(--red)}
#stage.ambient #demochip{opacity:.35}

/* views — y 120..632 (512 px) */
.view{position:absolute;left:0;top:120px;width:720px;height:512px;display:none;z-index:2;overflow:hidden}
#stage.t-agents #agents,#stage.t-master #master,#stage.t-settings #settings{display:block}

/* supervisor line — 28 px at the top of the list, hidden without a judge; tap opens the Master tab */
#svline{position:absolute;left:0;top:0;width:720px;height:28px;display:none;align-items:center;gap:8px;padding:0 20px;font:500 15px/1 var(--mono);letter-spacing:.04em;color:var(--dim);white-space:nowrap;z-index:3;border-bottom:1px solid var(--line);background:var(--stage)}
#svline span{overflow:hidden;text-overflow:ellipsis;min-width:0}
#svline i{flex:none;width:7px;height:7px;border-radius:50%;background:var(--faint)}
#svline i.on{background:var(--cu2);box-shadow:0 0 8px rgba(var(--cu2-rgb),.6);animation:pulse 1.2s ease-in-out infinite}
#svline.press{background:var(--press)}
#agents.sv #svline{display:flex}
#agents.sv #list{top:28px;height:484px}

/* list — layout "scroll" (default): one touch-scrolled list, scrollbar hidden; layout "pages": the pager below */
#list{position:absolute;left:0;top:0;width:720px;height:512px;overflow:hidden;z-index:2}
#list.scroll{overflow-y:auto;overflow-x:hidden;-webkit-overflow-scrolling:touch;touch-action:pan-y;scrollbar-width:none;overscroll-behavior:contain}
#list.scroll::-webkit-scrollbar{display:none}
#list.scroll{padding:6px 0 56px 0}   /* the last row scrolls clear of the medallion's ridge (y 588) */
.sh{height:30px;display:flex;align-items:flex-end;gap:10px;padding:0 20px 6px 20px;font:600 15px/1 var(--mono);letter-spacing:.14em;text-transform:uppercase;color:var(--dim)}
.sh .c{color:var(--faint);letter-spacing:.04em}
.sh.needs{color:var(--tneed)}.sh.working{color:var(--wk)}.sh.done{color:var(--tdone)}
.sh.closed{color:var(--faint)}

/* paging (layout "pages" only): a thin dot indicator at the foot of the list + two invisible 68 px zones in its bottom corners */
#dots{position:absolute;left:0;right:0;bottom:3px;height:6px;display:flex;justify-content:center;gap:8px;z-index:3;pointer-events:none}
#dots i{width:6px;height:6px;border-radius:50%;background:var(--faint)}
#dots i.on{background:var(--cu2)}
.pz{position:absolute;bottom:0;width:68px;height:68px;z-index:3;display:none;border-radius:12px}
.pz.pzl{left:0}.pz.pzr{right:0}
.pz.show{display:block}
.pz.press{background:rgba(var(--cream-rgb),.06)}

/* rows: an outer glass card (collapses on archive) + a sliding inner grid; 68 px tall, two lines (name + detail), 6 px gap */
.r{height:68px;margin:0 12px 6px 12px;position:relative;overflow:hidden;border-radius:16px;border:1px solid var(--glassbd);background:var(--glass);box-shadow:var(--glassin);-webkit-backdrop-filter:var(--blur);backdrop-filter:var(--blur);transition:height .2s ease-in,margin .2s,border-width .2s,opacity .2s}
.r.gone{height:0!important;margin-bottom:0;border-width:0;opacity:0}
/* the demo's large rows (three agents, larger — read on a recording): 104 px rows, 32 px names and marks (ROW_H follows);
   &real=1 (.dreal: the "Teraz" shots) keeps the demo's data at the real board's sizes */
#stage.demo:not(.dreal) .r{height:104px;margin-bottom:8px;border-radius:20px}
#stage.demo:not(.dreal) .r .rw{height:102px;grid-template-columns:56px minmax(0,1fr) auto;row-gap:4px}
#stage.demo:not(.dreal) .r .g{font-size:28px;line-height:30px}
#stage.demo:not(.dreal) .r .n{font-size:32px;line-height:38px;gap:12px}
#stage.demo:not(.dreal) .r .n .sg.br,#stage.demo:not(.dreal) .r .n .sg.br svg{width:30px;height:30px}
#stage.demo:not(.dreal) .r .d{font-size:21px;line-height:27px}
#stage.demo:not(.dreal) .r .rt{font-size:15px;gap:5px}
#stage.demo:not(.dreal) .r .bd{font-size:15px;padding:4px 9px}
.r .arch{position:absolute;right:0;top:0;height:100%;width:220px;display:flex;align-items:center;justify-content:flex-end;padding-right:26px;background:var(--archbg);color:var(--dim);font:600 15px/1 var(--mono);letter-spacing:.16em;text-transform:uppercase;opacity:0;transition:opacity .15s}
.r .arch.ready{color:var(--cream)}
.r .rw{position:relative;height:66px;display:grid;grid-template-columns:42px minmax(0,1fr) auto;grid-template-rows:auto auto;align-content:center;column-gap:4px;padding:0 14px 0 0;background:transparent;transition:transform .2s,background .25s;will-change:transform}
.r.drag .rw{transition:background .25s;background:var(--glassfill)}
.r.here .rw{background:var(--here)}
.r.here{border-color:rgba(var(--cu-rgb),.22)}
.r.press .rw{background:var(--press);transition:none}
.r.flash .rw{animation:rowflash 1.4s ease-out}
@keyframes rowflash{0%{background:rgba(var(--cu2-rgb),.26)}100%{background:transparent}}
.r .g{grid-row:1/3;align-self:center;text-align:center;font:400 21px/24px var(--mono)}
.r .n{display:flex;align-items:center;gap:8px;font:600 22px/26px var(--sans);letter-spacing:-.012em;min-width:0}
.r .n span.t{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.r .n .sg{flex:none;width:18px;height:18px;color:var(--dim);display:flex}
.r .n .sg svg{width:18px;height:18px}
/* the tool's mark (Claude Code, Codex, …; BoardBrands): 20 px before the name, in the text colour where the mark is monochrome */
.r .n .sg.br{width:20px;height:20px;color:var(--tx)}
.r .n .sg.br svg{width:20px;height:20px;display:block;overflow:visible}
.r.g-idle .n .sg.br,.r.g-closed .n .sg.br{opacity:.6}
.r .d{font:400 17px/22px var(--mono);color:var(--tx2);overflow:hidden;white-space:nowrap;text-overflow:ellipsis;min-width:0}
.r .d .p{margin-right:7px;font-weight:600}
.r .m{display:none}
.r .rt{grid-column:3;grid-row:1/3;display:flex;flex-direction:column;align-items:flex-end;justify-content:center;gap:3px;max-width:280px;font:500 15px/1 var(--mono);color:var(--dim)}
.r .age.fresh{color:var(--amber)}
.r .bd{font:600 15px/1 var(--mono);letter-spacing:.06em;text-transform:uppercase;padding:3px 7px;border-radius:4px}
.bd.certain{color:var(--tok);background:rgba(120,201,133,.12)}
.bd.probable{color:var(--twarn);background:rgba(243,187,82,.12)}
.bd.guess{color:#a49d95;background:rgba(255,255,255,.06)}
.bd.stale{color:#a49d95;background:rgba(255,255,255,.07)}
.bd.hollow{color:#8f8880;background:transparent;border:1px solid #3d3934;padding:2px 6px}
.bd.next{color:var(--cream);background:rgba(var(--cream-rgb),.09)}
.bd.ask{color:#f3bb52;background:rgba(243,187,82,.14)}
.r.rq .n{color:var(--hi)}
.r .rt .bl{display:flex;align-items:center;gap:6px;min-width:0;max-width:100%;overflow:hidden}
.r .rt .bl .bd{flex:0 1 auto;min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.r .jt{flex:0 4 auto;font:500 15px/1 var(--mono);color:var(--dim);letter-spacing:.02em;white-space:nowrap;min-width:0;overflow:hidden;text-overflow:ellipsis}
.r.nx .n{color:var(--hi)}
.r .ic{font:600 15px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--dim)}
.r .ic.here{color:var(--cu2)}
.spin{color:var(--spin);display:inline-block;width:1.2ch}
.gn{color:var(--amber);display:inline-block;animation:pulse 1.6s ease-in-out infinite}
.r.st .gn{animation:none;color:#9a8558}
.ge{color:var(--red)}
.gd{color:var(--green);font-size:15px}
.gi{color:var(--faint);font-size:15px}
.gt{color:var(--faint);font-size:16px}
@keyframes pulse{0%,100%{opacity:1;transform:scale(1)}50%{opacity:.45;transform:scale(.82)}}
.pa{color:var(--amber)}.pq{color:#d5a75a}.pe{color:var(--red)}.pw{color:var(--faint)}.pd{color:#6fb57b}.pi{color:var(--faint)}
.r.g-needs .n{color:var(--hi)}
.r.g-needs.st .n{color:var(--tx2)}
.r.g-idle .n,.r.g-terminal .n{color:var(--tx2);font-weight:500}
.r.g-closed .n{color:var(--cname);font-weight:500}
.r.g-closed .d{color:var(--cname)}
.r.g-closed{background:rgba(255,255,255,.03);border-color:rgba(255,255,255,.08);box-shadow:inset 0 1px 0 rgba(255,255,255,.1)}
.r.g-closed .ic{color:var(--cname)}
html[data-theme="light"] .r.g-closed{background:rgba(255,255,255,.28);border-color:rgba(0,0,0,.05);box-shadow:inset 0 1px 0 rgba(255,255,255,.6)}
.gx{display:inline-block;width:14px;height:14px;border-radius:50%;background:var(--cdot);box-shadow:0 0 0 1.5px var(--cdotbd);vertical-align:middle}
.r .ic.rs{color:var(--cu2)}
.el{color:var(--wk)}

/* workflow block */
.wf{position:relative;margin:0 12px;padding:0 14px 8px 34px}
.wf .wfh{height:30px;display:flex;align-items:center;gap:8px;font:500 15px/1 var(--mono);color:var(--tx2);white-space:nowrap}
.wf .wfh b{font:600 16px/1 var(--mono);color:var(--cream);overflow:hidden;text-overflow:ellipsis;max-width:330px}
.wf .wfh .k{color:var(--dim)}
.wf .wfh .age{margin-left:auto;color:var(--dim)}
.wfg{color:var(--cu2)}
.wft{position:relative;height:56px}
.wft svg{position:absolute;left:0;top:0;overflow:visible}
.wft .tb{stroke:#36322e;stroke-width:2}
.wft .td{stroke:var(--cu);stroke-width:2}
.wft .tr{stroke:var(--cu2);stroke-width:1;stroke-dasharray:3 10;animation:flow 1.1s linear infinite}
.wft .tr.b{animation-duration:1.6s;stroke-dasharray:2 13;opacity:.7}
.wft .tr.c{animation-duration:.8s;stroke-dasharray:1 8;opacity:.55}
@keyframes flow{to{stroke-dashoffset:-26}}
.wft .nd{fill:var(--cu);stroke:var(--cu2);stroke-width:1}
.wft .np{fill:var(--stage);stroke:#4a4540;stroke-width:1.5}
.wft .nr{fill:var(--stage);stroke:var(--cu2);stroke-width:2}
.wft .nh{fill:none;stroke:var(--cu2);stroke-width:1.2;transform-box:fill-box;transform-origin:center;animation:halo 1.8s ease-out infinite}
@keyframes halo{0%{transform:scale(.7);opacity:.9}100%{transform:scale(2.4);opacity:0}}
.wft .lb{position:absolute;top:24px;font:500 15px/16px var(--mono);color:var(--dim);white-space:nowrap;transform:translateX(-50%);text-align:center}
.wft .lb.first{transform:none;text-align:left}
.wft .lb.last{transform:translateX(-100%);text-align:right}
.wft .lb i{font-style:normal;display:block;color:var(--faint)}
.wft .lb.on{color:var(--cream)}
.wft .lb.on i{color:var(--cu2)}
.wft .lb.ok{color:#a99a8c}
.wft .sw{position:absolute;left:0;top:9px;height:4px;overflow:hidden;pointer-events:none}
.wft .sw::after{content:"";position:absolute;top:0;left:-35%;width:35%;height:4px;background:linear-gradient(90deg,rgba(var(--cream-rgb),0),rgba(var(--cream-rgb),.95),rgba(var(--cream-rgb),0));filter:blur(.6px);animation:sweep 2.4s cubic-bezier(.45,.05,.55,.95) infinite}
@keyframes sweep{to{left:100%}}
.wfa{height:22px;display:flex;align-items:center;gap:8px;font:400 15px/1 var(--mono);color:var(--tx2);white-space:nowrap;overflow:hidden}
.wfa b{font-weight:600;color:var(--tx);overflow:hidden;text-overflow:ellipsis;max-width:250px}
.wfa i{font-style:normal;color:var(--dim);overflow:hidden;text-overflow:ellipsis;min-width:0}
.wfa .spin{font-size:15px}
.wfa.more{color:var(--faint);padding-left:22px}
.wf.fin{height:32px;padding-bottom:0}
.wf.fin .wfh{height:32px}

/* supervisor countdown */
.nu{height:82px;margin:4px 12px 6px 12px;padding:6px 14px;border-radius:16px;background:var(--tint);border:1px solid var(--tintbd);display:grid;grid-template-columns:minmax(0,1fr) auto;column-gap:12px;align-items:center;box-shadow:0 0 22px rgba(var(--cu-rgb),.12)}
.nu .nt{font:500 15px/18px var(--mono);color:var(--cu3);letter-spacing:.04em;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.nu .nt b{color:var(--cream);font-weight:600}
.nu .nl{grid-column:1;font:500 17px/24px var(--sans);color:var(--tx);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;margin-top:4px}
.r.codex-action{height:82px;margin:4px 12px 6px;background:var(--tint);border-color:var(--tintbd)}
.r.codex-action .rw{width:100%;height:100%;margin:0;text-align:left;cursor:pointer;grid-template-columns:minmax(0,1fr);padding:6px 14px;border:0;border-radius:0;box-shadow:none}
.codex-action .nl{display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;white-space:normal;margin:0;line-height:22px}
.nu .nl q{color:var(--cream);font-family:var(--mono);font-size:16px;quotes:none}
.nu .cd{color:var(--cu2);font-variant-numeric:tabular-nums}
.nu .nb{grid-column:2;grid-row:1/3;display:flex;gap:8px}
.nu .btn{height:68px;min-width:68px;padding:0 20px;border-radius:10px;display:flex;align-items:center;font:600 16px/1 var(--mono);letter-spacing:.04em}
.nu .btn.stop{background:var(--tint);color:var(--cream);border:1px solid var(--tintbd)}
.nu .btn.now{background:transparent;color:var(--dim);border:1px solid #3a3530}
.nu .btn.press{background:var(--press)}
.nu .btn,.dc .bt{position:relative}
.bd.judging{color:var(--cu3);background:rgba(var(--cu-rgb),.10);display:inline-flex;align-items:center;gap:5px}
.bd.judging i{width:5px;height:5px;border-radius:50%;background:var(--cu2);animation:pulse 1.4s ease-in-out infinite}
.bd.verified{color:var(--tok);background:rgba(120,201,133,.14)}
.bd.unverified{color:var(--twarn);background:rgba(243,187,82,.12)}
.r .m .mn{color:var(--cu3)}
.nu .btn.dis{opacity:.35}
.nu.nc{background:#1f2a21;border-color:#2f4a35;box-shadow:0 0 22px rgba(120,201,133,.08)}
.nu.nc .nt{color:#9ec9a6;display:flex;align-items:center;gap:8px}
.nu.nc .nt i{width:7px;height:7px;border-radius:50%;background:var(--green);box-shadow:0 0 8px rgba(120,201,133,.6)}
.nu.nc .nl{font:400 17px/24px var(--mono);color:var(--tx2)}
.nu.nc .btn.stop{background:#24352a;color:#d6f0db;border-color:#3b5a43}
/* decision cards: siblings of their row (never a row gesture); every control is a real 68 px tap target. .ovf = taller than a page: scrolls inside */
.dc{position:relative;margin:0 12px 6px 36px;padding:8px 14px;border-radius:16px;background:var(--glass);border:1px solid var(--glassbd);box-shadow:var(--glassin);-webkit-backdrop-filter:var(--blur);backdrop-filter:var(--blur)}
.dc.ovf{overflow-y:auto;touch-action:pan-y;scrollbar-width:none}
.dc.ovf::-webkit-scrollbar{display:none}
.dc .dh{display:flex;align-items:center;gap:8px;height:20px;font:600 15px/1 var(--mono);letter-spacing:.12em;text-transform:uppercase;color:var(--cu3)}
.dc .dh i{width:6px;height:6px;border-radius:50%;background:var(--amber);box-shadow:0 0 8px rgba(243,187,82,.6)}
.dc .dh .k{margin-left:auto;display:flex;align-items:center;gap:10px;color:var(--dim);letter-spacing:.04em;text-transform:none;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.dc .dq{margin-top:4px;font:600 20px/25px var(--sans);letter-spacing:-.01em;color:var(--tx);max-height:50px;overflow:hidden}
.dc .dq.sent{font-weight:500;color:var(--tok);margin-top:4px}
.dc.done .dh i{background:var(--green);box-shadow:0 0 8px rgba(120,201,133,.6)}
.dc.done .dh{color:var(--tok)}
.dc .ds{margin-top:4px;font:400 17px/22px var(--mono);color:var(--tx2);max-height:44px;overflow:hidden;overflow-wrap:anywhere}
.dc .ds.one{white-space:nowrap;text-overflow:ellipsis;max-height:22px}
.dc .og{display:grid;gap:6px;margin-top:8px}
.dc .op{min-height:68px;padding:0 14px;border-radius:10px;border:1px solid var(--btnbd);background:var(--btn);display:flex;align-items:center;gap:12px;font:500 20px/24px var(--sans);color:var(--tx);min-width:0}
.dc .op .ol{min-width:0;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}
.dc .op .od{display:block;font:400 15px/16px var(--mono);color:var(--dim);margin-top:2px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.dc .op .mk{flex:none;width:24px;height:24px;border-radius:50%;border:1.5px solid #5a524a}
.dc .op.on{background:var(--tint);border-color:var(--tintbd);color:var(--cream)}
.dc .op.on .mk{background:var(--cu2);border-color:var(--cu2);box-shadow:0 0 8px rgba(var(--cu2-rgb),.5)}
.dc .op.press{filter:brightness(1.25)}
.dc .tx{display:flex;gap:8px;margin-top:8px}
.dc .tx .bt{flex:none}
.dc input,.dc textarea{flex:1;min-width:0;height:68px;padding:0 14px;border-radius:10px;border:1px solid var(--btnbd);background:var(--code);color:var(--tx);font:400 20px/24px var(--sans);outline:none;-webkit-user-select:text;user-select:text;cursor:none;-webkit-appearance:none;appearance:none}
.dc input::placeholder,.dc textarea::placeholder{color:var(--ph)}
.dc input:focus,.dc textarea:focus{border-color:var(--tintbd)}
.dc textarea{height:112px;padding:12px 14px;resize:none;margin-top:8px;width:100%;display:block}
.dc .dn{margin-top:8px;height:16px;font:500 15px/16px var(--mono);color:var(--dim);letter-spacing:.04em}
.bt{height:68px;min-width:104px;padding:0 20px;border-radius:10px;display:flex;align-items:center;justify-content:center;font:600 16px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;border:1px solid var(--btnbd);color:var(--tx2);background:var(--btn);white-space:nowrap}
.bt.pri{background:var(--cream);color:#24211d;border-color:var(--cream)}
.bt.dis{opacity:.35}
.bt.press{filter:brightness(1.2)}
.dc.busy .bt,.dc.busy .op{opacity:.4}
.dc .br{display:flex;gap:10px;margin-top:8px}
.dc .br .bt{flex:1}
.dc .df{display:flex;align-items:center;gap:10px;margin-top:8px;height:22px;font:400 15px/22px var(--mono);color:var(--tx2)}
.dc .df .f{flex:1;min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis;color:var(--cream)}
.dc .df .pm{color:var(--tok)}.dc .df .mn2{color:#e9a197}
.dc .diff{position:relative;margin-top:8px;overflow:hidden;border-radius:8px;background:var(--code);padding:4px 10px;font:400 15px/18px var(--mono);color:var(--tx2);white-space:pre-wrap;overflow-wrap:anywhere}
.dc .diff .ln{display:block;min-height:18px;margin:0 -10px;padding:0 10px}
.dc .diff .ln.a{color:#bfd0b0;background:rgba(120,201,133,.09)}
.dc .diff .ln.d{color:#dfb0a8;background:rgba(242,107,94,.09)}
.dc .fade::after{content:"";position:absolute;left:0;right:0;bottom:0;height:40px;background:linear-gradient(rgba(27,25,23,0),var(--code));pointer-events:none}
.dc .diff.fade::after{height:22px}
.dc .pl{position:relative;margin-top:8px;overflow:hidden;font:400 17px/23px var(--sans);color:var(--tx2);overflow-wrap:anywhere}
.dc .pl.fade::after{background:linear-gradient(rgba(34,31,27,0),var(--card2))}
.dc .pl h3{font:600 17px/23px var(--sans);color:var(--tx);margin:6px 0 2px}
.dc .pl h3:first-child{margin-top:0}
.dc .pl p{margin:0 0 6px;white-space:pre-wrap}
.dc .pl ul,.dc .pl ol{margin:0 0 6px;padding-left:22px}
.dc .pl li{margin:0 0 2px}
.dc .pl li::marker{color:var(--dim);font-family:var(--mono);font-size:15px}
.dc .pl pre{font:400 15px/18px var(--mono);background:var(--code);padding:6px 8px;border-radius:6px;margin:4px 0 8px;white-space:pre-wrap;overflow-wrap:anywhere;color:var(--tx)}
.empty{position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px;color:var(--dim);font:500 17px/1.4 var(--mono)}
.empty b{font:600 22px/1 var(--sans);color:var(--tx2)}

/* bottom bar (the pet medallion): a hairline at y 632 that rises in a soft ridge to y 588 around the medallion in the centre (x 360, the
   signet's axis); Agents (a list tile, centre x 198) and Settings (a gear tile, x 522) sit symmetrically, 76 x 64 glass tiles with no captions
   (the names are aria-labels). Tap targets: Agents --mo-safe..276, the medallion 282..438 (y 588..720), Settings 444..720 - --mo-safe.
   The active tab is a glowing rim. #tabs spans the ridge, so it lets taps through and only the tabs take them */
#tabs{position:absolute;left:0;top:576px;width:720px;height:144px;z-index:4;pointer-events:none}
#bar{position:absolute;left:0;top:0;width:720px;height:144px;display:block;transition:opacity .35s}
#bar .f{fill:var(--stage)}
#bar .s{fill:none;stroke:var(--line);stroke-width:1}
.tab{position:absolute;top:56px;height:88px;display:flex;align-items:center;justify-content:center;color:var(--dim);pointer-events:auto;-webkit-tap-highlight-color:transparent;transition:opacity .35s,color .2s}
.tab[data-tab="agents"]{left:var(--mo-safe,24px);width:calc(276px - var(--mo-safe,24px));justify-content:flex-end;padding-right:40px}
.tab[data-tab="settings"]{left:444px;width:calc(276px - var(--mo-safe,24px));justify-content:flex-start;padding-left:40px}
.tile{position:relative;width:76px;height:64px;border-radius:16px;display:flex;align-items:center;justify-content:center;transition:transform .2s cubic-bezier(.2,.8,.2,1)}
.tile::before{content:"";position:absolute;inset:0;border-radius:inherit;border:1px solid var(--glassbd);background:var(--glass);box-shadow:var(--glassin);opacity:0;transition:opacity .2s}
.tile::after{content:"";position:absolute;inset:-1px;border-radius:17px;border:1.5px solid var(--cu2);box-shadow:0 0 0 4px rgba(var(--cu-rgb),.16),0 0 22px rgba(var(--cu2-rgb),.38),inset 0 0 14px rgba(var(--cu2-rgb),.16);opacity:0;transform:scale(.86);transition:opacity .2s ease-out,transform .2s cubic-bezier(.2,.8,.2,1)}
.tile svg{position:relative;width:34px;height:34px;fill:none;stroke:currentColor;stroke-width:1.9;stroke-linecap:round;stroke-linejoin:round;transition:transform .2s cubic-bezier(.2,.8,.2,1)}
.tile svg .fl{fill:currentColor;stroke:none}
.tab.on{color:var(--cream)}
.tab.on .tile::before{opacity:1}
.tab.on .tile::after{opacity:1;transform:none}
.tab.on .tile svg{transform:scale(1.06)}
.tab.press .tile::before{opacity:1;background:var(--press)}
.tab.press .tile{transform:scale(.96)}
/* "waiting for you" on the Agents tile: an amber dot (the one pulse UI-UX §6 allows) */
.tile .dot{position:absolute;right:10px;top:9px;width:10px;height:10px;border-radius:50%;background:var(--amber);box-shadow:0 0 0 3px var(--stage),0 0 10px rgba(243,187,82,.7);display:none}
.tile .dot.on{display:block;animation:pulse 1.6s ease-in-out infinite}

/* the medallion (#med, the Master tab): 116 px, centre (360,654), raised over the bar's line on the ridge. It shows the pet (heads only, framed
   on the head of each cell, with a choreography of its own — K0-66, the pet's director) or, with the supervisor, the signet's arcs — the same circle either way.
   A tap opens the tab; a hold (220 ms, the charge ring closes in) talks to it at once and the release sends: the 30 px mic badge on the rim says
   so, and a short tip above it ("Hold to talk") comes on the first run and then once a day. Settings › Master tab › Talk: Hold | Tap.
   .rec = the medallion grows (1.08), soft rings breathe with the voice (the level from the page's recorder, simulated under the host), the
   badge turns into a small timer; .busy = a thin spinning arc while the words are recognised; .sent = a ring folds into the centre;
   .err = a red flash; .dim = no voice (the badge greys, a hold says why). The saver keeps it at .45 and live (a hold wakes into Master and
   records); a decision card hides it with the bar (the card's own mic answers that card). Transform, opacity and filter only */
#med{left:282px;top:12px;width:156px;height:132px;align-items:flex-start;touch-action:none}
#med .mw{position:relative;flex:none;width:116px;height:116px;margin-top:8px;border-radius:50%;transition:transform .26s cubic-bezier(.2,.8,.2,1)}
#med .face{position:absolute;inset:0;border-radius:50%;overflow:hidden;display:flex;align-items:center;justify-content:center;background:radial-gradient(circle at 50% 36%,var(--card),var(--card2));border:1px solid var(--glassbd);box-shadow:var(--glassin),0 6px 18px rgba(0,0,0,.28);color:var(--dim);transition:color .2s,border-color .2s}
#med .face canvas{position:absolute;inset:0;width:100%;height:100%;display:none;opacity:.88;transition:opacity .2s,transform .12s ease-out}
/* the medallion's own badge (K0-66): a check (green) on a verified finish, "!" (red) on a planner error; top right of the circle, 680 ms */
#med .pbd{position:absolute;left:84px;top:-4px;width:30px;height:30px;border-radius:50%;display:flex;align-items:center;justify-content:center;background:var(--green);color:var(--bg);font:700 18px/1 var(--sans);opacity:0;transform:scale(.6);transition:opacity .16s,transform .16s;pointer-events:none}
#med .pbd.err{background:var(--red)}
#med .pbd.on{opacity:1;transform:none}
#med .face svg{width:54px;height:54px;margin-top:6px;fill:none;stroke:currentColor;stroke-width:1.5;stroke-linecap:round}
#med.pet .face canvas{display:block}
#med.pet .face svg{display:none}
#med.on .face{color:var(--cream)}
#med.on .face canvas,#med.rec .face canvas{opacity:1}
#med .rim,#med .chg,#med .lv,#med .rp,#med .spn,#med .snt,#med .erg{position:absolute;inset:-7px;border-radius:50%;opacity:0;pointer-events:none}
#med .rim{inset:-6px;border:2px solid var(--cu2);box-shadow:0 0 0 5px rgba(var(--cu-rgb),.14),0 0 28px rgba(var(--cu2-rgb),.42);transform:scale(.9);transition:opacity .2s ease-out,transform .2s cubic-bezier(.2,.8,.2,1)}
#med.on .rim{opacity:1;transform:none}
#med.press .mw{transform:scale(.96)}
#med .mic{position:absolute;left:104px;top:92px;width:30px;height:30px;border-radius:50%;display:flex;align-items:center;justify-content:center;color:var(--micfg);background:var(--accf);box-shadow:0 0 0 3px var(--stage),inset 0 1px 0 rgba(255,255,255,.42);transition:opacity .18s,transform .18s}
#med .mic svg{width:16px;height:16px;fill:none;stroke:currentColor;stroke-width:2.4;stroke-linecap:round;stroke-linejoin:round}
#med.dim .mic{color:var(--dim);background:var(--swoff)}
#med .tm{position:absolute;left:104px;top:92px;height:30px;padding:0 11px 0 10px;border-radius:15px;display:flex;align-items:center;gap:7px;background:var(--accf);color:var(--micfg);box-shadow:0 0 0 3px var(--stage);font:600 15px/1 var(--mono);letter-spacing:.04em;font-variant-numeric:tabular-nums;white-space:nowrap;opacity:0;transform:scale(.8);transform-origin:15px 50%;transition:opacity .18s,transform .18s}
#med .tm::before{content:"";width:7px;height:7px;border-radius:50%;background:var(--micfg);animation:pulse 1.2s ease-in-out infinite}
#med.rec .mic{opacity:0;transform:scale(.6)}
#med.rec .tm{opacity:1;transform:none}
/* the hold: the medallion gives a little and a ring closes in over the 220 ms; then it grows and listens */
#med .chg{inset:-8px;border:3px solid var(--cu2);box-shadow:0 0 16px rgba(var(--cu2-rgb),.5)}
#med.charge .mw{transform:scale(.97)}
#med.charge .chg{animation:medchg .22s cubic-bezier(.3,.7,.4,1) forwards}
@keyframes medchg{from{opacity:0;transform:scale(1.34)}to{opacity:1;transform:none}}
#med.rec .mw{transform:scale(1.08)}
#med.rec .face{border-color:rgba(var(--cu2-rgb),.85)}
#med .halo{position:absolute;inset:-30px;border-radius:50%;background:radial-gradient(closest-side,rgba(var(--cu2-rgb),.5),rgba(var(--cu-rgb),.2) 58%,rgba(var(--cu-rgb),0));opacity:0;pointer-events:none;transition:opacity .25s}
#med .lv{border:3px solid var(--cu2);box-shadow:0 0 18px rgba(var(--cu2-rgb),.45)}
#med .rp{border:2px solid rgba(var(--cu2-rgb),.75)}
#med.rec .halo{opacity:.55}
#med.rec .lv{opacity:.7}
#med.rec .rp{animation:medrp 1.7s cubic-bezier(.2,.6,.3,1) infinite}
#med.rec .rp.b{animation-delay:.85s}
@keyframes medrp{0%{opacity:.75;transform:scale(1)}100%{opacity:0;transform:scale(1.55)}}
#med .spn{border:3px solid transparent;border-top-color:var(--cu2)}
#med.busy .spn{opacity:.8;animation:micspin 1.1s linear infinite}
#med .snt{border:3px solid var(--cu2);box-shadow:0 0 22px rgba(var(--cu2-rgb),.6)}
#med.sent .snt{animation:medsnt .55s cubic-bezier(.5,0,.2,1)}
@keyframes medsnt{0%{opacity:1;transform:scale(1.36)}100%{opacity:0;transform:scale(.5)}}
#med.sent .face{animation:medpop .55s ease-out}
@keyframes medpop{0%{filter:brightness(1.35)}100%{filter:none}}
#med .erg{border:3px solid var(--red);box-shadow:0 0 20px rgba(242,107,94,.6)}
#med.err .erg{animation:mederr .7s ease-out}
@keyframes mederr{0%{opacity:0}15%{opacity:1}100%{opacity:0}}
/* the tip over the medallion: one short line with a tail, on the first run and then once a day (no tap target) */
#med .tip{position:absolute;left:50%;bottom:calc(100% + 10px);height:40px;padding:0 16px 0 14px;border-radius:12px;display:flex;align-items:center;gap:9px;background:var(--toast);border:1px solid var(--glassbd);color:var(--cream);font:500 16px/1 var(--sans);white-space:nowrap;opacity:0;transform:translate(-50%,8px);transition:opacity .25s,transform .25s;pointer-events:none}
#med .tip::after{content:"";position:absolute;left:50%;bottom:-6px;width:11px;height:11px;margin-left:-6px;background:var(--toast);border-right:1px solid var(--glassbd);border-bottom:1px solid var(--glassbd);transform:rotate(45deg)}
#med .tip i{flex:none;width:22px;height:22px;border-radius:50%;display:flex;align-items:center;justify-content:center;background:var(--accf);color:var(--micfg)}
#med .tip svg{width:12px;height:12px;fill:none;stroke:currentColor;stroke-width:2.6;stroke-linecap:round;stroke-linejoin:round}
#med .tip.on{opacity:1;transform:translate(-50%,0)}
/* on a project's screen the actions row (Back / New agent / Close done) ends right above the medallion: the tip sits beside the medallion
   in the bar, pointing at it, never over New agent */
#stage.proj:not(.overview):not(.ambient):not(.focus) #med .tip{left:calc(100% - 4px);bottom:auto;top:28px;transform:translate(8px,0)}
#stage.proj:not(.overview):not(.ambient):not(.focus) #med .tip::after{left:-6px;top:50%;bottom:auto;margin:-6px 0 0 0;border-right:0;border-bottom:1px solid var(--glassbd);border-left:1px solid var(--glassbd)}
#stage.proj:not(.overview):not(.ambient):not(.focus) #med .tip.on{transform:none}
#stage.ambient #bar,#stage.ambient .tab:not(#med){opacity:0;pointer-events:none}
#stage.ambient #med{opacity:.45}
#stage.asking #tabs{opacity:0}
#stage.asking .tab{pointer-events:none}
@media (prefers-reduced-motion:reduce){.tab,.tile,.tile::before,.tile::after,.tile svg,#med .mw,#med .rim,#med .mic,#med .tm,#med .tip,#bar{transition:none}.tile .dot.on,#med .tm::before{animation:none}#med.charge .chg{animation:none;opacity:1}#med.rec .rp{animation:none;opacity:.35;transform:scale(1.18)}#med.busy .spn{animation:none;border-color:var(--cu2);opacity:.45}#med.sent .snt,#med.sent .face{animation:none}#med.err .erg{animation:none;opacity:1}}

/* master tab — chat with the supervisor: messages above a 64 px input bar (52 px controls, 6 px margins) that sits on the medallion's ridge (y 524..588).
   The bubble rules are scoped to .mbs: the chat log and the pet's speech bubble (#pet-bub) share them */
#chat{position:absolute;left:0;top:0;bottom:108px;width:720px;overflow:auto;touch-action:pan-y;padding:14px 16px 12px 16px;display:flex;flex-direction:column;gap:10px;scrollbar-width:none}
#chat::-webkit-scrollbar{display:none}
.mbs .mb{flex:none;max-width:608px;min-height:68px;padding:14px 18px;border-radius:16px;background:var(--glass);border:1px solid var(--glassbd);box-shadow:var(--glassin);-webkit-backdrop-filter:var(--blur);backdrop-filter:var(--blur);align-self:flex-start;display:flex;flex-direction:column;gap:6px;justify-content:center;min-width:0}
.mbs .mb.own{align-self:flex-end;background:var(--tint);border-color:var(--tintbd)}
.mbs .mb.sum{border-style:dashed}
.mbs .mb .ml{font:600 15px/16px var(--mono);letter-spacing:.14em;text-transform:uppercase;color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.mbs .mb .mt{font:400 22px/28px var(--sans);color:var(--tx);overflow-wrap:anywhere}
.mbs .mb .mt b{font-weight:600}
.mbs .mb.t-needs .ml{color:var(--tneed)}
.mbs .mb.t-needs .mt{color:var(--twarn)}
.mbs .mb.t-needs .sgl{color:var(--tneed)}
.mbs .mb.t-stuck .ml{color:var(--tstuck)}
.mbs .mb.t-stuck .mt{color:#f29a90}
.mbs .mb .sg.stuck .sgl{color:var(--tstuck)}
.mbs .mb .sg.needs .sgl{color:var(--tneed)}
.mbs .mb.t-done .ml{color:var(--tdone)}
.mbs .mb.rep{transition:background .2s}
.mbs .mb.rep.press{background:var(--press)}
/* chips name agents: 44 px visible, a 68 px tap zone through ::before (the bubble is not clipped) */
.mbs .mb .chip{position:relative;display:inline-flex;align-items:center;gap:8px;height:36px;max-width:100%;padding:0 14px;border-radius:10px;border:1px solid var(--btnbd);background:var(--code);font:600 16px/1 var(--mono);letter-spacing:.06em;color:var(--tx2);white-space:nowrap;align-self:flex-start;margin-top:4px;min-width:0}
.mbs .mb .chip::before{content:"";position:absolute;left:0;right:0;top:-26px;bottom:-26px}
.mbs .mb .chip .cn{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.mbs .mb .chip em{font-style:normal;color:var(--cu2);flex:none}
.mbs .mb .chip.pl{color:var(--dim);border-style:dashed}
.mbs .mb .chip.press{background:var(--press)}
/* a chips row scrolls sideways (one 44 px line however many agents); its 22 px paddings hold the chips' tap zones and the row itself lets taps fall through */
.mbs .chips{display:flex;flex-wrap:nowrap;gap:10px;overflow-x:auto;overflow-y:hidden;scrollbar-width:none;padding:26px 0;margin:-26px 0;min-width:0;touch-action:pan-x pan-y;pointer-events:none}
.mbs .chips::-webkit-scrollbar{display:none}
.mbs .chips.ov{-webkit-mask-image:linear-gradient(90deg,#000 calc(100% - 44px),transparent);mask-image:linear-gradient(90deg,#000 calc(100% - 44px),transparent)}
.mbs .chips .chip{pointer-events:auto;flex:none;margin-top:0;max-width:282px}
/* report bubble: the agent name is the title, the supervisor's sentence the body; a bare tool/path goes to a 15 px mono line */
.mbs .mb.rep .mt{font-weight:600}
.mbs .mb .mm{font:400 22px/1.4 var(--sans);color:var(--tx2);overflow-wrap:anywhere}
.mbs .mb .mb2{font:500 15px/18px var(--mono);letter-spacing:.02em;color:var(--tx2);overflow-wrap:anywhere}
/* the supervisor's reply as light rich text: paragraphs, 8 px lists, bold, code; collapsed to 4 lines behind Show more when longer than 6 */
.mbs .mb .rt{font:400 22px/1.4 var(--sans);color:var(--tx);overflow-wrap:anywhere;min-width:0}
.mbs .mb .rt p{margin:0}
.mbs .mb .rt p+p,.mbs .mb .rt ul+p,.mbs .mb .rt p+ul,.mbs .mb .rt ul+ul{margin-top:12px}
.mbs .mb .rt ul{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:8px}
.mbs .mb .rt li{position:relative;padding-left:24px}
.mbs .mb .rt li::before{content:"–";position:absolute;left:4px;top:0;color:var(--tx2)}
.mbs .mb .rt b{font-weight:600;color:var(--cream)}
.mbs .mb .rt code{font:500 18px/1.2 var(--mono);color:var(--cream);background:var(--code);border:1px solid #33302b;border-radius:6px;padding:1px 6px;overflow-wrap:anywhere}
.mbs .mb .rt.clp{max-height:93px;overflow:hidden;-webkit-mask-image:linear-gradient(#000 72%,transparent);mask-image:linear-gradient(#000 72%,transparent)}
.mbs .mb .mfr{display:none;height:40px;align-items:center;justify-content:space-between;gap:12px;min-width:0}
.mbs .mb .mfr.on{display:flex}
.mbs .mb .mfr .mn{margin-top:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.mbs .mb .more{position:relative;z-index:1;display:none;flex:none;height:40px;align-items:center;margin-left:auto;font:600 16px/1 var(--mono);letter-spacing:.14em;text-transform:uppercase;color:var(--cu2)}
.mbs .mb .more.on{display:flex}
.mbs .mb .more::before{content:"";position:absolute;left:-16px;right:-16px;top:-66px;bottom:0}
.mbs .mb .more.press{color:var(--cream)}
/* summary groups: a 15 px label and up to three name chips plus +N */
.mbs .mb .sg{display:flex;flex-direction:column;gap:6px;margin-top:4px;min-width:0}
.mbs .mb .sgl{font:600 15px/16px var(--mono);letter-spacing:.14em;text-transform:uppercase;color:var(--dim)}
.mbs .dvs{display:flex;flex-direction:column;gap:8px;margin-top:4px}
.mbs .dv{min-height:68px;display:flex;align-items:center;gap:14px;padding:12px 14px;border-radius:12px;border:1px solid var(--btnbd);background:var(--code);min-width:0}
.mbs .dv .mk{flex:none;width:24px;height:24px;border-radius:7px;border:1.5px solid #5a524a}
.mbs .dv.on{background:var(--tint);border-color:var(--tintbd)}
.mbs .dv.on .mk{background:var(--cu2);border-color:var(--cu2);box-shadow:0 0 8px rgba(var(--cu2-rgb),.5)}
.mbs .dv.press{filter:brightness(1.2)}
.mbs .dv .dvb{min-width:0;display:flex;flex-direction:column;gap:3px}
.mbs .dvn{font:600 15px/16px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--cream);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.mbs .dvp{font:400 22px/28px var(--sans);color:var(--tx2);overflow:hidden;display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow-wrap:anywhere}
.mbs .mbr{display:flex;gap:10px;margin-top:6px}
.mbs .mbr .bt{flex:1;height:68px;font-size:16px;letter-spacing:.1em}
.mbs .mn{font:500 15px/16px var(--mono);letter-spacing:.04em;color:var(--dim);margin-top:4px}
.mbs .rr{display:flex;flex-direction:column;gap:3px;padding:8px 0;border-top:1px dashed #33302b}
.mbs .rr:first-of-type{border-top:0;padding-top:2px}
.mbs .rr .dvn em{font-style:normal;color:var(--tok);margin-left:8px}
.mbs .rr.bad .dvn em{color:var(--red)}
.mbs .mb.busy .mt{color:var(--tx2)}
#mrow{position:absolute;left:0;bottom:44px;width:720px;height:64px;display:flex;gap:10px;padding:6px 16px;align-items:center;border-top:1px solid var(--line);background:var(--stage)}
/* the field is a glass pill like the bubbles (52 px, 18 px text); while dictating, the caption sits inside it (left when empty, right when there is text) */
#m-in{flex:1;min-width:0;height:52px;padding:0 18px;border-radius:14px;border:1px solid var(--glassbd);background:var(--glass);box-shadow:var(--glassin);color:var(--tx);font:400 18px/24px var(--sans);outline:none;-webkit-user-select:text;user-select:text;cursor:none;-webkit-appearance:none;appearance:none;transition:border-color .15s}
#m-in::placeholder{color:var(--ph)}
#m-in:focus{border-color:var(--tintbd)}
#m-in:disabled{color:var(--dim)}
#mrow.cap #m-in::placeholder{color:transparent}
#mrow.capr #m-in{padding-right:176px}
/* dictation (CONTRACT R6): THE control of this tab — a 52 px round button filled with the accent, a cream glyph, a glass rim (bright top edge, no drop shadow), a 68 px tap zone;
   hold = talk, short tap = toggle. .rec = a flat accent halo + a pulsing ring, .busy = a rotating arc while whisper works, .dim = no whisper on the Mac */
#m-mic{flex:none;position:relative;width:52px;height:52px;border-radius:50%;display:flex;align-items:center;justify-content:center;color:var(--micfg);background:var(--accf);border:1px solid rgba(255,255,255,.38);box-shadow:inset 0 1px 0 rgba(255,255,255,.42),inset 0 -1px 0 rgba(0,0,0,.16);touch-action:none;transition:opacity .2s,box-shadow .2s}
#m-mic svg{width:22px;height:22px;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round;transition:opacity .2s}
#m-mic::before{content:"";position:absolute;inset:-8px;border-radius:50%}
#m-mic::after{content:"";position:absolute;inset:-7px;border-radius:50%;border:2px solid var(--cu2);opacity:0;pointer-events:none}
#m-mic.rec{box-shadow:inset 0 1px 0 rgba(255,255,255,.42),inset 0 -1px 0 rgba(0,0,0,.16),0 0 0 6px rgba(var(--cu-rgb),.22)}
#m-mic.rec::after{animation:micring 1.3s ease-out infinite}
#m-mic.busy svg{opacity:.45}
#m-mic.busy::after{opacity:1;border-color:transparent;border-top-color:var(--micfg);animation:micspin 1s linear infinite}
#m-mic.dim{opacity:.35}
#m-mic.press{filter:brightness(1.12)}
@keyframes micring{0%{opacity:.9;transform:scale(.92)}100%{opacity:0;transform:scale(1.32)}}
@keyframes micspin{to{transform:rotate(360deg)}}
@media (prefers-reduced-motion:reduce){#m-mic.rec::after{animation:none;opacity:.8}#m-mic.busy::after{animation:none;border-color:var(--micfg);opacity:.5}}
/* the medallion took the role: the chat mic stays in the DOM (micUI and micDim still mark it) but leaves the row, so the screen has one mic */
#m-mic{display:none}
/* the caption: 15 px mono in the accent with a pulsing dot, vertically centred in the field — left when the field is empty, right (.end) when it holds text */
#m-cap{position:absolute;left:34px;top:6px;height:52px;max-width:300px;display:flex;align-items:center;gap:10px;font:500 15px/16px var(--mono);letter-spacing:.06em;color:var(--cu2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;opacity:0;transition:opacity .15s;pointer-events:none}
#m-cap::before{content:"";flex:none;width:8px;height:8px;border-radius:50%;background:var(--cu2);animation:pulse 1.2s ease-in-out infinite}
#m-cap.end{left:auto;right:104px}
#m-cap.on{opacity:1}
@media (prefers-reduced-motion:reduce){#m-cap::before{animation:none}}
#m-send{flex:none;width:60px;height:52px;border-radius:14px;display:flex;align-items:center;justify-content:center;font:600 16px/1 var(--mono);letter-spacing:.1em;text-transform:uppercase;background:var(--cream);color:#24211d;position:relative;transition:opacity .2s}
#m-send::before{content:"";position:absolute;inset:-8px -8px 0 -8px}   /* no zone below it: the strip under the composer stays the bar's */
#m-send.dis{opacity:.35}
#m-send.press{filter:brightness(1.2)}

/* settings tab — 68 px rows */
/* settings — Apple-style grouped inset lists; #sl-main slides left when a sub-view (#sl-sub) opens */
#sl{position:absolute;inset:0;overflow:hidden}
.sp{position:absolute;inset:0;overflow:auto;touch-action:pan-y;scrollbar-width:none;padding:10px 0 60px 0;background:var(--stage);transition:transform .28s cubic-bezier(.2,.7,.2,1),opacity .28s}
.sp::-webkit-scrollbar{display:none}
#sl-sub{transform:translateX(720px)}
#sl.sub #sl-main{transform:translateX(-160px);opacity:0;pointer-events:none}
#sl.sub #sl-sub{transform:none}
.sp .sgh{margin:0 20px;padding:14px 20px 8px 20px;font:600 15px/16px var(--mono);letter-spacing:.06em;text-transform:uppercase;color:var(--dim)}
.sp .sg{margin:0 20px 10px 20px;border-radius:16px;background:var(--glass);border:1px solid var(--glassbd);box-shadow:var(--glassin);overflow:hidden}
.sp .sg.off .pk{opacity:.3;pointer-events:none}
.sp .sfoot{padding:10px 40px 6px 40px;text-align:center;font:500 15px/18px var(--mono);letter-spacing:.04em;color:var(--dim)}
.srow{position:relative;min-height:68px;display:flex;align-items:center;gap:16px;padding:0 20px}
.srow+.srow::before{content:"";position:absolute;left:20px;right:0;top:0;height:1px;background:var(--rowsep)}
.srow.press{background:var(--press)}
.srow .lb{flex:1 1 auto;min-width:0;font:500 22px/26px var(--sans);color:var(--tx);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.srow .vl{flex:0 1 auto;min-width:0;font:400 22px/26px var(--sans);color:var(--tx2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;text-align:right}
.srow .vl.dim{color:var(--dim)}
.srow .vl.bad{color:var(--red)}
.srow .chev{flex:none;width:12px;height:20px;fill:none;stroke:var(--dim);stroke-width:2.2;stroke-linecap:round;stroke-linejoin:round}
.srow .chev.l{stroke:var(--cu2);margin-left:-4px}
.srow .chk{flex:none;width:26px;height:26px;fill:none;stroke:var(--cu2);stroke-width:2.6;stroke-linecap:round;stroke-linejoin:round}
.srow.back{margin:0 20px 2px 20px;padding:0 20px 0 12px;border-radius:16px}
.srow.back .lb{color:var(--cu2)}
.srow.act .lb{color:var(--cu2);text-align:center}
.srow.dis{opacity:.4}
.srow .sw{flex:none;width:72px;height:44px;border-radius:22px;background:var(--swoff);position:relative;transition:background .2s;box-shadow:inset 0 0 0 1px rgba(255,255,255,.06)}
.srow .sw::after{content:"";position:absolute;top:3px;left:3px;width:38px;height:38px;border-radius:50%;background:#f4efe9;box-shadow:0 0 0 1px rgba(0,0,0,.3);transition:transform .2s}
.srow .sw.on{background:var(--accf);box-shadow:none}
.srow .sw.on::after{transform:translateX(28px)}
/* iPhone-timer picker: two drums (hours 0-3, minutes 0-59), 56 px items, scroll-snap, the centre band marks the selection */
.pk{position:relative;height:168px;display:flex;overflow:hidden}
.pk::before{content:"";position:absolute;left:16px;right:16px;top:56px;height:56px;border-radius:12px;background:rgba(255,255,255,.075);pointer-events:none}
.pkc{position:relative;flex:1 1 0;min-width:0;height:168px}
.drum{position:absolute;inset:0;overflow-y:auto;overflow-x:hidden;scroll-snap-type:y mandatory;scrollbar-width:none;touch-action:pan-y;-webkit-mask-image:linear-gradient(rgba(0,0,0,0),#000 28%,#000 72%,rgba(0,0,0,0));mask-image:linear-gradient(rgba(0,0,0,0),#000 28%,#000 72%,rgba(0,0,0,0))}
.drum::-webkit-scrollbar{display:none}
.drum .pad{height:56px}
.drum .it{height:56px;display:flex;align-items:center;justify-content:flex-end;padding-right:calc(50% + 8px);scroll-snap-align:center;font:500 32px/1 var(--sans);font-variant-numeric:tabular-nums;color:var(--dim);transition:color .15s}
.drum .it.on{color:var(--tx)}
.pkc .un{position:absolute;left:50%;top:56px;height:56px;margin-left:14px;display:flex;align-items:center;font:600 22px/1 var(--sans);color:var(--tx);pointer-events:none}

#toast{position:absolute;left:50%;top:524px;transform:translate(-50%,10px);display:flex;align-items:center;padding:0 18px;height:48px;border-radius:12px;background:var(--toast);border:1px solid var(--glassbd);color:var(--cream);font:500 14px/1 var(--mono);opacity:0;transition:opacity .2s,transform .2s;pointer-events:none;white-space:nowrap;z-index:7}
#toast.on{opacity:1;transform:translate(-50%,0)}
#toast.undo{pointer-events:auto;padding-right:6px}
#toast .u{margin-left:16px;height:36px;padding:0 12px;display:flex;align-items:center;border-radius:8px;color:var(--amber);font-weight:700;letter-spacing:.06em;text-transform:uppercase;font-size:13px;border:1px solid rgba(243,187,82,.35)}

/* preview sheet */
#scrim{position:absolute;inset:0;background:rgba(20,19,18,0);z-index:5;pointer-events:none;transition:background .25s}
#scrim.on{background:rgba(20,19,18,.58);pointer-events:auto}
#sheet{position:absolute;left:0;top:720px;width:720px;height:420px;background:var(--sheetg);-webkit-backdrop-filter:var(--blur);backdrop-filter:var(--blur);border-top:1px solid var(--glassbd);border-radius:20px 20px 0 0;transition:transform .26s cubic-bezier(.2,.8,.2,1);z-index:6;padding:22px 32px 0 32px;display:flex;flex-direction:column;gap:10px}
#sheet.on{transform:translateY(-420px)}
#sheet .grip{position:absolute;left:50%;top:9px;width:38px;height:4px;border-radius:2px;background:#3d3934;transform:translateX(-50%)}
#sheet .sn{display:flex;align-items:center;gap:10px;font:600 21px/26px var(--sans);letter-spacing:-.014em;color:var(--tx);min-width:0}
#sheet .sn .t{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
#sheet .sn .g{font:400 20px/24px var(--mono);flex:none}
#sheet .sw2{font:500 15px/1 var(--mono);color:var(--dim);letter-spacing:.04em;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#sheet .sd{font:400 16px/21px var(--mono);color:var(--tx2);white-space:pre-wrap;overflow-wrap:anywhere;max-height:84px;overflow:hidden}
#sheet .sd .p{margin-right:7px;font-weight:600}
#sheet .swf{display:flex;flex-direction:column;gap:4px;font:400 15px/18px var(--mono);color:var(--tx2);max-height:62px;overflow:hidden}
#sheet .swf b{font-weight:600;color:var(--cream)}
#sheet .swf .k{color:var(--dim)}
#sheet .swf .ph{color:var(--dim)}
#sheet .swf .ph em{font-style:normal;color:var(--cu2)}
#sheet .sln{font:400 15px/16px var(--mono);color:var(--cu3);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#sheet .ssup{font:400 15px/16px var(--mono);color:var(--tx2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#sheet .ssup .k{color:var(--dim)}
#sheet .sln:empty,#sheet .ssup:empty{display:none}
#sheet .lane{margin-top:16px;padding-bottom:20px}
#sheet .lane .ax{display:flex;justify-content:space-between;font:500 15px/1 var(--mono);letter-spacing:.1em;color:var(--faint);margin-bottom:6px;text-transform:uppercase}
#sheet .lane .ax .now{color:var(--dim)}
#anim2{display:block;width:656px;height:36px}
#sheet .sact{display:flex;gap:10px;margin-top:4px}
#sheet .sact:empty{display:none}
#sheet .sact .bt{flex:1;height:68px}
#sheet.closed{top:auto;bottom:0;height:auto;padding-bottom:24px;gap:14px;transform:translateY(100%)}
#sheet.closed.on{transform:none}
#sheet.closed .sn{font-size:22px}
#sheet.closed .sd{max-height:none;display:flex;flex-direction:column;gap:14px;white-space:normal;font:400 22px/28px var(--sans);color:var(--tx)}
#sheet .cf .k{display:block;font:500 15px/16px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--dim);margin-bottom:3px}
#sheet .cf .v{display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;overflow-wrap:anywhere}
#sheet .cf .v.l3{-webkit-line-clamp:3}
#sheet .cf .v.none{color:var(--dim)}
#sheet .cf .v.path{display:block;white-space:nowrap;direction:rtl;text-align:left;text-overflow:ellipsis}
#sheet .swf:empty{display:none}
#sheet.closed .sact{margin-top:6px}

/* decision overlay — a question, a permission or a plan opens over everything the moment it arrives (from the saver, another tab or the home
   screen): a dim over the stage, one card with the agent's name, the full text (the body scrolls), the answer controls stuck to the card's
   foot and a Dictate button for a typed answer. Only the cross or an answer closes it; a tap on the dim does nothing */
#ask{position:absolute;inset:0;z-index:6;display:none;align-items:center;justify-content:center;padding:16px 20px;background:rgba(20,19,18,.62)}
#ask.on{display:flex}
/* the tabs cannot be used under the card (only an answer or the cross closes it), so they step out instead of showing dead or peeking under a long card */
#stage.asking #tabs{opacity:0;pointer-events:none}
#ask .ak{width:100%;max-height:100%;display:flex;flex-direction:column;border-radius:20px;background:var(--card);border:1px solid var(--glassbd);overflow:hidden}
#ask .ah{flex:none;position:relative;display:flex;align-items:center;gap:12px;min-height:68px;padding:12px 64px 10px 24px;border-bottom:1px solid var(--rowsep)}
#ask .ah .g{flex:none;font:400 24px/1 var(--mono);display:flex;align-items:center;gap:12px}
#ask .ah .g .br{display:flex;color:var(--tx)}
#ask .ah .g .br svg{width:24px;height:24px;display:block;overflow:visible}
#ask .ah .nm{min-width:0;display:flex;flex-direction:column;gap:3px}
#ask .ah .t{font:600 22px/26px var(--sans);letter-spacing:-.012em;color:var(--hi);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#ask .ah .w{font:500 15px/16px var(--mono);letter-spacing:.04em;color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#ask .ah .q{margin-left:auto;flex:none;font:600 15px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--amber);white-space:nowrap}
#ask .ah .q:empty{display:none}
#ask .bx{position:absolute;right:10px;top:12px;width:44px;height:44px;border-radius:22px;display:flex;align-items:center;justify-content:center;color:var(--dim)}
#ask .bx::before{content:"";position:absolute;inset:-12px}
#ask .bx svg{width:20px;height:20px;fill:none;stroke:currentColor;stroke-width:2.2;stroke-linecap:round}
#ask .bx.press{color:var(--tx)}
#ask .ab{flex:1 1 auto;min-height:0;overflow-y:auto;touch-action:pan-y;scrollbar-width:none;-webkit-overflow-scrolling:touch;overscroll-behavior:contain}
#ask .ab::-webkit-scrollbar{display:none}
/* the same card as in the list, without its own glass (the overlay card carries it) and without the list's clamps: the whole question, every option line, the full plan and diff */
#ask .dc{margin:0;padding:12px 24px 0 24px;border:0;border-radius:0;background:transparent;box-shadow:none;-webkit-backdrop-filter:none;backdrop-filter:none}
#ask .dc .dq{max-height:none;font:600 22px/28px var(--sans);margin-top:6px;overflow:visible;overflow-wrap:anywhere}
#ask .dc .ds{max-height:none;font:400 18px/24px var(--sans);color:var(--tx);white-space:normal;overflow:visible}
#ask .dc .op{padding:10px 14px}
#ask .dc .op .ol{display:block;overflow:visible;white-space:normal;overflow-wrap:anywhere}
#ask .dc .op .od{white-space:normal;overflow:visible;text-overflow:clip}
#ask .dc .pl,#ask .dc .diff{max-height:none!important}
#ask .dc .pl.fade::after,#ask .dc .diff.fade::after{display:none}
#ask .dc .pl{font:400 18px/25px var(--sans)}
#ask .dc .pl h3{font:600 18px/25px var(--sans)}
#ask .dc textarea{height:150px}
/* the typed answer in the overlay: one line high (68 px) and growing to five; the mic and the buttons stay on its last line */
#ask .dc .tx{align-items:flex-end}
#ask .dc .tx textarea{flex:1;width:auto;min-width:0;height:68px;margin:0;padding:21px 14px;font:400 20px/24px var(--sans);overflow-y:auto;scrollbar-width:none}
#ask .dc .tx textarea::-webkit-scrollbar{display:none}
/* the answer controls stick to the card's foot while the body scrolls above them; the row paints the card colour so nothing shows through */
#ask .dc .br,#ask .dc .tx{position:sticky;bottom:0;margin:12px -24px 0 -24px;padding:10px 24px 16px 24px;background:var(--card)}
#ask .dc .br::before,#ask .dc .tx::before{content:"";position:absolute;left:0;right:0;top:-18px;height:18px;background:linear-gradient(transparent,var(--card));pointer-events:none}
/* Dictate on the card: the chat's 52 px accent mic in a 68 px box; hold = talk, short tap = toggle; the caption goes into the field's placeholder */
.amic{flex:none;position:relative;width:68px;height:68px;display:flex;align-items:center;justify-content:center;touch-action:none;transition:opacity .2s}
.amic i{position:relative;width:52px;height:52px;border-radius:50%;display:flex;align-items:center;justify-content:center;color:var(--micfg);background:var(--accf);border:1px solid rgba(255,255,255,.38);box-shadow:inset 0 1px 0 rgba(255,255,255,.42),inset 0 -1px 0 rgba(0,0,0,.16);transition:box-shadow .2s}
.amic svg{width:22px;height:22px;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round;transition:opacity .2s}
.amic i::after{content:"";position:absolute;inset:-7px;border-radius:50%;border:2px solid var(--cu2);opacity:0;pointer-events:none}
.amic.rec i{box-shadow:inset 0 1px 0 rgba(255,255,255,.42),inset 0 -1px 0 rgba(0,0,0,.16),0 0 0 6px rgba(var(--cu-rgb),.22)}
.amic.rec i::after{animation:micring 1.3s ease-out infinite}
.amic.busy svg{opacity:.45}
.amic.busy i::after{opacity:1;border-color:transparent;border-top-color:var(--micfg);animation:micspin 1s linear infinite}
.amic.dim{opacity:.35}
.amic.press i{filter:brightness(1.12)}
@media (prefers-reduced-motion:reduce){.amic.rec i::after{animation:none;opacity:.8}.amic.busy i::after{animation:none;border-color:var(--micfg);opacity:.5}}
/* the card comes in: a short rise and fade (200 ms, opacity and transform only) */
@keyframes akin{from{opacity:0;transform:translateY(16px)}}
#ask.on .ak{animation:akin .2s ease-out}
@media (prefers-reduced-motion:reduce){#ask.on .ak{animation:none}}
/* demo: the card says who asks now and who just finished — its amber "waiting" dot pulses (the one pulse UI-UX §6 allows) and a hand-off
   line under the header ("✓ Accessibility QA — done · 8 s", information, not an action); after 20 s without a touch the card's mic gets a
   steady copper ring (no pulse) */
#stage.demo #ask .dc .dh i{animation:pulse 1.3s ease-in-out infinite}
#ask .hp{flex:none;padding:10px 24px 0 24px;font:600 15px/16px var(--mono);letter-spacing:.06em;text-transform:uppercase;color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#ask .hp:empty{display:none}
#ask .hp b{font-weight:600;color:var(--green)}
#ask.hint .amic:not(.rec):not(.busy) i{box-shadow:inset 0 1px 0 rgba(255,255,255,.42),inset 0 -1px 0 rgba(0,0,0,.16),0 0 0 3px rgba(var(--cu-rgb),.55)}
#stage.demovs .amic.dim{opacity:1}
/* the module has no keyboard (no text field there): a question is answered by an option or by voice, where the Mac window
   keeps its field. The voice is Glauka herself (14.11: a better place for Glauka instead of the wide orange bar): the owl steps out
   of the medallion and stands in the card's foot (#perch, the pet's whole body), with one quiet line beside her — "Hold me to answer".
   Holding her (or tapping, per the medallion's Hold/Tap setting) records: she raises her head, a copper glow rises behind her and a small
   wave with the timer takes the line; on release she works while the words are recognised, the transcript reads back above as a quote and
   she nods once. No box, no border, no fill: the owl and the line are the whole control (≥ 48 px, 96 px high). Without a pet sheet the
   52 px round mic stands where she would */
#ask .dc .tx .amic.avb{flex:1;width:auto;min-width:0;height:96px;justify-content:flex-start;gap:14px;padding:0 8px 0 70px}
#ask .dc .tx .amic.avb .lb{min-width:0;font:600 16px/20px var(--mono);letter-spacing:.1em;text-transform:uppercase;color:var(--tx2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#ask .dc .tx .amic.avb.rec .lb,#ask .dc .tx .amic.avb.busy .lb{color:var(--cream);letter-spacing:.06em;font-variant-numeric:tabular-nums}
/* the round mic (no owl) at the left of the row; with the owl (.ow) it gives way to her */
.amic.avb > i{position:absolute;left:8px;top:50%;margin-top:-26px}
.amic.avb.ow > i{display:none}
#ask .dc .tx .amic.avb.ow{padding-left:110px}
/* the take's wave: 9 bars that follow the voice level (transform only), shown while she listens */
.amic.avb .wv{display:none;flex:none;align-items:center;gap:4px;height:40px}
.amic.avb.rec .wv{display:flex}
.amic.avb .wv b{width:4px;height:36px;border-radius:2px;background:var(--cu2);transform:scaleY(.2)}
/* #perch: Glauka's whole body (the cell at 0.5, 96x104), feet on the row's floor; the glow sits behind her. Parked (display none) outside a card */
#perch{position:absolute;left:0;bottom:-4px;width:96px;height:104px;pointer-events:none;display:none}
.amic.avb.ow > #perch{display:block}
#perch canvas{position:absolute;inset:0;width:100%;height:100%}
#perch .gl{position:absolute;left:-36px;top:-24px;width:168px;height:168px;border-radius:50%;background:radial-gradient(closest-side,rgba(var(--cu2-rgb),.55),rgba(var(--cu-rgb),.18) 60%,rgba(var(--cu-rgb),0));opacity:0;transform:scale(.8);transition:opacity .2s}
.amic.avb.rec #perch .gl{opacity:.6}
.amic.avb.press #perch canvas{transform:translateY(2px) scaleY(.97);transform-origin:50% 100%}
/* she comes up out of the medallion's place when a card opens: two stages within 220 ms (transform and opacity only) */
@keyframes perchin{0%{opacity:0;transform:translateY(36px) scale(.86)}60%{opacity:1;transform:translateY(-4px) scale(1.02)}100%{opacity:1;transform:none}}
#perch.in canvas{animation:perchin .22s cubic-bezier(.2,.8,.2,1)}
@media (prefers-reduced-motion:reduce){#perch.in canvas{animation:none}#perch .gl{transition:none}.amic.avb.press #perch canvas{transform:none}}
/* the module's spoken answer reads back as a quote, not in a box that looks like a field (decision 19) */
.dc .avt{margin-top:10px;font:400 20px/26px var(--sans);color:var(--tx);overflow-wrap:anywhere;-webkit-user-select:none;user-select:none}
.dc .avt::before{content:"“"}
.dc .avt::after{content:"”"}
@media (prefers-reduced-motion:reduce){#stage.demo #ask .dc .dh i{animation:none}}

/* watermark — the signet, cream/ink at 5%, behind the glass lists (they show it blurred); hidden in the overview, behind the pet
   (the owl stands alone on the stage) and when switched off. Ambient keeps it: the same mark at the same 5%, laid over the animation
   (every engine paints an opaque dark stage, so "behind" is this overlay at 5%) and centred in the band under the clock's date line
   (y 230) — 276 to 676 — so its arcs never run under the numerals, in the dark palette's cream on both themes */
#wm{position:absolute;left:260px;top:182px;width:200px;height:400px;z-index:1;pointer-events:none;opacity:.05;color:var(--cream);transition:opacity .3s,top 0s .3s,z-index 0s .3s,color 0s .3s}
#wm svg{display:block;width:100%;height:100%;fill:currentColor}
#wm.off{display:none}
/* saver in / out: the mark fades where it stands, changes layer, place and ink unseen (the 0.3 s delays above), then fades back in */
#wm.swap{opacity:0!important}
#stage.ambient #wm{top:276px;z-index:4;color:var(--ambcream)}
#stage.overview #wm{opacity:0}
#stage.t-master.pet:not(.ambient) #wm{opacity:0}
@media (prefers-reduced-motion:reduce){#wm{transition:none}}

/* pet interface (companion = pet) — the whole master view: the owl large and centred (1.5x the 192x208 cell, the backing store at
   devicePixelRatio), a compact frosted pill under it (pencil = write, waveform = dictate) and nothing else; its animation row is the
   only ambient signal. The current exchange lives in one speech bubble (#pet-bub): in .talk the owl steps down to 1x on the left and
   the bubble takes the right; in .write the pill morphs into a slim field and the bubble hides until the field closes */
#pet{position:absolute;inset:0;display:none;z-index:2;--pillbg:rgba(255,236,224,.9);--pillfg:#2a2420;--pillbd:rgba(255,255,255,.42);--pilldv:rgba(0,0,0,.14);--pillph:rgba(42,36,32,.42)}
html[data-theme="light"] #pet{--pillbg:rgba(255,255,255,.94);--pillfg:#211e17;--pillbd:rgba(0,0,0,.14);--pilldv:rgba(0,0,0,.12);--pillph:rgba(33,30,23,.4)}
#master.pet #pet{display:block}
#master.pet #chat,#master.pet #mrow{display:none}
#pet-c{position:absolute;left:216px;top:30px;width:288px;height:312px;transform-origin:50% 100%;transition:left .3s cubic-bezier(.2,.7,.2,1),top .3s cubic-bezier(.2,.7,.2,1),width .3s cubic-bezier(.2,.7,.2,1),height .3s cubic-bezier(.2,.7,.2,1),transform .2s cubic-bezier(.2,.7,.2,1)}
/* the director's effects (K0-66), one run per event, never a loop: amber sparks round the owl on a verified finish (6-8 full dots, three
   180 ms stages) and a "!" badge on a planner error (in 160 ms, out after 520 ms); positioned by the script from the canvas */
#pet-fx{position:absolute;left:0;top:0;width:0;height:0;pointer-events:none;z-index:1}
#pet-fx i{position:absolute;left:-5px;top:-5px;border-radius:50%;background:var(--amber);opacity:0;transition:transform .18s cubic-bezier(.2,.7,.2,1),opacity .18s}
#pet-bdg{position:absolute;left:0;top:0;width:32px;height:32px;margin:-16px 0 0 -16px;border-radius:50%;display:flex;align-items:center;justify-content:center;background:var(--red);color:var(--bg);font:700 21px/1 var(--sans);opacity:0;transform:scale(.6);transition:opacity .16s,transform .16s;pointer-events:none;z-index:1}
#pet-bdg.on{opacity:1;transform:none}
#pet.talk #pet-c{left:36px;top:104px;width:192px;height:208px}
/* the pill: 116x80, fully rounded (once two icon halves split by a hairline, 232 px; the mic half is the medallion now); cream glass with ink icons on dark, white glass with ink on light */
#pill{position:absolute;left:302px;top:362px;width:116px;height:80px;border-radius:40px;overflow:hidden;color:var(--pillfg);background:var(--pillbg);border:1px solid var(--pillbd);-webkit-backdrop-filter:var(--blur);backdrop-filter:var(--blur);transition:left .3s cubic-bezier(.2,.7,.2,1),top .3s cubic-bezier(.2,.7,.2,1),width .26s cubic-bezier(.2,.7,.2,1),height .26s cubic-bezier(.2,.7,.2,1),border-radius .26s}
#pet.talk #pill{left:74px;top:336px}
/* the waveform half went to the medallion (one mic on the screen): the pill keeps Write; the owl (rows 6/7) and the medallion show a take */
#pill .dvl,#pill .pb.mic{display:none}
#pill .pbs{position:absolute;inset:0;display:flex;align-items:center;transition:opacity .18s}
#pill.dim .pbs{opacity:.45}
#pill .pb{flex:1 1 0;height:100%;display:flex;align-items:center;justify-content:center;transition:color .2s,background .2s}
#pill .pb svg{width:30px;height:30px;fill:none;stroke:currentColor;stroke-width:2;stroke-linecap:round;stroke-linejoin:round}
#pill .pb.mic svg{stroke-width:2.4}
#pill .pb.press{background:rgba(0,0,0,.06)}
#pill .dvl{flex:none;width:1px;height:36px;background:var(--pilldv)}
/* dictation on the pill: .rec = the waveform in the accent, its bars breathing; .busy = the waveform in the accent, pulsing slowly while whisper works */
#pill .mic svg line{transform-box:fill-box;transform-origin:center;transition:transform .2s}
#pill.rec .mic,#pill.busy .mic{color:var(--accf)}
#pill.rec .mic svg line{animation:wv .9s ease-in-out infinite}
#pill.rec .mic svg line:nth-child(2){animation-delay:.12s}#pill.rec .mic svg line:nth-child(3){animation-delay:.24s}#pill.rec .mic svg line:nth-child(4){animation-delay:.36s}#pill.rec .mic svg line:nth-child(5){animation-delay:.48s}
#pill.busy .mic svg{animation:pulse 1.4s ease-in-out infinite}
@keyframes wv{0%,100%{transform:scaleY(.5)}50%{transform:scaleY(1.2)}}
/* write: the pill becomes a 600x54 field with a send arrow and a close cross (44 px buttons on a 64 px pitch, each with a 64x64 touch area);
   the icons fade out, the field fades in; the owl returns to the centre */
#pill .pw{position:absolute;inset:0;display:flex;align-items:center;gap:20px;padding:0 5px 0 22px;opacity:0;pointer-events:none;transition:opacity .18s}
#pet.write #pet-c{left:216px;top:30px;width:288px;height:312px}
#pet.write #pill{left:60px;top:397px;width:600px;height:54px;border-radius:27px}
#pet.write #pill .pbs{opacity:0;pointer-events:none}
#pet.write #pill .pw{opacity:1;pointer-events:auto}
#pw-in{flex:1 1 auto;min-width:0;height:52px;padding:0;border:0;background:transparent;outline:none;color:var(--pillfg);font:400 18px/24px var(--sans);-webkit-user-select:text;user-select:text;cursor:none;-webkit-appearance:none;appearance:none}
#pw-in::placeholder{color:var(--pillph)}
#pill .pwb{flex:none;position:relative;width:44px;height:44px;border-radius:22px;display:flex;align-items:center;justify-content:center;color:var(--pillfg)}
#pill .pwb::before{content:"";position:absolute;inset:-10px}
#pill .pwb svg{width:20px;height:20px;fill:none;stroke:currentColor;stroke-width:2.2;stroke-linecap:round;stroke-linejoin:round}
#pill .pwb.snd{background:var(--accf);color:var(--onacc);transition:opacity .15s}
#pill .pwb.snd.dis{opacity:.3}
#pill .pwb.press{filter:brightness(1.12)}
/* a 15 px mono caption under the pill only while dictating ("Listening · 0:04", "Transcribing") */
#pet-cap{position:absolute;left:0;top:476px;width:720px;text-align:center;font:500 15px/16px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--cu2);opacity:0;transition:opacity .15s,left .3s,top .3s,width .3s;pointer-events:none}
#pet-cap.on{opacity:1}
#pet.talk #pet-cap{left:16px;top:428px;width:232px}
#pet.write #pet-cap{opacity:0}
#pet:not(.talk) #pet-cap{visibility:hidden}   /* under the centred pill it would sit on the medallion's ridge: the medallion shows the take (timer, spinner) */
/* the speech bubble: the owner's line small and dim, then the pet's reply or plan with its controls (the chat's bubble markup, flattened
   into this one card), a tail towards the owl, a close cross in the corner; it fades out 20 s after the plan was sent or cancelled */
#pet-bub{position:absolute;left:268px;right:16px;top:20px;border-radius:18px;background:var(--glass);border:1px solid var(--glassbd);box-shadow:var(--glassin);-webkit-backdrop-filter:var(--blur);backdrop-filter:var(--blur);isolation:isolate;visibility:hidden;opacity:0;transition:opacity .45s,visibility 0s .45s}
#pet-bub.on{visibility:visible;opacity:1;transition:opacity .22s}
#pet-bub::before{content:"";position:absolute;left:-8px;top:94px;width:15px;height:15px;z-index:-1;background:var(--glass);border-left:1px solid var(--glassbd);border-bottom:1px solid var(--glassbd);transform:rotate(45deg);clip-path:polygon(0 0,0 100%,100% 100%)}
#pet.write #pet-bub{opacity:0;visibility:hidden;transition:opacity .18s,visibility 0s .18s}
#pet-bub .bi{max-height:436px;overflow:auto;touch-action:pan-y;scrollbar-width:none;padding:16px 20px 0 20px;display:flex;flex-direction:column;gap:8px;border-radius:18px}
#pet-bub .bi::-webkit-scrollbar{display:none}
#pet-bub .bi > :last-child{margin-bottom:18px}
#pet-bub .mb.foot{margin-bottom:0}
#pet-bub .bx{position:absolute;right:4px;top:4px;width:44px;height:44px;border-radius:22px;display:flex;align-items:center;justify-content:center;color:var(--dim);z-index:1}
#pet-bub .bx::before{content:"";position:absolute;inset:-12px}
#pet-bub .bx svg{width:18px;height:18px;fill:none;stroke:currentColor;stroke-width:2.2;stroke-linecap:round}
#pet-bub .bx.press{color:var(--tx)}
#pet-bub .you{font:400 16px/20px var(--sans);color:var(--dim);padding-right:36px;overflow-wrap:anywhere}
#pet-bub .err{font:400 18px/24px var(--sans);color:var(--tx2);padding-right:36px;overflow-wrap:anywhere}
#pet-bub .mb{background:transparent;border:0;box-shadow:none;padding:0;max-width:none;min-height:0;-webkit-backdrop-filter:none;backdrop-filter:none;align-self:stretch}
#pet-bub .mb.plan > .ml{display:none}
#pet-bub .mb.busy .mt{font-size:18px;line-height:24px;padding-right:36px}
/* the plan in the bubble is denser than in the chat (prompts 18 px, two lines) and its Send / Cancel row (.mb.foot) sticks to the bubble's foot while the rest scrolls:
   the row carries the bubble's bottom padding itself */
#pet-bub .mb .rt{padding-right:24px}
#pet-bub .dv .dvp{font-size:18px;line-height:23px;-webkit-line-clamp:2}
#pet-bub .mbr{position:sticky;bottom:0;margin:4px -20px 0 -20px;padding:10px 20px 18px 20px;background:linear-gradient(var(--glass),var(--glass)),var(--stage)}   /* the bubble's own glass over the stage, so the row never shows as a darker band */
@media (prefers-reduced-motion:reduce){#pet-c,#pill,#pet-cap,#pet-bub{transition:none}#pill.rec .mic svg line,#pill.busy .mic svg{animation:none}}
/* GLAUKA-ROZMOWA §8: Glauka's conversation on the module (not the Mac window, which keeps the bubble and its keyboard). View coordinates
   (the view starts at y 120): header 0-48 (the owl at 44x48 = her mood, "2/3", the question, voice / new chat / close), the answer 48-380
   (say 24/32, points 18/26 with their hour; nothing folds, a longer one pans inside), the actions 388-452 (1-3 outlined pills 64 px, or the
   take, the countdown, the result line), the medallion below is the mic. #cv-live: the words of a first take above the medallion */
#cv{position:absolute;inset:0;display:none}
#pet.cv #cv{display:block}
#pet.cv #pet-bub,#pet.cv #pet-cap,#pet.cv #pill{display:none}
#pet.cv #pet-c{left:14px;top:0;width:44px;height:48px}
#cv .cvh{position:absolute;left:66px;right:8px;top:0;height:48px;display:flex;align-items:center;gap:6px;touch-action:none}
#cv .cvn{flex:none;font:500 15px/16px var(--mono);letter-spacing:.04em;color:var(--dim);font-variant-numeric:tabular-nums}
#cv .cvn:empty{display:none}
#cv .cvq{flex:1 1 auto;min-width:0;font:400 16px/20px var(--sans);color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#cv .cvb{flex:none;position:relative;width:48px;height:48px;border-radius:24px;display:flex;align-items:center;justify-content:center;color:var(--tx2)}
#cv .cvb svg{width:24px;height:24px;fill:none;stroke:currentColor;stroke-width:1.9;stroke-linecap:round;stroke-linejoin:round}
#cv .cvb .sl{display:none}
#cv .cvb.off{color:var(--dim)}
#cv .cvb.off .sl{display:inline}
#cv .cvb.off .wv{display:none}
#cv .cvb.press{background:var(--press);color:var(--tx)}
#cv .cva{position:absolute;left:16px;top:48px;width:688px;height:332px;overflow-x:hidden;overflow-y:auto;touch-action:pan-y;overscroll-behavior:contain;scrollbar-width:none;padding:10px 0 18px 0;transition:opacity .2s}
#cv .cva::-webkit-scrollbar{display:none}
#cv .cva.more{-webkit-mask-image:linear-gradient(#000 calc(100% - 44px),transparent);mask-image:linear-gradient(#000 calc(100% - 44px),transparent)}
#cv .cva.old{opacity:0}
#cv .say{font:400 24px/32px var(--sans);color:var(--tx);overflow-wrap:anywhere}
#cv .say.err{color:#f29a90}
#cv .say p{margin:0}
#cv .say p+p,#cv .say ul+p,#cv .say p+ul{margin-top:10px}
#cv .say ul{list-style:none;margin:0;padding:0}
#cv .say li{position:relative;padding-left:22px}
#cv .say li::before{content:"–";position:absolute;left:2px;color:var(--tx2)}
#cv .say code{font:500 18px/1.2 var(--mono);color:var(--cream)}
#cv .pts{list-style:none;margin:12px 0 0 0;padding:0;display:flex;flex-direction:column;gap:4px}
#cv .pts li{display:flex;gap:12px;font:400 18px/26px var(--sans);color:var(--tx2);overflow-wrap:anywhere;min-width:0}
#cv .pts .h{flex:none;width:52px;font:500 15px/26px var(--mono);color:var(--dim);font-variant-numeric:tabular-nums}
#cv .pts .h.w{width:auto}
#cv .pts .b{flex:none;width:52px;text-align:center;color:var(--dim)}
#cv .pts .t{min-width:0;flex:1 1 auto}
#cv .pts.nt .b{width:14px;text-align:left}
#cv .dlv{margin-top:14px;padding-top:12px;border-top:1px dashed var(--line);display:flex;flex-direction:column;gap:4px}
#cv .dlv .dn{font:600 15px/16px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--dim)}
#cv .dlv .dp{font:400 16px/22px var(--sans);color:var(--tx2);overflow-wrap:anywhere}
#cv .cvx{position:absolute;left:16px;top:388px;width:688px;height:64px;display:flex;align-items:center;justify-content:center;gap:12px}
#cv .cvp{flex:0 1 332px;min-width:0;position:relative;height:64px;padding:0 18px;border-radius:32px;border:1.5px solid var(--btnbd);display:flex;align-items:center;justify-content:center;font:600 18px/1 var(--sans);color:var(--tx);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;transition:background .15s}
#cv .cvp span{min-width:0;overflow:hidden;text-overflow:ellipsis}
#cv .cvp.cf{border-color:rgba(var(--cu2-rgb),.75);color:var(--cu2)}
#cv .cvp.sm{flex:0 0 auto;padding:0 26px}
#cv .cvp.press{background:var(--press)}
#cv .cvl{flex:1 1 auto;min-width:0;font:400 18px/24px var(--sans);color:var(--tx2);overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow-wrap:anywhere}
#cv .cvl.ok{color:var(--tok)}
#cv .cvl.bad{color:#f29a90}
#cv .cvl.cd{color:var(--cu2);font-variant-numeric:tabular-nums}
#cv .cvl:only-child{text-align:center}
#cv .cvl.sl{flex:0 1 240px;font:400 16px/21px var(--sans)}
#cv .cvl.sl:only-child{flex:1 1 auto}
#cv .cvl.spk{color:var(--cu2)}
#cv .cvs{flex:1 1 auto;min-width:0;display:flex;align-items:baseline;justify-content:center;gap:14px;overflow:hidden}
#cv .cvs .k{flex:none;font:500 15px/16px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--cu2)}
#cv .cvs .w{min-width:0;font:400 20px/26px var(--sans);color:var(--tx);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;direction:rtl}
#cv-live{position:absolute;left:40px;right:40px;top:356px;display:none;flex-direction:column;align-items:center;gap:10px;text-align:center;pointer-events:none}
#pet.live:not(.cv) #cv-live{display:flex}
#cv-live .k{font:500 15px/16px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--cu2)}
#cv-live .w{max-width:100%;font:400 22px/30px var(--sans);color:var(--tx);overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow-wrap:anywhere}
#cv-live .w:empty{display:none}
/* the medallion while Glauka speaks (.say: slow rings, the mic gives way) and while it listens on after her reply (.fol: a softer pulse, no timer) */
#med.say .rp{animation:medrp 2.4s cubic-bezier(.2,.6,.3,1) infinite}
#med.say .rp.b{animation-delay:1.2s}
#med.say .halo{opacity:.3}
#med.say .mic{opacity:0;transform:scale(.6)}
#med.fol .mw{transform:none}
#med.fol .tm{opacity:0}
#med.fol .halo{opacity:.25}
#med.fol .lv{opacity:.3}
#med.fol .rp{animation-duration:2.6s}
@media (prefers-reduced-motion:reduce){#cv .cva{transition:none}#med.say .rp,#med.fol .rp{animation:none;opacity:.35;transform:scale(1.18)}}

/* settings extras: colour swatches, pet thumbnails */
.srow .sx{flex:none;width:30px;height:30px;border-radius:50%;box-shadow:inset 0 0 0 1px rgba(255,255,255,.18)}
.srow .sx.sq{border-radius:8px}
.srow .th{flex:none;width:64px;height:69px;background-repeat:no-repeat;background-position:0 0}
.srow .th.ic{display:flex;align-items:center;justify-content:center;color:var(--dim)}
.srow .th.ic svg{width:28px;height:28px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round}
.srow .lb2{flex:1 1 auto;min-width:0;display:flex;flex-direction:column;gap:4px}
.srow .lb2 .lb{flex:none}
.srow .ds{font:400 15px/16px var(--mono);color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}

/* settings controls (ROUND 6): segmented switches, accent hue slider + swatches, hex label */
.seg{flex:none;display:flex;gap:3px;padding:3px;border-radius:14px;background:var(--btn);border:1px solid var(--btnbd)}
.seg .sgb{position:relative;min-width:104px;height:50px;padding:0 14px;display:flex;align-items:center;justify-content:center;border-radius:11px;font:600 16px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--tx2);white-space:nowrap}
.seg .sgb.on{background:var(--accf);color:var(--onacc)}
.seg .sgb::after{content:"";position:absolute;left:-2px;right:-2px;top:-9px;bottom:-9px}   /* the tap zone: 68 px, the row's full height */
.seg .sgb.press{filter:brightness(1.15)}
.hueRow{position:relative;height:68px;padding:0 20px;display:flex;align-items:center}
.hue{position:relative;width:100%;height:68px;border-radius:16px;touch-action:none;background:linear-gradient(90deg,hsl(0 90% 49%),hsl(30 90% 49%),hsl(60 90% 49%),hsl(90 90% 49%),hsl(120 90% 49%),hsl(150 90% 49%),hsl(180 90% 49%),hsl(210 90% 49%),hsl(240 90% 49%),hsl(270 90% 49%),hsl(300 90% 49%),hsl(330 90% 49%),hsl(360 90% 49%));background-clip:content-box}
.hue .th2{position:absolute;top:12px;width:44px;height:44px;margin-left:-22px;border-radius:50%;border:3px solid #fff;pointer-events:none;box-shadow:0 0 0 1px rgba(0,0,0,.25)}
.sws{display:flex;justify-content:space-between;height:68px;padding:0 6px}
.swc{position:relative;width:68px;height:68px;display:flex;align-items:center;justify-content:center}
.swc i{display:flex;align-items:center;justify-content:center;width:44px;height:44px;border-radius:50%;box-shadow:inset 0 0 0 1px rgba(128,128,128,.35)}
.swc i svg{width:22px;height:22px;fill:none;stroke:currentColor;stroke-width:2.8;stroke-linecap:round;stroke-linejoin:round;opacity:0;transition:opacity .12s}
.swc.on i svg{opacity:1}
.swc.on i{outline:2px solid var(--tx);outline-offset:3px}
.swc.press{filter:brightness(1.15)}
/* settings › Clock: six tiles in a 3 x 2 grid (each tile 226 x 164, the whole tile is the tap target), a live thumbnail of the face on the
   ambient stage colour (dark on both themes, like the saver), the name and a check; the chosen tile's thumbnail is ringed in the accent */
.cgrid{display:grid;grid-template-columns:repeat(3,1fr)}
.ctile{position:relative;display:flex;flex-direction:column;align-items:center;gap:8px;padding:14px 10px 10px 10px}
.ctile:nth-child(n+4)::before{content:"";position:absolute;left:12px;right:12px;top:0;height:1px;background:var(--rowsep)}
.ctile canvas{display:block;width:196px;height:104px;border-radius:12px;background:var(--ambbg)}
.ctile.on canvas{outline:2px solid var(--accf);outline-offset:3px}
.ctile .cl{display:flex;align-items:center;gap:6px;height:28px;font:500 20px/24px var(--sans);color:var(--tx2);white-space:nowrap}
.ctile.on .cl{color:var(--tx)}
.ctile .chk{flex:none;width:22px;height:22px;fill:none;stroke:var(--cu2);stroke-width:2.6;stroke-linecap:round;stroke-linejoin:round}
.ctile.press{background:var(--press)}
.srow .vl.hexv{font:600 15px/1 var(--mono);letter-spacing:.1em;text-transform:uppercase;color:var(--tx2)}
#sheet .sact .bt.pri{background:var(--accf);border-color:var(--accf);color:var(--onacc)}
#sheet .scl{font:400 16px/21px var(--mono);color:var(--tx2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#sheet .scl .k{color:var(--dim)}
#sheet.closed .lane{display:none}
@media (prefers-reduced-transparency:reduce){:root{--glass:var(--card);--glassbd:var(--line);--glassin:none;--blur:none;--sheetg:var(--sheet)}}

/* light theme (ROUND 6): cream page, white glass cards, ink text, the accent from settings; tokens are set inline by applyCfg, these are the rules a token cannot carry */
html[data-theme="light"] .bt.pri,html[data-theme="light"] #m-send{background:var(--accf);border-color:var(--accf);color:var(--onacc)}
html[data-theme="light"] .r .age.fresh{color:#996608}
html[data-theme="light"] .r.g-needs .n,html[data-theme="light"] .r.rq .n,html[data-theme="light"] .r.nx .n{color:var(--tx)}
html[data-theme="light"] .gn{color:#996608}
html[data-theme="light"] .pa{color:#996608}html[data-theme="light"] .pq{color:#9a6a12}html[data-theme="light"] .pd{color:#2f7d43}
html[data-theme="light"] .gd{color:#2a7a3c}
html[data-theme="light"] .bd.certain,html[data-theme="light"] .bd.verified{color:#2a7a3c;background:rgba(47,138,69,.12)}
html[data-theme="light"] .bd.probable,html[data-theme="light"] .bd.unverified{color:#8a5d08;background:rgba(184,120,15,.13)}
html[data-theme="light"] .bd.ask{color:#8a5d08;background:rgba(184,120,15,.14)}
html[data-theme="light"] .bd.guess,html[data-theme="light"] .bd.stale{color:#5d5848;background:rgba(0,0,0,.06)}
html[data-theme="light"] .bd.hollow{color:#6f6854;border-color:#cfc7b3}
html[data-theme="light"] .bd.next{color:var(--tx);background:rgba(0,0,0,.07)}
html[data-theme="light"] .dc .dh i{box-shadow:none}
html[data-theme="light"] .dc .df .pm{color:#2a7a3c}html[data-theme="light"] .dc .df .mn2{color:#b8362b}
html[data-theme="light"] .dc .diff .ln.a{color:#2a5a35}html[data-theme="light"] .dc .diff .ln.d{color:#8a3027}
html[data-theme="light"] .nu.nc{background:rgba(47,138,69,.1);border-color:rgba(47,138,69,.35)}
html[data-theme="light"] .nu.nc .nt{color:#1f6a31}html[data-theme="light"] .nu.nc .btn.stop{background:rgba(47,138,69,.14);color:#1f5a2e;border-color:rgba(47,138,69,.4)}
html[data-theme="light"] .nu .btn.now{border-color:#cfc7b3}
html[data-theme="light"] .nu{box-shadow:none}
html[data-theme="light"] .tile .dot{box-shadow:0 0 0 3px var(--stage)}
html[data-theme="light"] #med .face{box-shadow:var(--glassin),0 4px 14px rgba(0,0,0,.12)}
html[data-theme="light"] .mbs .mb .rt code{background:var(--code);border-color:#d8d1bf}
html[data-theme="light"] .mbs .mb.t-needs .mt{color:#8a5d08}html[data-theme="light"] .mbs .mb.t-stuck .mt{color:#b8362b}
html[data-theme="light"] .mbs .mb .chip{background:var(--btn)}
html[data-theme="light"] .srow .sw::after{box-shadow:0 0 0 1px rgba(0,0,0,.12);background:#fff}
html[data-theme="light"] .srow .sw{box-shadow:inset 0 0 0 1px rgba(0,0,0,.08)}
html[data-theme="light"] .swc i,html[data-theme="light"] .srow .sx{box-shadow:inset 0 0 0 1px rgba(0,0,0,.14)}
html[data-theme="light"] #scrim.on{background:rgba(250,247,242,.55)}
html[data-theme="light"] #ask{background:rgba(250,247,242,.62)}
html[data-theme="light"] .sh.needs{color:#8a5d08}html[data-theme="light"] .sh.working{color:#9a5a2a}html[data-theme="light"] .sh.done{color:#2f7d43}
html[data-theme="light"] .spin{color:var(--cu2)}
html[data-theme="light"] .el{color:var(--cu2)}
html[data-theme="light"] #svline i.on{box-shadow:none}

/* a decision waiting behind the task launcher (#task, WP1-F3): after 2 min without input there the card announces itself here, over the
   launcher, instead of covering the draft; a tap opens the card and the draft stays (spec D1 D1-48) */
#askban{position:absolute;left:24px;right:24px;top:24px;height:68px;display:none;align-items:center;gap:12px;padding:0 20px;border-radius:16px;background:var(--card);border:1px solid rgba(243,187,82,.45);color:var(--hi);font:600 20px/24px var(--sans);white-space:nowrap;z-index:7}
#askban.on{display:flex}
#askban .g{flex:none;color:var(--amber);font:400 22px/1 var(--mono)}
#askban .t{min-width:0;overflow:hidden;text-overflow:ellipsis}
#askban.press{background:var(--press)}
html[data-theme="light"] #askban{border-color:rgba(184,120,15,.45)}

/* ---------- focus round (K0-54…K0-57, WP-FOCUS F2) ---------- */
/* swipe reveal (K0-54): a short swipe left uncovers Hide and Close (68 px each, the row's full height) under the row; a long one hides
   the row as before (the "archive" label takes over past 200 px). The row's inner grid stays opaque while it is moved (.drag) */
.r .rv{position:absolute;right:0;top:0;height:100%;width:138px;display:flex;align-items:stretch;justify-content:flex-end;gap:2px;opacity:0;pointer-events:none;transition:opacity .15s}
.r .rvb{position:relative;flex:none;width:68px;display:flex;align-items:center;justify-content:center;font:600 16px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--tx);background:var(--press)}
.r .rvb.cls{color:var(--cream);background:rgba(242,107,94,.24)}
.r .rvb.press{filter:brightness(1.3)}
.r.rvo .rv{opacity:1;pointer-events:auto}
.r.long .rv{opacity:0!important}
.r .ta{display:flex;align-items:center;gap:8px}
.r .tk{font:600 15px/1 var(--mono);letter-spacing:.04em;color:var(--tx2);font-variant-numeric:tabular-nums}
.r .ic.wch{color:var(--cu2)}
.bd.closing{color:#e9a197;background:rgba(242,107,94,.12)}
#stage.demo:not(.dreal) .r .tk{font-size:15px}
/* idle sessions folded into one row at the foot of the list (K0-57): "4 idle ›", a tap unfolds them under it */
.ir{height:56px;margin:0 12px 6px 12px;border-radius:16px;border:1px solid var(--rowsep);display:flex;align-items:center;gap:12px;padding:0 22px;font:600 16px/1 var(--mono);letter-spacing:.12em;text-transform:uppercase;color:var(--dim);transition:background .2s}
.ir .gi{font-size:16px}
.ir em{margin-left:auto;font:400 22px/1 var(--sans);font-style:normal;color:var(--tx2);transition:transform .2s}
.ir.open em{transform:rotate(90deg)}
.ir.press{background:var(--press)}
/* the tidy model (16.11): the rest of "mine" folds into "Recent · N" under the list (an amber dot when someone there waits); a stale
   question there is greyed; "Clear finished" sits at the foot like the fold rows (56 px, 16 px type) */
.ir .rw{flex:none;width:10px;height:10px;border-radius:5px;background:var(--amber)}
.ir.tdy{justify-content:center;color:var(--tx2)}
.ir.tdy .c{color:var(--dim)}
.r.rcn.st{opacity:.55}
/* the hold sheet's Watch switch (K0-55) and the destructive button (Close on a working agent) */
.bt.wt{gap:12px}
.bt.wt i{position:relative;flex:none;width:40px;height:24px;border-radius:12px;background:var(--swoff);transition:background .2s}
.bt.wt i::after{content:"";position:absolute;left:3px;top:3px;width:18px;height:18px;border-radius:50%;background:#f4efe9;transition:transform .2s}
.bt.wt.on{background:var(--tint);border-color:var(--tintbd);color:var(--cream)}
.bt.wt.on i{background:var(--accf)}
.bt.wt.on i::after{transform:translateX(16px)}
.bt.dng{background:rgba(242,107,94,.2);border-color:rgba(242,107,94,.5);color:var(--cream)}
/* "Stop a working agent?" (K0-54): a card on the page, never confirm(); Cancel or Close, a tap beside the card cancels */
#cfm{position:absolute;inset:0;z-index:6;display:none;align-items:center;justify-content:center;padding:24px;background:rgba(20,19,18,.66)}
#cfm.on{display:flex}
#cfm .ck{width:100%;max-width:620px;border-radius:20px;background:var(--card);border:1px solid var(--glassbd);box-shadow:var(--glassin);padding:28px 28px 24px 28px}
#cfm .ch{display:flex;align-items:center;gap:10px;font:600 15px/1 var(--mono);letter-spacing:.14em;text-transform:uppercase;color:#e9a197}
#cfm .ch i{width:8px;height:8px;border-radius:50%;background:var(--red)}
#cfm .ct{margin-top:12px;font:600 28px/34px var(--sans);letter-spacing:-.015em;color:var(--hi)}
#cfm .cs{margin-top:10px;font:400 19px/27px var(--sans);color:var(--tx2);overflow-wrap:anywhere}
#cfm .cb{display:flex;gap:10px;margin-top:24px}
#cfm .cb .bt{flex:1}
/* the way back to the dial from the list or the home screen while someone is watched: a chip in the clock's row */
#ovfocus{position:absolute;right:96px;top:2px;height:36px;padding:0 14px 0 12px;border-radius:10px;border:1px solid var(--tintbd);background:var(--card);display:none;align-items:center;gap:9px;font:600 16px/1 var(--mono);letter-spacing:.1em;text-transform:uppercase;color:var(--cream);z-index:4;transition:background .2s}
#ovfocus::before{content:"";position:absolute;left:-4px;right:-4px;top:-3px;bottom:-27px}   /* a 64 px tap zone, y 0..64 (clear of the LIST chip beside it) */
#ovfocus i{width:8px;height:8px;border-radius:50%;background:var(--cu2);box-shadow:0 0 8px rgba(var(--cu2-rgb),.6)}
#ovfocus em{font-style:normal;color:var(--cu2)}
#ovfocus.press{background:var(--press)}
#stage.watching #ovfocus{display:flex}
#stage.watching.overview #ovfocus{right:188px}   /* the LIST chip (84 px at right 96) + 8 px */
html[data-surface="module"] #ovfocus{right:calc(var(--mo-safe) + 84px)}
html[data-surface="module"] #stage.watching.overview #ovfocus{right:calc(var(--mo-safe) + 176px)}
/* focus (K0-56): the watched agent's dial over the stage above the bar — the lanes and the list step back, the clock and the tabs stay.
   One dial per watched agent (up to 5) in a sideways snap scroller; dots on top from two up; another agent waiting = the corner chip */
#focus{position:absolute;left:0;top:0;width:720px;height:632px;z-index:3;display:none;overflow:hidden;background:var(--stage)}
#stage.focus #focus{display:block}
#stage.focus .view,#stage.focus #bandsep,#stage.focus #anim,#stage.focus #ovlist{opacity:0;pointer-events:none}
#fx{position:absolute;left:0;top:0;width:720px;height:632px;display:flex;overflow-x:auto;overflow-y:hidden;scroll-snap-type:x mandatory;scrollbar-width:none;touch-action:pan-x;overscroll-behavior:contain}
#fx::-webkit-scrollbar{display:none}
.fd{position:relative;flex:none;width:720px;height:632px;scroll-snap-align:start}
.fd .fr{position:absolute;left:206px;top:68px;width:308px;height:308px}
.fd .fg{position:absolute;inset:-18px;border-radius:50%;box-shadow:0 0 64px 10px rgba(var(--cu-rgb),.30),inset 0 0 48px 6px rgba(var(--cu-rgb),.22);opacity:.6;animation:fbreath 5.6s ease-in-out infinite}
@keyframes fbreath{0%,100%{opacity:.4;transform:scale(.98)}50%{opacity:1;transform:scale(1.02)}}
.fd .fr svg{position:absolute;left:0;top:0;width:308px;height:308px;overflow:visible}
.fd .ft{fill:none;stroke:var(--line);stroke-width:18}
.fd .fk{fill:var(--faint)}
.fd .fp{fill:none;stroke:var(--cu);stroke-width:18;stroke-linecap:round;transition:stroke-dashoffset 1.1s cubic-bezier(.3,.7,.3,1),stroke .5s}
.fd .fhg{transform-box:view-box;transform-origin:154px 154px;transition:transform 1.1s cubic-bezier(.3,.7,.3,1)}
.fd .fhh{fill:rgba(var(--cu2-rgb),.3);transform-box:fill-box;transform-origin:center;animation:fhalo 2.8s ease-in-out infinite}
@keyframes fhalo{0%,100%{opacity:.5;transform:scale(.8)}50%{opacity:1;transform:scale(1.25)}}
.fd .fhd{fill:var(--cream)}
.fd .fc{position:absolute;left:0;top:0;width:308px;height:308px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:12px}
.fd .fv{font:300 88px/1 var(--mono);letter-spacing:-.04em;color:var(--tx);font-variant-numeric:tabular-nums;white-space:nowrap}
.fd .fvr{display:flex;align-items:baseline;gap:10px}
.fd .fxn{font:600 24px/1 var(--mono);font-style:normal;color:var(--dim);font-variant-numeric:tabular-nums}
.fd .fxn:empty{display:none}
.fd .fl{margin-top:7px;font:600 16px/1 var(--mono);letter-spacing:.22em;text-transform:uppercase;color:var(--dim)}
.fd .fn{position:absolute;left:40px;right:40px;top:398px;height:40px;display:flex;justify-content:center;align-items:center;gap:14px;font:600 32px/40px var(--sans);letter-spacing:-.016em;color:var(--hi)}
.fd .fn .t{overflow:hidden;white-space:nowrap;text-overflow:ellipsis;min-width:0}
.fd .fn .br{flex:none;display:flex;color:var(--tx)}
.fd .fn .br svg{width:30px;height:30px;display:block;overflow:visible}
.fd .fn .br:empty{display:none}
.fd .fs{position:absolute;left:56px;right:56px;top:446px;height:26px;text-align:center;font:400 18px/26px var(--mono);color:var(--tx2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.fd .fs .p{margin-right:8px;font-weight:600}
.fd .fph{position:absolute;left:24px;right:24px;top:486px;height:34px;display:flex;justify-content:center;gap:8px;overflow:hidden}
.fd .fph span{flex:0 1 auto;min-width:0;height:34px;padding:0 14px;border-radius:17px;display:flex;align-items:center;gap:7px;font:500 16px/1 var(--mono);letter-spacing:.03em;color:var(--dim);background:var(--glass);border:1px solid var(--rowsep);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.fd .fph span.ok{color:var(--tx2)}
.fd .fph span.ok b{color:var(--green);font-weight:600}
.fd .fph span.on{color:var(--cream);background:var(--tint);border-color:var(--tintbd)}
.fd .fph span em{font-style:normal;color:var(--cu2)}
.fd .fm{position:absolute;left:24px;right:24px;top:536px;height:18px;text-align:center;font:500 15px/18px var(--mono);letter-spacing:.12em;text-transform:uppercase;color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.fd .fb{position:absolute;left:96px;right:96px;top:488px;display:none;gap:12px}
.fd .fb .bt{flex:1}
.fd.s-done .fb,.fd.s-needs .fb{display:flex}
.fd.s-done .fph,.fd.s-done .fm,.fd.s-needs .fph,.fd.s-needs .fm{display:none}
.fd.s-done .fp{stroke:var(--green)}
.fd.s-done .fg{box-shadow:0 0 64px 10px rgba(120,201,133,.26),inset 0 0 48px 6px rgba(120,201,133,.16);animation:none;opacity:.85}
.fd.s-done .fhg{display:none}
.fd.s-rest .fhh{animation:none}
.fd.s-done .fv{font:600 72px/1 var(--sans);letter-spacing:-.025em;color:var(--green)}
.fd.s-done .fl{color:var(--tdone)}
.fd.s-needs .fp{stroke:var(--amber)}
.fd.s-needs .fg{box-shadow:0 0 64px 10px rgba(243,187,82,.26),inset 0 0 48px 6px rgba(243,187,82,.16);animation-duration:1.6s}
.fd.s-needs .fhh{fill:rgba(243,187,82,.3)}
.fd.s-needs .fv{color:var(--amber);font-weight:400}
.fd.s-needs .fl{color:var(--tneed)}
.fd.s-rest .fp{stroke:var(--idle)}
.fd.s-rest .fg{opacity:.2;animation:none}
/* FOCUS-WF (14.11): a watched workflow that failed or was stopped — its end stays on the dial (red, Open/Next + OK) until OK */
.fd.s-fail .fb{display:flex}
.fd.s-fail .fph,.fd.s-fail .fm,.fd.s-fail .fhg{display:none}
.fd.s-fail .fp{stroke:var(--red)}
.fd.s-fail .fg{box-shadow:0 0 64px 10px rgba(242,107,94,.24),inset 0 0 48px 6px rgba(242,107,94,.14);animation:none;opacity:.85}
.fd.s-fail .fv{font:600 64px/1 var(--sans);letter-spacing:-.025em;color:var(--red)}
.fd.s-fail .fl{color:var(--red)}
/* over the dial the toast moves to the top (the dots' row) instead of covering the step, the meta line or the Done buttons */
#stage.focus #toast{top:8px}
#fdots{position:absolute;left:200px;right:200px;top:8px;height:48px;display:flex;justify-content:center;align-items:center;z-index:2}
#fdots i{position:relative;width:48px;height:48px;display:flex;align-items:center;justify-content:center}
#fdots i::after{content:"";width:12px;height:12px;border-radius:50%;background:var(--faint);transition:background .2s,transform .2s}
#fdots i.on::after{background:var(--cu2);transform:scale(1.15);box-shadow:0 0 10px rgba(var(--cu2-rgb),.55)}
#fdots .lb{display:flex;align-items:center;gap:10px;font:600 15px/1 var(--mono);letter-spacing:.22em;text-transform:uppercase;color:var(--dim)}
#fdots .lb::before{content:"";width:8px;height:8px;border-radius:50%;background:var(--cu2);box-shadow:0 0 8px rgba(var(--cu2-rgb),.6)}
#fneed{position:absolute;left:36px;top:12px;height:48px;padding:0 18px 0 16px;border-radius:14px;display:none;align-items:center;gap:10px;background:var(--card);border:1px solid rgba(243,187,82,.45);font:600 16px/1 var(--mono);letter-spacing:.06em;color:var(--amber);z-index:2;transition:background .2s}
#fneed.on{display:flex}
#fneed i{width:9px;height:9px;border-radius:50%;background:var(--amber);box-shadow:0 0 8px rgba(243,187,82,.6);animation:pulse 1.6s ease-in-out infinite}
#fneed.press{background:var(--press)}
html[data-surface="module"] #fneed{left:calc(var(--mo-safe) + 12px)}
/* TEMPO (16.11: the green end must not keep covering the board while the person already does something else): the green end stays on the whole
   screen for 10 s, then folds into this chip in the top-left corner, where the dial's "needs you" chip sits. The name opens the agent's
   session (POST /api/focus, as a row does), OK confirms the end (the dial's OK). Two targets of 48 px, 6 px apart; hidden on the dial,
   under the full alarm and on the saver */
#endmk{position:absolute;left:36px;top:8px;height:48px;display:none;align-items:center;gap:6px;z-index:4}
#stage.endmk #endmk{display:flex}
#endmk .eo{height:48px;max-width:196px;min-width:0;padding:0 14px;border-radius:14px;display:flex;align-items:center;gap:10px;background:var(--card);border:1px solid rgba(120,201,133,.45);font:600 17px/1 var(--sans);letter-spacing:-.01em;color:var(--hi);transition:background .2s}
#endmk .eo i{flex:none;width:9px;height:9px;border-radius:50%;background:var(--green);box-shadow:0 0 8px rgba(120,201,133,.6)}
#endmk .eo span{min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
#endmk .eo em{flex:none;font:600 16px/1 var(--mono);font-style:normal;color:var(--green)}
#endmk .ek{flex:none;height:48px;min-width:56px;padding:0 14px;border-radius:14px;display:flex;align-items:center;justify-content:center;background:var(--card);border:1px solid var(--rowsep);font:600 16px/1 var(--mono);letter-spacing:.1em;color:var(--tx2);transition:background .2s}
#endmk .press{background:var(--press)}
html[data-surface="module"] #endmk{left:calc(var(--mo-safe) + 12px)}
html[data-theme="light"] #endmk .eo em{color:#2f7d43}
/* TEMPO: the dial's ring is a button — a tap opens the agent's session (Answer for a question) */
.fd .fr.press{transform:scale(.98)}
.fd .fr{transition:transform .15s}
/* the alarm (K0-55): a watched agent finished (green) or waits for the owner (the accent) — the whole stage, "1 of N", a tap takes it */
#alarm{position:absolute;inset:0;z-index:8;display:none;flex-direction:column;align-items:center;justify-content:center;background:var(--bg);overflow:hidden}
#alarm.on{display:flex}
#alarm::before{content:"";position:absolute;inset:0;background:rgba(120,201,133,.12)}
#alarm.k-needs::before{background:rgba(var(--cu-rgb),.16)}
#alarm>*{position:relative}
#alarm .aq{position:absolute;right:48px;top:40px;font:600 15px/1 var(--mono);letter-spacing:.14em;text-transform:uppercase;color:var(--tx2)}
#alarm .aq:empty{display:none}
#alarm .ar{width:232px;height:232px;border-radius:50%;border:16px solid var(--green);display:flex;align-items:center;justify-content:center;box-shadow:0 0 0 12px rgba(120,201,133,.14),0 0 72px rgba(120,201,133,.4)}
#alarm .ar::after{content:"";position:absolute;inset:-16px;border-radius:50%;border:5px solid var(--green);animation:alring 2.2s ease-out infinite}
@keyframes alring{0%{opacity:.85;transform:scale(1)}100%{opacity:0;transform:scale(1.5)}}
#alarm .ar b{font:400 104px/1 var(--sans);color:var(--green)}
#alarm.k-needs .ar{border-color:var(--cu);box-shadow:0 0 0 12px rgba(var(--cu-rgb),.16),0 0 72px rgba(var(--cu-rgb),.45)}
#alarm.k-needs .ar::after{border-color:var(--cu2);animation-duration:1.4s}
#alarm.k-needs .ar b{color:var(--cu2);font-family:var(--mono)}
#alarm .ak{margin-top:40px;font:600 17px/1 var(--mono);letter-spacing:.26em;text-transform:uppercase;color:var(--green)}
#alarm.k-needs .ak{color:var(--cu2)}
#alarm.k-fail::before{background:rgba(242,107,94,.12)}
#alarm.k-fail .ar{border-color:var(--red);box-shadow:0 0 0 12px rgba(242,107,94,.14),0 0 72px rgba(242,107,94,.4)}
#alarm.k-fail .ar::after{border-color:var(--red)}
#alarm.k-fail .ar b,#alarm.k-fail .ak{color:var(--red)}
#alarm .an{margin-top:16px;max-width:640px;display:flex;align-items:center;gap:16px;font:600 48px/56px var(--sans);letter-spacing:-.02em;color:var(--hi)}
#alarm .an .t{min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
#alarm .an .br{flex:none;display:flex;color:var(--tx)}
#alarm .an .br svg{width:42px;height:42px;display:block;overflow:visible}
#alarm .at{margin-top:14px;font:400 21px/1 var(--mono);color:var(--tx2)}
#alarm .ah{position:absolute;left:0;right:0;bottom:52px;text-align:center;font:600 16px/1 var(--mono);letter-spacing:.18em;text-transform:uppercase;color:var(--dim)}
html[data-theme="light"] #cfm{background:rgba(250,247,242,.62)}
html[data-theme="light"] #alarm .ar b{color:#2f7d43}
html[data-theme="light"] #alarm .ak{color:#2f7d43}
html[data-theme="light"] #alarm.k-fail .ar b,html[data-theme="light"] #alarm.k-fail .ak{color:#b0433a}
html[data-theme="light"] .r .rvb.cls{color:#8a3027}
/* ?still=1 (for headless screenshots): no transitions or animations, so a headless shot
   under a virtual clock shows the end state of a sheet, a toast or a fade, not its first frame */
html.still *,html.still *::before,html.still *::after{transition:none!important;animation:none!important}
@media (prefers-reduced-motion:reduce){.fd .fg,.fd .fhh,#alarm .ar::after,#fneed i{animation:none}.fd .fp,.fd .fhg,.ir em,.bt.wt i,.bt.wt i::after{transition:none}}
/* NOC-B · projects (K0-64, WP-NOC K.9): the list's Projects mode (a 56 px header per project, "N idle ›" per project, Other), the project
   screen (the view band 120–632, its actions end above the medallion's ridge at y 588), the start card (it leaves the bar free: the medallion
   records the first message) and Stop turn in the hold sheet. Colours only from the tokens (UI-UX §5); the state dot's halo is its own colour */
.ph{height:56px;margin:0 12px 6px 12px;border-radius:16px;border:1px solid var(--rowsep);display:flex;align-items:center;gap:14px;padding:0 18px 0 22px;min-width:0;transition:background .2s}
.ph .pd{flex:none;position:relative;width:10px;height:10px;border-radius:50%;background:currentColor;color:var(--idle)}
.ph .pd::after{content:"";position:absolute;inset:-5px;border-radius:50%;background:currentColor;opacity:.2}
.ph.s-needs .pd{color:var(--amber);animation:pulse 1.6s ease-in-out infinite}
.ph.s-stuck .pd{color:var(--red)}
.ph.s-working .pd{color:var(--cu)}
.ph.s-done .pd{color:var(--green)}
.ph .pn{flex:1 1 auto;min-width:0;font:600 16px/20px var(--sans);letter-spacing:-.005em;color:var(--tx);overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ph .pm{flex:0 1 auto;min-width:0;max-width:300px;font:500 15px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--dim);overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ph em{flex:none;font:400 22px/1 var(--sans);font-style:normal;color:var(--tx2)}
.ph.oth{border-color:transparent}
.ph.oth .pn{color:var(--tx2)}
.ph.press{background:var(--press)}
#proj{position:absolute;left:0;top:120px;width:720px;height:512px;z-index:3;display:none;background:var(--stage)}
#stage.t-agents.proj:not(.overview):not(.ambient):not(.focus) #proj{display:block}
#stage.t-agents.proj:not(.overview):not(.ambient):not(.focus) #agents{visibility:hidden}
#stage.t-agents.proj:not(.overview):not(.ambient):not(.focus):not(.spw) #toast{top:440px}   /* above the screen's actions, never over them (under the start card it stays below the card) */
#proj .pjh{position:absolute;left:24px;right:24px;top:14px}
#proj .pjt{font:600 24px/30px var(--sans);letter-spacing:-.014em;color:var(--hi);overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
#proj .pjw{margin-top:6px;height:18px;font:500 15px/18px var(--mono);letter-spacing:.04em;color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#proj .pjc{margin-top:4px;height:18px;font:600 15px/18px var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--tx2);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#pj-list{position:absolute;left:0;top:100px;width:720px;bottom:128px;overflow-y:auto;overflow-x:hidden;-webkit-overflow-scrolling:touch;touch-action:pan-y;scrollbar-width:none;overscroll-behavior:contain;padding-top:2px}
#pj-list::-webkit-scrollbar{display:none}
#pj-list .r{-webkit-backdrop-filter:none;backdrop-filter:none}   /* the screen is opaque: no blur bleeding the orange action through the last row */
#proj.why #pj-list{bottom:150px}
#pj-list .pje{padding:28px 24px;font:500 16px/20px var(--mono);color:var(--dim)}
#proj .pjs{position:absolute;left:24px;right:24px;bottom:130px;height:18px;font:500 15px/18px var(--mono);letter-spacing:.02em;color:var(--twarn);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;display:none}
#proj.why .pjs{display:block}
#proj .pja{position:absolute;left:12px;right:12px;bottom:54px;display:flex;gap:10px}
#proj .pja .bt{flex:1;min-width:0}
#proj .pja .bt.pri,#spw .cb .bt.pri{background:var(--accf);border-color:var(--accf);color:var(--onacc)}
#proj .pja .bt.pri.dis,#spw .cb .bt.pri.dis{background:var(--btn);border-color:var(--btnbd);color:var(--tx2)}
#spw{position:absolute;left:0;top:0;width:720px;height:576px;z-index:6;display:none;align-items:center;justify-content:center;padding:24px}
#spw.on{display:flex}
#spw .sx{position:absolute;inset:0;background:var(--bg);opacity:.8}
#spw .ck{position:relative;width:100%;max-width:640px;border-radius:20px;background:var(--card);border:1px solid var(--glassbd);box-shadow:var(--glassin);padding:24px 28px}
#spw .ch{display:flex;align-items:center;gap:14px;min-width:0}
#spw .ct{flex:none;font:600 28px/34px var(--sans);letter-spacing:-.015em;color:var(--hi)}
#spw .cp{flex:0 1 auto;min-width:0;height:34px;padding:0 14px;border-radius:17px;border:1px solid var(--btnbd);background:var(--btn);display:flex;align-items:center;gap:8px;font:600 15px/1 var(--mono);letter-spacing:.06em;color:var(--tx2);overflow:hidden;white-space:nowrap}
#spw .cp i{flex:none;width:8px;height:8px;border-radius:50%;background:var(--idle)}
#spw .cp span{overflow:hidden;text-overflow:ellipsis}
#spw .cp.s-needs i{background:var(--amber)}
#spw .cp.s-stuck i{background:var(--red)}
#spw .cp.s-working i{background:var(--cu)}
#spw .cp.s-done i{background:var(--green)}
#spw .spv{display:flex;gap:10px;margin-top:18px}
#spw .spv:empty{display:none}
#spw .spv .pv{flex:1;height:56px;border-radius:10px;border:1px solid var(--btnbd);background:var(--btn);display:flex;align-items:center;justify-content:center;font:600 16px/1 var(--mono);letter-spacing:.08em;text-transform:uppercase;color:var(--tx2)}
#spw .spv .pv.on{background:var(--cream);border-color:var(--cream);color:var(--onacc)}
#spw .spv .pv.press{filter:brightness(1.2)}
#spw .cl{margin-top:18px;font:600 15px/16px var(--mono);letter-spacing:.12em;text-transform:uppercase;color:var(--dim)}
/* the first message is no field (nothing on the module looks like a place to type) and no bar: Glauka stands in the
   card (#perch, as on the question card) with one line beside her — a caption while there is nothing to send (and no FIRST MESSAGE label
   over it), the wave and "Listening…" while she records, then the take read back as a quote. She and the line are the hold target */
#spw .cl.off{display:none}
#spw .cm{margin-top:8px;min-height:104px;display:flex;align-items:center;font:400 20px/26px var(--sans);color:var(--tx);overflow-wrap:anywhere}
#spw .cm .amic.avb{flex:1;width:auto;min-width:0;height:auto;min-height:104px;justify-content:flex-start;gap:14px;padding:0 0 0 70px}
#spw .cm .amic.avb.ow{padding-left:112px}
#spw .cm .lb{min-width:0;font:400 20px/26px var(--sans);color:var(--tx)}
#spw .cm .tx{display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden}
#spw .cm .tx::before{content:"“"}
#spw .cm .tx::after{content:"”"}
#spw .cm.hint{margin-top:18px}
#spw .cm.hint .lb{font:400 18px/24px var(--sans);color:var(--dim)}
#spw .cm.rec .lb{font:500 16px/26px var(--mono);letter-spacing:.02em;color:var(--cream);font-variant-numeric:tabular-nums}
#spw .ce{margin-top:12px;min-height:18px;font:500 15px/18px var(--mono);letter-spacing:.02em;color:var(--twarn);overflow-wrap:anywhere}
#spw .ce:empty{display:none}
#spw .cb{display:flex;gap:10px;margin-top:20px}
#spw .cb .bt{flex:1}
#sheet .sact .bt.stp i{flex:none;width:12px;height:12px;margin-right:10px;border-radius:3px;border:2px solid currentColor}
html[data-theme="light"] #spw .sx{opacity:.7}
@media (prefers-reduced-motion:reduce){.ph.s-needs .pd{animation:none}.ph{transition:none}}
/* /NOC-B */

/* surfaces (K0-29, WP1-F1): the main script puts the host's window.__mo.surface (or ?surface= in a browser test) on html[data-surface];
   without either the board is the module as it always was — no attribute, none of the rules below */
/* the Mac window: mouse and keyboard. The pointer shows (over the fields too), text in a card selects with the mouse, the browser pans */
html[data-surface="window"],html[data-surface="window"] body{cursor:auto;-webkit-user-select:auto;user-select:auto;touch-action:auto}
html[data-surface="window"] .dc input,html[data-surface="window"] .dc textarea,html[data-surface="window"] #m-in,html[data-surface="window"] #pw-in{cursor:auto}
/* the module: the panel's corners are rounded (E07), so nothing to read or tap sits within --mo-safe of two edges at once (the clock and
   the LIST chip step in from the top-right corner); text is 15 px or more, 16 px on what is tapped (the whole sheet is but
   the corner clock and the toast, 14 px; the braun clock's date follows in ClockFace) */
html[data-surface="module"]{--mo-safe:24px}
/* the module has no text fields: the voice is the way in — the medallion. No supervisor field and Send, no pet's Write pill;
   the caption row stays for "Listening…". The Mac window keeps them (it has a keyboard) */
html:not([data-surface="window"]) #m-in,html:not([data-surface="window"]) #m-send,html:not([data-surface="window"]) #pill{display:none}
html:not([data-surface="window"]) #mrow{border-top-color:transparent;background:transparent;pointer-events:none}
html[data-surface="module"] #clock{right:var(--mo-safe)}
html[data-surface="module"] #ovlist{right:calc(var(--mo-safe) + 84px)}
</style>
</head>
<body>
<div id="stage" class="t-agents">
  <canvas id="anim"></canvas>
  <div id="wm"><svg viewBox="0 0 25.75 51.49" aria-hidden="true"><path d="M21.77,12.02c-.53-.83-1.09-1.6-1.68-2.33-.01-.02-.03-.03-.04-.05C15.85,4.37,10.21,1.34,4.3.38c-.4-.07-.8-.13-1.2-.18-.08,0-.15-.02-.23-.03C2.27.11,1.67.06,1.07.03.81.02.55,0,.3,0c-.1,0-.2,0-.3,0v1.03c1.07.02,2.15.1,3.23.27.26.05.51.1.77.16,2.87.83,5.58,2.49,7.8,5.1,2.46,2.92,3.66,6.32,3.82,9.69-2.49-2.67-5.69-4.76-9.42-5.92-2.07-.64-4.15-.95-6.19-.99v.96c1.93.08,3.9.42,5.87,1.07,4.02,1.33,7.33,3.86,9.71,7.03-.17,2.02-.69,3.99-1.54,5.81-3.04-4.28-8-7.26-14.03-7.3v1c5.9.18,10.57,3.4,13.22,7.83-2.65,4.43-7.31,7.65-13.22,7.83v1c6.04-.03,10.99-3.02,14.03-7.3.85,1.82,1.38,3.79,1.54,5.81-2.38,3.17-5.69,5.7-9.71,7.03-1.97.65-3.94.99-5.87,1.07v.96c2.04-.04,4.12-.34,6.19-.99,3.74-1.16,6.94-3.25,9.42-5.92-.16,3.37-1.36,6.77-3.82,9.69-2.22,2.62-4.93,4.28-7.8,5.1-.26.06-.51.11-.77.16-1.08.17-2.16.25-3.23.27v1.03c.1,0,.2,0,.3,0,.26,0,.52-.02.77-.03.6-.03,1.2-.07,1.8-.14.08,0,.15-.02.23-.03.4-.05.8-.1,1.2-.17,5.9-.96,11.55-3.99,15.75-9.25.01-.02.03-.03.04-.05.59-.74,1.15-1.51,1.68-2.33,2.76-4.19,4.02-8.97,3.98-13.73.04-4.76-1.23-9.54-3.98-13.73ZM13.74,6.82c.86.86,1.68,1.8,2.43,2.85,2.78,3.91,3.83,8.39,3.48,12.73-.63-1.46-1.43-2.85-2.37-4.14.26-3.88-.8-7.92-3.53-11.44ZM15.02,25.75c.92-1.62,1.58-3.39,1.95-5.22.94,1.64,1.66,3.4,2.12,5.22-.46,1.83-1.18,3.58-2.12,5.22-.37-1.83-1.03-3.6-1.95-5.22ZM13.74,44.67c2.74-3.52,3.8-7.55,3.53-11.44.95-1.29,1.74-2.68,2.37-4.14.35,4.33-.7,8.82-3.48,12.73-.75,1.05-1.57,1.99-2.43,2.85ZM16.4,43.71c.3-.35.6-.7.88-1.08,3.96-5.23,4.88-11.34,3.5-16.89,1.38-5.55.46-11.67-3.5-16.89-.28-.37-.58-.73-.88-1.08,4.87,4.63,7.55,11.29,7.64,17.97-.09,6.68-2.77,13.33-7.64,17.97Z"/></svg></div>
  <div id="clock"><i></i><span id="clock-t">--:--</span></div>
  <div id="aclock" class="s-minimal"><canvas id="aclockc"></canvas><b id="aclock-t">--:--</b><span class="d"><i></i><span id="aclock-d"></span></span></div>
  <div id="bandsep"></div>
  <div id="agents" class="view">
    <div id="svline"><i id="svd"></i><span id="svt">supervisor</span></div>
    <div id="list"></div>
    <div id="dots"></div>
    <div class="pz pzl" data-pg="-1"></div>
    <div class="pz pzr" data-pg="1"></div>
  </div>
  <div id="master" class="view">
    <div id="pet">
      <canvas id="pet-c" width="288" height="312" role="img" aria-label=""></canvas>
      <div id="pill" role="group" aria-label="Talk to the pet">
        <div class="pbs">
          <div class="pb" data-pact="write" role="button" aria-label="Write"><svg viewBox="0 0 24 24"><path d="M12 5H7a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-5"/><path d="M17.5 3.5a2.1 2.1 0 0 1 3 3L13 14l-4 1 1-4z"/></svg></div>
          <i class="dvl"></i>
          <div class="pb mic" id="p-mic" role="button" aria-label="Dictate"><svg viewBox="0 0 28 28"><line x1="5" y1="11" x2="5" y2="17"/><line x1="9.5" y1="7" x2="9.5" y2="21"/><line x1="14" y1="4" x2="14" y2="24"/><line x1="18.5" y1="8" x2="18.5" y2="20"/><line x1="23" y1="11" x2="23" y2="17"/></svg></div>
        </div>
        <div class="pw">
          <input id="pw-in" type="text" maxlength="4000" placeholder="Tell the pet what to do" autocomplete="off" aria-label="Message">
          <div class="pwb snd dis" id="pw-snd" data-pact="pw-send" role="button" aria-label="Send"><svg viewBox="0 0 24 24"><path d="M12 19V5M6 11l6-6 6 6"/></svg></div>
          <div class="pwb" data-pact="pw-close" role="button" aria-label="Close"><svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg></div>
        </div>
      </div>
      <div id="pet-cap" aria-live="polite"></div>
      <div id="pet-bub" class="mbs"><div class="bx" data-pact="dismiss" role="button" aria-label="Close"><svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg></div><div class="bi" id="pet-bi"></div></div>
      <div id="cv-live" aria-live="polite"><span class="k" id="cv-lk"></span><span class="w" id="cv-lw"></span></div>
      <div id="cv" role="region" aria-label="Conversation">
        <div class="cvh" id="cv-h"><span class="cvn" id="cv-n"></span><span class="cvq" id="cv-q"></span>
          <div class="cvb" id="cv-mute" data-vact="mute" role="button" aria-label="Voice"><svg viewBox="0 0 24 24"><path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path class="wv" d="M15.5 9a4.2 4.2 0 0 1 0 6M18.3 6.6a7.6 7.6 0 0 1 0 10.8"/><path class="sl" d="M16 9.5l5 5M21 9.5l-5 5"/></svg></div>
          <div class="cvb" data-vact="new" role="button" aria-label="New chat"><svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg></div>
          <div class="cvb" data-vact="close" role="button" aria-label="Close"><svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg></div>
        </div>
        <div class="cva" id="cv-a" aria-live="polite"></div>
        <div class="cvx" id="cv-x"></div>
      </div>
    </div>
    <div id="chat" class="mbs"></div>
    <div id="mrow">
      <div id="m-mic" class="dim"><svg viewBox="0 0 24 24"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3M9 21h6"/></svg></div>
      <input id="m-in" type="text" maxlength="4000" placeholder="Tell the supervisor what to do" autocomplete="off">
      <div id="m-send" class="dis" data-mact="say">Send</div>
      <div id="m-cap"></div>
    </div>
  </div>
  <div id="focus" aria-label="Following"><div id="fx"></div><div id="fdots"></div><div id="fneed" role="button"><i></i><span id="fneed-t"></span></div></div>
  <div id="settings" class="view"><div id="sl"><div id="sl-main" class="sp"></div><div id="sl-sub" class="sp"></div></div></div>
  <div id="proj" aria-label="Project"><div class="pjh"><div class="pjt" id="pj-t"></div><div class="pjw" id="pj-w"></div><div class="pjc" id="pj-c"></div></div><div id="pj-list"></div><div class="pjs" id="pj-s"></div><div class="pja" id="pj-a"></div></div>
  <div id="tabs" role="tablist">
    <svg id="bar" viewBox="0 576 720 144" preserveAspectRatio="none" aria-hidden="true"><path class="f" d="M0 632 H252 C292 632 298 588 360 588 C422 588 428 632 468 632 H720 V720 H0 Z"/><path class="s" d="M0 632.5 H252 C292 632.5 298 588.5 360 588.5 C422 588.5 428 632.5 468 632.5 H720"/></svg>
    <div class="tab on" data-tab="agents" role="tab" aria-label="Agents"><span class="tile"><svg viewBox="0 0 24 24"><circle class="fl" cx="4.6" cy="6" r="1.7"/><circle class="fl" cx="4.6" cy="12" r="1.7"/><circle class="fl" cx="4.6" cy="18" r="1.7"/><path d="M9.4 6h11.2M9.4 12h8.4M9.4 18h10"/></svg><b class="dot" id="tab-dot"></b></span></div>
    <div class="tab" id="med" data-tab="master" role="tab" aria-label="Supervisor"><span class="mw"><i class="halo"></i><i class="rp"></i><i class="rp b"></i><i class="lv"></i><i class="chg"></i><span class="face"><canvas id="med-pet" width="116" height="116" aria-hidden="true"></canvas><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M1.22 20A11.5 11.5 0 1 1 22.78 20"/><path d="M5.07 20A8 8 0 1 1 18.93 20"/><path d="M9.94 20A4.5 4.5 0 1 1 14.06 20"/></svg></span><i class="rim"></i><i class="spn"></i><i class="snt"></i><i class="erg"></i></span><b class="mic" aria-hidden="true"><svg viewBox="0 0 24 24"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3"/></svg></b><span class="tm" id="med-t" aria-hidden="true">0:00</span><span class="tip" id="med-tip" aria-hidden="true"><i><svg viewBox="0 0 24 24"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3"/></svg></i><span id="med-tipt"></span></span></div>
    <div class="tab" data-tab="settings" role="tab" aria-label="Settings"><span class="tile"><svg viewBox="0 0 24 24"><path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/></svg></span></div>
  </div>
  <div id="ovlist" role="button" aria-label="Open the agent list"><span>List</span><em>›</em></div>
  <div id="ovfocus" role="button" aria-label="Back to the followed agent"><i></i><span id="ovfocus-t">Following</span><em>›</em></div>
  <div id="endmk" aria-label="Finished agent"><div class="eo" role="button" data-emk="open" aria-label="Open its session"><i></i><span id="endmk-t"></span><em>›</em></div><div class="ek" role="button" data-emk="ok">OK</div></div>
  <div id="demochip" role="button" aria-label="End demo"><span id="demochip-t">Demo</span><svg viewBox="0 0 24 24"><path d="M7 7l10 10M17 7L7 17"/></svg></div>
  <div id="scrim"></div>
  <div id="sheet">
    <div class="grip"></div>
    <div class="sn"><span class="g" id="sh-g"></span><span class="t" id="sh-name"></span></div>
    <div class="sw2" id="sh-where"></div>
    <div class="sd" id="sh-detail"></div>
    <div class="swf" id="sh-wf"></div>
    <div class="sln" id="sh-nudge"></div>
    <div class="ssup" id="sh-sup"></div>
    <div class="sact" id="sh-act"></div>
    <div class="lane"><div class="ax"><span>30 min</span><span>15</span><span class="now">now</span></div><canvas id="anim2"></canvas></div>
  </div>
  <div id="ask">
    <div class="ak">
      <div class="ah"><span class="g" id="ak-g"></span><div class="nm"><span class="t" id="ak-name"></span><span class="w" id="ak-where"></span></div><span class="q" id="ak-q"></span><div class="bx" data-aact="close" role="button" aria-label="Close"><svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg></div></div>
      <div class="hp" id="ak-prev"></div>
      <div class="ab" id="ak-body"></div>
    </div>
  </div>
  <div id="cfm" role="dialog" aria-modal="true"><div class="ck"><div class="ch"><i></i><span>Close</span></div><div class="ct" id="cfm-t"></div><div class="cs" id="cfm-s"></div><div class="cb"><span class="bt" data-cact="cancel">Cancel</span><span class="bt dng" data-cact="close">Close</span></div></div></div>
  <div id="spw" role="dialog" aria-modal="true" aria-label="New agent"><div class="sx" data-wact="cancel"></div><div class="ck"><div class="ch"><span class="ct">New agent</span><span class="cp" id="spw-p"><i></i><span id="spw-pl"></span></span></div><div class="spv" id="spw-pv"></div><div class="cl" id="spw-l">First message</div><div class="cm hint" id="spw-f"></div><div class="ce" id="spw-e"></div><div class="cb"><span class="bt" data-wact="cancel" role="button">Cancel</span><span class="bt pri" id="spw-go" data-wact="start" role="button">Start</span></div></div></div>
  <div id="perch" aria-hidden="true"><span class="gl"></span><canvas></canvas></div>
  <div id="askban" role="button" data-aact="ban"><span class="g">✱</span><span class="t" id="askban-t"></span></div>
  <div id="toast"></div>
  <div id="alarm" role="button" aria-live="assertive"></div>
</div>
<script>
/* brand marks: the agent's tool in front of its name (the home screen's lanes, the list rows, the decision card). They only identify the
   tool — the marks belong to their owners, nothing here implies an integration or an endorsement. Geometry and colours unchanged from:
   Claude Code — the pixel-grid trace of the Claude Code character (Anthropic); Codex — the OpenAI Blossom of openai/openai-agents-python
   docs/assets/logo.svg (monochrome: cream on the dark board, ink on the light one); OpenClaw — openclaw/openclaw ui/public/favicon.svg at
   59c74d52601820df7f751b89391acc34e187cd87 (its SMIL animation dropped). Inline only (SVG in the DOM, Path2D on the canvas), no files.
   A real session shows a mark only when its own data names the tool (of(): the model in meta); otherwise none */
(function () {
  "use strict";
  function circ(cx, cy, r) { return "M" + (cx - r) + " " + cy + "a" + r + " " + r + " 0 1 0 " + 2 * r + " 0a" + r + " " + r + " 0 1 0 " + -2 * r + " 0Z"; }
  var B = {
    claude: { name: "Claude Code", vb: [-1, -3.5, 18, 18], parts: [{ d: "M2 0h12v4h2v2h-2v2h-1v2h-1V8h-1v2h-1V8H6v2H5V8H4v2H3V8H2V6H0V4h2V0ZM4 2v2h1V2H4Zm7 0v2h1V2h-1Z", fill: "#d97757", rule: "evenodd" }] },
    codex: { name: "Codex", vb: [100, 100, 521, 521], parts: [{ d: "M304.246 295.411V249.828C304.246 245.989 305.687 243.109 309.044 241.191L400.692 188.412C413.167 181.215 428.042 177.858 443.394 177.858C500.971 177.858 537.44 222.482 537.44 269.982C537.44 273.34 537.44 277.179 536.959 281.018L441.954 225.358C436.197 222 430.437 222 424.68 225.358L304.246 295.411ZM518.245 472.945V364.024C518.245 357.304 515.364 352.507 509.608 349.149L389.174 279.096L428.519 256.543C431.877 254.626 434.757 254.626 438.115 256.543L529.762 309.323C556.154 324.679 573.905 357.304 573.905 388.971C573.905 425.436 552.315 459.024 518.245 472.941V472.945ZM275.937 376.982L236.592 353.952C233.235 352.034 231.794 349.154 231.794 345.315V239.756C231.794 188.416 271.139 149.548 324.4 149.548C344.555 149.548 363.264 156.268 379.102 168.262L284.578 222.964C278.822 226.321 275.942 231.119 275.942 237.838V376.986L275.937 376.982ZM360.626 425.922L304.246 394.255V327.083L360.626 295.416L417.002 327.083V394.255L360.626 425.922ZM396.852 571.789C376.698 571.789 357.989 565.07 342.151 553.075L436.674 498.374C442.431 495.017 445.311 490.219 445.311 483.499V344.352L485.138 367.382C488.495 369.299 489.936 372.179 489.936 376.018V481.577C489.936 532.917 450.109 571.785 396.852 571.785V571.789ZM283.134 464.79L191.486 412.01C165.094 396.654 147.343 364.029 147.343 332.362C147.343 295.416 169.415 262.309 203.48 248.393V357.791C203.48 364.51 206.361 369.308 212.117 372.665L332.074 442.237L292.729 464.79C289.372 466.707 286.491 466.707 283.134 464.79ZM277.859 543.48C223.639 543.48 183.813 502.695 183.813 452.314C183.813 448.475 184.294 444.636 184.771 440.797L279.295 495.498C285.051 498.856 290.812 498.856 296.568 495.498L417.002 425.927V471.509C417.002 475.349 415.562 478.229 412.204 480.146L320.557 532.926C308.081 540.122 293.206 543.48 277.854 543.48H277.859ZM396.852 600.576C454.911 600.576 503.37 559.313 514.41 504.612C568.149 490.696 602.696 440.315 602.696 388.976C602.696 355.387 588.303 322.762 562.392 299.25C564.791 289.173 566.231 279.096 566.231 269.024C566.231 200.411 510.571 149.067 446.274 149.067C433.322 149.067 420.846 150.984 408.37 155.305C386.775 134.192 357.026 120.758 324.4 120.758C266.342 120.758 217.883 162.02 206.843 216.721C153.104 230.637 118.557 281.018 118.557 332.357C118.557 365.946 132.95 398.571 158.861 422.083C156.462 432.16 155.022 442.237 155.022 452.309C155.022 520.922 210.682 572.266 274.978 572.266C287.931 572.266 300.407 570.349 312.883 566.028C334.473 587.141 364.222 600.576 396.852 600.576Z", fill: "ink" }] },
    openclaw: { name: "OpenClaw", vb: [0, 0, 120, 120], parts: [
      { d: "M60 10 C30 10 15 35 15 55 C15 75 30 95 45 100 L45 110 L55 110 L55 100 C55 100 60 102 65 100 L65 110 L75 110 L75 100 C90 95 105 75 105 55 C105 35 90 10 60 10Z", fill: "grad" },
      { d: "M20 45 C5 40 0 50 5 60 C10 70 20 65 25 55 C28 48 25 45 20 45Z", fill: "grad" },
      { d: "M100 45 C115 40 120 50 115 60 C110 70 100 65 95 55 C92 48 95 45 100 45Z", fill: "grad" },
      { d: "M45 15 Q35 5 30 8", stroke: "#ff4d4d", w: 3 }, { d: "M75 15 Q85 5 90 8", stroke: "#ff4d4d", w: 3 },
      { d: circ(45, 35, 6), fill: "#050810" }, { d: circ(75, 35, 6), fill: "#050810" },
      { d: circ(46, 34, 2.5), fill: "#00e5cc" }, { d: circ(76, 34, 2.5), fill: "#00e5cc" }] }
  };
  var INK = { dark: "#f2ece5", light: "#161616" }, GRAD = ["#ff4d4d", "#991b1b"];
  // the tool of an agent: the demo names it (a.tool); a real session through the model the daemon reports in meta ("where · model · folder")
  function of(a) {
    if (!a) return "";
    if (typeof a.tool === "string" && B[a.tool]) return a.tool;
    var m = String(a.meta || "");
    if (/\bclaude-|\b(opus|sonnet|haiku)\b/i.test(m)) return "claude";
    if (/\bgpt-\d|\bcodex\b/i.test(m)) return "codex";
    return "";
  }
  // DOM: the ink follows currentColor (the row's text colour in either theme); the gradient id is shared, every copy defines the same one
  function svg(tool) {
    var b = B[tool];
    if (!b) return "";
    var out = '<svg viewBox="' + b.vb.join(" ") + '" aria-hidden="true">', grad = false;
    b.parts.forEach(function (p) {
      if (p.fill === "grad") grad = true;
      out += '<path d="' + p.d + '"' + (p.stroke ? ' fill="none" stroke="' + p.stroke + '" stroke-width="' + p.w + '" stroke-linecap="round"'
        : ' fill="' + (p.fill === "ink" ? "currentColor" : p.fill === "grad" ? "url(#bb-grad)" : p.fill) + '"' + (p.rule ? ' fill-rule="' + p.rule + '"' : "")) + "/>";
    });
    if (grad) out += '<defs><linearGradient id="bb-grad" x1="0%" y1="0%" x2="100%" y2="100%"><stop offset="0%" stop-color="' + GRAD[0] + '"/><stop offset="100%" stop-color="' + GRAD[1] + '"/></linearGradient></defs>';
    return out + "</svg>";
  }
  // canvas: the mark fitted into a size × size box at (x, y), alpha from the caller's globalAlpha; Path2D objects are built once
  var cache = {};
  function draw(ctx, tool, x, y, size, light) {
    var b = B[tool];
    if (!b || typeof Path2D !== "function") return false;
    var ps = cache[tool] || (cache[tool] = b.parts.map(function (p) { return new Path2D(p.d); })), k = size / Math.max(b.vb[2], b.vb[3]);
    ctx.save();
    ctx.translate(x + (size - b.vb[2] * k) / 2, y + (size - b.vb[3] * k) / 2);
    ctx.scale(k, k);
    ctx.translate(-b.vb[0], -b.vb[1]);
    b.parts.forEach(function (p, i) {
      if (p.stroke) { ctx.strokeStyle = p.stroke; ctx.lineWidth = p.w; ctx.lineCap = "round"; ctx.stroke(ps[i]); return; }
      var f = p.fill;
      if (f === "ink") f = light ? INK.light : INK.dark;
      else if (f === "grad") { var g = ctx.createLinearGradient(b.vb[0], b.vb[1], b.vb[0] + b.vb[2], b.vb[1] + b.vb[3]); g.addColorStop(0, GRAD[0]); g.addColorStop(1, GRAD[1]); f = g; }
      ctx.fillStyle = f;
      ctx.fill(ps[i], p.rule || "nonzero");
    });
    ctx.restore();
    return true;
  }
  window.BoardBrands = { of: of, svg: svg, draw: draw, name: function (t) { return B[t] ? B[t].name : ""; } };
})();
</script>
<script>
/* lanes — one silk lane per agent, in list order. Beads = real activity (ageMs dropped).
   The band and the overview get the board's time-window set (laneAgents: working or waiting always, the rest only with a sign of
   life in the last 3 h or today), so both draw every agent they get as its own lane; ambient folds idle + terminals into one count.
   The axis spans 30 minutes, the window hours: a lane with no bead on the axis (done, idle, a waiting agent already seen) draws no
   silk in the band and the overview, only its name, state and dot.
   Overview (a tap on the band): every agent as its own lane in state groups, 22 px names with a 15 px state suffix,
   36-64 px pitch (64 px tap rows while they fit, denser only with many agents), touch scroll with soft fades when the list is taller than the stage; the band grows into it
   over 320 ms (ease-out) and folds back the same way. */
(function () {
  "use strict";
  var cv = null, ctx = null, W = 720, H = 120, R = 1, mode = "band", running = false, raf = 0;
  var lastT = 0, lastDraw = 0, nowBase = 0, nowPerf = 0;
  // the axis spans 30 minutes; the demo narrows it to 2 (setSpan), so its beads visibly travel (about 6 px/s instead of 0.4)
  var SPAN = 30 * 60000, BAND_H = 120, TAB_H = 88, light = false;
  // the demo's large overview (setBig): three agents in 112 px rows, 32 px names and marks, the state word on a second line
  var BIG = false;
  var lanes = {}, order = [], prevAge = {}, idle = { n: 0, y: 0, yT: 0, a: 0, aT: 0 }, focusId = null, flashId = null, flashAt = 0;
  var layoutGeom = { x0: 16, x1: 704, top: 12, bottom: 108, gap: 10, names: false, caps: [] }, GE = layoutGeom;
  // overview geometry (design px): header at y 20 (the clock's row), groups from OVW.top, lanes right of the name column, axis above the tab bar.
  // On the home screen a lane is a tap target (the list at its row, or its closed decision card), so the pitch is 64 px while the agents fit
  // (about seven); with more it tightens down to 36 px so the whole fleet stays in view, and the overview scrolls past that
  // x0 416 (was 404, 14.11): the state word and age went from 13 to 15 px mono, the lanes start 12 px later so the names keep their room
  var OVW = { top: 58, capH: 30, pitchMin: 36, pitchMax: 64, x0: 416, nameX: 28, dur: 320 };
  var sy = 0, syMax = 0, lblA = 0, tr = null;
  var MONO = '"JetBrains Mono",ui-monospace,Menlo,monospace', SANS = '"Inter Tight","Inter",system-ui,-apple-system,sans-serif';
  var CAP = { needs: "NEEDS YOU", working: "WORKING", done: "COMPLETED", idle: "IDLE", terminal: "TERMINALS" };
  var CAPC = { needs: "201,155,72", working: "196,122,76", done: "106,164,117", idle: "124,118,111", terminal: "124,118,111" };
  var TC = { cream: "255,232,217" };
  var LT = { nm: "#b9b1a8", wk: "#ffd9bd", id: "#7c766f", fa: "70,66,61", hd: "#b9b1a8", tint: "185,177,168", ne: "#f3bb52", er: "#f26b5e", fb: "#46423d", hn: "243,187,82", he: "242,107,94", mid: "124,118,111" };
  var COL = {
    needs: { line: "255,232,217", bead: "255,232,217", mark: "243,187,82", la: .34 },
    working: { line: "255,157,107", bead: "255,157,107", mark: "235,103,15", la: .5 },
    done: { line: "255,232,217", bead: "255,232,217", mark: "120,201,133", la: .2 },
    error: { line: "255,232,217", bead: "255,232,217", mark: "242,107,94", la: .34 },
    idle: { line: "139,133,126", bead: "139,133,126", mark: "139,133,126", la: .12 }
  };
  var sprites = {};
  function sprite(rgb) {
    if (sprites[rgb]) return sprites[rgb];
    var c = document.createElement("canvas"), s = 32;
    c.width = s; c.height = s;
    var g = c.getContext("2d"), gr = g.createRadialGradient(s / 2, s / 2, 0, s / 2, s / 2, s / 2);
    gr.addColorStop(0, "rgba(" + rgb + ",1)");
    gr.addColorStop(.18, "rgba(" + rgb + ",.9)");
    gr.addColorStop(.45, "rgba(" + rgb + ",.22)");
    gr.addColorStop(1, "rgba(" + rgb + ",0)");
    g.fillStyle = gr; g.fillRect(0, 0, s, s);
    sprites[rgb] = c;
    return c;
  }
  function hash(str, salt) {
    var h = 2166136261 ^ (salt | 0);
    for (var i = 0; i < str.length; i++) { h ^= str.charCodeAt(i); h = Math.imul(h, 16777619); }
    h ^= h >>> 15; h = Math.imul(h, 2246822519); h ^= h >>> 13;
    return (h >>> 0) / 4294967296;
  }
  function tone(a) {
    if (a.detail && (a.detail.kind === "error" || a.detail.kind === "stuck")) return "error";
    return a.group === "needs" || a.group === "working" || a.group === "done" ? a.group : "idle";
  }
  function clock() { return nowBase + (performance.now() - nowPerf); }
  function fmtAge(ms) {
    if (ms == null || ms < 0) return "";
    var s = Math.floor(ms / 1000);
    if (s < 60) return "now";
    var m = Math.floor(s / 60);
    if (m < 60) return m + " m";
    var h = Math.floor(m / 60);
    return h < 48 ? h + " h" : Math.floor(h / 24) + " d";
  }
  function lane(a, now) {
    var l = lanes[a.id];
    if (!l) {
      l = lanes[a.id] = { id: a.id, name: a.name || a.id, tone: tone(a), group: a.group || "idle", stale: false, y: 0, yT: 0, y0: null, a: 0, aT: 1, seed: hash(a.id, 1), seed2: hash(a.id, 2), beads: [], gone: false, ageMs: a.ageMs, elapsedMs: null, fresh: false, placed: false, lastAct: null, lbl: null, lblFor: "" };
      if (!Array.isArray(a.activity) && a.ageMs != null && a.ageMs < SPAN) l.beads.push({ t: now - a.ageMs, k: tone(a) });
    }
    l.name = String(a.name || a.id).replace(/\s+/g, " ").trim();
    // the tool's mark before the name (only when the agent's data names the tool) and the demo's own lane colour ("r,g,b", a.tint)
    l.tool = window.BoardBrands ? window.BoardBrands.of(a) : "";
    l.tint = typeof a.tint === "string" && /^\d{1,3},\d{1,3},\d{1,3}$/.test(a.tint) ? a.tint : null;
    l.tone = tone(a);
    l.group = a.group || "idle";
    l.gone = false; l.aT = 1;
    l.ageMs = a.ageMs;
    l.elapsedMs = a.group === "working" && a.elapsedMs != null ? a.elapsedMs : null;
    // the board decides staleness (owner presence); fall back to age alone when it did not
    l.stale = a._stale != null ? !!a._stale : (a.group === "needs" && !a.pendingCodexAction && a.ageMs != null && a.ageMs > SPAN);
    if (Array.isArray(a.activity)) {
      // real event times (epoch ms, newest last): every timestamp newer than what we have is a bead
      var mx = l.lastAct == null ? -Infinity : l.lastAct, nmx = mx, j, ta;
      for (j = 0; j < a.activity.length; j++) {
        ta = +a.activity[j];
        if (!(ta > mx)) continue;
        if (now - ta < SPAN) l.beads.push({ t: ta, k: tone(a), s: l.lastAct != null ? now : 0 });   // s = when it arrived (not on the first read)
        if (ta > nmx) nmx = ta;
      }
      if (l.lastAct != null && nmx > l.lastAct) l.fresh = true;
      if (nmx > mx) { l.lastAct = nmx; l.beads.sort(function (p1, p2) { return p1.t - p2.t; }); }
    } else {
      var p = prevAge[a.id];
      if (p != null && a.ageMs != null && a.ageMs < p - 250) { l.beads.push({ t: now - a.ageMs, k: tone(a), s: now }); l.fresh = true; }
    }
    prevAge[a.id] = a.ageMs;
    while (l.beads.length && now - l.beads[0].t > SPAN + 60000) l.beads.shift();
    if (l.beads.length > 400) l.beads.splice(0, l.beads.length - 400);
    return l;
  }
  function relayout() {
    var ovw = mode === "overview", amb = mode === "ambient", inl = mode === "inline";
    var vis = [], i, l;
    for (i = 0; i < order.length; i++) if (!lanes[order[i]].gone) vis.push(lanes[order[i]]);
    if (inl) {
      layoutGeom = { x0: 4, x1: W - 6, top: H / 2, bottom: H / 2, gap: 0, names: false, caps: [] };
      for (i = 0; i < vis.length; i++) { vis[i].yT = H / 2; if (!vis[i].placed) { vis[i].y = H / 2; vis[i].placed = true; } }
      return;
    }
    if (ovw) {
      // a grouped list: a caption row before the first lane of each state group, then one lane per agent
      // the axis labels (bottom + 24) stay clear of the medallion's ridge, which rises to y 588 in the middle of the bar
      var top = OVW.top, bottom = H - TAB_H - 80, cnt = {}, groups = 0, g0 = null, n = vis.length;
      for (i = 0; i < n; i++) { l = vis[i]; cnt[l.group] = (cnt[l.group] || 0) + 1; if (l.group !== g0) { groups++; g0 = l.group; } }
      var avail = bottom - top;
      var pitch = n ? Math.max(OVW.pitchMin, Math.min(BIG ? 112 : OVW.pitchMax, Math.floor((avail - groups * OVW.capH) / n))) : OVW.pitchMin;
      syMax = Math.max(0, n * pitch + groups * OVW.capH - avail);
      if (sy > syMax) sy = syMax;
      var y = top, caps = []; g0 = null;
      for (i = 0; i < n; i++) {
        l = vis[i];
        if (l.group !== g0) { g0 = l.group; caps.push({ g: g0, n: cnt[g0], y: y + OVW.capH * .5 + 4 }); y += OVW.capH; }
        l.yT = y + pitch / 2; y += pitch;
        if (!l.placed) { l.y = l.yT; l.a = 0; l.placed = true; }
      }
      layoutGeom = { x0: OVW.x0, x1: W - 16, top: top, bottom: bottom, gap: pitch, names: false, caps: caps };
      idle.aT = 0;
      return;
    }
    // the band is always 120 px tall even while its canvas is still full-stage (folding back from the overview)
    var HB = amb ? H : BAND_H, n2 = vis.length + (idle.n > 0 ? 1 : 0);
    var top2 = amb ? 110 : 14, bottom2 = amb ? HB - 100 : HB - 14, x0 = amb ? 196 : 16, x1 = amb ? W - 28 : W - 16;
    var maxGap = amb ? 30 : 13, gap = n2 > 1 ? Math.min(maxGap, (bottom2 - top2) / (n2 - 1)) : 0;
    var start = top2 + ((bottom2 - top2) - gap * Math.max(0, n2 - 1)) / 2;
    layoutGeom = { x0: x0, x1: x1, top: top2, bottom: bottom2, gap: gap, names: amb, caps: [] };
    syMax = 0; sy = 0;
    for (i = 0; i < vis.length; i++) {
      l = vis[i];
      l.yT = start + gap * i;
      if (!l.placed) { l.y = l.yT; l.a = 0; l.placed = true; }
    }
    if (idle.n > 0) { idle.yT = start + gap * (n2 - 1); idle.aT = 1; if (!idle.placed) { idle.y = idle.yT; idle.placed = true; } }
    else idle.aT = 0;
  }
  function update(agents, now) {
    nowBase = now; nowPerf = performance.now();
    var i, a;
    if (mode === "inline") {
      a = agents && agents[0];
      if (!a) return;
      focusId = a.id;
      lane(a, now);
      if (order.indexOf(a.id) < 0) order.push(a.id);
      relayout();
      return;
    }
    var seen = {}, next = [], idleN = 0;
    for (i = 0; i < agents.length; i++) {
      a = agents[i];
      if (!a || a.empty) continue;
      seen[a.id] = 1;
      // the band and the overview show every agent they get as its own lane (the board already dropped the ones outside the time
      // window, so the quiet ones left did something lately); ambient (the full live set) folds idle + terminals into one count
      if ((a.group === "idle" || a.group === "terminal") && mode === "ambient") { idleN++; prevAge[a.id] = a.ageMs; seen[a.id] = 2; continue; }
      lane(a, now);
      next.push(a.id);
    }
    for (var k in lanes) if (!seen[k] || seen[k] === 2) { lanes[k].gone = true; lanes[k].aT = 0; }
    for (k in prevAge) if (!seen[k]) delete prevAge[k];
    // keep fading lanes in their old slot until they vanish
    var merged = next.slice();
    for (i = 0; i < order.length; i++) if (lanes[order[i]] && lanes[order[i]].gone && merged.indexOf(order[i]) < 0) merged.splice(Math.min(i, merged.length), 0, order[i]);
    order = merged;
    idle.n = idleN;
    if (idleN > 0) idle.txt = idleN + " idle";   // the fading count keeps its last number instead of "0 idle"
    relayout();
  }
  function x(t, now) { return GE.x1 - (now - t) / SPAN * (GE.x1 - GE.x0); }
  function spanLbl() { return Math.round(SPAN / 60000) + " MIN"; }
  function strand(l, y, amp, motion, k) {
    var g = GE, step = mode === "inline" ? 8 : 12, ph = l.seed * 6.283 + k * 2.1, f = .018 + .006 * l.seed2, off = (k - 1) * (mode === "ambient" ? 1.6 : 1.1);
    ctx.beginPath();
    for (var px = g.x0; px <= g.x1 + step; px += step) {
      var xx = Math.min(px, g.x1), yy = y + off + amp * Math.sin(xx * f + ph + motion) * (k === 1 ? .6 : 1);
      if (px === g.x0) ctx.moveTo(xx, yy); else ctx.lineTo(xx, yy);
    }
    ctx.stroke();
  }
  function stateWord(l) {
    if (l.tone === "error") return "stuck";
    if (l.tone === "needs") return "needs";
    if (l.tone === "working") return "working";
    if (l.tone === "done") return "done";
    return l.group === "terminal" ? "terminal" : "idle";
  }
  // overview label: the name in 22 px Inter Tight, state-tinted; the state word and age in 15 px mono (mono 15 or more), right-aligned at the lane column
  function drawOvwLabel(l, y, a) {
    var xr = OVW.x0 - 16, sfx = stateWord(l) + " · " + fmtAge(l.ageMs);
    var hot = l.tone === "needs" && !l.stale ? LT.hn : l.tone === "error" ? LT.he : null;
    // large (the demo): the name 12 px above the row's middle, the state word under it, left-aligned with the name
    var ny = BIG ? y - 12 : y, fs = BIG ? 32 : 22, ms = BIG ? 32 : 22, bx = l.tool ? (BIG ? 44 : 30) : 0;
    ctx.textBaseline = "middle"; ctx.textAlign = BIG ? "left" : "right";
    ctx.font = "500 " + (BIG ? 16 : 15) + "px " + MONO;
    var sw = BIG ? 0 : ctx.measureText(sfx).width;
    ctx.fillStyle = "rgba(" + (hot || LT.mid) + "," + (a * (hot ? .8 : 1)).toFixed(3) + ")";
    ctx.fillText(sfx, BIG ? OVW.nameX + bx : xr, BIG ? y + 22 : y + .5);
    ctx.textAlign = "left";
    var dim = l.tone === "idle", weight = dim ? "500" : "600";
    ctx.font = weight + " " + fs + "px " + SANS;
    try { ctx.letterSpacing = BIG ? "-0.4px" : "-0.26px"; } catch (err) {}
    // the tool's mark (22 px, 32 large) in the name column, the name 30 px (44) further right
    var maxW = xr - (BIG ? 0 : sw + 14) - OVW.nameX - bx, key = l.name + "|" + Math.round(maxW) + "|" + fs;
    if (l.lblFor !== key) {
      var name = l.name;
      if (ctx.measureText(name).width > maxW) { while (name.length > 1 && ctx.measureText(name + "…").width > maxW) name = name.slice(0, -1); name = name.replace(/\s+$/, "") + "…"; }
      l.lbl = name; l.lblFor = key;
    }
    var tint = hot || (l.tone === "working" ? TC.cream : LT.tint), ta = hot ? 1 : l.tone === "working" ? 1 : l.tone === "done" ? .9 : l.stale ? .8 : .6;
    ctx.fillStyle = "rgba(" + tint + "," + (a * ta).toFixed(3) + ")";
    ctx.fillText(l.lbl, OVW.nameX + bx, ny + 1);
    try { ctx.letterSpacing = "0px"; } catch (err) {}
    if (bx) {
      var ga = ctx.globalAlpha;
      ctx.globalAlpha = a * (dim ? .6 : l.tone === "done" ? .85 : 1);
      window.BoardBrands.draw(ctx, l.tool, OVW.nameX, ny - ms / 2 + 1, ms, light);
      ctx.globalAlpha = ga;
    }
  }
  function hasRecentBead(l, now) { for (var i = 0; i < l.beads.length; i++) if (now - l.beads[i].t <= SPAN) return true; return false; }
  function drawLane(l, t, now, dt) {
    var g = GE, c = COL[l.tone] || COL.idle, ovw = mode === "overview", amb = mode === "ambient" || ovw, inl = mode === "inline";
    // a lane with its own colour (the demo's sessions, as on the product page): the silk, the beads and the sheen in it; the marker at
    // "now" keeps the state's colour (amber waiting, green done), except for work, which breathes in the lane's colour too
    if (l.tint && l.tone !== "idle") c = { line: l.tint, bead: l.tint, mark: l.tone === "working" ? l.tint : c.mark, la: c.la * (l.tone === "working" ? 1.25 : 1.4) };
    if (tr && l.y0 != null) l.y = l.y0 + (l.yT - l.y0) * tr.e;
    else l.y += (l.yT - l.y) * (1 - Math.exp(-dt / 260));
    l.a += (l.aT - l.a) * (1 - Math.exp(-dt / 420));
    if (l.a < .01) return;
    var y = l.y - (ovw ? sy : 0);
    var amp = inl ? 2.2 : amb ? 2.6 : 1.3;
    var work = l.tone === "working";
    var motion = work ? t * .00055 + l.seed * 3 : 0;
    var la = c.la * (l.stale ? .5 : 1);
    if (l.tone === "done" && l.ageMs != null) la *= Math.max(.3, 1 - l.ageMs / (2 * SPAN));
    var fl = flashId === l.id ? Math.max(0, 1 - (t - flashAt) / 1400) : 0;
    ctx.globalAlpha = l.a * (la + fl * .5);
    ctx.strokeStyle = "rgb(" + c.line + ")";
    ctx.lineWidth = inl || amb ? .8 : .7;
    // the band and the home screen: a lane with nothing on the 30-min axis (done, idle, or a waiting agent already seen and left,
    // l.stale) draws no silk, only its name, state and dot — the time window keeps it listed, the axis has nothing to show
    // (no flat inactive lines). Working, stuck and fresh waiting lanes always draw
    var quiet = (mode === "band" || ovw) && !work && l.tone !== "error" && (l.tone !== "needs" || l.stale) && !hasRecentBead(l, now);
    if (!quiet) { strand(l, y, amp, motion, 0); strand(l, y, amp, motion, 1); strand(l, y, amp, motion, 2); }
    // working: the current turn as a slightly brighter segment from its start to now
    if (work && l.elapsedMs != null) {
      var xs = Math.max(g.x0, x(now - l.elapsedMs, now));
      ctx.globalAlpha = l.a * .22;
      ctx.lineWidth = 2.2;
      ctx.beginPath(); ctx.moveTo(xs, y); ctx.lineTo(g.x1, y); ctx.stroke();
    }
    // beads: real activity, drifting left, fading with age
    var r = inl ? 7 : amb ? 7 : 5, i;
    for (i = 0; i < l.beads.length; i++) {
      var b = l.beads[i], age = now - b.t;
      if (age < 0 || age > SPAN) continue;
      var f = 1 - age / SPAN, ba = (.18 + .82 * f * f) * (age < 90000 ? 1 : .75);
      var bc = l.tint ? c : COL[b.k] || c;
      var bx = x(b.t, now), rr = r;
      // a bead that just arrived lands with a short swell (0.7 s) — new activity reads as it happens
      var sa = b.s ? now - b.s : 1e9;
      if (sa >= 0 && sa < 700) { var sw = 1 - sa / 700; rr = r * (1 + .8 * sw * sw); ba = Math.min(1, ba + .35 * sw); }
      ctx.globalAlpha = l.a * ba;
      ctx.drawImage(sprite(bc.bead), bx - rr, y - rr, 2 * rr, 2 * rr);
    }
    // marker at "now": amber only where he is needed, copper breathing for work, green pin for done
    var mr = inl ? 9 : amb ? 9 : 6, ma = 0;
    if (l.tone === "needs" || l.tone === "error") ma = l.stale ? .35 : .95;
    else if (work) ma = .6 + .3 * Math.sin(t * .0012 + l.seed * 6);
    else if (l.tone === "done") ma = .5;
    if (ma > 0) {
      ctx.globalAlpha = l.a * ma;
      ctx.drawImage(sprite(c.mark), g.x1 - mr, y - mr, 2 * mr, 2 * mr);
    }
    // sheen: a slow travelling highlight, only on lanes that really work
    if (work) {
      var sx = g.x1 - 30 - 90 * (.5 + .5 * Math.sin(t * .00042 + l.seed * 9));
      ctx.globalAlpha = l.a * .35;
      ctx.drawImage(sprite(c.line), sx - 16, y - 5, 32, 10);
    }
    if (lblA > .01 && (ovw || tr)) { ctx.globalAlpha = 1; drawOvwLabel(l, y, lblA * l.a); }
    else if (g.names) {
      ctx.globalAlpha = l.a * (l.tone === "needs" ? .95 : l.tone === "working" ? .8 : .45);
      ctx.fillStyle = l.tone === "needs" && !l.stale ? LT.ne : l.tone === "error" ? LT.er : l.tone === "working" ? LT.wk : LT.nm;
      ctx.font = "500 15px " + MONO;
      ctx.textBaseline = "middle";
      var name = l.name, maxW = g.x0 - 44;
      if (ctx.measureText(name).width > maxW) { while (name.length > 1 && ctx.measureText(name + "…").width > maxW) name = name.slice(0, -1); name = name.replace(/\s+$/, "") + "…"; }
      ctx.fillText(name, 28, y + .5);
    }
  }
  function drawCaps(caps, a) {
    if (!caps || !caps.length || a < .01) return;
    ctx.textBaseline = "middle"; ctx.textAlign = "left";
    ctx.font = "600 15px " + MONO;
    try { ctx.letterSpacing = "1.8px"; } catch (err) {}
    for (var i = 0; i < caps.length; i++) {
      var cp = caps[i], y = cp.y - (mode === "overview" ? sy : 0), txt = CAP[cp.g] || String(cp.g).toUpperCase();
      ctx.fillStyle = "rgba(" + (CAPC[cp.g] || CAPC.idle) + "," + a.toFixed(3) + ")";
      ctx.fillText(txt, OVW.nameX, y);
      ctx.fillStyle = "rgba(" + LT.fa + "," + a.toFixed(3) + ")";
      ctx.fillText(String(cp.n), OVW.nameX + ctx.measureText(txt).width + 10, y);
    }
    try { ctx.letterSpacing = "0px"; } catch (err) {}
  }
  function fadeEdge(y0, y1, downward) {
    var gr = ctx.createLinearGradient(0, y0, 0, y1);
    gr.addColorStop(0, downward ? "rgba(0,0,0,0)" : "rgba(0,0,0,1)");
    gr.addColorStop(1, downward ? "rgba(0,0,0,1)" : "rgba(0,0,0,0)");
    ctx.globalCompositeOperation = "destination-out";
    ctx.globalAlpha = 1; ctx.fillStyle = gr; ctx.fillRect(0, y0, W, y1 - y0);
    ctx.globalCompositeOperation = "source-over";
  }
  function draw(t) {
    if (!ctx) return;
    var dt = lastT ? Math.min(120, t - lastT) : 16;
    lastT = t;
    var now = clock(), i, ovw = mode === "overview";
    // the band -> overview growth (and the fold back): one ease-out over 320 ms drives lane y, the lane span and the labels
    if (tr) {
      var p = Math.min(1, (t - tr.t0) / tr.dur), e = 1 - Math.pow(1 - p, 3);
      tr.e = e;
      lblA = tr.open ? tr.la0 + (1 - tr.la0) * e : tr.la0 * (1 - Math.min(1, p * 1.6));
      GE = { x0: tr.x0 + (layoutGeom.x0 - tr.x0) * e, x1: tr.x1 + (layoutGeom.x1 - tr.x1) * e, top: layoutGeom.top, bottom: layoutGeom.bottom, gap: layoutGeom.gap, names: layoutGeom.names, caps: layoutGeom.caps };
      if (p >= 1) { tr = null; GE = layoutGeom; for (var k in lanes) lanes[k].y0 = null; }
    } else { GE = layoutGeom; lblA = ovw ? 1 : 0; }
    var g = GE;
    ctx.setTransform(R, 0, 0, R, 0, 0);
    ctx.clearRect(0, 0, W, H);
    ctx.lineCap = "round"; ctx.lineJoin = "round";
    if (mode === "inline") {
      var fl = focusId && lanes[focusId];
      if (fl) drawLane(fl, t, now, dt);
      ctx.globalAlpha = 1;
      return;
    }
    var clip = ovw && !tr;
    if (clip) { ctx.save(); ctx.beginPath(); ctx.rect(0, layoutGeom.top - 2, W, layoutGeom.bottom - layoutGeom.top + 4); ctx.clip(); }
    drawCaps(ovw ? layoutGeom.caps : (tr && tr.caps0), lblA);
    for (i = 0; i < order.length; i++) {
      var l = lanes[order[i]];
      if (!l) continue;
      drawLane(l, t, now, dt);
      if (l.gone && l.a < .01) { delete lanes[l.id]; order.splice(i, 1); i--; relayout(); }
    }
    if (clip) {
      ctx.restore();
      if (syMax > 0 && sy < syMax - .5) fadeEdge(layoutGeom.bottom - 48, layoutGeom.bottom, true);
      if (sy > .5) fadeEdge(layoutGeom.top - 2, layoutGeom.top + 30, false);
    }
    // idle + terminals: one faint collapsed lane with a count
    var kk = 1 - Math.exp(-dt / 420);
    idle.y += (idle.yT - idle.y) * (1 - Math.exp(-dt / 260)); idle.a += (idle.aT - idle.a) * kk;
    if (idle.a > .01) {
      ctx.globalAlpha = idle.a * .14;
      ctx.strokeStyle = "rgb(139,133,126)"; ctx.lineWidth = .7;
      ctx.beginPath(); ctx.moveTo(g.x0, idle.y); ctx.lineTo(g.x1 - 52, idle.y); ctx.stroke();
      ctx.globalAlpha = idle.a * .6;
      ctx.fillStyle = LT.id;
      ctx.font = "500 15px " + MONO;
      ctx.textBaseline = "middle"; ctx.textAlign = "right";
      ctx.fillText(idle.txt || (idle.n + " idle"), g.x1, idle.y + .5);
      ctx.textAlign = "left";
    }
    if (lblA > .01 && (ovw || tr)) {
      var nv = 0;
      for (i = 0; i < order.length; i++) if (lanes[order[i]] && !lanes[order[i]].gone && lanes[order[i]].aT > 0) nv++;
      ctx.globalAlpha = .75 * lblA; ctx.fillStyle = LT.hd;
      ctx.font = "600 15px " + MONO;
      ctx.textBaseline = "middle"; ctx.textAlign = "left";
      // the header sits in the clock's row (y 20), clear of the LIST chip and the clock in the top-right corner; it names the time window
      var bh = window.BoardHome || {}, today = bh.win === "today";
      // a narrowed axis (the demo's 2 min) names its own span, so the header never contradicts the axis below it
      var win = SPAN !== 30 * 60000 ? "LAST " + Math.round(SPAN / 60000) + " MIN" : today ? "TODAY" : "LAST 3 H";
      // TEMPO: the corner chip of a green end sits on this row — the header steps aside while it is up
      if (!bh.endMark) ctx.fillText("AGENTS · " + win + (nv ? " · " + nv : ""), OVW.nameX, 20);
      if (nv) {
        ctx.globalAlpha = .55 * lblA; ctx.fillStyle = LT.fb;
        ctx.font = "500 15px " + MONO;
        ctx.fillText(spanLbl(), layoutGeom.x0, layoutGeom.bottom + 24);
        ctx.textAlign = "right"; ctx.fillText("NOW", layoutGeom.x1, layoutGeom.bottom + 24); ctx.textAlign = "left";
      } else if (ovw && !tr) {
        // the home screen with nobody inside the time window: a calm line centred where the lanes would be; when the list still holds
        // sessions (the board sets window.BoardHome.total), the line points there instead of "no agents"
        var cy = (layoutGeom.top + layoutGeom.bottom) / 2, hc = bh.total > 0 ? bh.total : 0;
        ctx.textAlign = "center";
        ctx.globalAlpha = lblA; ctx.fillStyle = LT.hd; ctx.font = "600 22px " + SANS;
        ctx.fillText(hc ? (today ? "Nothing today" : "Nothing in the last 3 h") : "No agents yet", W / 2, cy - 16);
        ctx.globalAlpha = .9 * lblA; ctx.fillStyle = LT.id; ctx.font = "500 17px " + MONO;
        ctx.fillText(hc ? "LIST › shows all " + hc + (hc === 1 ? " session" : " sessions") : "start Claude in Obsidian or with claude --bg", W / 2, cy + 16);
        ctx.textAlign = "left";
      }
    } else if (mode === "band" && !tr && !order.some(function (id) { var lb = lanes[id]; return lb && !lb.gone && lb.aT > 0; })) {
      // the band with nobody inside the time window: one quiet line instead of an empty strip
      var bb = window.BoardHome || {}, bbT = bb.win === "today";
      ctx.globalAlpha = .7; ctx.fillStyle = LT.id; ctx.font = "500 15px " + MONO; ctx.textBaseline = "middle"; ctx.textAlign = "center";
      ctx.fillText(bb.total > 0 ? (bbT ? "Nothing today" : "Nothing in the last 3 h") : "No agents yet", W / 2, BAND_H / 2);
      ctx.textAlign = "left";
    } else if (mode === "ambient") {
      ctx.globalAlpha = .55; ctx.fillStyle = LT.fb;
      ctx.font = "500 15px " + MONO;
      ctx.textBaseline = "middle";
      ctx.fillText(spanLbl(), g.x0, g.bottom + 24);
      ctx.textAlign = "right"; ctx.fillText("NOW", g.x1, g.bottom + 24); ctx.textAlign = "left";
    }
    ctx.globalAlpha = 1;
  }
  function loop(t) {
    if (!running) return;
    raf = requestAnimationFrame(loop);
    if (document.hidden) { lastT = 0; return; }
    var busy = !!tr;
    for (var i = 0; i < order.length && !busy; i++) { var l = lanes[order[i]]; if (l && (l.tone === "working" || Math.abs(l.y - l.yT) > .3 || Math.abs(l.a - l.aT) > .02)) busy = true; }
    if (flashId && t - flashAt < 1500) busy = true;
    // a narrowed axis (the demo) moves every bead a few px per second: keep the smooth frame rate
    if (SPAN < 10 * 60000) busy = true;
    if (t - lastDraw < (busy ? 33 : 100)) return;
    lastDraw = t;
    draw(t);
  }
  (window.BoardAnims = window.BoardAnims || {}).lanes = {
    name: "Lanes",
    mount: function (canvas) { cv = canvas; ctx = cv.getContext("2d"); },
    resize: function (cssW, cssH, ratio) {
      W = cssW; H = cssH; R = ratio;
      cv.width = Math.round(cssW * ratio); cv.height = Math.round(cssH * ratio);
      ctx = cv.getContext("2d");
      relayout();
      // a resize snaps lanes to their slots; a running growth keeps its own course
      if (!tr) { for (var k in lanes) if (lanes[k].placed) lanes[k].y = lanes[k].yT; if (idle.placed) idle.y = idle.yT; }
      lastT = 0;
      draw(performance.now());
    },
    update: update,
    setMode: function (m) {
      var nm = m === "ambient" || m === "inline" || m === "overview" ? m : "band";
      var morph = (nm === "overview" && mode === "band") || (nm === "band" && mode === "overview");
      if (morph) {
        // every lane starts from where it is on screen now; the span and the labels follow the same curve
        for (var k in lanes) { var l = lanes[k]; l.y0 = l.placed ? l.y - (mode === "overview" ? sy : 0) : null; }
        tr = { t0: performance.now(), dur: OVW.dur, e: 0, open: nm === "overview", x0: GE.x0, x1: GE.x1, la0: lblA, caps0: (layoutGeom.caps || []).map(function (c) { return { g: c.g, n: c.n, y: c.y - sy }; }) };
      } else { tr = null; for (var k2 in lanes) { lanes[k2].placed = false; lanes[k2].y0 = null; } idle.placed = false; }
      mode = nm;
      if (mode !== "inline") focusId = null;
      if (mode === "overview") { idle.aT = 0; sy = 0; }
      relayout();
      lastDraw = 0;
    },
    start: function () {
      if (!cv) return;
      ctx = cv.getContext("2d");
      running = true; lastT = 0; lastDraw = 0;
      cancelAnimationFrame(raf);
      draw(performance.now());
      raf = requestAnimationFrame(loop);
    },
    stop: function () { running = false; cancelAnimationFrame(raf); },
    draw: draw,
    /* board extensions (optional): which agent sits at (x, y) in canvas css px; flash one lane */
    hit: function (px, py) {
      if (mode === "inline") return null;
      var ovw = mode === "overview", off = ovw ? sy : 0;
      if (ovw && (py < layoutGeom.top || py > layoutGeom.bottom)) return null;
      var best = null, bd = Math.max(5, layoutGeom.gap * .5 + 1);
      for (var i = 0; i < order.length; i++) {
        var l = lanes[order[i]];
        if (!l || l.gone) continue;
        var d = Math.abs(py + off - l.y);
        if (d < bd) { bd = d; best = l.id; }
      }
      return best;
    },
    highlight: function (id) { flashId = id; flashAt = performance.now(); },
    // overview: touch scroll in canvas css px (positive = content moves up); answers whether anything moved
    scroll: function (dy) {
      if (mode !== "overview") return false;
      var p = sy;
      sy = Math.max(0, Math.min(syMax, sy + dy));
      lastDraw = 0;
      return Math.abs(sy - p) > .01;
    },
    /* board extension: the colour preset recolours the lanes (rgb arrays) */
    setTheme: function (cu, cu2, cream, lt) {
      var cr = cream.join(","), c2 = cu2.join(",");
      light = !!lt;   // the closure flag: BoardBrands.draw reads it for the Codex ink
      if (light) LT = { nm: "#4a4538", wk: "rgb(" + c2 + ")", id: "#6f6854", fa: "111,104,84", hd: "#4a4538", tint: "58,54,42", ne: "#a8700f", er: "#c8372b", fb: "#8b8472", hn: "158,104,10", he: "190,50,38", mid: "100,94,76" };
      else LT = { nm: "#b9b1a8", wk: "#ffd9bd", id: "#7c766f", fa: "70,66,61", hd: "#b9b1a8", tint: "185,177,168", ne: "#f3bb52", er: "#f26b5e", fb: "#46423d", hn: "243,187,82", he: "242,107,94", mid: "124,118,111" };
      COL.needs.line = cr; COL.needs.bead = cr; COL.done.line = cr; COL.done.bead = cr; COL.error.line = cr; COL.error.bead = cr;
      COL.working.line = c2; COL.working.bead = c2; COL.working.mark = cu.join(",");
      TC.cream = cr;
      CAPC.needs = light ? "168,112,15" : "201,155,72"; CAPC.done = light ? "47,125,67" : "106,164,117"; CAPC.idle = CAPC.terminal = light ? "111,104,84" : "124,118,111";
      CAPC.working = [cu[0] + (cu2[0] - cu[0]) * .3, cu[1] + (cu2[1] - cu[1]) * .3, cu[2] + (cu2[2] - cu[2]) * .3].map(function (v) { return Math.round(v * .86); }).join(",");
      lastDraw = 0;
    },
    /* board extension: the axis span in ms (null = the 30 minutes); the demo narrows it to 2 min and gives it back when it ends */
    setSpan: function (ms) { var v = ms > 0 ? +ms : 30 * 60000; if (v === SPAN) return; SPAN = v; lastDraw = 0; },
    setBig: function (on) { on = !!on; if (on === BIG) return; BIG = on; for (var k in lanes) lanes[k].lblFor = ""; relayout(); lastDraw = 0; },
    stats: function () { var b = 0, per = {}; for (var i = 0; i < order.length; i++) { var l = lanes[order[i]]; if (l) { b += l.beads.length; per[l.id] = l.beads.length; } } return { lanes: order.length, beads: b, per: per }; },
    // test hook: the overview as laid out (design px): pitch, captions, scroll, one entry per visible lane
    overview: function () {
      var out = [], i, l;
      for (i = 0; i < order.length; i++) { l = lanes[order[i]]; if (l && !l.gone) out.push({ id: l.id, group: l.group, tool: l.tool || "", text: l.lbl || l.name, suffix: stateWord(l) + " · " + fmtAge(l.ageMs), y: +(l.y - sy).toFixed(1), yT: l.yT, a: +l.a.toFixed(2) }); }
      return { mode: mode, span: SPAN, pitch: layoutGeom.gap, top: layoutGeom.top, bottom: layoutGeom.bottom, x0: layoutGeom.x0, nameFont: "600 22px " + SANS, suffixFont: "500 15px " + MONO, captions: (layoutGeom.caps || []).map(function (c) { return { g: c.g, n: c.n, y: +(c.y - sy).toFixed(1) }; }), scroll: +sy.toFixed(1), scrollMax: +syMax.toFixed(1), transition: !!tr, labelAlpha: +lblA.toFixed(2), lanes: out };
    }
  };
})();
</script>
<!-- ANIM:SLOT -->
<script>window.FLUX_BASE = "/assets/flux/";   /* Flux bundle served by the plugin; webpack reads its publicPath from this script src */</script>
<script id="amb-ribbons">
(function () {
  "use strict";
  var COPPER = [235, 103, 15], PEACH = [255, 157, 107], CREAM = [255, 232, 217], AMBER = [243, 187, 82];
  var RUST = [176, 98, 78], GREY = [150, 138, 126];
  var TAU = Math.PI * 2, MIN = 60000;
  var DONE_KEEP = 8 * MIN, STALE_NEEDS = 20 * MIN, SHEEN_GAP = 3500;
  var FONT = "400 13px \"JetBrains Mono\", ui-monospace, Menlo, monospace";

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { x = clamp((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
  function hashStr(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } h ^= h >>> 13; h = Math.imul(h, 1274126177); h ^= h >>> 16; return (h >>> 0) / 4294967296; }
  function mix(a, b, f) { return [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f]; }
  function rgba(c, a) { return "rgba(" + (c[0] | 0) + "," + (c[1] | 0) + "," + (c[2] | 0) + "," + clamp(a, 0, 1).toFixed(3) + ")"; }
  function parseColor(s, fb) {
    s = String(s || "").trim(); var m = /^#([0-9a-f]{6})$/i.exec(s);
    if (m) { var n = parseInt(m[1], 16); return [n >> 16 & 255, n >> 8 & 255, n & 255]; }
    m = /rgba?\(\s*(\d+)[ ,]+(\d+)[ ,]+(\d+)/.exec(s);
    return m ? [+m[1], +m[2], +m[3]] : fb;
  }
  function perfNow() { return window.performance ? performance.now() : Date.now(); }
  // a colour scaled so its brightest channel sits at v (0..1) of full scale: "25-45% brightness"
  function atV(c, v) { var mx = Math.max(c[0], c[1], c[2], 1), k = v * 255 / mx; return [c[0] * k, c[1] * k, c[2] * k]; }
  var NEEDS_C = mix(mix(COPPER, PEACH, 0.35), AMBER, 0.4), SHEEN_C = atV(PEACH, 0.6);

  function create() {
    var canvas = null, ctx = null, mode = "band", W = 720, H = 120, ratio = 1;
    var running = false, raf = 0, lastFrame = -1e9, lastT = -1;
    var lastNow = Date.now(), lastPerf = perfNow();
    var rows = {}, order = [], seq = 0, ownerIdle = null, quietF = 0, flashId = null;
    var G = null, bg = [20, 19, 18], fadeK = null;
    var XS = new Float32Array(200), CY = new Float32Array(200), A = new Float32Array(200), B = new Float32Array(200), NX = 0;
    var AGG = newRow({ id: "__agg", name: "" }, 0); AGG.isAgg = true; AGG.members = []; AGG.present = false;

    function newRow(a, now) {
      var h = hashStr(a.id), h2 = hashStr(a.id + "~"), h3 = hashStr(a.id + "#");
      return { id: a.id, name: "", label: null, labelFor: "", seq: seq++, h: h, h2: h2, h3: h3,
        st: "working", lastAt: -1, histMax: -1, doneAt: 0, born: now, present: true, hidden: false, placed: false,
        y: 0, ty: 0, la: 0, lx: 0, lxT: 0, lhome: -1, lhomeT: 0, lcf: 1, lhold: 0, lhi: 0, lq: null, lA: 0, ltw: 0, cyb: null, cyIs: 0, cyOk: false, boostAt: -1e9, vis: 0, tw: 1, spr: 1, lum: 0.3, c: COPPER.slice(), amb: 0, thin: 1, sag: 0, act: 0,
        drift: h * 400, ph: h2 * TAU, phC: h3 * TAU, brP: h * TAU, ambP: h2 * TAU,
        lam: 0, kt: 0, kc: 0, kap: 0.7 + 0.5 * h3, kx: 0, N: 0, sk: null, sheens: [], lastSheenAt: -1e12, isAgg: false, members: null };
    }

    // ---------- geometry per mode ----------
    function layout() {
      var g = { mode: mode };
      if (mode === "ambient") {
        g.top = 312; g.bottom = 640; g.gapMax = 130; g.maxRows = 7; g.jit = 0.16;   // the stack sits under the ambient clock: top row minus jitter, spread and wave stays below y 230
        g.labelW = 180; g.kx = 56; g.kxVar = 8; g.gather = 170; g.widen = 0.55;
        g.lHome0 = 92; g.lHomeSpan = 190;   // label home along the calm left stretch of its ribbon
        // v14: the saver's silk reads from across the desk: thicker, brighter threads, wider bundles, a deeper sway
        g.S = 26; g.N0 = 26; g.N1 = 36; g.lw = 1.15; g.alpha = 0.5; g.wave = 12; g.step = 10; g.lumK = 1.35; g.lumMax = 0.85;
        g.lamA = 430; g.lamB = 620; g.lamC = 900; g.sheenV = 34; g.sheenW = 150; g.sheenA = 0.5;
        g.fadeL = 90; g.fadeR = 200;
      } else if (mode === "inline") {
        g.top = H / 2; g.bottom = H / 2; g.gapMax = 0; g.maxRows = 1; g.jit = 0;
        g.kx = -10; g.kxVar = 0; g.gather = 0; g.widen = 0; g.S = Math.min(7, H * 0.2); g.N0 = 10; g.N1 = 12; g.lw = 0.6; g.alpha = 0.3; g.wave = 1.5; g.step = 8;
        g.lamA = 240; g.lamB = 340; g.lamC = 600; g.sheenV = 46; g.sheenW = 90; g.sheenA = 0.4;
        g.fadeL = 50; g.fadeR = 50;
      } else {
        g.top = 16; g.bottom = H - 16; g.gapMax = 18; g.maxRows = 7; g.jit = 0.1;
        g.kx = -10; g.kxVar = 0; g.gather = 0; g.widen = 0; g.S = 5.5; g.N0 = 11; g.N1 = 14; g.lw = 0.6; g.alpha = 0.3; g.wave = 1.6; g.step = 14;
        g.lamA = 280; g.lamB = 400; g.lamC = 760; g.sheenV = 46; g.sheenW = 110; g.sheenA = 0.42;
        g.fadeL = 90; g.fadeR = 90;
      }
      var x0 = mode === "ambient" ? g.kx - 2 : g.kx, n = Math.min(199, Math.ceil((W + 4 - x0) / g.step));
      for (var i = 0; i <= n; i++) XS[i] = x0 + (W + 4 - x0) * i / n;
      NX = n + 1;
      G = g;
      for (var k = 0; k < order.length; k++) prep(rows[order[k]]);
      prep(AGG);
      buildBg();
    }
    // strand constants of one bundle (thread count, twist helix, rim brightness, thinning rank)
    function prep(R) {
      if (!G) return;
      var g = G, N = R.isAgg ? Math.max(8, Math.round(g.N0 * 0.6)) : Math.round(g.N0 + (g.N1 - g.N0) * R.h);
      R.N = N; R.lam = g.lamA + (g.lamB - g.lamA) * R.h2; R.kt = TAU / R.lam; R.kc = TAU / (g.lamC * (0.8 + 0.4 * R.h3));
      R.kx = g.kx + (R.h3 - 0.5) * 2 * g.kxVar;
      var sk = { a: new Float32Array(N), b: new Float32Array(N), al: new Float32Array(N), rank: new Float32Array(N) };
      for (var k = 0; k < N; k++) {
        var u = N > 1 ? -1 + 2 * k / (N - 1) : 0, au = Math.abs(u);
        sk.a[k] = u * Math.cos(R.kap * u); sk.b[k] = u * Math.sin(R.kap * u);
        sk.al[k] = (0.5 + 0.5 * Math.pow(au, 1.6)) * (0.8 + 0.4 * hashStr(R.id + ":" + k));
        sk.rank[k] = hashStr(R.id + "/" + k);
      }
      R.sk = sk;
    }
    // v15: the background is the flat stage colour, nothing else — no haze, no noise, no background-coloured overlay at the ends: on the
    // module's compressed USB picture every full-stage gradient breaks into rings. The soft ends of the bundles are the threads' own
    // opacity (fadeStroke: a horizontal ramp on the thin strokes only), so the empty background stays one flat colour
    function buildBg() { fadeK = null; }
    // the ramp of the ends (x in css px, opacity): in from just left of the bundle start, out over the last fadeR px of the stage
    function fadeStops() {
      if (fadeK) return fadeK;
      var xa = Math.max(0, G.kx - 8), xb = Math.max(xa + 1, G.kx + G.fadeL), xc = Math.max(xb, W - G.fadeR), st = [], k, f;
      for (k = 0; k <= 8; k++) { f = k / 8; st.push([xa + (xb - xa) * f, f * f * (3 - 2 * f)]); }
      for (k = 0; k <= 8; k++) { f = k / 8; st.push([xc + (W - xc) * f, 1 - f * f * (3 - 2 * f)]); }
      return (fadeK = st);
    }
    function fadeStroke(c) {
      var st = fadeStops(), gr = ctx.createLinearGradient(0, 0, W, 0);
      for (var i = 0; i < st.length; i++) gr.addColorStop(clamp(st[i][0] / W, 0, 1), rgba(c, st[i][1]));
      return gr;
    }
    function edgeAt(R, x) { var g = G; return sstep(R.kx, R.kx + g.fadeL, x) * (1 - sstep(W - g.fadeR, W, x)); }

    // ---------- rows: priority, stacking, label rows ----------
    function prio(R) { return R.st === "needs" ? 0 : R.st === "working" ? 1 : R.st === "stuck" ? 2 : R.st === "stale" ? 3 : 4; }
    function arrange() {
      if (!G) return;
      var vis = [], i, R, g = G;
      for (i = 0; i < order.length; i++) { R = rows[order[i]]; if (R && R.present) vis.push(R); }
      vis.sort(function (a, b) { return prio(a) - prio(b) || a.seq - b.seq; });
      var shown = vis, agg = [];
      if (vis.length > g.maxRows) { shown = vis.slice(0, Math.max(0, g.maxRows - 1)); agg = vis.slice(Math.max(0, g.maxRows - 1)); if (mode === "inline") { shown = vis.slice(0, 1); agg = []; for (i = 1; i < vis.length; i++) vis[i].hidden = true; } }
      var n = shown.length + (agg.length ? 1 : 0), cy = (g.top + g.bottom) / 2, gap = n > 1 ? Math.min(g.gapMax, (g.bottom - g.top) / (n - 1)) : 0;
      var list = [];
      for (i = 0; i < shown.length; i++) {
        R = shown[i]; R.hidden = false;
        R.ty = cy + (i - (n - 1) / 2) * gap + (R.h2 - 0.5) * 2 * g.jit * gap;
        if (!R.placed) { R.y = R.ty; R.placed = true; }
        list.push(R);
      }
      for (i = 0; i < agg.length; i++) { agg[i].hidden = true; if (!agg[i].placed) { agg[i].placed = true; agg[i].y = cy + (n - 1) / 2 * gap; } }
      AGG.members = agg; AGG.present = agg.length > 0; AGG.hidden = false; AGG.name = "+" + agg.length + " more"; AGG.label = null;
      if (AGG.present) { AGG.ty = cy + (n - 1) / 2 * gap; if (!AGG.placed) { AGG.y = AGG.ty; AGG.placed = true; } list.push(AGG); }
      G.gapNow = gap || g.gapMax || 16;
      // label homes: each name rides its own ribbon at a spot along the calm left stretch; neighbours
      // (in y order) are staggered by >= 64 px so the names never line up into a column
      if (mode === "ambient") {
        list.sort(function (a, b) { return a.ty - b.ty; });
        var prevH = -1e9, span = g.lHomeSpan;
        for (i = 0; i < list.length; i++) {
          R = list[i]; if (R.isAgg) continue;
          var f = R.h3 * span;
          for (var tries = 0; tries < 4 && Math.abs(g.lHome0 + f - prevH) < 64; tries++) f = (f + 97) % span;
          R.lhomeT = g.lHome0 + f; prevH = R.lhomeT;
          R.lhome = R.lhomeT;   // ambient draws no labels (v11), so the home needs no easing — and busy() must never wait for it
        }
      }
    }

    // ---------- data ----------
    function event(R, now) {
      R.act = Math.min(1, R.act + 0.24);
      if (R.st !== "working") return;
      var s = R.sheens;
      if (now - R.lastSheenAt > SHEEN_GAP && s.length < 2) { s.push({ t: now, a: 1 }); R.lastSheenAt = now; }
      else if (s.length) s[s.length - 1].a = Math.min(1.35, s[s.length - 1].a + 0.12);
    }
    function update(list, now, extra) {
      if (!Array.isArray(list)) return;
      if (!Number.isFinite(now)) now = Date.now();
      lastNow = now; lastPerf = perfNow();
      if (extra && extra.owner && Number.isFinite(extra.owner.idleMs)) ownerIdle = extra.owner.idleMs;
      else if (extra && extra.owner === null) ownerIdle = null;
      var seen = {}, i, j, R;
      for (i = 0; i < list.length; i++) {
        var a = list[i];
        if (!a || a.empty || !a.id || a.kind === "terminal" || a.group === "terminal") continue;
        var age = Number(a.ageMs); if (!Number.isFinite(age) || age < 0) age = 0;
        var lastAt = now - age, g = a.group, dk = a.detail && a.detail.kind;
        R = rows[a.id];
        var st = g === "needs" ? (dk === "error" || dk === "stuck" ? "stuck" : "needs") : g === "working" ? "working" : g === "done" ? "done" : (g === "idle" && R && R.present ? "done" : null);
        if (!st) continue;
        if (st === "done") {
          var doneAt = R ? (R.st === "done" ? R.doneAt : now) : lastAt;
          if (now - doneAt > DONE_KEEP) continue;
        }
        // needs-input older than 20 min goes grey, unless the owner has been away from the Mac the whole time
        if (st === "needs" && !a.pendingCodexAction && age > STALE_NEEDS && !(ownerIdle !== null && ownerIdle >= age - MIN)) st = "stale";
        var fresh = !R;
        if (fresh) {
          R = newRow(a, now); rows[a.id] = R; order.push(a.id); prep(R);
          R.lastAt = lastAt; R.histMax = lastAt;
          if (Array.isArray(a.activity)) for (j = 0; j < a.activity.length; j++) { var t0 = Number(a.activity[j]); if (t0 > R.histMax) R.histMax = t0; if (now - t0 < 5 * MIN) R.act = Math.min(0.7, R.act + 0.05); }
          R.st = st;
        } else if (Array.isArray(a.activity)) {
          var mx = R.histMax, nNew = 0;
          for (j = 0; j < a.activity.length; j++) { var ts = Number(a.activity[j]); if (ts > R.histMax && ts <= now + 1000) { nNew++; if (ts > mx) mx = ts; } }
          R.histMax = mx; R.lastAt = Math.max(R.lastAt, lastAt);
          R.st = st;
          for (j = 0; j < Math.min(nNew, 4); j++) event(R, now);
        } else {
          R.st = st;
          if (lastAt > R.lastAt + 400) { event(R, now); R.lastAt = lastAt; }
        }
        if (st === "done" && !R.doneAt) R.doneAt = fresh ? lastAt : now;
        if (st !== "done") R.doneAt = 0;
        var nm = String(a.name || a.id).replace(/\s+/g, " ").trim(); if (nm !== R.name) { R.name = nm; R.label = null; }
        R.present = true; seen[a.id] = 1;
      }
      for (i = 0; i < order.length; i++) { R = rows[order[i]]; if (R && !seen[R.id]) R.present = false; }
      arrange();
    }

    function labelOf(R) {
      var key = R.name + "|" + mode;
      if (R.label !== null && R.labelFor === key) return R.label;
      var s = R.name;
      if (s.length > 24) { var cut = s.slice(0, 24), sp = cut.lastIndexOf(" "); s = (sp >= 12 ? cut.slice(0, sp) : cut.slice(0, 23)).replace(/[\s,.:;·-]+$/, "") + "…"; }
      if (ctx.measureText(s).width > G.labelW) { while (s.length > 2 && ctx.measureText(s + "…").width > G.labelW) s = s.slice(0, -1); s = s.replace(/\s+$/, "") + "…"; }
      R.label = s; R.labelFor = key; R.ltw = ctx.measureText(s).width; return s;
    }

    // ---------- one bundle ----------
    function drawRow(R, nowD, dt) {
      var g = G, st = R.st, tc, tl, ttw = 1, tspr = 1, tamb = 0, tthin = 1, tsag = 0, tauL = 3;
      if (R.isAgg) { tc = GREY; tl = 0.2; ttw = 0.3; tspr = 0.7; }
      else if (st === "working") {
        var stall = sstep(3 * MIN, 10 * MIN, nowD - R.lastAt);
        tc = mix(COPPER, PEACH, 0.2 + 0.5 * R.act);
        tl = 0.31 + 0.14 * R.act - 0.07 * stall; tl += (0.25 - tl) * quietF;
        ttw = 1 - 0.55 * stall;
      } else if (st === "needs") { tc = NEEDS_C; tl = 0.36; ttw = 0; tspr = 0.8; tamb = 1; }
      else if (st === "stale") { tc = GREY; tl = 0.2; ttw = 0; tspr = 0.45; }
      else if (st === "stuck") { tc = RUST; tl = 0.21; ttw = 0; tspr = 0.34; tsag = g.S * 0.22; }
      else {
        var sd = Math.max(0, nowD - R.doneAt), cool = sstep(0, 30000, sd), fade = sstep(30000, DONE_KEEP, sd);
        tc = mix(mix(COPPER, PEACH, 0.45), CREAM, cool); tl = 0.34 - 0.06 * cool - 0.16 * fade; tthin = 1 - (mode === "ambient" ? 0.45 : 0.7) * cool; ttw = 0.85 - 0.55 * cool; tspr = 1 - 0.25 * cool; tauL = 5;
      }
      var eC = 1 - Math.exp(-dt / tauL), eT = 1 - Math.exp(-dt / 4), eA = 1 - Math.exp(-dt / 2.5), eY = 1 - Math.exp(-dt / 2.2), eV = 1 - Math.exp(-dt / 2);
      R.c[0] += (tc[0] - R.c[0]) * eC; R.c[1] += (tc[1] - R.c[1]) * eC; R.c[2] += (tc[2] - R.c[2]) * eC;
      R.lum += (tl - R.lum) * eC; R.tw += (ttw - R.tw) * eT; R.spr += (tspr - R.spr) * eT; R.amb += (tamb - R.amb) * eA;
      R.thin += (tthin - R.thin) * (1 - Math.exp(-dt / 1.5)); R.sag += (tsag - R.sag) * eT;
      R.y += (R.ty - R.y) * eY;
      R.vis += ((R.present && !R.hidden ? 1 : 0) - R.vis) * eV;
      R.act *= Math.exp(-dt / 12);
      var calm = 1 - 0.72 * quietF;
      R.drift += 6 * (0.3 + 0.7 * R.tw) * calm * dt;      // the twist pattern glides ~6 px/s
      R.phC += dt * TAU / 52 * calm;                        // the whole bundle sways, 52 s
      R.brP += dt * TAU / 25 * calm;                        // spread breathes, 25 s
      R.ambP += dt * TAU / 20;                              // needs-you core, 20 s (nothing cycles faster)
      R.cyOk = false;
      if (R.vis < 0.004) return;
      var boost = boostOf(R);

      // centre line + twist (A: in-plane, B: out-of-plane) per x sample
      var kx = R.kx, tw = R.tw, flat = 0.62, i, k;
      var S = (mode === "ambient" ? clamp((G.gapNow || 90) * 0.42, 28, 54) : g.S) * R.spr * (1 + 0.12 * Math.sin(R.brP) * (0.35 + 0.65 * tw)), waveA = g.wave * (0.35 + 0.65 * tw);
      var is = 0; while (is < NX - 1 && XS[is + 1] <= kx) is++;
      var span = Math.max(1, W - kx), sag = R.sag;
      for (i = is; i < NX; i++) {
        var x = XS[i], gx = g.gather > 0 ? sstep(kx, kx + g.gather, x) : 1, ga = (0.18 + 0.82 * gx) * (1 + g.widen * (x - kx) / span);
        var th = (x - R.drift) * R.kt + R.ph, c = Math.cos(th), s = Math.sin(th), sx = S * ga;
        CY[i] = R.y + waveA * Math.sin(x * R.kc + R.phC) * gx + (sag ? sag * Math.sin(Math.PI * clamp((x - kx) / span, 0, 1)) : 0);
        A[i] = sx * (flat + (c - flat) * tw); B[i] = sx * s * tw;
      }
      // keep this bundle's centre line: its label rides on it
      if (mode === "ambient") {
        if (!R.cyb) R.cyb = new Float32Array(200);
        for (i = is; i < NX; i++) R.cyb[i] = CY[i];
        R.cyIs = is; R.cyOk = true;
      }
      var vis = R.vis, sk = R.sk, N = R.N, col = atV(R.c, Math.min(g.lumMax || 0.75, R.lum * (g.lumK || 1) * (1 + 0.6 * boost)));
      ctx.strokeStyle = fadeStroke(col);
      ctx.lineWidth = g.lw;
      var base = g.alpha * vis * (R.isAgg ? 0.8 : 1) * (1 + 1.4 * (1 - R.spr) * (1 - R.tw)) * (1 + 0.9 * boost), x0 = Math.max(XS[is], kx);
      for (k = 0; k < N; k++) {
        var al = base * sk.al[k];
        if (R.thin < 0.999) al *= clamp((R.thin - sk.rank[k]) * 10, 0, 1);
        if (al < 0.004) continue;
        var ka = sk.a[k], kb = sk.b[k];
        ctx.globalAlpha = al > 1 ? 1 : al;
        ctx.beginPath();
        ctx.moveTo(x0, CY[is] + ka * A[is] - kb * B[is]);
        for (i = is + 1; i < NX; i++) ctx.lineTo(XS[i], CY[i] + ka * A[i] - kb * B[i]);
        ctx.stroke();
      }
      ctx.globalAlpha = 1;

      // needs you: a faint warm core that breathes every 20 s
      if (R.amb > 0.01) {
        var br = (0.74 + 0.26 * Math.sin(R.ambP)) * R.amb * vis;
        ctx.strokeStyle = fadeStroke(AMBER);
        var widths = [S * 1.5, S * 0.55, 1.1], alphas = [0.03, 0.055, 0.2];
        for (var w = 0; w < 3; w++) {
          ctx.lineWidth = widths[w]; ctx.globalAlpha = alphas[w] * br;
          ctx.beginPath(); ctx.moveTo(x0, CY[is]); for (i = is + 1; i < NX; i++) ctx.lineTo(XS[i], CY[i]); ctx.stroke();
        }
        ctx.globalAlpha = 1;
      }

      // activity: a soft sheen glides along the silk (never more than 2, never closer than 3.5 s)
      var sh = R.sheens;
      for (var q = sh.length - 1; q >= 0; q--) {
        var sq = sh[q], age = nowD - sq.t, xs = kx - 40 + age / 1000 * g.sheenV;
        if (xs - g.sheenW > W || age < 0 && age < -5000) { sh.splice(q, 1); continue; }
        var sa = sq.a * sstep(0, 1800, age) * vis * g.sheenA * (1 - 0.5 * quietF) * edgeAt(R, xs);
        if (sa < 0.01) continue;
        // a bell of 5 overlapping solid segments (cheap) instead of a gradient shader
        ctx.strokeStyle = fadeStroke(SHEEN_C); ctx.lineWidth = g.lw * 1.1;
        for (var b5 = 1; b5 <= 5; b5++) {
          var hw = g.sheenW * b5 / 5, xa = xs - hw, xb = xs + hw, i0 = is, i1 = NX - 1;
          while (i0 < NX - 1 && XS[i0 + 1] < xa) i0++;
          while (i1 > i0 && XS[i1 - 1] > xb) i1--;
          if (i1 - i0 < 1) continue;
          ctx.globalAlpha = sa * 0.24;
          ctx.beginPath();
          for (k = 0; k < N; k += 2) {
            var ka2 = sk.a[k], kb2 = sk.b[k];
            ctx.moveTo(XS[i0], CY[i0] + ka2 * A[i0] - kb2 * B[i0]);
            for (i = i0 + 1; i <= i1; i++) ctx.lineTo(XS[i], CY[i] + ka2 * A[i] - kb2 * B[i]);
          }
          ctx.stroke();
        }
        ctx.globalAlpha = 1;
      }
    }

    // ---------- names ride their own ribbons: dormant since v11 (ambient draws no names, see draw) ----------
    // A name sits on the calm left stretch of its ribbon, rotated to the ribbon's chord under the text
    // (max 12 deg), led by a small state dot. Names are separated by the ribbons themselves, never by a
    // column. Placement runs in arrival order: an earlier name keeps its spot, a later one that would
    // touch it slides right along its own ribbon (x only) until clear, and glides back when the way is free.
    var LEAD = 10, HH = 10, PADX = 12, PADY = 6, MAXANG = 12 * Math.PI / 180;
    var tip = null, placed = [], aggBox = null, aggA = 0, aggTxt = "", QC = new Float64Array(10), hideEvents = 0;
    function boostOf(R) { var a = perfNow() - R.boostAt; return a < 0 || a > 2000 ? 0 : sstep(0, 150, a) * (1 - sstep(1400, 2000, a)); }
    function cyAt(R, x) {
      var f = (x - XS[0]) / (XS[1] - XS[0]), i = Math.floor(f);
      if (i < R.cyIs) { i = R.cyIs; f = i; }
      if (i > NX - 2) { i = NX - 2; f = i + 1; }
      return R.cyb[i] + (R.cyb[i + 1] - R.cyb[i]) * (f - i);
    }
    // oriented box of a name whose dot sits at x on its ribbon: out[0..7] corners, out[8] angle, out[9] anchor y
    function labelBox(R, x, out, padX, padY) {
      var tw = LEAD + R.ltw, y0 = cyAt(R, x), y1 = cyAt(R, x + tw), ang = clamp(Math.atan2(y1 - y0, tw), -MAXANG, MAXANG);
      var c = Math.cos(ang), s = Math.sin(ang), a0 = -7 - padX, a1 = tw + 3 + padX, hh = HH + padY;
      out[0] = x + c * a0 + s * hh; out[1] = y0 + s * a0 - c * hh;
      out[2] = x + c * a1 + s * hh; out[3] = y0 + s * a1 - c * hh;
      out[4] = x + c * a1 - s * hh; out[5] = y0 + s * a1 + c * hh;
      out[6] = x + c * a0 - s * hh; out[7] = y0 + s * a0 + c * hh;
      out[8] = ang; out[9] = y0;
      return out;
    }
    function sepAxis(P, Q, k) {
      var nx = P[2 * k + 1] - P[2 * k + 3], ny = P[2 * k + 2] - P[2 * k], pa = 1e9, pb = -1e9, qa = 1e9, qb = -1e9;
      for (var j = 0; j < 4; j++) {
        var p = P[2 * j] * nx + P[2 * j + 1] * ny, q = Q[2 * j] * nx + Q[2 * j + 1] * ny;
        if (p < pa) pa = p; if (p > pb) pb = p; if (q < qa) qa = q; if (q > qb) qb = q;
      }
      return pb < qa || qb < pa;
    }
    function quadsOverlap(P, Q) { return !(sepAxis(P, Q, 0) || sepAxis(P, Q, 1) || sepAxis(Q, P, 0) || sepAxis(Q, P, 1)); }
    function xMin(q) { return Math.min(q[0], q[2], q[4], q[6]); }
    function xMax(q) { return Math.max(q[0], q[2], q[4], q[6]); }
    // a spot is clear of every earlier name now AND on the way: two ribbons glide to their targets with
    // the same easing, so the gap between them moves monotonically; a sign change means they will cross
    function clearOf(R, q) {
      var x0 = xMin(q), x1 = xMax(q), yc = (q[1] + q[3] + q[5] + q[7]) / 4, dyR = R.ty - R.y;
      for (var j = 0; j < placed.length; j++) {
        var o = placed[j];
        if (quadsOverlap(q, o.q)) return false;
        if (x1 < o.x0 || x0 > o.x1) continue;
        var d0 = yc - o.yc, d1 = d0 + dyR - o.dy;
        if ((d0 > 0) !== (d1 > 0) || Math.abs(d1) < 2 * HH + PADY) return false;
      }
      return true;
    }
    function wrap(text, maxW) {
      var words = String(text).split(" "), lines = [], cur = "";
      for (var i = 0; i < words.length; i++) {
        var w = words[i], tryS = cur ? cur + " " + w : w;
        if (ctx.measureText(tryS).width <= maxW) { cur = tryS; continue; }
        if (cur) lines.push(cur);
        cur = w;
        while (ctx.measureText(cur).width > maxW && cur.length > 4) { var k = cur.length - 1; while (k > 4 && ctx.measureText(cur.slice(0, k)).width > maxW) k--; lines.push(cur.slice(0, k)); cur = cur.slice(k); }
      }
      if (cur) lines.push(cur);
      if (lines.length > 2) { var l2 = lines[1]; while (l2.length > 2 && ctx.measureText(l2 + "…").width > maxW) l2 = l2.slice(0, -1); lines = [lines[0], l2.replace(/\s+$/, "") + "…"]; }
      return lines;
    }
    function rrect(x, y, w, h, r) {
      ctx.beginPath(); ctx.moveTo(x + r, y); ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r);
      ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r); ctx.closePath();
    }
    function drawLabels(dt) {
      ctx.font = FONT; ctx.textAlign = "left"; ctx.textBaseline = "middle"; ctx.lineJoin = "round"; ctx.globalAlpha = 1;
      var list = [], i, j, R;
      for (i = 0; i < order.length; i++) list.push(rows[order[i]]);
      // names that stay go first (in arrival order); a name on its way out never pushes anyone aside
      list.sort(function (a, b) { return (b.present && !b.hidden ? 1 : 0) - (a.present && !a.hidden ? 1 : 0) || a.seq - b.seq; });
      placed.length = 0;
      var eH = 1 - Math.exp(-dt / 0.8), eHi = 1 - Math.exp(-dt / 1);
      for (i = 0; i < list.length; i++) {
        R = list[i];
        var want = R.present && !R.hidden, fresh = R.la <= 0;
        R.la = want ? Math.min(1, R.la + dt / 1.5) : Math.max(0, R.la - dt / 2);   // in over 1.5 s, out over 2 s
        if (R.la <= 0 || !R.cyOk) { if (R.la <= 0) { R.lx = R.lxT = 0; R.lcf = 1; } R.lA = 0; continue; }
        labelOf(R);
        if (R.lhome < 0) R.lhome = R.lhomeT;
        R.lhome += (R.lhomeT - R.lhome) * eH;
        R.lhi += ((R.st === "needs" ? 1 : R.st === "working" ? clamp(R.act * 2.5, 0, 1) : 0) - R.lhi) * eHi;
        var maxD = Math.max(0, W - 18 - (LEAD + R.ltw + 3) - R.lhome), tgt = -1;
        if (want) for (var d = 0; d <= maxD + 0.01; d += 8) { labelBox(R, R.lhome + d, QC, PADX, PADY); if (clearOf(R, QC)) { tgt = d; break; } }
        if (tgt < 0) tgt = R.lxT;   // nowhere clear: hold course, the overlap guard below hides it
        R.lxT = tgt;
        if (fresh) R.lx = tgt;   // a name that is not on screen yet starts at its clear spot
        R.lx += (tgt - R.lx) * (1 - Math.exp(-dt / (tgt > R.lx ? 0.22 : 0.6)));
        if (!R.lq) R.lq = new Float64Array(10);
        labelBox(R, R.lhome + R.lx, R.lq, 0, 0);
        var hit = false;
        for (j = 0; j < placed.length; j++) if (placed[j].a > 0.004 && quadsOverlap(R.lq, placed[j].q)) { hit = true; break; }
        // last resort: never draw two names over each other; a hidden name waits 0.6 s clear before it returns
        if (hit) { if (R.lcf > 0) hideEvents++; R.lcf = 0; R.lhold = perfNow() + 600; }
        else if (!(perfNow() < R.lhold)) R.lcf += (1 - R.lcf) * (1 - Math.exp(-dt / 0.4));
        var a = (0.4 + 0.2 * R.lhi + 0.25 * boostOf(R)) * sstep(0, 1, R.la) * R.lcf;
        R.lA = a;
        placed.push({ q: R.lq, x0: xMin(R.lq), x1: xMax(R.lq), yc: (R.lq[1] + R.lq[3] + R.lq[5] + R.lq[7]) / 4, dy: R.ty - R.y, a: sstep(0, 1, R.la) });
        if (a < 0.004) continue;
        ctx.save();
        ctx.translate(R.lhome + R.lx, R.lq[9]); ctx.rotate(R.lq[8]);
        var dc = R.st === "needs" ? AMBER : R.st === "working" ? COPPER : R.st === "stuck" ? RUST : R.st === "stale" ? GREY : null;
        if (dc) {
          ctx.fillStyle = rgba(bg, 0.85 * Math.min(1, a * 2.4)); ctx.beginPath(); ctx.arc(0, 0.5, 5.5, 0, TAU); ctx.fill();
          ctx.fillStyle = rgba(dc, 0.95 * Math.min(1, a * 1.9)); ctx.beginPath(); ctx.arc(0, 0.5, 2.6, 0, TAU); ctx.fill();
        }
        ctx.lineWidth = 6; ctx.strokeStyle = rgba(bg, 0.9 * Math.min(1, a * 2.4));
        ctx.strokeText(R.label, LEAD, 0.5);
        ctx.fillStyle = rgba(CREAM, a);
        ctx.fillText(R.label, LEAD, 0.5);
        ctx.restore();
      }
      // overflow: one quiet "+N" in the bottom-right corner
      var nAgg = AGG.present ? AGG.members.length : 0;
      aggA = nAgg ? Math.min(1, aggA + dt / 1.5) : Math.max(0, aggA - dt / 2);
      if (nAgg) aggTxt = "+" + nAgg;
      aggBox = null;
      if (aggA > 0.004 && aggTxt) {
        var ax = W - 20, ay = H - 20, atw = ctx.measureText(aggTxt).width;
        aggBox = { x0: ax - atw - 12, y0: ay - 16, x1: ax + 12, y1: ay + 16 };
        ctx.textAlign = "right";
        ctx.fillStyle = rgba(CREAM, (0.3 + 0.25 * boostOf(AGG)) * sstep(0, 1, aggA));
        ctx.fillText(aggTxt, ax, ay + 0.5);
        ctx.textAlign = "left";
      }
      // tap: the full name in a small tooltip near the touch point for 2 s
      if (tip) {
        var age = perfNow() - tip.at;
        if (age > 2000) tip = null;
        else {
          var ta = sstep(0, 150, age) * (1 - sstep(1500, 2000, age)), mw = 0;
          for (i = 0; i < tip.lines.length; i++) mw = Math.max(mw, ctx.measureText(tip.lines[i]).width);
          var bw = Math.ceil(mw) + 20, bh = tip.lines.length * 16 + 12;
          var bx = clamp(tip.x - bw / 2, 12, W - 12 - bw), by = tip.y - bh - 22;
          if (by < 8) by = tip.y + 22;
          if (by + bh > H - 8) by = H - 8 - bh;
          rrect(bx + 0.5, by + 0.5, bw, bh, 6);
          ctx.fillStyle = "rgba(32,30,27," + (0.94 * ta).toFixed(3) + ")"; ctx.fill();
          ctx.lineWidth = 1; ctx.strokeStyle = rgba(CREAM, 0.14 * ta); ctx.stroke();
          ctx.fillStyle = rgba(CREAM, 0.88 * ta);
          for (i = 0; i < tip.lines.length; i++) ctx.fillText(tip.lines[i], bx + 10, by + 14 + i * 16);
        }
      }
    }
    function inLabel(R, x, y, pad) {
      if (!R.lq || R.lA < 0.05) return false;
      var c = Math.cos(R.lq[8]), s = Math.sin(R.lq[8]), dx = x - (R.lhome + R.lx), dy = y - R.lq[9];
      var al = dx * c + dy * s, pp = -dx * s + dy * c;
      return al >= -7 - pad && al <= LEAD + R.ltw + 3 + pad && Math.abs(pp) <= HH + pad;
    }
    // tap: the ribbon brightens for 2 s; no tooltip (ambient shows no names)
    function tapFeedback(R) {
      if (mode !== "ambient" || !R) return;
      R.boostAt = perfNow();
    }

    function draw(t) {
      if (!ctx || !G) return;
      if (!Number.isFinite(t)) t = perfNow();
      var dt = lastT < 0 ? 0.033 : clamp((t - lastT) / 1000, 0, 0.1); lastT = t;
      var nowD = lastNow + clamp(t - lastPerf, 0, 60000), i, R;
      // all quiet: the summed activity of every bundle decides how awake the field is
      var e = 0; for (i = 0; i < order.length; i++) { R = rows[order[i]]; if (R.present && R.st === "working") e += R.act; }
      var tq = 1 - clamp(e / 0.5, 0, 1);
      quietF += (tq - quietF) * (1 - Math.exp(-dt / (tq > quietF ? 5 : 2)));
      ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over";
      ctx.fillStyle = rgba(bg, 1); ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.lineJoin = "round";
      var dead = null;
      for (i = 0; i < order.length; i++) {
        R = rows[order[i]];
        drawRow(R, nowD, dt);
        if (!R.present && R.vis < 0.004) (dead || (dead = [])).push(R.id);
      }
      if (AGG.present || AGG.vis > 0.004) drawRow(AGG, nowD, dt);
      if (dead) for (i = 0; i < dead.length; i++) { delete rows[dead[i]]; order.splice(order.indexOf(dead[i]), 1); }
      // ambient draws neither names nor the signet (v11): the stage carries the shared watermark and the big clock instead
    }

    function busy() {
      if (quietF < 0.9) return true;
      if (tip || (aggA > 0 && aggA < 1 && mode === "ambient")) return true;
      for (var i = 0; i < order.length; i++) { var R = rows[order[i]]; if (R.sheens.length || Math.abs(R.y - R.ty) > 0.3 || Math.abs(R.vis - (R.present && !R.hidden ? 1 : 0)) > 0.01 || R.amb > 0.01) return true;
        // the label state (la, lx, lhome, lcf) is asleep in ambient — drawLabels no longer runs — so only a tap boost keeps the field at 30 fps
        if (mode === "ambient" && boostOf(R) > 0) return true; }
      return false;
    }
    function loop(t) {
      if (!running) return;
      raf = requestAnimationFrame(loop);
      if (document.hidden) { lastT = -1; return; }
      if (t - lastFrame < (busy() ? 32 : 66)) return;   // 30 fps when something moves, 15 fps at rest
      lastFrame = t; draw(t);
    }
    function nearest(x, y) {
      if (!G) return null;
      var best = null, bd = Math.max(12, (G.gapNow || 16) * 0.5), i, R, list = order.map(function (id) { return rows[id]; });
      if (mode === "ambient") {
        // the "+N" corner resolves the aggregate, a name (box + 8 px) resolves its own ribbon
        if (aggBox && AGG.present && x >= aggBox.x0 && x <= aggBox.x1 && y >= aggBox.y0 && y <= aggBox.y1) return AGG;
        for (i = 0; i < list.length; i++) if (!list[i].hidden && inLabel(list[i], x, y, 8)) return list[i];
      }
      if (AGG.present) list.push(AGG);
      for (i = 0; i < list.length; i++) {
        R = list[i]; if (R.vis < 0.3 || R.hidden) continue;
        var d = Math.abs((R.cyOk && mode === "ambient" && x > R.kx ? cyAt(R, x) : R.y) - y);
        if (d < bd) { bd = d; best = R; }
      }
      return best;
    }

    var api = {
      name: "Desktop ribbons",
      mount: function (cv) { canvas = cv; ctx = canvas.getContext("2d"); bg = parseColor(getComputedStyle(canvas).getPropertyValue("--bg"), bg); if (G) buildBg(); },
      resize: function (cssW, cssH, r) {
        W = cssW || W; H = cssH || H; ratio = r || 1;
        if (canvas) { canvas.width = Math.max(1, Math.round(W * ratio)); canvas.height = Math.max(1, Math.round(H * ratio)); ctx = canvas.getContext("2d"); }
        layout(); arrange();
        for (var i = 0; i < order.length; i++) { var R = rows[order[i]]; R.y = R.ty; R.lhome = R.lhomeT; R.label = null; }
        AGG.y = AGG.ty;
        if (ctx) draw(perfNow());
      },
      update: update,
      start: function () { if (!canvas) return; ctx = canvas.getContext("2d"); lastT = -1; running = true; cancelAnimationFrame(raf); raf = requestAnimationFrame(loop); if (G) draw(perfNow()); },
      stop: function () { running = false; cancelAnimationFrame(raf); },
      draw: draw,
      setMode: function (m) {
        if (m !== "band" && m !== "ambient" && m !== "inline") return;
        if (m === mode && G) return;
        mode = m;
        tip = null;
        if (G) { layout(); arrange(); for (var i = 0; i < order.length; i++) { var R = rows[order[i]]; R.y = R.ty; R.lhome = R.lhomeT; R.lx = R.lxT = 0; R.label = null; } AGG.y = AGG.ty; }
      },
      // which agent is at (x, y) in canvas css px (the nearest ribbon); a tap in ambient brightens that ribbon for 2 s
      pick: function (x, y) {
        var R = nearest(x, y); if (!R) return null;
        tapFeedback(R);
        if (R.isAgg) return { id: null, name: R.name, ids: R.members.map(function (m) { return m.id; }) };
        return { id: R.id, name: R.name, state: R.st };
      },
      hit: function (x, y) { var R = nearest(x, y); if (R) tapFeedback(R); return R && !R.isAgg ? R.id : null; },
      // test hook: the name boxes as drawn (corners in canvas css px) + the "+N" corner
      labels: function () {
        var out = [];
        for (var i = 0; i < order.length; i++) { var R = rows[order[i]]; if (R.lq && R.lA > 0.004) out.push({ id: R.id, text: R.label, alpha: +R.lA.toFixed(3), angle: +(R.lq[8] * 180 / Math.PI).toFixed(2), x: +(R.lhome + R.lx).toFixed(1), slide: +R.lx.toFixed(1), q: Array.prototype.slice.call(R.lq, 0, 8).map(function (v) { return +v.toFixed(1); }) }); }
        return { labels: out, agg: aggBox ? { text: aggTxt, box: [aggBox.x0, aggBox.y0, aggBox.x1, aggBox.y1] } : null, hideEvents: hideEvents, signet: null };
      },
      highlight: function (id) { var R = rows[id]; if (!R) return; flashId = { id: id, at: perfNow() }; R.boostAt = perfNow(); R.sheens.push({ t: lastNow + clamp(perfNow() - lastPerf, 0, 60000), a: 0.8 }); },
      // the colour preset (rgb arrays): the silk, the needs-you mix, the sheen and the signet follow it; amber and rust stay
      setTheme: function (cu, cu2, cream) {
        COPPER = cu.slice(); PEACH = cu2.slice(); CREAM = cream.slice();
        NEEDS_C = mix(mix(COPPER, PEACH, 0.35), AMBER, 0.4); SHEEN_C = atV(PEACH, 0.6);
        if (G) buildBg();
      },
      create: create
    };
    return api;
  }

  (window.BoardAnims = window.BoardAnims || {}).ribbons = create();
})();
</script>
<script id="amb-labels">
/* Shared ambient name treatment: the one ribbons and wing draw, for every engine that names its agents.
   A name rides ON its own element (line, pool, band), rotated to the element's chord under the text (max 12 deg),
   led by a small state dot; dim cream over a dark halo; in over 1.5 s, out over 2 s. Placement runs in arrival
   order: an earlier name keeps its spot, a later one that would touch it slides along x on its own element until
   clear (never into a column); when nothing is clear it holds course and a last-resort guard hides it until the
   way is free. Homes come from stagger(): neighbours in y order sit >= 64 px apart in x. */
(function () {
  "use strict";
  var MAXANG = 12 * Math.PI / 180, TAU = Math.PI * 2;
  var CREAM = [255, 232, 217];
  var DOT = { needs: [243, 187, 82], working: [235, 103, 15], stuck: [176, 98, 78], stale: [150, 138, 126] };
  var FONT = "400 13px \"JetBrains Mono\", ui-monospace, Menlo, monospace";
  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { x = clamp((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
  function rgba(c, a) { return "rgba(" + (c[0] | 0) + "," + (c[1] | 0) + "," + (c[2] | 0) + "," + clamp(a, 0, 1).toFixed(3) + ")"; }
  function hash01(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } h ^= h >>> 13; h = Math.imul(h, 1274126177); h ^= h >>> 16; return (h >>> 0) / 4294967296; }
  function parseColor(s, fb) {
    if (Array.isArray(s)) return s;
    s = String(s || "").trim(); var m = /^#([0-9a-f]{6})$/i.exec(s);
    if (m) { var n = parseInt(m[1], 16); return [n >> 16 & 255, n >> 8 & 255, n & 255]; }
    m = /rgba?\(\s*(\d+)[ ,]+(\d+)[ ,]+(\d+)/.exec(s);
    return m ? [+m[1], +m[2], +m[3]] : fb;
  }
  function perfNow() { return window.performance ? performance.now() : Date.now(); }

  // list: [{ id, y }] -> { id: home x }; the y-order neighbour of a name never shares its x (>= gap apart)
  function stagger(list, lo, span, gap) {
    var arr = list.slice().sort(function (a, b) { return a.y - b.y; }), out = {}, prev = -1e9;
    gap = gap || 64; span = Math.max(1, span);
    for (var i = 0; i < arr.length; i++) {
      var f = hash01(arr[i].id + "@home") * span;
      for (var t = 0; t < 8 && Math.abs(lo + f - prev) < gap; t++) f = (f + 97) % span;
      out[arr[i].id] = lo + f; prev = lo + f;
    }
    return out;
  }

  function create(opt) {
    opt = opt || {};
    var font = opt.font || FONT, LEAD = 10, HH = 10, PADX = 12, PADY = 6, MAXC = opt.maxChars || 24, MAXW = opt.maxW || 200;
    // knockout: the name cuts a soft gap in a hairline it rides on (a halo alone lets the line show between words)
    var KNOCK = !!opt.knockout;
    var S = Object.create(null), seq = 0, placed = [], QC = new Float64Array(10), hideEvents = 0, ctx = null, bg = [20, 19, 18];

    function labelOf(s) {
      if (s.label !== null && s.labelFor === s.text) return;
      var t = String(s.text).replace(/\s+/g, " ").trim();
      if (t.length > MAXC) { var cut = t.slice(0, MAXC), sp = cut.lastIndexOf(" "); t = (sp >= 12 ? cut.slice(0, sp) : cut.slice(0, MAXC - 1)).replace(/[\s,.:;·-]+$/, "") + "…"; }
      if (ctx.measureText(t).width > MAXW) { while (t.length > 2 && ctx.measureText(t + "…").width > MAXW) t = t.slice(0, -1); t = t.replace(/\s+$/, "") + "…"; }
      s.label = t; s.labelFor = s.text; s.ltw = ctx.measureText(t).width;
    }
    // oriented box of a name whose dot sits at x on its element: out[0..7] corners, out[8] angle, out[9] anchor y
    function box(s, x, out, padX, padY) {
      var tw = LEAD + s.ltw, y0 = s.yAt(x), y1 = s.yAt(x + tw), ang = clamp(Math.atan2(y1 - y0, tw), -MAXANG, MAXANG);
      var c = Math.cos(ang), sn = Math.sin(ang), a0 = -7 - padX, a1 = tw + 3 + padX, hh = HH + padY;
      out[0] = x + c * a0 + sn * hh; out[1] = y0 + sn * a0 - c * hh;
      out[2] = x + c * a1 + sn * hh; out[3] = y0 + sn * a1 - c * hh;
      out[4] = x + c * a1 - sn * hh; out[5] = y0 + sn * a1 + c * hh;
      out[6] = x + c * a0 - sn * hh; out[7] = y0 + sn * a0 + c * hh;
      out[8] = ang; out[9] = y0;
      return out;
    }
    function sepAxis(P, Q, k) {
      var nx = P[2 * k + 1] - P[2 * k + 3], ny = P[2 * k + 2] - P[2 * k], pa = 1e9, pb = -1e9, qa = 1e9, qb = -1e9;
      for (var j = 0; j < 4; j++) {
        var p = P[2 * j] * nx + P[2 * j + 1] * ny, q = Q[2 * j] * nx + Q[2 * j + 1] * ny;
        if (p < pa) pa = p; if (p > pb) pb = p; if (q < qa) qa = q; if (q > qb) qb = q;
      }
      return pb < qa || qb < pa;
    }
    function quadsOverlap(P, Q) { return !(sepAxis(P, Q, 0) || sepAxis(P, Q, 1) || sepAxis(Q, P, 0) || sepAxis(Q, P, 1)); }
    function xMin(q) { return Math.min(q[0], q[2], q[4], q[6]); }
    function xMax(q) { return Math.max(q[0], q[2], q[4], q[6]); }
    // clear of every earlier name now AND on the way: two elements easing to their targets move monotonically,
    // so a sign change of the gap between them means they will cross
    function clearOf(s, q) {
      var x0 = xMin(q), x1 = xMax(q), yc = (q[1] + q[3] + q[5] + q[7]) / 4;
      for (var j = 0; j < placed.length; j++) {
        var o = placed[j];
        if (quadsOverlap(q, o.q)) return false;
        if (x1 < o.x0 || x0 > o.x1) continue;
        var d0 = yc - o.yc, d1 = d0 + s.dy - o.dy;
        if ((d0 > 0) !== (d1 > 0) || Math.abs(d1) < 2 * HH + PADY) return false;
      }
      return true;
    }

    // items: [{ id, text, want, yAt(x), home | homeC, xLo (dot min), xHi (text end max), dotHi? (dot max), st,
    //          lift (0..1), alpha (0..1), boost (0..1), dy (how far the element still has to travel in y) }]
    function frame(c, items, dt, o) {
      ctx = c; o = o || {};
      if (o.bg) bg = parseColor(o.bg, bg);
      if (!(dt >= 0)) dt = 0.033;
      dt = Math.min(dt, 0.25);
      var i, j, s, it, id, now = perfNow();
      ctx.save();
      ctx.font = font; ctx.textAlign = "left"; ctx.textBaseline = "middle"; ctx.lineJoin = "round";
      ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over"; ctx.shadowBlur = 0; ctx.shadowColor = "rgba(0,0,0,0)";
      for (id in S) S[id].want = false;
      for (i = 0; i < items.length; i++) {
        it = items[i]; if (!it || !it.id || !it.text || typeof it.yAt !== "function") continue;
        s = S[it.id] || (S[it.id] = { id: it.id, seq: seq++, la: 0, x: null, xT: null, hx: null, lcf: 1, lhold: 0, lq: null, lA: 0, label: null, labelFor: "", ltw: 0, lift: 0 });
        s.want = it.want !== false; s.text = it.text; s.yAt = it.yAt; s.xLo = it.xLo; s.xHi = it.xHi; s.dotHi = it.dotHi == null ? null : it.dotHi;
        s.home = it.home; s.homeC = it.homeC; s.st = it.st || null; s.liftT = it.lift || 0;
        s.mul = it.alpha == null ? 1 : clamp(it.alpha, 0, 1); s.boost = it.boost || 0; s.dy = it.dy || 0;
      }
      var list = [];
      for (id in S) list.push(S[id]);
      // names that stay go first (in arrival order); a name on its way out never pushes anyone aside
      list.sort(function (a, b) { return (b.want ? 1 : 0) - (a.want ? 1 : 0) || a.seq - b.seq; });
      placed.length = 0;
      var obs = o.obstacles || [];
      for (i = 0; i < obs.length; i++) { var r = obs[i], q = [r[0], r[1], r[2], r[1], r[2], r[3], r[0], r[3]]; placed.push({ q: q, x0: r[0], x1: r[2], yc: (r[1] + r[3]) / 2, dy: 0, a: 1 }); }
      var eH = 1 - Math.exp(-dt / 0.8), eL = 1 - Math.exp(-dt / 1), eX = 1 - Math.exp(-dt / 0.35);
      for (i = 0; i < list.length; i++) {
        s = list[i];
        var fresh = s.la <= 0;
        s.la = s.want ? Math.min(1, s.la + dt / 1.5) : Math.max(0, s.la - dt / 2);
        if (s.la <= 0) { s.lA = 0; if (!s.want) delete S[s.id]; else { s.x = s.xT = s.hx = null; s.lcf = 1; } continue; }
        labelOf(s);
        var tw = LEAD + s.ltw + 3, lo = s.xLo, hiX = s.xHi - tw;
        if (s.dotHi !== null) hiX = Math.min(hiX, s.dotHi);
        if (hiX < lo) lo = hiX = Math.max(8, Math.min(lo, s.xHi - tw));   // element shorter than its name: keep the name on screen
        var homeT = clamp(s.homeC != null ? s.homeC - tw / 2 : s.home, lo, hiX);
        if (fresh || s.hx === null) s.hx = homeT; else s.hx += (homeT - s.hx) * eH;
        s.lift += (s.liftT - s.lift) * eL;
        var tgt = null;
        if (s.want) {
          for (var k = 0; k <= 120; k++) {
            var m = Math.ceil(k / 2) * 8, x = s.hx + (k & 1 ? m : -m);
            if (s.hx + m > hiX + 0.01 && s.hx - m < lo - 0.01) break;
            if (x < lo - 0.01 || x > hiX + 0.01) continue;
            box(s, x, QC, PADX, PADY);
            if (clearOf(s, QC)) { tgt = x; break; }
          }
        }
        if (tgt === null) tgt = s.xT === null ? s.hx : s.xT;   // nowhere clear: hold course, the guard below hides it
        s.xT = tgt;
        if (fresh || s.x === null) s.x = tgt;   // a name not on screen yet starts at its clear spot
        s.x += (tgt - s.x) * eX;
        if (!s.lq) s.lq = new Float64Array(10);
        box(s, s.x, s.lq, 0, 0);
        var hit = false;
        for (j = 0; j < placed.length; j++) if (placed[j].a > 0.004 && quadsOverlap(s.lq, placed[j].q)) { hit = true; break; }
        // last resort: never draw two names over each other; a hidden name waits 0.6 s clear before it returns
        if (hit) { if (s.lcf > 0) hideEvents++; s.lcf = 0; s.lhold = now + 600; }
        else if (!(now < s.lhold)) s.lcf += (1 - s.lcf) * (1 - Math.exp(-dt / 0.4));
        var a = (0.4 + 0.2 * s.lift + 0.25 * s.boost) * sstep(0, 1, s.la) * s.lcf * s.mul;
        s.lA = a;
        placed.push({ q: s.lq, x0: xMin(s.lq), x1: xMax(s.lq), yc: (s.lq[1] + s.lq[3] + s.lq[5] + s.lq[7]) / 4, dy: s.dy, a: sstep(0, 1, s.la) * (s.mul > 0.02 ? 1 : 0) });
        if (a < 0.004) continue;
        ctx.save();
        ctx.translate(s.x, s.lq[9]); ctx.rotate(s.lq[8]);
        if (KNOCK) {
          var kx0 = -8, kx1 = LEAD + s.ltw + 5, kr = HH - 2;
          ctx.fillStyle = rgba(bg, 0.85 * sstep(0, 1, s.la) * s.lcf * Math.min(1, s.mul * 3));
          ctx.beginPath(); ctx.moveTo(kx0 + kr, -kr); ctx.lineTo(kx1 - kr, -kr); ctx.arc(kx1 - kr, 0, kr, -Math.PI / 2, Math.PI / 2); ctx.lineTo(kx0 + kr, kr); ctx.arc(kx0 + kr, 0, kr, Math.PI / 2, Math.PI * 1.5); ctx.closePath(); ctx.fill();
        }
        var dc = DOT[s.st];
        if (dc) {
          ctx.fillStyle = rgba(bg, 0.85 * Math.min(1, a * 2.4)); ctx.beginPath(); ctx.arc(0, 0.5, 5.5, 0, TAU); ctx.fill();
          ctx.fillStyle = rgba(dc, 0.95 * Math.min(1, a * 1.9)); ctx.beginPath(); ctx.arc(0, 0.5, 2.6, 0, TAU); ctx.fill();
        }
        ctx.lineWidth = 6; ctx.strokeStyle = rgba(bg, 0.9 * Math.min(1, a * 2.4));
        ctx.strokeText(s.label, LEAD, 0.5);
        ctx.fillStyle = rgba(CREAM, a);
        ctx.fillText(s.label, LEAD, 0.5);
        ctx.restore();
      }
      ctx.restore();
    }
    function inBox(s, x, y, pad) {
      if (!s.lq || s.lA < 0.05) return false;
      var c = Math.cos(s.lq[8]), sn = Math.sin(s.lq[8]), dx = x - s.x, dy = y - s.lq[9];
      var al = dx * c + dy * sn, pp = -dx * sn + dy * c;
      return al >= -7 - pad && al <= LEAD + s.ltw + 3 + pad && Math.abs(pp) <= HH + pad;
    }
    return {
      frame: frame,
      // the name under (x, y) (box + pad), or null
      hit: function (x, y, pad) { for (var id in S) if (S[id].want && inBox(S[id], x, y, pad == null ? 8 : pad)) return id; return null; },
      // test hook: the name boxes as drawn (corners in canvas css px)
      boxes: function () {
        var out = [];
        for (var id in S) { var s = S[id]; if (s.lq && s.lA > 0.004) out.push({ id: id, text: s.label, alpha: +s.lA.toFixed(3), angle: +(s.lq[8] * 180 / Math.PI).toFixed(2), x: +s.x.toFixed(1), q: Array.prototype.slice.call(s.lq, 0, 8).map(function (v) { return +v.toFixed(1); }) }); }
        return { labels: out, hideEvents: hideEvents };
      },
      busy: function () { for (var id in S) { var s = S[id]; if ((s.la > 0 && s.la < 1) || (s.x !== null && Math.abs(s.x - s.xT) > 0.5) || (s.lcf > 0 && s.lcf < 0.99)) return true; } return false; },
      reset: function () { S = Object.create(null); }
    };
  }
  // the colour preset: names in the theme's cream, the working dot in its accent
  function setTheme(cu, cu2, cream) { CREAM = cream.slice(); DOT.working = cu.slice(); }
  window.AmbLabels = { create: create, stagger: stagger, FONT: FONT, setTheme: setTheme };
})();
</script>
<script id="amb-staff">
(function () {
  "use strict";
  var REG = (window.BoardAnims = window.BoardAnims || {});
  var SIG_D = "M21.77,12.02c-.53-.83-1.09-1.6-1.68-2.33-.01-.02-.03-.03-.04-.05C15.85,4.37,10.21,1.34,4.3.38c-.4-.07-.8-.13-1.2-.18-.08,0-.15-.02-.23-.03C2.27.11,1.67.06,1.07.03.81.02.55,0,.3,0c-.1,0-.2,0-.3,0v1.03c1.07.02,2.15.1,3.23.27.26.05.51.1.77.16,2.87.83,5.58,2.49,7.8,5.1,2.46,2.92,3.66,6.32,3.82,9.69-2.49-2.67-5.69-4.76-9.42-5.92-2.07-.64-4.15-.95-6.19-.99v.96c1.93.08,3.9.42,5.87,1.07,4.02,1.33,7.33,3.86,9.71,7.03-.17,2.02-.69,3.99-1.54,5.81-3.04-4.28-8-7.26-14.03-7.3v1c5.9.18,10.57,3.4,13.22,7.83-2.65,4.43-7.31,7.65-13.22,7.83v1c6.04-.03,10.99-3.02,14.03-7.3.85,1.82,1.38,3.79,1.54,5.81-2.38,3.17-5.69,5.7-9.71,7.03-1.97.65-3.94.99-5.87,1.07v.96c2.04-.04,4.12-.34,6.19-.99,3.74-1.16,6.94-3.25,9.42-5.92-.16,3.37-1.36,6.77-3.82,9.69-2.22,2.62-4.93,4.28-7.8,5.1-.26.06-.51.11-.77.16-1.08.17-2.16.25-3.23.27v1.03c.1,0,.2,0,.3,0,.26,0,.52-.02.77-.03.6-.03,1.2-.07,1.8-.14.08,0,.15-.02.23-.03.4-.05.8-.1,1.2-.17,5.9-.96,11.55-3.99,15.75-9.25.01-.02.03-.03.04-.05.59-.74,1.15-1.51,1.68-2.33,2.76-4.19,4.02-8.97,3.98-13.73.04-4.76-1.23-9.54-3.98-13.73ZM13.74,6.82c.86.86,1.68,1.8,2.43,2.85,2.78,3.91,3.83,8.39,3.48,12.73-.63-1.46-1.43-2.85-2.37-4.14.26-3.88-.8-7.92-3.53-11.44ZM15.02,25.75c.92-1.62,1.58-3.39,1.95-5.22.94,1.64,1.66,3.4,2.12,5.22-.46,1.83-1.18,3.58-2.12,5.22-.37-1.83-1.03-3.6-1.95-5.22ZM13.74,44.67c2.74-3.52,3.8-7.55,3.53-11.44.95-1.29,1.74-2.68,2.37-4.14.35,4.33-.7,8.82-3.48,12.73-.75,1.05-1.57,1.99-2.43,2.85ZM16.4,43.71c.3-.35.6-.7.88-1.08,3.96-5.23,4.88-11.34,3.5-16.89,1.38-5.55.46-11.67-3.5-16.89-.28-.37-.58-.73-.88-1.08,4.87,4.63,7.55,11.29,7.64,17.97-.09,6.68-2.77,13.33-7.64,17.97Z";
  var SIG_W = 25.75, SIG_H = 51.49;
  var TAU = Math.PI * 2;
  var SPAN = 30 * 60000;
  var MAXL = 12, MINL = 5;
  var STALE_MS = 20 * 60000, AWAY_MS = 5 * 60000;
  var RISE = 5000, HOLD = 3000, FADE = 30000, DONE_ALL = RISE + HOLD + FADE;
  var NEEDS_MS = 24000, PULSE_MS = 5200, CLUSTER_MS = 25000;
  var CREAM = [255, 232, 217], CU = [235, 103, 15], AMBER = [243, 187, 82], GREY = [139, 133, 126], WARMLINE = [214, 150, 112];
  var BASE = { working: 0.18, needs: 0.2, stale: 0.12, stuck: 0.1, idle: 0.11, done: 0.18 };
  var PRIO = { needs: 0, stuck: 1, stale: 1, working: 2, done: 3, idle: 4 };

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { x = clamp((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
  function hashStr(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } h ^= h >>> 13; h = Math.imul(h, 1274126177); h ^= h >>> 16; return h >>> 0; }
  function h01(h, salt) { var n = Math.imul((h ^ Math.imul(salt, 668265263)) | 0, 374761393); n = Math.imul(n ^ (n >>> 13), 1274126177); n ^= n >>> 16; return (n >>> 0) / 4294967296; }
  function rgba(c, a) { return "rgba(" + c[0] + "," + c[1] + "," + c[2] + "," + a + ")"; }
  function mix(a, b, k) { return [Math.round(a[0] + (b[0] - a[0]) * k), Math.round(a[1] + (b[1] - a[1]) * k), Math.round(a[2] + (b[2] - a[2]) * k)]; }
  function ease(cur, target, dt, tau) { return cur + (target - cur) * (1 - Math.exp(-dt / tau)); }
  function cleanName(s) {
    s = String(s == null ? "" : s).replace(/\s+/g, " ").trim();
    if (s.length > 24) s = s.slice(0, 23).replace(/\s+$/, "") + "…";
    return s;
  }
  function classify(a, owner) {
    var k = a.detail && a.detail.kind;
    if (k === "stuck" || k === "error") return "stuck";
    if (a.group === "needs") {
      var away = owner && isFinite(owner.idleMs) && owner.idleMs >= AWAY_MS;
      return (!a.pendingCodexAction && a.ageMs > STALE_MS && !away) ? "stale" : "needs";
    }
    if (a.group === "working") return "working";
    if (a.group === "done") return "done";
    return "idle";
  }

  function create() {
    var canvas = null, ctx = null, mode = "band", W = 720, H = 120, ratio = 1, bg = "#1b1a18";
    var lines = Object.create(null), empties = Object.create(null), dissolved = Object.create(null);
    var offEpoch = Date.now() - performance.now(), more = 0, owner = null;
    var lastT = -1, clock = 0, running = false, raf = 0, lastFrame = -1e9, busy = 0;
    var G = null, spr = null, sigPath = null, grads = null, layoutDirty = true;
    var NSEG = 40, px = new Float32Array(NSEG + 1), py = new Float32Array(NSEG + 1);
    var LBL = window.AmbLabels ? window.AmbLabels.create({ knockout: true }) : null, lastDt = 16;

    /* ---------- geometry per mode ---------- */
    function geometry() {
      var g;
      if (mode === "ambient") {
        var u = Math.min(W, H) / 720;
        // the stave sits under the ambient clock (cy at 60% of the stage); v11: no names and no clef (signet) — the stage carries the shared watermark and the clock
        g = { u: u, x0: 30 * u, x1: 604 * u, xEnd: W - 30 * u, cy: H * 0.6, spMax: 56 * u, span: 540 * u,
          amp: 2 * u, lw: 1, noteR0: 4 * u, noteRk: 2 * u, needsR: 6 * u, glowR: 34 * u, fadeL: 110 * u, labels: false, clef: false, fs: Math.round(12 * u) };
      } else if (mode === "inline") {
        var ui = H / 36;
        g = { u: ui, x0: 6 * ui, x1: W - 22 * ui, xEnd: W - 8 * ui, cy: H / 2, spMax: 0, span: 0,
          amp: 1 * ui, lw: 1, noteR0: 2.6 * ui, noteRk: 1 * ui, needsR: 4 * ui, glowR: 14 * ui, fadeL: 40 * ui, labels: false, clef: false, fs: 0 };
      } else {
        var ub = H / 120;
        g = { u: ub, x0: 18 * ub, x1: W - 34 * ub, xEnd: W - 14 * ub, cy: H / 2, spMax: 15 * ub, span: 84 * ub,
          amp: 1 * ub, lw: 1, noteR0: 2.4 * ub, noteRk: 1.2 * ub, needsR: 3.6 * ub, glowR: 16 * ub, fadeL: 70 * ub, labels: false, clef: false, fs: 0 };
      }
      g.k = TAU / (W * 1.35);
      g.pxPerMs = (g.x1 - g.x0) / SPAN;
      return g;
    }
    function sprite(c, hard) {
      var s = 64, cv = document.createElement("canvas"); cv.width = s; cv.height = s;
      var x = cv.getContext("2d"), gr = x.createRadialGradient(s / 2, s / 2, 0, s / 2, s / 2, s / 2);
      if (hard) {
        gr.addColorStop(0, rgba(c, 1)); gr.addColorStop(0.42, rgba(c, 0.92)); gr.addColorStop(0.7, rgba(c, 0.4)); gr.addColorStop(1, rgba(c, 0));
      } else {
        gr.addColorStop(0, rgba(c, 1)); gr.addColorStop(0.25, rgba(c, 0.55)); gr.addColorStop(0.6, rgba(c, 0.14)); gr.addColorStop(1, rgba(c, 0));
      }
      x.fillStyle = gr; x.fillRect(0, 0, s, s);
      return cv;
    }
    function rebuild() {
      G = geometry();
      if (!spr) spr = { cu: sprite(CU, true), amber: sprite(AMBER, true), grey: sprite(GREY, true), cuGlow: sprite(CU, false), amberGlow: sprite(AMBER, false) };
      if (!sigPath) sigPath = new Path2D(SIG_D);
      // the background is the flat stage colour, filled per frame (v15: no warm wash, no vignette — on the module's compressed USB
      // picture any full-stage gradient breaks into rings)
      // line gradients: fade in from the left (the past), fade out past the now edge
      var x0 = G.x0, x1 = G.x1, xe = G.xEnd, f0 = (G.fadeL) / (xe - x0), fn = (x1 - x0) / (xe - x0);
      function lineGrad(cA, cB) {
        var g = ctx.createLinearGradient(x0, 0, xe, 0);
        g.addColorStop(0, rgba(cA, 0)); g.addColorStop(f0, rgba(cA, 1));
        g.addColorStop(Math.max(f0 + 0.01, fn - 0.18), rgba(cA, 1));
        g.addColorStop(fn, rgba(cB, 1)); g.addColorStop(1, rgba(cB, 0));
        return g;
      }
      if (ctx) {
        grads = { cream: lineGrad(CREAM, CREAM), warm: lineGrad(WARMLINE, WARMLINE), needs: lineGrad(CREAM, AMBER) };
      }
      layoutDirty = true;
      for (var id in lines) lines[id].placed = false;
      for (var e in empties) empties[e].placed = false;
    }

    /* ---------- lines ---------- */
    function newLine(id) {
      var h = hashStr(id);
      return lines[id] = { id: id, h: h, name: "", label: "", cls: "working", alpha: 0, y: 0, yT: 0, placed: false, gone: false,
        amp: 0, warm: 0, stale: 0, stuck: 0, period: 26000 + 8000 * h01(h, 1), phase: h01(h, 2) * TAU, phase2: h01(h, 3) * TAU,
        phase3: h01(h, 4) * TAU, seed: h01(h, 5) * NEEDS_MS, ev: [], lastEv: -Infinity, doneAt: -1 };
    }
    function pushEv(L, t, now) {
      if (!isFinite(t) || t <= now - SPAN || t <= L.lastEv) return;
      L.ev.push(t); L.lastEv = t;
      if (L.ev.length > 400) L.ev.splice(0, L.ev.length - 400);
    }
    function update(agents, now, extra) {
      agents = Array.isArray(agents) ? agents : [];
      if (!isFinite(now)) now = Date.now();
      offEpoch = now - performance.now();
      owner = extra && extra.owner ? extra.owner : null;
      var perf = performance.now(), cand = [], i, a, c, L, id;
      for (i = 0; i < agents.length; i++) {
        a = agents[i];
        if (!a || !a.id || a.empty || a.group === "terminal" || a.kind === "terminal") continue;
        c = classify(a, owner);
        if (c !== "done") delete dissolved[a.id];
        if (c === "done") {
          if (dissolved[a.id]) continue;
          L = lines[a.id];
          if (!L && !(a.ageMs < DONE_ALL)) continue;
          if (L && L.cls === "done" && L.doneAt >= 0 && perf - L.doneAt > DONE_ALL) continue;
        }
        if (c === "idle" && !(a.ageMs < SPAN) && !lines[a.id]) continue;
        cand.push({ a: a, c: c });
      }
      cand.sort(function (x, y) { return PRIO[x.c] - PRIO[y.c] || (x.a.id < y.a.id ? -1 : 1); });
      var cap = mode === "inline" ? 1 : MAXL;
      more = Math.max(0, cand.length - cap);
      var keep = Object.create(null);
      for (i = 0; i < cand.length && i < cap; i++) {
        a = cand[i].a; c = cand[i].c; id = a.id; keep[id] = 1;
        L = lines[id] || newLine(id);
        L.gone = false;
        L.name = a.name || ""; L.label = cleanName(L.name);
        if (c === "done" && L.cls !== "done") {
          var fresh = L.alpha === 0 && L.ev.length === 0;
          L.doneAt = fresh && isFinite(a.ageMs) ? perf - a.ageMs : perf;
        }
        if (c !== "done") L.doneAt = -1;
        L.cls = c;
        if (Array.isArray(a.activity)) { for (var j = 0; j < a.activity.length; j++) pushEv(L, +a.activity[j], now); }
        else if (isFinite(a.ageMs)) { var last = now - a.ageMs; if (last > L.lastEv + 1500) pushEv(L, last, now); }
      }
      for (id in lines) if (!keep[id]) lines[id].gone = true;
      layoutDirty = true;
    }

    function relayout() {
      layoutDirty = false;
      var arr = [], id, i;
      for (id in lines) arr.push(lines[id]);
      arr.sort(function (x, y) { return x.h - y.h || (x.id < y.id ? -1 : 1); });
      if (mode === "inline") { for (i = 0; i < arr.length; i++) { arr[i].yT = G.cy; if (!arr[i].placed) { arr[i].y = G.cy; arr[i].placed = true; } } return; }
      var ne = Math.max(0, MINL - arr.length), nb = Math.ceil(ne / 2), nt = ne - nb, slots = [], k;
      for (k = nt - 1; k >= 0; k--) slots.push("t" + k);
      for (i = 0; i < arr.length; i++) slots.push(arr[i]);
      for (k = 0; k < nb; k++) slots.push("b" + k);
      var N = slots.length, sp = N > 1 ? Math.min(G.spMax, G.span / (N - 1)) : 0;
      for (var key in empties) empties[key].want = false;
      for (i = 0; i < N; i++) {
        var y = G.cy + (i - (N - 1) / 2) * sp, s = slots[i];
        if (typeof s === "string") {
          var E = empties[s] || (empties[s] = { key: s, h: hashStr("empty-" + s), alpha: 0, y: y, yT: y, placed: true, want: true });
          E.want = true; E.yT = y; if (!E.placed) { E.y = y; E.placed = true; }
        } else { s.yT = y; if (!s.placed) { s.y = y; s.placed = true; } }
      }
      G.sp = sp;
    }

    function targetAlpha(L, t) {
      if (L.gone) return 0;
      if (L.cls === "done" && L.doneAt >= 0) {
        var e = t - L.doneAt;
        if (e < RISE) return 0.18 + 0.12 * sstep(0, 1, e / RISE);
        if (e < RISE + HOLD) return 0.3;
        return 0.3 * (1 - sstep(0, 1, (e - RISE - HOLD) / FADE));
      }
      return BASE[L.cls] || 0.15;
    }
    function advance(t, dt) {
      var id, L, removed = false, moving = 0;
      for (id in lines) {
        L = lines[id];
        var ta = targetAlpha(L, t), tauA = L.gone ? 1400 : L.cls === "done" ? 500 : 1800;
        L.alpha = ease(L.alpha, ta, dt, tauA);
        L.y = ease(L.y, L.yT, dt, 2200);
        L.amp = ease(L.amp, L.cls === "stuck" || L.cls === "stale" ? 0 : 1, dt, 4000);
        L.warm = ease(L.warm, L.cls === "needs" && !L.gone ? 1 : 0, dt, 2600);
        L.stale = ease(L.stale, L.cls === "stale" && !L.gone ? 1 : 0, dt, 2600);
        L.stuck = ease(L.stuck, L.cls === "stuck" ? 1 : 0, dt, 3000);
        if (Math.abs(L.alpha - ta) > 0.004 || Math.abs(L.y - L.yT) > 0.3) moving++;
        var doneOver = L.cls === "done" && L.doneAt >= 0 && t - L.doneAt > DONE_ALL && L.alpha < 0.004;
        if ((L.gone && L.alpha < 0.004) || doneOver) { if (doneOver) dissolved[id] = 1; delete lines[id]; removed = true; }
      }
      for (id in empties) {
        var E = empties[id];
        E.alpha = ease(E.alpha, E.want ? 1 : 0, dt, 1800);
        E.y = ease(E.y, E.yT, dt, 2200);
        if (!E.want && E.alpha < 0.01) { delete empties[id]; removed = true; }
        else if (Math.abs(E.alpha - (E.want ? 1 : 0)) > 0.01 || Math.abs(E.y - E.yT) > 0.3) moving++;
      }
      if (removed) layoutDirty = true;
      return moving;
    }

    /* ---------- drawing ---------- */
    function buildPath(yBase, amp, ph, ph2, period, t, off) {
      var x0 = G.x0, xe = G.xEnd, k = G.k, w = TAU * t / period, w2 = TAU * t / (period * 1.7);
      for (var i = 0; i <= NSEG; i++) {
        var x = x0 + (xe - x0) * i / NSEG;
        px[i] = x;
        py[i] = yBase + amp * (Math.sin(ph + w + x * k) + 0.35 * Math.sin(ph2 - w2 - x * k * 1.9)) + off;
      }
    }
    function buildRibbon(L, amp, t, sep, q) {
      var x0 = G.x0, xe = G.xEnd, k = G.k, w = TAU * t / L.period, w2 = TAU * t / (L.period * 1.7), wr = TAU * t / (L.period * 1.45);
      var tw = L.phase3 + q * 0.35;
      for (var i = 0; i <= NSEG; i++) {
        var x = x0 + (xe - x0) * i / NSEG;
        var pinch = 0.25 + 0.75 * (0.5 + 0.5 * Math.sin(tw + wr + x * k * 2.6));
        px[i] = x;
        py[i] = L.y + amp * (Math.sin(L.phase + w + x * k) + 0.35 * Math.sin(L.phase2 - w2 - x * k * 1.9)) + sep * pinch;
      }
    }
    function yAt(L, x, t) {
      var amp = G.amp * L.amp, w = TAU * t / L.period, w2 = TAU * t / (L.period * 1.7);
      return L.y + amp * (Math.sin(L.phase + w + x * G.k) + 0.35 * Math.sin(L.phase2 - w2 - x * G.k * 1.9));
    }
    function strokePath() {
      ctx.beginPath(); ctx.moveTo(px[0], py[0]);
      for (var i = 1; i <= NSEG; i++) ctx.lineTo(px[i], py[i]);
      ctx.stroke();
    }
    function drawLine(L, t, epoch) {
      var A = L.alpha; if (A < 0.003) return 0;
      var amp = G.amp * L.amp, ribbon = mode === "ambient";
      // a loose bundle of four warm threads around the line, pinching and opening slowly: the ribbons of the original design
      if (ribbon && A > 0.02) {
        var open = (1 - 0.75 * L.stuck) * (1 - 0.5 * L.stale);
        ctx.strokeStyle = grads.warm; ctx.lineWidth = 1;
        for (var q = 0; q < 4; q++) {
          var side = q < 2 ? -1 : 1, lv = (q & 1) + 1;
          buildRibbon(L, amp, t, side * lv * 1.7 * G.u * open, q);
          ctx.globalAlpha = A * (lv === 1 ? 0.42 : 0.26);
          strokePath();
        }
      }
      buildPath(L.y, amp, L.phase, L.phase2, L.period, t, 0);
      ctx.lineWidth = G.lw;
      ctx.strokeStyle = grads.cream; ctx.globalAlpha = A; strokePath();
      if (L.warm > 0.01) { ctx.strokeStyle = grads.needs; ctx.globalAlpha = A * 0.9 * L.warm; strokePath(); }

      // notes: actions placed by time, newest at the now edge, drifting left and fading
      var ev = L.ev, n = ev.length, noteMul = clamp(A / 0.18, 0, 1.15) * (1 - 0.55 * L.stuck) * (1 - 0.3 * L.stale), pulse = 0;
      if (n && noteMul > 0.01) {
        var i = n - 1;
        while (i >= 0) {
          var tNew = ev[i], sum = 0, cnt = 0;
          while (i >= 0 && tNew - ev[i] < CLUSTER_MS) { sum += ev[i]; cnt++; i--; }
          var tm = sum / cnt, age = epoch - tm;
          if (age > SPAN) break;
          if (age < 0) age = 0;
          var x = G.x1 - age * G.pxPerMs;
          if (x < G.x0 - 8) break;
          var r = (G.noteR0 + G.noteRk * Math.min(1, Math.log(cnt) / Math.LN2 / 3)) * (1 - 0.3 * age / SPAN);
          var fade = Math.pow(1 - age / SPAN, 0.9) * (0.45 + 0.55 * (1 - sstep(0, 0.35, age / SPAN))) * sstep(G.x0 - 6, G.x0 + G.fadeL * 0.6, x);
          var pAge = epoch - tNew, p = pAge >= 0 && pAge < PULSE_MS ? 1 - pAge / PULSE_MS : 0;
          p = p * p * (3 - 2 * p);
          if (p > pulse) pulse = p;
          var y = yAt(L, x, t), a = (0.4 * fade + 0.16 * p) * noteMul;
          if (p > 0.01) {
            var gr = G.noteR0 * 4.2 * (1 + 0.25 * (1 - p));
            ctx.globalAlpha = 0.16 * p * noteMul;
            ctx.drawImage(spr.cuGlow, x - gr, y - gr, gr * 2, gr * 2);
          }
          if (a > 0.004) {
            var d = r * 2 / 0.7; // sprite solid core is 70% of its width
            ctx.globalAlpha = a > 1 ? 1 : a;
            ctx.drawImage(spr.cu, x - d / 2, y - d / 2, d, d);
          }
        }
      }
      // needs you: one warm, slowly breathing disc at the now edge
      var xn = G.x1 + 8 * G.u;
      if (L.warm > 0.01) {
        var b = 0.5 - 0.5 * Math.cos(TAU * (t + L.seed) / NEEDS_MS), yn = yAt(L, xn, t);
        var gR = G.glowR * (0.85 + 0.2 * b);
        ctx.globalAlpha = (0.09 + 0.06 * b) * L.warm * clamp(A / 0.2, 0, 1);
        ctx.drawImage(spr.amberGlow, xn - gR, yn - gR, gR * 2, gR * 2);
        var dR = (G.needsR * (0.9 + 0.2 * b)) * 2 / 0.7;
        ctx.globalAlpha = (0.25 + 0.11 * b) * L.warm * clamp(A / 0.2, 0, 1);
        ctx.drawImage(spr.amber, xn - dR / 2, yn - dR / 2, dR, dR);
      }
      if (L.stale > 0.01) {
        var ys = yAt(L, xn, t), sR = G.needsR * 0.8 * 2 / 0.7;
        ctx.globalAlpha = 0.22 * L.stale * clamp(A / 0.12, 0, 1);
        ctx.drawImage(spr.grey, xn - sR / 2, ys - sR / 2, sR, sR);
      }
      return pulse;
    }
    function drawEmpty(E, t) {
      if (E.alpha < 0.005) return;
      buildPath(E.y, G.amp * 0.6, h01(E.h, 2) * TAU, h01(E.h, 3) * TAU, 30000 + 4000 * h01(E.h, 1), t, 0);
      ctx.strokeStyle = grads.cream; ctx.lineWidth = 1; ctx.globalAlpha = (mode === "ambient" ? 0.075 : 0.06) * E.alpha;
      strokePath();
    }
    function drawClef() {
      var top = Infinity, bot = -Infinity, id;
      for (id in lines) { top = Math.min(top, lines[id].y); bot = Math.max(bot, lines[id].y); }
      for (id in empties) { top = Math.min(top, empties[id].y); bot = Math.max(bot, empties[id].y); }
      if (!isFinite(top)) { top = G.cy - 60 * G.u; bot = G.cy + 60 * G.u; }
      var hgt = clamp((bot - top) * 0.55, 92 * G.u, 124 * G.u), sc = hgt / SIG_H, cyc = (top + bot) / 2;
      var x = G.xEnd - SIG_W * sc + 4 * G.u, y = cyc - hgt / 2;
      // the signet in ambient: a quiet 20% cream outline, no fill, no glow
      ctx.save();
      ctx.setTransform(ratio * sc, 0, 0, ratio * sc, ratio * x, ratio * y);
      ctx.globalAlpha = 0.2; ctx.strokeStyle = rgba(CREAM, 1); ctx.lineWidth = 1 / sc; ctx.lineJoin = "round";
      ctx.stroke(sigPath);
      ctx.restore();
      G.clefBox = [x - 8 * G.u, y - 8 * G.u, x + SIG_W * sc + 8 * G.u, y + hgt + 8 * G.u];
    }
    // names ride their own lines (the shared ambient treatment, as ribbons and wing): each on the calm left
    // stretch of its line, rotated to the line's local slope, a state dot in front; neighbours are staggered
    // along x and a name that would touch another slides along its own line, never into a column
    function lineYAt(L) { return L.yAtF || (L.yAtF = function (x) { return yAt(L, x, clock); }); }
    function drawLabels(arr) {
      if (!G.labels || !LBL) return;
      var items = [], i, L, homes = AmbLabels.stagger(arr.filter(function (q) { return q.label && !q.gone; }).map(function (q) { return { id: q.id, y: q.yT }; }), G.x0 + 40 * G.u, 230 * G.u, 64 * G.u);
      for (i = 0; i < arr.length; i++) {
        L = arr[i]; if (!L.label) continue;
        var base = BASE[L.cls] || 0.15, pres = L.cls === "done" ? clamp(L.alpha / 0.18, 0, 1) : clamp(L.alpha / Math.max(0.1, base), 0, 1);
        items.push({ id: L.id, text: L.label, want: !L.gone && L.alpha > 0.01, yAt: lineYAt(L), home: homes[L.id] != null ? homes[L.id] : G.x0 + 40 * G.u,
          xLo: G.x0 + 16 * G.u, xHi: G.x1 - 16 * G.u, st: L.cls, lift: L.cls === "needs" ? 1 : 0, dy: L.yT - L.y,
          alpha: pres * (L.cls === "stuck" ? 0.55 : L.cls === "stale" || L.cls === "idle" ? 0.6 : 1) });
      }
      LBL.frame(ctx, items, lastDt / 1000, { bg: bg, obstacles: G.clefBox ? [G.clefBox] : null });
      if (more > 0) {
        ctx.font = "400 " + Math.round(13 * G.u) + "px \"JetBrains Mono\", ui-monospace, Menlo, monospace"; ctx.textBaseline = "alphabetic"; ctx.textAlign = "right";
        ctx.fillStyle = "rgb(139,133,126)"; ctx.globalAlpha = 0.35;
        ctx.fillText("+" + more + " more", W - 20 * G.u, H - 16 * G.u);
        ctx.textAlign = "left"; ctx.globalAlpha = 1;
      }
    }

    function draw(t) {
      if (!ctx || !G) return;
      if (!isFinite(t)) t = performance.now();
      var dt = lastT < 0 ? 16 : clamp(t - lastT, 0, 1000); lastT = t; clock = t; lastDt = dt;
      if (layoutDirty) relayout();
      var moving = advance(t, dt);
      if (layoutDirty) relayout();
      var epoch = t + offEpoch;
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over";
      ctx.fillStyle = bg; ctx.fillRect(0, 0, canvas.width, canvas.height);
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.lineCap = "round"; ctx.lineJoin = "round";
      var id, arr = [], pulse = 0;
      for (id in empties) drawEmpty(empties[id], t);
      for (id in lines) arr.push(lines[id]);
      arr.sort(function (p, q) { return p.y - q.y; });
      for (var i = 0; i < arr.length; i++) pulse = Math.max(pulse, drawLine(arr[i], t, epoch));
      if (G.clef) drawClef();
      drawLabels(arr);
      ctx.globalAlpha = 1;
      busy = moving > 0 || pulse > 0.01 || (G.labels && LBL && LBL.busy()) ? 1 : 0;
    }

    function frame(t) {
      raf = 0;
      if (!running) return;
      if (!document.hidden) {
        var gap = busy ? 33 : 66;
        if (t - lastFrame >= gap - 2) { lastFrame = t; draw(t); }
      }
      raf = requestAnimationFrame(frame);
    }
    function onVis() { if (!running) return; if (document.hidden) { if (raf) cancelAnimationFrame(raf); raf = 0; } else if (!raf) { raf = requestAnimationFrame(frame); } }

    function nearest(x, y) {
      if (!G) return null;
      var best = null, bd = Math.max(12 * G.u, (G.sp || 20) / 2);
      if (G.labels && LBL) { var hid = LBL.hit(x, y, 8); if (hid && lines[hid] && !lines[hid].gone) return lines[hid]; }
      for (var id in lines) {
        var L = lines[id]; if (L.gone || L.alpha < 0.04) continue;
        var d = Math.abs(y - L.y); if (d < bd) { bd = d; best = L; }
      }
      return best;
    }

    return {
      name: "Staff",
      mount: function (c) {
        canvas = c; ctx = c.getContext("2d");
        try { var v = getComputedStyle(c).getPropertyValue("--anim-bg") || getComputedStyle(c).getPropertyValue("--stage"); if (v && v.trim()) bg = v.trim(); } catch (e) {}
        rebuild();
      },
      resize: function (cssW, cssH, r) {
        W = cssW || W; H = cssH || H; ratio = r || 1;
        if (canvas) { canvas.width = Math.max(1, Math.round(W * ratio)); canvas.height = Math.max(1, Math.round(H * ratio)); canvas.style.width = W + "px"; canvas.style.height = H + "px"; ctx = canvas.getContext("2d"); }
        rebuild();
        if (ctx) draw(clock || performance.now());
      },
      update: update,
      start: function () {
        if (!canvas) return;
        ctx = canvas.getContext("2d"); lastT = -1;
        draw(performance.now());
        if (running) return;
        running = true; document.addEventListener("visibilitychange", onVis);
        raf = requestAnimationFrame(frame);
      },
      stop: function () { running = false; if (raf) cancelAnimationFrame(raf); raf = 0; document.removeEventListener("visibilitychange", onVis); },
      draw: draw,
      setMode: function (m) { var nm = m === "ambient" || m === "inline" ? m : "band"; if (nm !== mode && LBL) LBL.reset(); mode = nm; if (canvas) rebuild(); },
      pick: function (x, y) { var L = nearest(x, y); return L ? { id: L.id, name: L.name } : null; },
      hit: function (x, y) { if (mode === "inline") return null; var L = nearest(x, y); return L ? L.id : null; },
      // test hook: the name boxes as drawn
      labels: function () { return LBL ? LBL.boxes() : null; },
      // the colour preset (rgb arrays): the accent, the cream lines and the warm line follow it; amber and grey stay
      setTheme: function (cu, cu2, cream) {
        CU = cu.slice(); CREAM = cream.slice();
        var w = [cu2[0] + (cream[0] - cu2[0]) * 0.25, cu2[1] + (cream[1] - cu2[1]) * 0.25, cu2[2] + (cream[2] - cu2[2]) * 0.25], mx = Math.max(w[0], w[1], w[2], 1);
        WARMLINE = [w[0] * 214 / mx, w[1] * 214 / mx, w[2] * 214 / mx];
        spr = null;
        if (canvas) rebuild();
      }
    };
  }
  REG.staff = create();
  REG.staff.create = create;
})();
</script>
<script id="amb-tide">
(function () {
  "use strict";
  var REG = (window.BoardAnims = window.BoardAnims || {});
  var TAU = Math.PI * 2;
  var COL = {
    work: [240, 118, 46],
    needs: [243, 187, 82],
    done: [255, 232, 217],
    idle: [139, 133, 126],
    cream: [255, 232, 217],
    rim: [242, 107, 94],
    shade: [6, 5, 5]
  };
  var MAXB = 14, STALE_MS = 20 * 60000, AWAY_MS = 5 * 60000, GRACE_MS = 10 * 60000;
  var RISE_MS = 4000, RELAX_MS = 9000, BREATH_MS = 20000, DONE_FADE_MS = 30000;
  var RANK = { needs: 0, stuck: 1, working: 2, done: 3, idle: 4 };

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { x = clamp((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
  function ease(cur, target, dt, tau) { return cur + (target - cur) * (1 - Math.exp(-dt / tau)); }
  function hashStr(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } h ^= h >>> 13; h = Math.imul(h, 1274126177); h ^= h >>> 16; return h >>> 0; }
  function h01(h, salt) { var n = Math.imul((h ^ Math.imul(salt, 668265263)) | 0, 374761393); n = Math.imul(n ^ (n >>> 13), 1274126177); n ^= n >>> 16; return (n >>> 0) / 4294967296; }
  function classify(a) {
    var k = a.detail && a.detail.kind;
    if (k === "stuck" || k === "error") return "stuck";
    if (a.group === "needs") return "needs";
    if (a.group === "working") return "working";
    if (a.group === "done") return "done";
    return "idle";
  }
  function cleanName(a) {
    var s = String(a.name || a.id || "").replace(/\s+/g, " ").trim();
    if (s.length > 24) s = s.slice(0, 23).replace(/\s+$/, "") + "…";
    return s;
  }

  // ---------- sprites (built once per ratio; never a per-frame gradient) ----------
  function sprite(rgb, size, profile, core) {
    var c = document.createElement("canvas"); c.width = c.height = size;
    var x = c.getContext("2d"), img = x.createImageData(size, size), d = img.data, h = size / 2, seed = 12345;
    for (var j = 0; j < size; j++) for (var i = 0; i < size; i++) {
      var dx = (i + 0.5 - h) / h, dy = (j + 0.5 - h) / h, r = Math.sqrt(dx * dx + dy * dy), a = r >= 1 ? 0 : profile(r);
      seed = (Math.imul(seed, 1103515245) + 12345) | 0;
      var n = ((seed >>> 16) & 255) / 255 - 0.5, p = (j * size + i) * 4;
      var m = core ? Math.pow(a, 1.6) : 0;
      d[p] = rgb[0] + (core ? (core[0] - rgb[0]) * m : 0); d[p + 1] = rgb[1] + (core ? (core[1] - rgb[1]) * m : 0); d[p + 2] = rgb[2] + (core ? (core[2] - rgb[2]) * m : 0); d[p + 3] = clamp(Math.round(a * 255 + n), 0, 255);
    }
    x.putImageData(img, 0, 0);
    return c;
  }
  function pBlob(r) { return Math.exp(-3.2 * r * r) * (1 - sstep(0.72, 1, r)); }
  function pRing(r) { var q = (r - 0.6) / 0.24; return Math.exp(-q * q) * (1 - sstep(0.82, 1, r)) * sstep(0.1, 0.45, r); }
  function pHaze(r) { var q = (r - 0.5) / 0.26; return Math.exp(-q * q) * (1 - sstep(0.7, 1, r)); }
  function pPool(r) { return Math.exp(-3.4 * r * r) * (1 - sstep(0.75, 1, r)); }
  var SPR = null, WORK_BASE = [222, 94, 30], WORK_CORE = [255, 152, 84], DONE_BASE = [236, 196, 172], DONE_CORE = [255, 242, 230];
  function mixc(a, b, f) { return [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f]; }
  function atV(c, v) { var mx = Math.max(c[0], c[1], c[2], 1), k = v * 255 / mx; return [c[0] * k, c[1] * k, c[2] * k]; }
  // the colour preset (rgb arrays): the working and done blobs and the cream rings follow it; amber and the red rim stay
  function setTheme(cu, cu2, cream) {
    COL.work = mixc(cu, cu2, 0.2); COL.done = cream.slice(); COL.cream = cream.slice();
    WORK_BASE = atV(mixc(cu, cu2, 0.1), 0.93); WORK_CORE = cu2.slice();
    DONE_BASE = atV(mixc(cream, cu2, 0.25), 0.925); DONE_CORE = mixc(cream, [255, 255, 255], 0.5);
    SPR = null;
  }
  function buildSprites() {
    if (SPR) return SPR;
    SPR = {
      work: sprite(WORK_BASE, 160, pBlob, WORK_CORE),
      needs: sprite([236, 146, 46], 160, pBlob, [255, 200, 108]),
      done: sprite(DONE_BASE, 160, pBlob, DONE_CORE),
      idle: sprite(COL.idle, 160, pBlob),
      ring: sprite(COL.cream, 192, pRing),
      rim: sprite(COL.rim, 192, pHaze),
      pool: sprite(COL.shade, 128, pPool)
    };
    return SPR;
  }

  // v15: no overlay over the stage (it was soft background-coloured edges plus a static grain): the background is the flat stage
  // colour and nothing else, since on the module's compressed USB picture any full-stage ramp or grain breaks into rings

  function create() {
    var canvas = null, ctx = null, mode = "ambient", W = 720, H = 720, ratio = 1, bg = "#161514";
    var blobs = Object.create(null), order = [], lastT = -1, clock = 0, running = false, raf = 0, lastFrame = -1e9;
    var dataNow = Date.now(), dataPerf = performance.now(), owner = null, ownerReturnAt = -Infinity, ownerWasAway = false;
    var global = { live: 0, ph1: 0, ph2: 0, ph3: 0 }, anyPulse = false, labelsDirty = true;
    var hiId = null, hiAt = -1e9, lineBuf = null;
    var LBL = window.AmbLabels ? window.AmbLabels.create({ maxChars: 22 }) : null, lastDt = 16;

    function geomOf(B) {
      // resting point (anchor) in the current mode's coordinates
      if (mode === "ambient") {
        var L = 92, R = 628, T = 168, Bt = 560, cols = 4, rows = 3, cw = (R - L) / (cols - 1), rh = (Bt - T) / (rows - 1);
        var c = B.cell % cols, r = Math.floor(B.cell / cols) % rows, stag = (r % 2) ? cw * 0.32 : -cw * 0.12;
        B.ax = clamp(L + c * cw + stag + (B.j1 - 0.5) * 56, 80, 640) * W / 720;
        B.ay = (T + r * rh + (B.j2 - 0.5) * 52) * H / 720;
        B.amp = Math.min(W, H) / 720 * (30 + 22 * B.j3);
        B.ampY = B.amp * 0.72;
        B.size = Math.min(W, H) / 720 * (184 + 72 * B.j4);
        B.sy = 1;
      } else if (mode === "band") {
        var u = H / 120, slot = (B.cell * 7 + 3) % 12;
        B.ax = (54 + slot * (612 / 11) + (B.j1 - 0.5) * 24) * W / 720;
        B.ay = H * 0.5 + (B.j2 - 0.5) * 14 * u;
        B.amp = (18 + 16 * B.j3) * W / 720; B.ampY = 5 * u;
        B.size = (150 + 60 * B.j4) * W / 720; B.sy = clamp(0.62 * H / (B.size * 0.82), 0.2, 1);
      } else {
        B.ax = W * 0.5; B.ay = H * 0.5; B.amp = W * 0.12; B.ampY = H * 0.06; B.size = W * 0.42; B.sy = clamp(H * 1.4 / B.size, 0.05, 1);
      }
    }
    function freeCell(h, takenSet) {
      for (var k = 0; k < 12; k++) { var c = (h + k * 5) % 12; if (!takenSet[c]) return c; }
      return h % 12;
    }
    function newBlob(a, takenSet) {
      var h = hashStr(a.id);
      var B = {
        id: a.id, name: "", cls: "idle", h: h,
        cell: freeCell(h % 12, takenSet),
        j1: h01(h, 1), j2: h01(h, 2), j3: h01(h, 3), j4: h01(h, 4),
        px: 40000 + 30000 * h01(h, 5), py: 40000 + 30000 * h01(h, 6),
        phx: TAU * h01(h, 7), phy: TAU * h01(h, 8), brPh: TAU * h01(h, 9),
        vis: 0, tVis: 1, wW: 0, wN: 0, wD: 0, wI: 0, wS: 0,
        live: 0, tLive: 0, level: 0, tLevel: 0, pulse: 0, riseLeft: 0,
        judge: 0, tJudge: 0, doneAt: null, stale: false, staleAt: 0,
        lastAgeSeen: null, lastActSeen: 0, x: 0, y: 0, lx: 0, ly: 0, lw: 0, labelA: 0
      };
      B.wanted = true;
      geomOf(B);
      return B;
    }
    function modelNow() { return dataNow + (clock - dataPerf); }

    function update(agents, now, extra) {
      agents = Array.isArray(agents) ? agents : [];
      if (isFinite(now)) { dataNow = now; dataPerf = clock || performance.now(); }
      var ow = (extra && extra.owner) || agents.owner || null;
      if (ow && isFinite(ow.idleMs)) {
        owner = ow;
        var away = ow.idleMs >= AWAY_MS;
        if (ownerWasAway && !away) ownerReturnAt = dataNow - ow.idleMs;
        ownerWasAway = away;
      }
      var list = [], i, a, B, id;
      for (i = 0; i < agents.length; i++) {
        a = agents[i]; if (!a || !a.id || a.empty) continue;
        if (a.group === "terminal" || a.kind === "terminal") continue;
        var c = classify(a), age = isFinite(a.ageMs) ? a.ageMs : 0;
        if (c === "idle" && age > 30 * 60000) continue;
        if (c === "done" && age > 3 * 3600000) continue;
        list.push({ a: a, c: c });
      }
      list.sort(function (x, y) { return RANK[x.c] - RANK[y.c] || (x.a.id < y.a.id ? -1 : x.a.id > y.a.id ? 1 : 0); });
      if (mode === "inline") list = list.slice(0, 1); else list = list.slice(0, MAXB);
      for (id in blobs) blobs[id].wanted = false;
      var taken = {};
      for (id in blobs) if (blobs[id].vis > 0.02 || blobs[id].tVis > 0) taken[blobs[id].cell] = 1;
      var changed = false;
      for (i = 0; i < list.length; i++) {
        a = list[i].a; var cls = list[i].c;
        B = blobs[a.id];
        if (!B) {
          // a fading-out ghost may hold the cell; reclaim it only if it is gone
          for (id in blobs) if (!blobs[id].wanted && blobs[id].tVis === 0 && blobs[id].vis < 0.05) delete taken[blobs[id].cell];
          B = blobs[a.id] = newBlob(a, taken); taken[B.cell] = 1; changed = true;
        }
        B.wanted = true; B.tVis = 1;
        var nm = cleanName(a); if (nm !== B.name) { B.name = nm; changed = true; }
        var age = isFinite(a.ageMs) ? a.ageMs : 0;
        // activity events: the activity array when present, else ageMs drops
        var ev = 0, recent = 0, mNow = dataNow;
        if (Array.isArray(a.activity) && a.activity.length) {
          for (var k = 0; k < a.activity.length; k++) {
            var ts = a.activity[k];
            if (ts > B.lastActSeen) ev++;
            if (mNow - ts < 120000) recent++;
          }
          if (B.lastActSeen === 0) ev = 0;
          B.lastActSeen = a.activity[a.activity.length - 1];
        } else {
          if (B.lastAgeSeen != null && age + 250 < B.lastAgeSeen) ev = 1;
          recent = age < 120000 ? Math.max(1, Math.round(6 * (1 - age / 120000))) : 0;
        }
        B.lastAgeSeen = age;
        if (cls !== B.cls) {
          if (cls === "done") B.doneAt = dataNow - Math.min(age, DONE_FADE_MS * 4);
          if (B.cls !== "idle" || B.vis > 0) changed = true;
          B.cls = cls;
        }
        // stale ask: grey after 20 min, unless the owner has been away (then it stays his next step)
        var stale = false;
        if (cls === "needs" && !a.pendingCodexAction && age > STALE_MS) {
          var staleAt = dataNow - age + STALE_MS;
          if (!owner) stale = true;
          else if (owner.idleMs >= AWAY_MS) stale = false;
          else stale = !(ownerReturnAt > staleAt - AWAY_MS && dataNow - ownerReturnAt < GRACE_MS);
        }
        if (stale !== B.stale) { B.stale = stale; changed = true; }
        if (ev && cls !== "stuck") { B.riseLeft = RISE_MS; }
        var lvl = cls === "working" ? clamp(recent / 5, 0, 1) : cls === "needs" ? 0.4 : 0;
        if (cls === "working" && !Array.isArray(a.activity)) lvl = clamp(1 - age / 180000, 0, 1);
        B.tLevel = lvl;
        B.tLive = cls === "working" ? 0.35 + 0.65 * lvl : cls === "needs" ? (stale ? 0.12 : 0.4) : cls === "done" ? 0.2 : cls === "stuck" ? 0.06 : 0.1;
        B.tJudge = a.judging ? 1 : 0;
      }
      for (id in blobs) { B = blobs[id]; if (!B.wanted) { if (B.tVis !== 0) changed = true; B.tVis = 0; } }
      order = Object.keys(blobs).sort();
      if (changed) labelsDirty = true;
    }

    function advance(dt) {
      var sumLive = 0, n = 0;
      anyPulse = false;
      for (var id in blobs) {
        var B = blobs[id];
        B.vis = ease(B.vis, B.tVis, dt, B.tVis ? 2200 : 2600);
        if (!B.wanted && B.vis < 0.004) { delete blobs[id]; labelsDirty = true; continue; }
        var c = B.cls, st = B.stale;
        B.wW = ease(B.wW, c === "working" ? 1 : 0, dt, 1600);
        B.wN = ease(B.wN, c === "needs" && !st ? 1 : 0, dt, 1600);
        B.wD = ease(B.wD, c === "done" ? 1 : 0, dt, 1600);
        B.wS = ease(B.wS, c === "stuck" ? 1 : 0, dt, 2200);
        B.wI = ease(B.wI, c === "idle" || (c === "needs" && st) ? 1 : 0, dt, 2200);
        B.level = ease(B.level, B.tLevel, dt, 6000);
        B.live = ease(B.live, B.tLive, dt, 5000);
        B.judge = ease(B.judge, B.tJudge, dt, 1400);
        if (B.riseLeft > 0) { B.pulse = Math.min(1, B.pulse + dt / RISE_MS); B.riseLeft -= dt; anyPulse = true; }
        else if (B.pulse > 0.001) { B.pulse = Math.max(0, B.pulse - dt / RELAX_MS); anyPulse = true; }
        // phase advances at a speed tied to liveliness: quiet agents almost stop
        var sp = 0.12 + 0.88 * B.live;
        B.phx += TAU * dt / B.px * sp; B.phy += TAU * dt / B.py * sp;
        sumLive += B.vis * (c === "working" ? 0.4 + 0.6 * B.level : c === "needs" ? 0.25 : 0.08);
        n++;
      }
      global.live = ease(global.live, clamp(sumLive / 3, 0, 1), dt, 8000);
      var gs = 0.15 + 0.85 * global.live;
      global.ph1 += TAU * dt / 97000 * gs; global.ph2 += TAU * dt / 131000 * gs; global.ph3 += TAU * dt / 61000 * gs;
    }

    function blobIntensity(B, t) {
      // returns per-color alpha weights for this frame
      var mNow = modelNow(), vis = B.vis;
      var work = B.wW * (0.13 + 0.07 * B.level + 0.08 * B.pulse);
      var br = 0.5 - 0.5 * Math.cos(TAU * t / BREATH_MS + B.brPh);
      var needs = B.wN * (0.17 + 0.1 * br + 0.03 * B.pulse);
      var dEl = B.doneAt == null ? 1e9 : mNow - B.doneAt;
      var fresh = 1 - sstep(0, DONE_FADE_MS, dEl);
      var done = B.wD * (0.04 + 0.16 * fresh + 0.04 * B.pulse);
      var idle = B.wI * 0.06;
      return { work: work * vis, needs: needs * vis, done: done * vis, idle: idle * vis, stuck: B.wS * vis, br: br };
    }

    function place(B) {
      B.x = B.ax + B.amp * Math.sin(B.phx);
      B.y = B.ay + B.ampY * Math.sin(B.phy);
    }

    function drawStaff(t) {
      var u = Math.min(W, H) / 720, lines = mode === "inline" ? 1 : 5;
      var sp = mode === "ambient" ? 18 * u : mode === "band" ? 9 * H / 120 : 0;
      var cy = mode === "ambient" ? H * 0.52 : H * 0.5, segs = mode === "inline" ? 40 : 48;
      var x0 = W * 0.03, x1 = W * 0.97, amp = mode === "ambient" ? 3.2 * u : 1.2 * H / 120;
      if (!lineBuf || lineBuf.length < 32) { lineBuf = []; for (var q = 0; q < 32; q++) lineBuf.push([]); }
      for (q = 0; q < 32; q++) lineBuf[q].length = 0;
      var lit = [];
      for (var id in blobs) { var B = blobs[id], I = B._I; if (!I) continue; var s = I.work + I.needs * 0.8 + I.done * 0.9 + I.idle * 0.5; if (s > 0.01) lit.push(B.x, B.y, s, B.size * 0.36 * B.sy, B.size * 0.36); }
      var wph = global.ph3;
      for (var i = 0; i < lines; i++) {
        var base = cy + (i - (lines - 1) / 2) * sp, prevX = 0, prevY = 0;
        for (var k = 0; k <= segs; k++) {
          var f = k / segs, x = x0 + (x1 - x0) * f;
          var y = base + amp * Math.sin(TAU * (f * 0.8 + i * 0.07) + wph) + amp * 0.5 * Math.sin(TAU * (f * 1.7 - i * 0.11) - wph * 0.6);
          if (k > 0) {
            var mx = (x + prevX) / 2, my = (y + prevY) / 2, light = 0;
            for (var b = 0; b < lit.length; b += 5) {
              var dx = (mx - lit[b]) / lit[b + 4], dy = (my - lit[b + 1]) / Math.max(1, lit[b + 3]);
              var d2 = dx * dx + dy * dy; if (d2 < 6) light += lit[b + 2] * Math.exp(-d2);
            }
            var env = sstep(0, 0.14, f) * (1 - sstep(0.86, 1, f));
            var al = env * (0.055 + 0.2 * Math.min(1, light));
            var bucket = clamp(Math.round(al * 120), 0, 31);
            if (bucket > 0) lineBuf[bucket].push(prevX, prevY, x, y);
          }
          prevX = x; prevY = y;
        }
      }
      ctx.lineWidth = Math.max(0.8, 1 * u);
      ctx.strokeStyle = "rgb(" + (COL.cream[0] | 0) + "," + (COL.cream[1] | 0) + "," + (COL.cream[2] | 0) + ")";
      for (q = 1; q < 32; q++) {
        var L = lineBuf[q]; if (!L.length) continue;
        ctx.globalAlpha = q / 120;
        ctx.beginPath();
        for (var m = 0; m < L.length; m += 4) { ctx.moveTo(L[m], L[m + 1]); ctx.lineTo(L[m + 2], L[m + 3]); }
        ctx.stroke();
      }
    }

    function spr(img, x, y, w, h, a) {
      if (a < 0.003) return;
      ctx.globalAlpha = a > 1 ? 1 : a;
      ctx.drawImage(img, x - w / 2, y - h / 2, w, h);
    }

    function draw(tMs) {
      if (!ctx) return;
      var t = isFinite(tMs) ? tMs : performance.now();
      var dt = lastT < 0 ? 16 : clamp(t - lastT, 0, 1000); lastT = t; clock = t; lastDt = dt;
      advance(dt);
      labelsDirty = false;
      var S = buildSprites(), u = Math.min(W, H) / 720, id, B, I;
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.globalCompositeOperation = "source-over"; ctx.globalAlpha = 1;
      ctx.fillStyle = bg; ctx.fillRect(0, 0, W, H);

      // 1. (v15) no full-stage warmth any more: the background stays the flat stage colour; the agents' own pools carry the work

      for (id in blobs) { B = blobs[id]; place(B); B._I = blobIntensity(B, t); }

      // 2. stuck: a dark pool that swallows the warmth, a faint red rim
      ctx.globalCompositeOperation = "source-over";
      for (var oi = 0; oi < order.length; oi++) {
        B = blobs[order[oi]]; if (!B) continue; I = B._I;
        if (I.stuck > 0.01) { var ps = B.size * 0.85; spr(S.pool, B.x, B.y, ps, ps * B.sy, 0.6 * I.stuck); }
      }

      // 3. the staff: five hairlines that catch the light of nearby agents
      drawStaff(t);

      // 4. agents: additive glows from cached sprites
      ctx.globalCompositeOperation = "lighter";
      for (oi = 0; oi < order.length; oi++) {
        B = blobs[order[oi]]; if (!B) continue; I = B._I;
        var sw = B.size * (1 + 0.15 * B.pulse + 0.05 * I.br * B.wN), sh = sw * B.sy;
        spr(S.work, B.x, B.y, sw, sh, I.work);
        spr(S.needs, B.x, B.y, sw * 1.04, sh * 1.04, I.needs);
        spr(S.done, B.x, B.y, sw, sh, I.done);
        spr(S.idle, B.x, B.y, sw * 0.86, sh * 0.86, I.idle);
        if (I.stuck > 0.01) { var rs = B.size * 1.05; spr(S.rim, B.x, B.y, rs, rs * B.sy, 0.045 * I.stuck); }
        if (B.judge > 0.01) { var js = sw * 1.05; spr(S.ring, B.x, B.y, js, js * B.sy, 0.026 * B.judge * B.vis); }
      }

      // 5. (v15) no overlay: no background-coloured edges, no grain

      // 6. (v11) no names in ambient: the pools speak for themselves; the stage carries the shared watermark and the clock

      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over";
    }

    function frame(t) {
      raf = 0;
      if (!running) return;
      if (!document.hidden) {
        var gap = anyPulse || (hiId && t - hiAt < 5000) || (mode === "ambient" && LBL && LBL.busy()) ? 33 : 50;
        if (t - lastFrame >= gap - 2) { lastFrame = t; draw(t); }
      }
      raf = requestAnimationFrame(frame);
    }
    function onVis() { if (!running) return; if (document.hidden) { if (raf) cancelAnimationFrame(raf); raf = 0; } else if (!raf) raf = requestAnimationFrame(frame); }
    function relayout() { for (var id in blobs) geomOf(blobs[id]); labelsDirty = true; }

    function pick(x, y) {
      var best = null, bd = mode === "ambient" ? 110 * Math.min(W, H) / 720 : mode === "band" ? 70 * W / 720 : 1e9;
      for (var id in blobs) {
        var B = blobs[id]; if (!B.wanted || B.vis < 0.25) continue;
        var d = Math.hypot((B.x - x) * (mode === "band" ? 1 : 1), (B.y - y) / (mode === "band" ? 0.5 : 1));
        if (mode === "ambient" && LBL && LBL.hit(x, y, 6) === B.id) d = 0;
        if (d < bd) { bd = d; best = B; }
      }
      return best ? { id: best.id, name: best.name } : null;
    }

    var api = {
      name: "Tide",
      mount: function (c) {
        canvas = c; ctx = c.getContext("2d");
        try { var v = getComputedStyle(c).getPropertyValue("--anim-bg"); if (v && v.trim()) bg = v.trim(); } catch (e) {}
      },
      resize: function (cssW, cssH, r) {
        W = cssW || W; H = cssH || H; ratio = r || 1;
        if (canvas) {
          canvas.width = Math.max(1, Math.round(W * ratio)); canvas.height = Math.max(1, Math.round(H * ratio));
          canvas.style.width = W + "px"; canvas.style.height = H + "px"; ctx = canvas.getContext("2d");
        }
        relayout();
        if (ctx) draw(clock || performance.now());
      },
      update: update,
      start: function () {
        if (!canvas) return;
        ctx = canvas.getContext("2d"); lastT = -1;
        draw(performance.now());
        if (running) return;
        running = true; document.addEventListener("visibilitychange", onVis);
        raf = requestAnimationFrame(frame);
      },
      stop: function () { running = false; if (raf) cancelAnimationFrame(raf); raf = 0; document.removeEventListener("visibilitychange", onVis); },
      draw: draw,
      setMode: function (m) { var nm = m === "band" || m === "inline" ? m : "ambient"; if (nm !== mode && LBL) LBL.reset(); mode = nm; relayout(); },
      pick: pick,
      hit: function (x, y) { var p = pick(x, y); return p ? p.id : null; },
      // test hook: the name boxes as drawn
      labels: function () { return LBL ? LBL.boxes() : null; },
      highlight: function (id) { hiId = id; hiAt = clock || performance.now(); var B = blobs[id]; if (B) B.riseLeft = Math.max(B.riseLeft, 1500); },
      setTheme: function (cu, cu2, cream) { setTheme(cu, cu2, cream); if (ctx) draw(clock || performance.now()); }
    };
    return api;
  }
  REG.tide = create();
  REG.tide.create = create;
})();
</script>
<script id="amb-currents">
(function () {
  "use strict";
  var KEY = "currents";
  var W = window;

  /* ---------- shared Flux loader (one Flux per page) ---------- */
  var FX = W.__fluxShared || (W.__fluxShared = { backend: null, glNoise: 1.8, glGrid: 1.6, flux: null, paused: false, injected: false, hooked: false, waiters: [], canvas: null, controls: null });

  function onCapture(inst) {
    if (FX.flux) return;
    FX.flux = inst;
    /* captured: put the global hooks back */
    if (FX.origCreate) Object.create = FX.origCreate;
    if (FX.origReg) FinalizationRegistry.prototype.register = FX.origReg;
    var protoAnimate = Object.getPrototypeOf(inst).animate;
    inst.animate = function (t) { if (FX.paused) return; return protoAnimate.call(this, t); };
    var ws = FX.waiters.splice(0);
    for (var i = 0; i < ws.length; i++) { try { ws[i](inst); } catch (e) { console.log("currents waiter " + e); } }
  }
  function isFluxProto(p) { return p && typeof p.animate === "function" && typeof p.save_image === "function"; }

  function installHooks() {
    if (FX.hooked) return;
    FX.hooked = true;
    /* WebGPU path: wasm-bindgen static async new() -> __wrap -> Object.create(Flux.prototype) */
    var origCreate = FX.origCreate = Object.create;
    Object.create = function (proto) {
      var o = origCreate.apply(Object, arguments);
      if (isFluxProto(proto) && !proto.__hooked) {
        proto.__hooked = true;
        var origAnimate = proto.animate;
        proto.animate = function (t) {
          if (!FX.flux) onCapture(this);
          return origAnimate.call(this, t);
        };
      }
      return o;
    };
    /* WebGL2 path: the class is built with a constructor (no Object.create); both paths register the instance here */
    if (typeof FinalizationRegistry === "function") {
      var origReg = FX.origReg = FinalizationRegistry.prototype.register;
      FinalizationRegistry.prototype.register = function (target) {
        if (!FX.flux && target && isFluxProto(Object.getPrototypeOf(target))) {
          var inst = target;
          setTimeout(function () { onCapture(inst); }, 0);
        }
        return origReg.apply(this, arguments);
      };
    }
  }

  installHooks();   /* at load, not at mount: another Flux engine may inject index.js first and this one must still see the instance */

  function injectFlux() {
    if (FX.injected || W.__fluxInjected) return;   /* one index.js per page, whichever Flux engine mounts first */
    FX.injected = W.__fluxInjected = true;
    var go = function () {
      FX.backend = navigator.gpu ? "webgpu" : "webgl2";
      var s = document.createElement("script");
      s.src = (W.FLUX_BASE || "") + "index.js";
      document.head.appendChild(s);
    };
    /* Flux panics when navigator.gpu exists but has no adapter: fall back to WebGL2 */
    if (navigator.gpu && navigator.gpu.requestAdapter) {
      navigator.gpu.requestAdapter().then(function (a) {
        if (!a) { try { Object.defineProperty(navigator, "gpu", { value: undefined, configurable: true }); } catch (e) {} }
        go();
      }, function () {
        try { Object.defineProperty(navigator, "gpu", { value: undefined, configurable: true }); } catch (e) {}
        go();
      });
    } else go();
  }

  function whenFlux(fn) { if (FX.flux) fn(FX.flux); else FX.waiters.push(fn); }

  /* ---------- palette & helpers ---------- */
  function hex(h) { return [parseInt(h.substr(1, 2), 16) / 255, parseInt(h.substr(3, 2), 16) / 255, parseInt(h.substr(5, 2), 16) / 255]; }
  var C_COPPER = hex("#eb670f"), C_COPPER_HI = hex("#ff9d6b"), C_AMBER = hex("#f3bb52"), C_RUST = hex("#5a2a12"),
      C_CREAM = hex("#ffe8d9"), C_IDLE = hex("#120c08");
  function mix(a, b, t) { return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]; }
  function clamp01(x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
  function smooth(e0, e1, x) { var t = clamp01((x - e0) / (e1 - e0)); return t * t * (3 - 2 * t); }
  function hash(s) { var h = 2166136261; for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } return (h >>> 0) / 4294967295; }
  function ease(cur, target, dt, tau) { return cur + (target - cur) * (1 - Math.exp(-dt / tau)); }

  /* ---------- Flux settings ---------- */
  /* The WebGL2 module is an older Flux build: no noiseMultiplier / overallScale, and spacing is not scaled by viewScale.
     Fold the noise strength into the channel multipliers and widen the grid so both backends look alike. */
  function fluxSettings(p) {
    var gl = FX.backend === "webgl2", nm = gl ? p.noise * FX.glNoise : 1;
    return {
      mode: "Normal", seed: p.seed || null, fluidSize: 128, fluidFrameRate: 60, fluidTimestep: 1 / 60,
      viscosity: p.viscosity, velocityDissipation: 0, pressureMode: { ClearWith: 0 },
      diffusionIterations: 3, pressureIterations: 20, colorMode: { ImageFile: "/assets/flux/colors/copper.png" },
      lineLength: p.lineLength, lineWidth: p.lineWidth, lineBeginOffset: 0.45, lineVariance: 0.45,
      gridSpacing: gl ? Math.round(p.gridSpacing * FX.glGrid) : p.gridSpacing, viewScale: 1.6, overallScale: 1, noiseMultiplier: p.noise,
      noiseChannels: [
        { scale: 2.5, multiplier: 1 * nm, offsetIncrement: 0.001 * p.drift },
        { scale: 15, multiplier: 0.7 * nm, offsetIncrement: 0.006 * p.drift },
        { scale: 30, multiplier: 0.49 * nm, offsetIncrement: 0.012 * p.drift }
      ]
    };
  }
  var PRESET = {
    ambient: { viscosity: 8, lineLength: 440, lineWidth: 6, gridSpacing: 22, noiseBusy: 0.3, noiseQuiet: 0.2, driftBusy: 0.45, driftQuiet: 0.45 * 0.3, seed: "board-currents" },
    band:    { viscosity: 10, lineLength: 300, lineWidth: 5, gridSpacing: 18, noiseBusy: 0.4, noiseQuiet: 0.3, driftBusy: 0.3, driftQuiet: 0.3 * 0.3, seed: "board-currents" }
  };

  /* Flux image mode samples the colour bitmap at 0.5 * fluidVelocity + 0.5 (a velocity lookup, not a position).
     So the 500x500 map encodes speed -> brightness (slow strands sink into the dark) with a faint warm sheen;
     the spatial agent colour comes from the multiply tint layer above the canvas. */
  function buildSpeedMap() {
    var c = document.createElement("canvas"); c.width = 500; c.height = 500;
    var g = c.getContext("2d"), img = g.createImageData(500, 500), d = img.data;
    for (var y = 0; y < 500; y++) {
      for (var x = 0; x < 500; x++) {
        var vx = (x + 0.5) / 250 - 1, vy = (y + 0.5) / 250 - 1;
        var sp = Math.sqrt(vx * vx + vy * vy), ang = Math.atan2(vy, vx);
        var b = 0.42 + 0.58 * smooth(0.03, 0.40, sp);
        b *= 0.93 + 0.07 * Math.cos(ang - 0.7);
        var k = (y * 500 + x) * 4;
        d[k] = 255 * b; d[k + 1] = 246 * b; d[k + 2] = 236 * b; d[k + 3] = 255;
      }
    }
    g.putImageData(img, 0, 0);
    return c;
  }

  /* ---------- the animation ---------- */
  function Currents() {
    this.name = "Currents";
    this.host = null; this.tint = null; this.ov = null; this.tg = null; this.og = null;
    this.cssW = 720; this.cssH = 720; this.ratio = 1; this.mode = "ambient";
    this.bands = {}; this.order = []; this.track = {}; this.lastActivity = 0; this.dataNow = 0; this.dataAt = 0;
    this.quiet = 0; this.pushed = null; this.lastT = 0;
    this.running = false; this.raf = 0; this.stats = { n: 0, ms: 0, max: 0 };
    this.tintW = 64; this.tintH = 128; this.img = null; this.presets = PRESET; this.gain = 1.8;
    this.lbl = W.AmbLabels ? W.AmbLabels.create() : null;
  }
  var P = Currents.prototype;

  P.mount = function (host) {
    this.host = host;
    var hs = host.style;
    if (!hs.position || hs.position === "static") hs.position = "relative";
    hs.overflow = "hidden"; hs.background = "#000"; hs.isolation = "isolate";
    var cv = FX.canvas;
    if (!cv) {
      cv = document.getElementById("canvas") || document.createElement("canvas");
      cv.id = "canvas";
      FX.canvas = cv;
    }
    cv.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;background:#000";
    host.appendChild(cv);
    if (!FX.controls) {
      var hide = document.createElement("div");
      hide.style.cssText = "display:none";
      hide.setAttribute("aria-hidden", "true");
      var ctl = document.createElement("div"); ctl.id = "controls";
      hide.appendChild(ctl);
      FX.controls = hide;
    }
    host.appendChild(FX.controls);
    this.tint = document.createElement("canvas");
    this.tint.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;mix-blend-mode:multiply;pointer-events:none";
    this.tg = this.tint.getContext("2d");
    host.appendChild(this.tint);
    this.ov = document.createElement("canvas");
    this.ov.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;pointer-events:none";
    this.og = this.ov.getContext("2d");
    host.appendChild(this.ov);
    this.resize(host.clientWidth || 720, host.clientHeight || 720, W.devicePixelRatio || 1);

    installHooks();
    var self = this;
    whenFlux(function (fx) {
      createImageBitmap(buildSpeedMap()).then(function (bmp) {
        fx.save_image(bmp);
        self.pushSettings(true);
      });
    });
    injectFlux();
  };

  P.resize = function (cssW, cssH, ratio) {
    this.cssW = cssW; this.cssH = cssH; this.ratio = ratio || 1;
    if (this.ov) { this.ov.width = Math.round(cssW * this.ratio); this.ov.height = Math.round(cssH * this.ratio); }
    if (this.tint) {
      this.tintW = 64; this.tintH = Math.max(24, Math.round(cssH / 5.6));
      this.tint.width = this.tintW; this.tint.height = this.tintH;
      this.img = this.tg.createImageData(this.tintW, this.tintH);
    }
  };

  P.setMode = function (m) {
    if (m !== this.mode && this.lbl) this.lbl.reset();
    this.mode = m;
    this.gain = m === "band" ? 1.3 : 1.8;
    FX.paused = (m === "inline") || !this.running;
    if (this.og) this.og.clearRect(0, 0, this.ov.width, this.ov.height);
    this.pushSettings(true);
  };

  P.pushSettings = function (force) {
    if (!FX.flux || this.mode === "inline") return;
    var pr = this.presets[this.mode === "band" ? "band" : "ambient"], q = this.quiet;
    var noise = pr.noiseBusy + (pr.noiseQuiet - pr.noiseBusy) * q, drift = pr.driftBusy + (pr.driftQuiet - pr.driftBusy) * q;
    var key = this.mode + "|" + noise.toFixed(3) + "|" + drift.toFixed(3);
    if (!force && key === this.pushed) return;
    this.pushed = key;
    try { FX.flux.settings = fluxSettings({ viscosity: pr.viscosity, lineLength: pr.lineLength, lineWidth: pr.lineWidth, gridSpacing: pr.gridSpacing, noise: noise, drift: drift, seed: pr.seed }); }
    catch (e) { console.log("currents settings " + e); }
  };

  /* agents -> bands */
  P.update = function (agents, now) {
    now = now || Date.now();
    var wall = performance.now();
    var seen = {}, list = [], i, a;
    for (i = 0; i < (agents || []).length; i++) {
      a = agents[i];
      if (!a || a.empty) continue;
      var stuck = a.detail && a.detail.kind === "stuck";
      var kind = a.group === "needs" ? (stuck ? "stuck" : "needs") : a.group === "working" ? "working" : a.group === "done" ? "done" : null;
      var tr = this.track[a.id] || (this.track[a.id] = { age: null, at: now, act: 0, doneAt: 0 });
      /* activity: ageMs dropped, or a newer timestamp in activity[] */
      var acted = false;
      if (typeof a.ageMs === "number" && tr.age !== null && a.ageMs + 400 < tr.age + (now - tr.at)) acted = true;
      if (a.activity && a.activity.length) {
        var mx = Math.max.apply(null, a.activity);
        if (mx > tr.act) { if (tr.act) acted = true; tr.act = mx; }
      }
      tr.age = typeof a.ageMs === "number" ? a.ageMs : tr.age; tr.at = now;
      var lastAct = typeof a.ageMs === "number" ? now - a.ageMs : 0;
      if (kind && lastAct > this.lastActivity) this.lastActivity = lastAct;
      if (!kind) continue;
      if (kind === "done") { if (!tr.doneAt) tr.doneAt = now - (tr.age || 0); }
      else tr.doneAt = 0;
      var b = this.bands[a.id];
      if (!b) {
        b = this.bands[a.id] = { id: a.id, w: 0, col: null, bright: 0, pulse: -1e9, y: 0, h: 0, alpha: 0 };
      }
      b.name = String(a.name || "agent").replace(/\s+/g, " ").trim() || "agent"; b.kind = kind; b.age = typeof a.ageMs === "number" ? a.ageMs : 0;
      b.doneAtWall = kind === "done" ? wall - (now - tr.doneAt) : 0;
      b.hue = hash(a.id);
      if (acted && kind !== "done") b.pulse = wall;
      b.live = true; seen[a.id] = 1;
      var rank = kind === "needs" ? 0 : kind === "stuck" ? 1 : kind === "working" ? 2 : 3;
      list.push({ id: a.id, rank: rank, idx: i });
    }
    for (var id in this.bands) if (!seen[id]) this.bands[id].live = false;
    list.sort(function (x, y) { return x.rank - y.rank || x.idx - y.idx; });
    var ord = [];
    for (i = 0; i < list.length; i++) ord.push(list[i].id);
    /* leaving bands keep their slot while they shrink */
    for (i = 0; i < this.order.length; i++) {
      var oid = this.order[i];
      if (!seen[oid] && this.bands[oid] && this.bands[oid].w > 0.01) {
        var pos = Math.min(i, ord.length);
        ord.splice(pos, 0, oid);
      }
    }
    this.order = ord;
    this.dataNow = now; this.dataAt = wall;
  };

  P.bandTarget = function (b, wall) {
    /* returns [r,g,b] already scaled by brightness, plus weight target */
    var col, br, wT = b.live ? 1 : 0;
    var pulse = Math.exp(-Math.max(0, wall - b.pulse) / 1600) * smooth(0, 500, wall - b.pulse);
    if (b.kind === "working") {
      col = mix(C_COPPER, C_COPPER_HI, b.hue);
      var ageNow = b.age + (wall - this.dataAt);
      br = 0.35 + 0.20 * (1 - smooth(5000, 120000, ageNow)) + 0.08 * (b.alt || 0);
      br += 0.25 * pulse;
    } else if (b.kind === "needs") {
      col = C_AMBER;
      br = 0.5 + 0.08 * Math.sin((wall / 9500) * Math.PI * 2 + b.hue * 6.28) + 0.2 * pulse;
    } else if (b.kind === "stuck") {
      col = C_RUST; br = 0.95;
    } else {
      col = C_CREAM;
      var dt = wall - b.doneAtWall;
      br = dt < 4000 ? 0.45 - 0.2 * smooth(0, 4000, dt) : 0.25 * (1 - clamp01((dt - 4000) / 30000));
      if (dt > 34000) wT = 0;
    }
    return { col: col, br: br, w: wT };
  };

  P.start = function () {
    if (this.running) return;
    this.running = true;
    FX.paused = this.mode === "inline";
    var self = this;
    var loop = function (t) { if (!self.running) return; self.draw(t); self.raf = requestAnimationFrame(loop); };
    this.raf = requestAnimationFrame(loop);
  };
  P.stop = function () {
    this.running = false; FX.paused = true;
    if (this.raf) cancelAnimationFrame(this.raf); this.raf = 0;
  };

  P.draw = function (tMs) {
    if (this.mode === "inline" || !this.tint) return;
    var t0 = performance.now(), wall = t0;
    var dt = this.lastT ? Math.min(100, wall - this.lastT) : 16; this.lastT = wall;
    var H = this.cssH, Wd = this.cssW, i, b, id;

    /* calm vs busy: last action anywhere */
    var sinceAct = this.dataNow ? (this.dataNow + (wall - this.dataAt)) - this.lastActivity : 1e9;
    /* Every settings change appears to restart Flux's noise; a smooth ramp of many pushes starved the flow (measured),
       switch in one step with hysteresis and let the fluid's own inertia do the easing */
    var q = this.quiet;
    if (!q && sinceAct > 12000) q = 1; else if (q && sinceAct < 2500) q = 0;
    if (q !== this.quiet) { this.quiet = q; this.pushSettings(false); }

    /* animate band weights and colours */
    var sumW = 0, ord = this.order, par = 0;
    for (i = 0; i < ord.length; i++) {
      b = this.bands[ord[i]]; if (!b) continue;
      if (b.live) par++;
      b.alt = par % 2 ? 1 : -1;
      var tg = this.bandTarget(b, wall);
      b.w = ease(b.w, tg.w, dt, 1400);
      var gb = tg.br * this.gain, target = [Math.min(1, tg.col[0] * gb), Math.min(1, tg.col[1] * gb), Math.min(1, tg.col[2] * gb)];
      if (!b.col) b.col = [C_IDLE[0], C_IDLE[1], C_IDLE[2]];
      for (var k = 0; k < 3; k++) b.col[k] = ease(b.col[k], target[k], dt, b.kind === "done" ? 900 : 500);
      sumW += b.w;
    }
    /* layout: height proportional to weight */
    var y = 0, keep = [];
    for (i = 0; i < ord.length; i++) {
      b = this.bands[ord[i]]; if (!b) continue;
      b.h = sumW > 0.0001 ? H * b.w / Math.max(sumW, 1e-4) : 0;
      if (sumW < 1) b.h = H * b.w / Math.max(1, ord.length);
      b.y = y; y += b.h;
      if (b.live || b.w > 0.01) keep.push(ord[i]); else delete this.bands[ord[i]];
    }
    this.order = keep;

    /* tint strip: per row colour, per column vignette */
    var tw = this.tintW, th = this.tintH, d = this.img.data, F = 30, rows = new Float32Array(th * 3);
    /* seam width follows the thinnest live band so many thin currents never drown in their own gaps */
    var minH = H;
    for (i = 0; i < keep.length; i++) if (this.bands[keep[i]].live && this.bands[keep[i]].h < minH) minH = this.bands[keep[i]].h;
    var sw = Math.max(4, Math.min(26, minH * 0.3)), seamFloor = this.mode === "band" ? 0.5 : 0.14;
    for (var r = 0; r < th; r++) {
      var py = (r + 0.5) / th * H, cr = C_IDLE[0], cg = C_IDLE[1], cb = C_IDLE[2];
      for (i = 0; i < keep.length; i++) {
        b = this.bands[keep[i]]; if (b.h < 1) continue;
        var f = Math.min(F, b.h * 0.5);
        var top = i === 0 ? 1 : smooth(b.y - f * 0.5, b.y + f * 0.5, py);
        var bot = i === keep.length - 1 ? 1 : 1 - smooth(b.y + b.h - f * 0.5, b.y + b.h + f * 0.5, py);
        var wIn = top * bot;
        wIn *= Math.min(1, b.w * 1.4);
        if (wIn <= 0) continue;
        cr += (b.col[0] - C_IDLE[0]) * wIn; cg += (b.col[1] - C_IDLE[1]) * wIn; cb += (b.col[2] - C_IDLE[2]) * wIn;
      }
      /* seams: a soft dark gap between neighbouring currents */
      var seam = 1;
      for (i = 1; i < keep.length; i++) { var sy = this.bands[keep[i]].y; seam = Math.min(seam, seamFloor + (1 - seamFloor) * smooth(sw * 0.12, sw, Math.abs(py - sy))); }
      /* top/bottom edge falloff */
      var edge = 0.78 + 0.22 * smooth(0, H * 0.12, Math.min(py, H - py));
      rows[r * 3] = cr * seam * edge; rows[r * 3 + 1] = cg * seam * edge; rows[r * 3 + 2] = cb * seam * edge;
    }
    var labelZone = this.mode === "band" ? 0.34 : 0.44;
    for (var cx = 0; cx < tw; cx++) {
      var u = (cx + 0.5) / tw;
      var vig = (0.34 + 0.66 * smooth(0.04, labelZone, u)) * (0.86 + 0.14 * smooth(0, 0.18, 1 - u));
      for (r = 0; r < th; r++) {
        var o = (r * tw + cx) * 4;
        d[o] = Math.min(255, rows[r * 3] * vig * 255);
        d[o + 1] = Math.min(255, rows[r * 3 + 1] * vig * 255);
        d[o + 2] = Math.min(255, rows[r * 3 + 2] * vig * 255);
        d[o + 3] = 255;
      }
    }
    this.tg.putImageData(this.img, 0, 0);

    /* overlay: names only (v15: no state-colour wash and no stuck haze behind the bands — the background between the lines stays
       flat; on the module's compressed USB picture those soft full-width ramps broke into stripes and rings) */
    var g = this.og, R = this.ratio;
    g.setTransform(R, 0, 0, R, 0, 0);
    g.clearRect(0, 0, Wd, H);
    /* names ride their own bands (the shared ambient treatment, as ribbons and wing): on the band's centre line,
       a state dot in front, homes staggered along x so neighbours never line up; a name that would touch another
       slides along its own band. Bands too thin to carry a name are counted in a quiet "+N more".
       Only in the (forced) band since v11: ambient draws no names — the stage carries the shared watermark and the clock. */
    var cutoff = 0, items = [], cand = [];
    for (i = 0; i < keep.length; i++) {
      b = this.bands[keep[i]];
      var vis = Math.min(1, b.w * 1.2);
      if (b.kind === "done") { var dd = wall - b.doneAtWall; vis *= dd < 4000 ? 1 : 1 - clamp01((dd - 4000) / 30000) * 0.85; }
      if (vis < 0.04) continue;
      if (b.h < 22) { if (b.live) cutoff++; continue; }
      cand.push({ b: b, vis: vis });
    }
    if (this.lbl && this.mode === "band") {
      var homes = W.AmbLabels.stagger(cand.map(function (c) { return { id: c.b.id, y: c.b.y + c.b.h / 2 }; }), 28, Wd * 0.4, 64);
      for (i = 0; i < cand.length; i++) {
        b = cand[i].b;
        if (!b.yAtF) b.yAtF = (function (bb) { return function () { return bb.y + bb.h / 2; }; })(b);
        items.push({ id: b.id, text: b.name, want: b.live, yAt: b.yAtF, home: homes[b.id], xLo: 18, xHi: Wd - 18,
          st: b.kind === "done" ? null : b.kind, lift: b.kind === "needs" ? 1 : 0, alpha: cand[i].vis * (b.kind === "stuck" ? 0.8 : 1) });
      }
      this.lbl.frame(g, items, dt / 1000, { bg: [8, 6, 5] });
    }
    if (cutoff > 0 && this.mode === "band") {
      g.font = "400 13px \"JetBrains Mono\", ui-monospace, Menlo, monospace"; g.textBaseline = "middle";
      g.textAlign = "right"; g.fillStyle = "rgba(255,232,217,0.3)";
      g.fillText("+" + cutoff + " more", Wd - 20, H - 12); g.textAlign = "left";
    }

    var ms = performance.now() - t0, s = this.stats;
    s.n++; s.ms += ms; if (ms > s.max) s.max = ms;
  };

  P.pick = function (x, yy) {
    for (var i = 0; i < this.order.length; i++) {
      var b = this.bands[this.order[i]];
      if (b && b.live && yy >= b.y && yy < b.y + b.h) return b.id;
    }
    return null;
  };

  /* test hook: the name boxes as drawn */
  P.labels = function () { return this.lbl ? this.lbl.boxes() : null; };

  (W.BoardAnims = W.BoardAnims || {})[KEY] = new Currents();
})();
</script>
<script id="amb-wells">
/* Flux wells: ambient animation for the agent board.
   Fluid: Flux by Sander Melnikov (MIT), github.com/sandydoo/flux, loaded from the local bundle (index.js + wasm).
   Flux colours each line from a VELOCITY-indexed lookup (texture(colorTexture, 0.5 * velocity + 0.5)),
   not from its screen position, so per-agent regions are drawn by a multiply "lens" canvas laid over the fluid:
   near-black everywhere, a feathered pool of the agent's state colour at each well. Lines light up only inside wells. */
(function () {
  var KEY = "wells";
  var FH = window.__fluxHost || (window.__fluxHost = { flux: null, ready: [], hooked: false, injected: false, paused: false, offset: 0, pausedAt: 0, lastT: 0 });
  // Capture the wasm-bindgen Flux instance BEFORE index.js loads (technique from probe-copper.html, extended):
  // the WebGPU path builds it via Object.create (static new -> __wrap), the WebGL2 path via a plain constructor,
  // which still passes through FinalizationRegistry.register(this, ...). Both hooks patch the shared prototype's animate.
  function hookProto(proto) {
    if (!proto || typeof proto.animate !== "function" || typeof proto.save_image !== "function" || proto.__fhHooked) return;
    proto.__fhHooked = true;
    var origAnimate = proto.animate;
    proto.animate = function (t) {
      FH.lastT = t;
      if (!FH.flux) {
        FH.flux = this;
        var q = FH.ready.splice(0);
        for (var i = 0; i < q.length; i++) { try { q[i](this); } catch (e) { console.log("wells ready error " + e); } }
      }
      if (FH.paused) return;
      return origAnimate.call(this, t - FH.offset);
    };
  }
  if (!FH.hooked) {
    FH.hooked = true;
    var origCreate = Object.create;
    Object.create = function (proto) { var o = origCreate.apply(Object, arguments); try { hookProto(proto); } catch (e) {} return o; };
    if (window.FinalizationRegistry) {
      var origReg = FinalizationRegistry.prototype.register;
      FinalizationRegistry.prototype.register = function (target) {
        try { if (target && typeof target === "object") hookProto(Object.getPrototypeOf(target)); } catch (e) {}
        return origReg.apply(this, arguments);
      };
    }
  }
  // The WebGL2 backend ignores grid/line settings pushed after construction, so the INITIAL settings must already be ours.
  // Elm hands them to index.js through ports.initFlux; its ports object is built by plain assignment, so a one-shot
  // Object.prototype setter can wrap initFlux.subscribe and swap in our settings before Flux is constructed.
  if (!FH.portHooked) {
    FH.portHooked = true;
    var unhook = function () { try { delete Object.prototype.initFlux; } catch (e) {} };
    try {
      Object.defineProperty(Object.prototype, "initFlux", { configurable: true, get: function () { return undefined; }, set: function (port) {
        if (port && typeof port.subscribe === "function") {   // Elm first registers an effect manager under the same key; wait for the port
          unhook();
          var sub = port.subscribe;
          port.subscribe = function (cb) {
            return sub.call(port, function (elmSettings) {
              var mine = FH.initSettings ? FH.initSettings() : null;
              if (mine && elmSettings) mine.colorMode = elmSettings.colorMode;
              FH.initApplied = !!mine;
              return cb(mine || elmSettings);
            });
          };
        }
        Object.defineProperty(this, "initFlux", { value: port, writable: true, configurable: true, enumerable: true });
      } });
    } catch (e) { console.log("wells port hook failed " + e); }
    setTimeout(unhook, 20000);
  }
  function injectFlux() {
    if (FH.injected || window.__fluxInjected) return;   /* one index.js per page, whichever Flux engine mounts first */
    FH.injected = window.__fluxInjected = true;
    var go = function () { var s = document.createElement("script"); s.src = (window.FLUX_BASE || "") + "index.js"; document.head.appendChild(s); };
    // index.js picks WebGPU whenever navigator.gpu exists, and panics if no adapter is granted. Fall back to WebGL2 then.
    FH.backend = "webgpu";
    if (!navigator.gpu) { FH.backend = "webgl2"; go(); return; }
    var forceGL = /[?&]gl=webgl2/.test(location.search);
    Promise.resolve(forceGL ? null : navigator.gpu.requestAdapter()).catch(function () { return null; }).then(function (ad) {
      if (!ad) { FH.backend = "webgl2"; try { Object.defineProperty(Navigator.prototype, "gpu", { get: function () { return undefined; }, configurable: true }); } catch (e) {} }
      go();
    });
  }

  // ---------- palette & helpers ----------
  function hex(h) { var n = parseInt(h.slice(1), 16); return [(n >> 16) & 255, (n >> 8) & 255, n & 255]; }
  var C = { copperA: hex("#eb670f"), copperB: hex("#ff9d6b"), amber: hex("#f3bb52"), rust: hex("#5a2a12"), cream: hex("#ffe8d9"), idle: hex("#120c08") };
  function mix(a, b, t) { return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]; }
  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function ease(t) { t = clamp(t, 0, 1); return t * t * (3 - 2 * t); }
  function hash(s) { var h = 2166136261; for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } return h >>> 0; }
  function h01(s, salt) { return (hash(s + "|" + salt) % 10000) / 10000; }
  function rgb(c, k, a) { return "rgba(" + Math.round(clamp(c[0] * k, 0, 255)) + "," + Math.round(clamp(c[1] * k, 0, 255)) + "," + Math.round(clamp(c[2] * k, 0, 255)) + "," + (a == null ? 1 : a) + ")"; }

  // Flux settings: sparse, slow silk. Noise and drift speed are eased between "live" and "all quiet".
  var BASE_CH = [{ scale: 2.5, multiplier: 1, offsetIncrement: 0.001 }, { scale: 15, multiplier: 0.7, offsetIncrement: 0.006 }, { scale: 30, multiplier: 0.49, offsetIncrement: 0.012 }];
  // The WebGL2 backend draws visibly longer/brighter lines than WebGPU at equal settings; GL = per-backend trim.
  function fluxSettings(noise, offK, band) {
    var gl = FH.backend === "webgl2";
    if (gl) noise *= 0.62;
    return {
      mode: "Normal", seed: null, fluidSize: 128, fluidFrameRate: 60, fluidTimestep: 1 / 60,
      viscosity: band ? 18 : 14, velocityDissipation: 0, pressureMode: { ClearWith: 0 }, diffusionIterations: 3, pressureIterations: 20,
      colorMode: { ImageFile: "/assets/flux/colors/copper.png" },
      lineLength: band ? 300 : (gl ? 320 : 400), lineWidth: band ? 5 : (gl ? 5 : 7), lineBeginOffset: 0.4, lineVariance: 0.45, gridSpacing: band ? 22 : 22,
      viewScale: 1.6, overallScale: 1, noiseMultiplier: noise,
      noiseChannels: BASE_CH.map(function (c) { return { scale: c.scale, multiplier: c.multiplier, offsetIncrement: c.offsetIncrement * offK }; })
    };
  }
  // Velocity-indexed colour lookup: near-white with a faint warm shimmer by direction, so the lens alone decides hue.
  function makeColorMap() {
    var c = document.createElement("canvas"); c.width = c.height = 500;
    var g = c.getContext("2d"), im = g.createImageData(500, 500), d = im.data;
    for (var y = 0; y < 500; y++) for (var x = 0; x < 500; x++) {
      var vx = x / 249.5 - 1, vy = y / 249.5 - 1, m = Math.sqrt(vx * vx + vy * vy), a = Math.atan2(vy, vx);
      var lum = 0.88 + 0.12 * (0.5 + 0.5 * Math.sin(a * 2)) + 0 * m;
      var i = (y * 500 + x) * 4;
      d[i] = 255 * lum; d[i + 1] = 238 * lum; d[i + 2] = 224 * lum; d[i + 3] = 255;
    }
    g.putImageData(im, 0, 0);
    return c;
  }

  var ACT_MS = 4000, DONE_MS = 30000, IN_MS = 2500, OUT_MS = 3000;
  var FLOOR = [13, 10, 8];         // lens value between wells: lines there drop to ~4-5%
  var LABEL_FONT = "13px ui-monospace, SFMono-Regular, Menlo, monospace";

  var A = {
    name: "Flux wells",
    host: null, cvFlux: null, cvLens: null, cvLab: null, gLens: null, gLab: null,
    w: 720, h: 720, ratio: 1, lensScale: 0.25, mode: "ambient", running: false, raf: 0,
    wells: {}, finished: {}, lastActivityAt: 0, calm: 0, pushedNoise: -1, pushedOff: -1, lastPush: 0, lastDrawT: -1, lastFrameT: 0,
    stats: { n: 0, sum: 0, max: 0 }, widths: {},

    mount: function (host) {
      this.host = host;
      host.style.position = "relative"; host.style.overflow = "hidden"; host.style.background = "#000"; host.style.isolation = "isolate";
      var fc = document.getElementById("canvas") || document.createElement("canvas"); fc.id = "canvas";   /* Flux stays bound to the first #canvas: reuse it */
      fc.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;background:#000";
      var hid = document.createElement("div"); hid.style.display = "none"; hid.setAttribute("aria-hidden", "true");
      if (!document.getElementById("controls")) { var ctl = document.createElement("div"); ctl.id = "controls"; hid.appendChild(ctl); }  // Elm replaces #controls; the hidden parent keeps its UI invisible
      var lens = document.createElement("canvas");
      lens.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;mix-blend-mode:multiply;pointer-events:none";
      var lab = document.createElement("canvas");
      lab.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;pointer-events:none";
      host.appendChild(fc); host.appendChild(hid); host.appendChild(lens); host.appendChild(lab);
      this.cvFlux = fc; this.cvLens = lens; this.cvLab = lab;
      this.gLens = lens.getContext("2d"); this.gLab = lab.getContext("2d");
      this.resize(host.clientWidth || 720, host.clientHeight || 720, window.devicePixelRatio || 1);
      var self = this;
      var onFlux = function (flux) {
        self.pushedNoise = -1; self.applyFlux(performance.now(), true);
        createImageBitmap(makeColorMap()).then(function (bmp) { flux.save_image(bmp); FH.colorApplied = (FH.colorApplied || 0) + 1; });
        // Re-assert after Elm's own initial settings/colour load may have landed.
        setTimeout(function () { self.pushedNoise = -1; self.applyFlux(performance.now(), true); createImageBitmap(makeColorMap()).then(function (bmp) { flux.save_image(bmp); FH.colorApplied = (FH.colorApplied || 0) + 1; }); }, 1500);
      };
      FH.initSettings = function () { return fluxSettings(0.3, 0.35, self.mode === "band"); };
      if (FH.flux) onFlux(FH.flux); else FH.ready.push(onFlux);
      injectFlux();
    },

    resize: function (cssW, cssH, ratio) {
      this.w = cssW; this.h = cssH; this.ratio = ratio || 1;
      if (!this.host) return;
      this.host.style.width = cssW + "px"; this.host.style.height = cssH + "px";
      this.cvLens.width = Math.max(8, Math.round(cssW * this.lensScale)); this.cvLens.height = Math.max(8, Math.round(cssH * this.lensScale));
      this.cvLab.width = Math.round(cssW * this.ratio); this.cvLab.height = Math.round(cssH * this.ratio);
      for (var id in this.wells) this.wells[id].placed = false;
    },

    setMode: function (m) {
      this.mode = m;
      if (!this.host) return;
      this.host.style.display = m === "inline" ? "none" : "";
      if (m === "band") this.resize(720, 120, this.ratio);
      else if (m === "ambient") this.resize(720, 720, this.ratio);
      this.pushedNoise = -1;
      if (m === "inline") this.pauseFlux(); else if (this.running && FH.paused) this.resumeFlux();
    },

    pauseFlux: function () { if (!FH.paused) { FH.paused = true; FH.pausedAt = FH.lastT; } },
    resumeFlux: function () { if (FH.paused) { FH.offset += Math.max(0, FH.lastT - FH.pausedAt); FH.paused = false; } },

    start: function () {
      if (this.running) return;
      this.running = true; this.resumeFlux();
      var self = this;
      var loop = function (t) { if (!self.running) return; self.draw(t); self.raf = requestAnimationFrame(loop); };
      this.raf = requestAnimationFrame(loop);
    },
    stop: function () { this.running = false; cancelAnimationFrame(this.raf); this.pauseFlux(); },

    classify: function (a) {
      var v = a.verdict, k = a.detail && a.detail.kind;
      if (a.group === "needs" && (v === "stuck" || k === "stuck")) return "stuck";
      if (a.group === "needs") return "needs";
      if (a.group === "working") return "working";
      if (a.group === "done") return "done";
      return "idle";
    },

    update: function (agents, now) {
      var t = performance.now(), seen = {};
      now = now || Date.now();
      var list = (agents || []).filter(function (a) { return a && !a.empty; });
      for (var i = 0; i < list.length; i++) {
        var a = list[i], st = this.classify(a), w = this.wells[a.id];
        if (st !== "done") delete this.finished[a.id];
        if (st === "idle" || (st === "done" && this.finished[a.id] && !w)) { if (w && !w.leaving) { w.leaving = t; } if (w) seen[a.id] = 1; continue; }
        seen[a.id] = 1;
        if (!w) {
          w = this.wells[a.id] = { id: a.id, name: a.name || a.id, state: st, born: t, since: t, actAt: -1e9, leaving: 0, x: 0, y: 0, placed: false,
            prevAge: a.ageMs, lastAct: now, shrink: 1, h: h01(a.id, "c"), ph1: h01(a.id, "p") * 6.283, ph2: h01(a.id, "q") * 6.283 };
          if (a.ageMs != null && a.ageMs < 4000) { w.actAt = t; this.lastActivityAt = t; }
          if (a.activity && a.activity.length) w.lastAct = Math.max.apply(null, a.activity);
        } else {
          if (w.leaving) { w.leaving = 0; w.born = t - IN_MS * w.presence; }
          var act = false;
          if (a.activity && a.activity.length) { var mx = Math.max.apply(null, a.activity); if (mx > w.lastAct) { act = true; w.lastAct = mx; } }
          else if (a.ageMs != null && w.prevAge != null && a.ageMs + 1000 < w.prevAge) act = true;
          w.prevAge = a.ageMs;
          if (act) { w.actAt = t; this.lastActivityAt = t; }
        }
        w.name = a.name || a.id;
        if (w.state !== st) { w.state = st; w.since = t; }
      }
      for (var id in this.wells) if (!seen[id] && !this.wells[id].leaving) this.wells[id].leaving = t;
    },

    // ---------- per-frame model ----------
    frameModel: function (t) {
      var out = [], band = this.mode === "band";
      var baseR = band ? 46 : 100;
      for (var id in this.wells) {
        var w = this.wells[id];
        var pin = ease((t - w.born) / IN_MS), pout = w.leaving ? 1 - ease((t - w.leaving) / OUT_MS) : 1;
        var col, b, r = 1, age = t - w.since;
        var la = 1;
        if (w.state === "working") { col = mix(C.copperA, C.copperB, w.h); b = 0.74 + 0.1 * w.h; }
        else if (w.state === "needs") { col = C.amber; b = 0.9 + 0.14 * Math.sin(t / 10000 * 6.283); r = 1.06; }
        else if (w.state === "stuck") { col = C.rust; b = 1.4; r = 1 - 0.4 * ease(age / 8000); }
        else { // done: cream cools to 25% in 6 s, then fades out over the rest of 30 s
          col = C.cream;
          b = age < 6000 ? 0.76 - 0.38 * ease(age / 6000) : 0.38 * (1 - ease((age - 6000) / (DONE_MS - 6000)));
          la = clamp(b / 0.38, 0, 1);
          r = 1 - 0.12 * ease(age / DONE_MS);
          if (age > DONE_MS) { delete this.wells[id]; this.finished[id] = 1; continue; }
        }
        var ae = t - w.actAt, act = 0;
        if (ae >= 0 && ae < ACT_MS) act = ae < 700 ? ease(ae / 700) : 0.5 + 0.5 * Math.cos((ae - 700) / (ACT_MS - 700) * Math.PI);
        if (w.state === "working" || w.state === "needs") { r *= 1 + 0.15 * act; b *= 1 + 0.25 * act; }
        var p = pin * pout;
        if (w.leaving && t - w.leaving > OUT_MS) { delete this.wells[id]; continue; }
        if (band) b *= 0.7;
        out.push({ w: w, col: col, b: b * p * (FH.backend === "webgl2" ? 0.72 : 1), r: baseR * r * (0.75 + 0.25 * p), p: p * la });
      }
      // at most MAX pools: needs > stuck > working > done, older first (stable)
      var MAX = band ? 8 : 7, PR = { needs: 0, stuck: 1, working: 2, done: 3 };
      this.hidden = 0;
      if (out.length > MAX) {
        out.sort(function (a, b) { return (PR[a.w.state] - PR[b.w.state]) || (a.w.born - b.w.born); });
        this.hidden = out.length - MAX;
        out = out.slice(0, MAX);
      }
      return out;
    },

    layout: function (items, t, dt) {
      var W = this.w, H = this.h, band = this.mode === "band", i, j;
      items.sort(function (a, b) { return a.w.h - b.w.h; });
      if (band) {
        for (i = 0; i < items.length; i++) { items[i].tx = W * (i + 0.5) / items.length; items[i].ty = H / 2; }
      } else {
        // loose 3x3 grid; the cell comes from the id hash (probing to a free cell), plus a stable jitter
        var taken = {}, cells = [0, 1, 2, 3, 4, 5, 6, 7, 8];
        var byId = items.slice().sort(function (a, b) { return a.w.born - b.w.born; });
        for (i = 0; i < byId.length; i++) {
          var it = byId[i], w = it.w;
          if (w.cell == null || taken[w.cell]) {
            var c0 = hash(w.id) % 9, k = 0;
            while (taken[(c0 + k * 5) % 9] && k < 9) k++;
            w.cell = (c0 + k * 5) % 9;
          }
          taken[w.cell] = 1;
          var cx = w.cell % 3, cy = Math.floor(w.cell / 3);
          it.tx = W * (0.19 + 0.31 * cx) + (h01(w.id, "jx") - 0.5) * 50;
          it.ty = H * (0.17 + 0.31 * cy) + (h01(w.id, "jy") - 0.5) * 40;
        }
      }
      var k2 = 1 - Math.exp(-dt / 2500);
      for (i = 0; i < items.length; i++) {
        var o = items[i];
        if (!o.w.placed) { o.w.x = o.tx; o.w.y = o.ty; o.w.placed = true; }
        o.w.x += (o.tx - o.w.x) * k2; o.w.y += (o.ty - o.w.y) * k2;
      }
      // keep pools apart: centre distance >= rA + rB + gap (soft, a few iterations)
      var gap = band ? 16 : 40;
      for (var it2 = 0; it2 < 3; it2++) {
        for (i = 0; i < items.length; i++) for (j = i + 1; j < items.length; j++) {
          var A1 = items[i].w, B1 = items[j].w, dx = B1.x - A1.x, dy = B1.y - A1.y, d = Math.sqrt(dx * dx + dy * dy) || 0.01;
          var need = (items[i].r + items[j].r) * 0.82 + gap;
          if (d < need) { var push = (need - d) * 0.5 * 0.5, ux = dx / d, uy = dy / d; A1.x -= ux * push; A1.y -= uy * push; B1.x += ux * push; B1.y += uy * push; }
        }
        for (i = 0; i < items.length; i++) {
          var m = band ? items[i].r * 0.6 : items[i].r * 0.62;
          items[i].w.x = clamp(items[i].w.x, m, W - m); items[i].w.y = clamp(items[i].w.y, band ? H / 2 : m, band ? H / 2 : H - m - 18);
        }
      }
      // 60-s Lissajous drift, <= 20 px
      var amp = band ? 6 : 14;
      for (i = 0; i < items.length; i++) {
        var q = items[i];
        q.x = q.w.x + amp * Math.sin(t / 60000 * 6.283 + q.w.ph1);
        q.y = q.w.y + amp * Math.sin(t / 30000 * 6.283 + q.w.ph2);
      }
    },

    applyFlux: function (t, force) {
      var flux = FH.flux; if (!flux) return;
      var band = this.mode === "band";
      var noise = band ? 0.16 : 0.3 - 0.12 * this.calm;           // 0.30 live -> 0.18 quiet (line opacity follows speed, so not lower)
      var offK = band ? 0.25 : 0.35 - 0.35 * 0.7 * this.calm;      // x0.35 live -> x0.105 quiet (x0.3): the field itself evolves slowly
      if (!force && Math.abs(noise - this.pushedNoise) < 0.006 && Math.abs(offK - this.pushedOff) < 0.01) return;
      if (!force && t - this.lastPush < 700) return;
      this.pushedNoise = noise; this.pushedOff = offK; this.lastPush = t;
      try { flux.settings = fluxSettings(noise, offK, band); } catch (e) { console.log("wells settings error " + e); }
    },

    draw: function (t) {
      if (!this.host || this.mode === "inline") return;
      if (t == null) t = performance.now();
      if (Math.abs(t - this.lastDrawT) < 2) return;               // drawn this frame already
      var t0 = performance.now();
      var dt = this.lastDrawT < 0 ? 16 : clamp(t - this.lastDrawT, 0, 100);
      this.lastDrawT = t;
      var items = this.frameModel(t);
      this.layout(items, t, dt);
      // calm: nobody needs you, nobody stuck, no activity for 20 s
      var alarm = items.some(function (o) { return o.w.state === "needs" || o.w.state === "stuck"; });
      var quiet = !alarm && (t - this.lastActivityAt > 20000);
      this.calm += ((quiet ? 1 : 0) - this.calm) * (1 - Math.exp(-dt / 6000));
      this.applyFlux(t, false);

      // lens (multiply over the fluid; low-res, upscaled: it is all soft gradients)
      var g = this.gLens, s = this.lensScale, LW = this.cvLens.width, LH = this.cvLens.height, i;
      var floorK = 1 + 0.15 * this.calm;
      g.globalCompositeOperation = "source-over";
      g.fillStyle = rgb(FLOOR, floorK, 1); g.fillRect(0, 0, LW, LH);
      g.globalCompositeOperation = "lighter";
      for (i = 0; i < items.length; i++) {
        var o = items[i]; if (o.b <= 0.002) continue;
        var x = o.x * s, y = o.y * s, r = o.r * s, k = o.b;
        var gr = g.createRadialGradient(x, y, 0, x, y, r);
        gr.addColorStop(0, rgb(o.col, k, 1)); gr.addColorStop(0.45, rgb(o.col, k * 0.9, 1));
        gr.addColorStop(0.75, rgb(o.col, k * 0.38, 1)); gr.addColorStop(1, "rgba(0,0,0,1)");
        g.fillStyle = gr; g.fillRect(x - r, y - r, r * 2, r * 2);
      }

      // v15: no haze behind a pool any more (a soft radial glow over the background broke into rings on the module's compressed USB
      // picture): a pool is only where its lines are lit (the lens above). v11: no names and no "+N more" in ambient (the stage carries
      // the shared watermark and the clock), so drawLabels below is dormant and the label layer stays clear
      var L = this.gLab;
      L.setTransform(1, 0, 0, 1, 0, 0); L.clearRect(0, 0, this.cvLab.width, this.cvLab.height);
      var ms = performance.now() - t0;
      this.stats.n++; this.stats.sum += ms; if (ms > this.stats.max && this.stats.n > 30) this.stats.max = ms;
      this.lastItems = items;
    },

    drawLabels: function (L, items) {
      L.font = LABEL_FONT; L.textBaseline = "top"; L.textAlign = "left";
      var boxes = [], i, W = this.w, H = this.h, self = this;
      var lab = items.filter(function (o) { return o.p > 0.05; }).map(function (o) {
        var name = o.w.name.replace(/\s+/g, " ").trim(); if (name.length > 30) name = name.slice(0, 29) + "…";
        var tag = o.w.state === "needs" ? "needs you" : o.w.state === "stuck" ? "stuck" : o.w.state === "done" ? "done" : "";
        var key = name + "|" + tag, wd = self.widths[key];
        if (!wd) { wd = self.widths[key] = [L.measureText(name).width, tag ? L.measureText(tag).width : 0]; }
        var bw = Math.max(wd[0], wd[1]), bh = tag ? 31 : 15;
        var x = clamp(o.x - bw / 2, 16, W - 16 - bw), y = o.y + o.r * 0.6 + 4;
        return { o: o, name: name, tag: tag, wd: wd, x: x, y: y, w: bw, h: bh };
      }).sort(function (a, b) { return a.y - b.y; });
      for (i = 0; i < lab.length; i++) {
        var b = lab[i], moved = true, guard = 0;
        while (moved && guard++ < 12) {
          moved = false;
          for (var j = 0; j < boxes.length; j++) {
            var c = boxes[j];
            if (b.x < c.x + c.w + 8 && b.x + b.w + 8 > c.x && b.y < c.y + c.h + 3 && b.y + b.h + 3 > c.y) { b.y = c.y + c.h + 4; moved = true; }
          }
        }
        b.y = Math.min(b.y, H - 16 - b.h);
        boxes.push(b);
        var a = Math.min(1, b.o.p);
        L.fillStyle = "rgba(255,232,217," + (0.45 * a).toFixed(3) + ")";
        L.fillText(b.name, b.x + (b.w - b.wd[0]) / 2, b.y);
        if (b.tag) {
          var tc = b.o.w.state === "needs" ? "rgba(243,187,82," + (0.62 * a).toFixed(3) + ")" : b.o.w.state === "stuck" ? "rgba(176,96,58," + (0.6 * a).toFixed(3) + ")" : "rgba(255,232,217," + (0.28 * a).toFixed(3) + ")";
          L.fillStyle = tc; L.fillText(b.tag, b.x + (b.w - b.wd[1]) / 2, b.y + 16);
        }
      }
    },

    pick: function (x, y) {
      var items = this.lastItems || [];
      for (var i = items.length - 1; i >= 0; i--) {
        var o = items[i], dx = x - o.x, dy = y - o.y;
        if (dx * dx + dy * dy <= o.r * o.r * 0.5) return { id: o.w.id, name: o.w.name, state: o.w.state };
      }
      return null;
    }
  };
  (window.BoardAnims = window.BoardAnims || {})[KEY] = A;
})();
</script>
<script id="amb-sectors">
(function () {
  "use strict";
  var KEY = "sectors";
  var G = window;

  /* ---------- Flux capture: must be installed before index.js runs ---------- */
  if (!G.__fluxHook) {
    var HK = G.__fluxHook = { inst: null, waiters: [], paused: false, pauseAt: 0, pausedTotal: 0 };
    var isFluxProto = function (p) { return !!p && typeof p.animate === "function" && typeof p.save_image === "function"; };
    var patchProto = function (p) {
      if (p.__ambHooked) return;
      p.__ambHooked = true;
      var origAnimate = p.animate;
      p.animate = function (t) {
        if (!HK.inst) {
          HK.inst = this;
          var w = HK.waiters.splice(0);
          for (var i = 0; i < w.length; i++) { try { w[i](this); } catch (e) { console.log("flux waiter error " + e); } }
        }
        if (HK.paused) return;
        return origAnimate.call(this, t - HK.pausedTotal);
      };
    };
    /* WebGPU backend: wasm-bindgen __wrap uses Object.create(Flux.prototype) */
    var origCreate = Object.create;
    Object.create = function (proto) {
      var o = origCreate.apply(Object, arguments);
      if (isFluxProto(proto)) patchProto(proto);
      return o;
    };
    /* WebGL2 backend: plain constructor, but it always registers with a FinalizationRegistry */
    if (typeof FinalizationRegistry !== "undefined") {
      var origRegister = FinalizationRegistry.prototype.register;
      FinalizationRegistry.prototype.register = function (target) {
        try { var p = target && Object.getPrototypeOf(target); if (isFluxProto(p)) patchProto(p); } catch (e) {}
        return origRegister.apply(this, arguments);
      };
    }
  }
  var HOOK = G.__fluxHook;

  /* index.js picks WebGPU whenever navigator.gpu exists and panics if no adapter is granted;
     probe first and hide navigator.gpu so it falls back to WebGL2 instead. */
  function loadFluxOnce() {
    if (G.__fluxScriptInjected || G.__fluxInjected) return;   /* one index.js per page, whichever Flux engine mounts first */
    G.__fluxScriptInjected = G.__fluxInjected = true;
    var inject = function () {
      var s = document.createElement("script");
      s.src = (G.FLUX_BASE || "") + "index.js";
      HOOK.backend = navigator.gpu ? "webgpu" : "webgl2";
      document.head.appendChild(s);
    };
    var hideGpu = function () { try { Object.defineProperty(navigator, "gpu", { value: undefined, configurable: true }); } catch (e) {} };
    if (!navigator.gpu || G.FLUX_FORCE_WEBGL) { if (navigator.gpu) hideGpu(); inject(); return; }
    var done = false;
    var go = function (ok) { if (done) return; done = true; if (!ok) hideGpu(); inject(); };
    setTimeout(function () { go(false); }, 1500);
    navigator.gpu.requestAdapter().then(function (ad) { go(!!ad); }, function () { go(false); });
  }

  /* ---------- helpers ---------- */
  function clamp(x, a, b) { return x < a ? a : x > b ? b : x; }
  function lerp(a, b, t) { return a + (b - a) * t; }
  function smooth(e0, e1, x) { var t = clamp((x - e0) / (e1 - e0), 0, 1); return t * t * (3 - 2 * t); }
  function hex(h) { return [parseInt(h.slice(1, 3), 16), parseInt(h.slice(3, 5), 16), parseInt(h.slice(5, 7), 16)]; }
  function mix(a, b, t) { return [lerp(a[0], b[0], t), lerp(a[1], b[1], t), lerp(a[2], b[2], t)]; }
  function scale(c, k) { return [c[0] * k, c[1] * k, c[2] * k]; }
  function rgba(c, a) { return "rgba(" + Math.round(c[0]) + "," + Math.round(c[1]) + "," + Math.round(c[2]) + "," + a + ")"; }

  var C_COPPER = hex("#eb670f"), C_COPPER_HI = hex("#ff9d6b"), C_AMBER = hex("#f3bb52"),
      C_RUST = hex("#5a2a12"), C_CREAM = hex("#ffe8d9"), C_IDLE = hex("#120c08"), C_VOID = [5, 3, 2];
  var MONO = 'ui-monospace, "SF Mono", Menlo, Consolas, monospace';

  var CORE_R = 90;          /* near-black core, stage px */
  var RIM_RX = 150, RIM_RY = 185; /* label rim (ellipse) */
  var CX = 440 / 720, CY = 360 / 720; /* centre, normalised */
  var LOW = 128;            /* low-res tint side, CSS-upscaled */
  var MAP = 500;            /* Flux colour image side */
  var BREATH_MS = 10000;    /* needs-you breathing period */
  var DONE_FADE_MS = 30000;
  var BURST_MS = 4000;
  var TINT_GAIN = 1.35;     /* tint multiplies Flux lines whose own peak luminance is ~0.75 */

  function baseSettings() {
    return {
      mode: "Normal", seed: null, fluidSize: 128, fluidFrameRate: 60, fluidTimestep: 1 / 60,
      viscosity: 9, velocityDissipation: 0, pressureMode: { ClearWith: 0 }, diffusionIterations: 3, pressureIterations: 20,
      colorMode: { ImageFile: "/assets/flux/colors/copper.png" },
      lineLength: 420, lineWidth: 7, lineBeginOffset: 0.4, lineVariance: 0.5, gridSpacing: 22, viewScale: 1.6, overallScale: 1,
      noiseMultiplier: 0.28,
      noiseChannels: [
        { scale: 2.5, multiplier: 1, offsetIncrement: 0.001 },
        { scale: 15, multiplier: 0.7, offsetIncrement: 0.006 },
        { scale: 30, multiplier: 0.49, offsetIncrement: 0.012 }
      ]
    };
  }

  var A = {
    name: "Sectors",
    host: null, fluxCanvas: null, overlay: null, octx: null,
    w: 720, h: 720, ratio: 1, mode: "ambient",
    agents: {}, order: [], running: false, raf: 0,
    quiet: 0, quietTarget: 0, lastSettingsAt: 0, pushedNoise: -1, pushedOffset: -1, pushedMode: "",
    lastMapAt: 0, mapBusy: false, lastOvAt: 0, lastDrawT: 0, fluxReady: false,
    low: null, lowCtx: null, lowImg: null, map: null, mapCtx: null, geo: null, labels: [],
    stats: { ovAvg: 0, ovMax: 0, ovN: 0, mapAvg: 0, mapMax: 0, mapN: 0 },

    mount: function (host) {
      this.host = host;
      host.style.position = host.style.position || "relative";
      host.style.overflow = "hidden";
      host.style.background = "#000";
      var fc = document.getElementById("canvas");
      if (!fc) {
        fc = document.createElement("canvas");
        fc.id = "canvas";
      }
      fc.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;display:block;background:#000;opacity:0;transition:opacity 2.5s ease";
      host.appendChild(fc);
      this.fluxCanvas = fc;
      if (!document.getElementById("controls")) {
        var ctl = document.createElement("div");
        ctl.id = "controls";
        ctl.style.display = "none";
        host.appendChild(ctl);
      }
      /* Tint layer: Flux colours a line by its DIRECTION (the colour image is indexed by velocity, verified),
         not by position. So Flux draws neutral silk and this low-res region map multiplies colour onto it:
         lines inside an agent's wedge take that agent's state colour, near-black tint hides them. */
      this.low = document.createElement("canvas");
      this.low.width = this.low.height = LOW;
      this.low.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none;mix-blend-mode:multiply";
      host.appendChild(this.low);
      this.lowCtx = this.low.getContext("2d");
      this.lowImg = this.lowCtx.createImageData(LOW, LOW);
      var ov = document.createElement("canvas");
      ov.style.cssText = "position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none";
      host.appendChild(ov);
      this.overlay = ov;
      this.octx = ov.getContext("2d");
      var self = this;
      if (HOOK.inst) self.onFlux(HOOK.inst); else HOOK.waiters.push(function (f) { self.onFlux(f); });
      var r = host.getBoundingClientRect();
      this.resize(host.clientWidth || r.width || 720, host.clientHeight || r.height || 720, G.devicePixelRatio || 1);
      loadFluxOnce();
    },

    onFlux: function (f) {
      this.flux = f;
      this.fluxReady = true;
      this.pushSettings(true);
      this.pushSheen();
      this.paintMap(performance.now(), true);
      var fc = this.fluxCanvas;
      setTimeout(function () { fc.style.opacity = "1"; }, 400);
    },

    resize: function (cssW, cssH, ratio) {
      this.w = cssW; this.h = cssH; this.ratio = ratio || 1;
      if (this.host) { this.host.style.width = cssW + "px"; this.host.style.height = cssH + "px"; }
      if (this.overlay) {
        this.overlay.width = Math.round(cssW * this.ratio);
        this.overlay.height = Math.round(cssH * this.ratio);
      }
      this.buildGeo();
      this.lastOvAt = 0;
      this.lastMapAt = 0;
    },

    /* per-pixel geometry of the low-res map, in stage px */
    buildGeo: function () {
      var n = LOW * LOW, ang = new Float32Array(n), rad = new Float32Array(n), ell = new Float32Array(n), u = new Float32Array(n);
      var cx = CX * this.w, cy = CY * this.h;
      for (var j = 0; j < LOW; j++) {
        for (var i = 0; i < LOW; i++) {
          var k = j * LOW + i;
          var x = (i + 0.5) / LOW * this.w, y = (j + 0.5) / LOW * this.h;
          var dx = x - cx, dy = y - cy;
          var a = Math.atan2(dx, -dy); if (a < 0) a += Math.PI * 2;
          ang[k] = a;
          rad[k] = Math.sqrt(dx * dx + dy * dy);
          ell[k] = Math.sqrt((dx / RIM_RX) * (dx / RIM_RX) + (dy / RIM_RY) * (dy / RIM_RY));
          u[k] = x;
        }
      }
      this.geo = { ang: ang, rad: rad, ell: ell, x: u };
    },

    setMode: function (m) {
      this.mode = m;
      this.lastOvAt = 0; this.lastMapAt = 0;
      if (m === "inline") { this.stop(); if (this.octx) this.octx.clearRect(0, 0, this.overlay.width, this.overlay.height); return; }
      this.pushSettings(true);
    },

    /* ---------- data ---------- */
    update: function (list, now) {
      now = now || Date.now();
      var seen = {}, idx = 0, i;
      for (i = 0; i < (list || []).length; i++) {
        var a = list[i];
        if (!a || a.empty) continue;
        var kind = null, g = a.group;
        if (g === "working") kind = "working";
        else if (g === "needs") kind = (a.detail && (a.detail.kind === "stuck" || a.detail.kind === "error")) ? "stuck" : "needs";
        else if (g === "done") kind = "done";
        else if (g === "idle") kind = (a.ageMs != null && a.ageMs < 600000) ? "idle" : null;
        if (!kind) continue;
        var lastAct = now - (a.ageMs || 0);
        var s = this.agents[a.id];
        if (!s) {
          s = this.agents[a.id] = { id: a.id, w: 0, wT: 1, kind: kind, lastAct: lastAct, burstAt: -1e15, doneAt: 0, maxAct: 0, col: null, rank: idx };
          if ((a.ageMs || 0) < 4000) s.burstAt = lastAct;
          if (this.order.indexOf(a.id) < 0) this.order.push(a.id);
        }
        s.name = String(a.name || "agent").replace(/\s+/g, " ").trim().slice(0, 80);
        s.rank = idx++;
        if (kind === "done" && s.kind !== "done") s.doneAt = s.kind ? now : lastAct;
        if (kind === "done" && !s.doneAt) s.doneAt = lastAct;
        s.kind = kind;
        if (lastAct > s.lastAct + 1500) s.burstAt = lastAct;
        s.lastAct = Math.max(s.lastAct, lastAct);
        if (a.activity && a.activity.length) {
          var mx = Math.max.apply(null, a.activity);
          if (s.maxAct && mx > s.maxAct) s.burstAt = Math.max(s.burstAt, mx);
          s.maxAct = mx;
        }
        s.wT = (kind === "done" && now - s.doneAt > DONE_FADE_MS + 6000) ? 0 : 1;
        seen[a.id] = 1;
      }
      for (var id in this.agents) if (!seen[id]) this.agents[id].wT = 0;
      /* keep board order: present agents by rank, leaving ones keep their slot */
      var self = this;
      var present = this.order.filter(function (id) { return seen[id]; }).sort(function (x, y) { return self.agents[x].rank - self.agents[y].rank; });
      var out = [], pi = 0;
      for (i = 0; i < this.order.length; i++) { var oid = this.order[i]; if (!this.agents[oid]) continue; out.push(seen[oid] ? present[pi++] : oid); }
      this.order = out;
      var quietNow = true;
      for (id in this.agents) { var q = this.agents[id]; if (q.wT > 0 && now - Math.max(q.lastAct, q.burstAt) < 5000) quietNow = false; }
      this.quietTarget = quietNow ? 1 : 0;
      this.now = now;
      this.nowAt = performance.now();
    },

    wallNow: function (tMs) { return (this.now || Date.now()) + (tMs - (this.nowAt || tMs)); },

    /* current colour of an agent region (brightness baked in) */
    targetColour: function (s, now) {
      var c, since = now - s.lastAct;
      var burst = now - s.burstAt, env = 0;
      if (burst >= 0 && burst < BURST_MS) env = burst < 800 ? smooth(0, 800, burst) : 1 - smooth(800, BURST_MS, burst);
      if (s.kind === "working") {
        var rec = Math.exp(-since / 60000);
        c = scale(mix(C_COPPER, C_COPPER_HI, 0.25 + 0.5 * rec), 0.35 + 0.2 * rec + 0.25 * env);
      } else if (s.kind === "needs") {
        var br = 0.45 + 0.08 * Math.sin(now / BREATH_MS * Math.PI * 2);
        c = scale(C_AMBER, br + 0.2 * env);
      } else if (s.kind === "stuck") {
        c = scale(C_RUST, 0.85 + 0.25 * env);
      } else if (s.kind === "done") {
        var d = now - s.doneAt;
        if (d < 5000) c = scale(C_CREAM, lerp(0.5, 0.25, smooth(0, 5000, d)));
        else c = mix(scale(C_CREAM, 0.25), C_IDLE, smooth(5000, 5000 + DONE_FADE_MS, d));
      } else {
        c = mix(C_IDLE, scale(C_COPPER, 0.3), env * 0.8);
      }
      return c;
    },

    sectors: function () {
      var list = [], tot = 0, i;
      for (i = 0; i < this.order.length; i++) { var s = this.agents[this.order[i]]; if (s && s.w > 0.004) { list.push(s); tot += s.w; } }
      var a0 = 0, out = [];
      for (i = 0; i < list.length; i++) {
        var span = list[i].w / tot;
        out.push({ s: list[i], a0: a0, a1: a0 + span });
        a0 += span;
      }
      return out;
    },

    tick: function (tMs) {
      var dt = this.lastDrawT ? Math.min(0.25, (tMs - this.lastDrawT) / 1000) : 0;
      this.lastDrawT = tMs;
      var now = this.wallNow(tMs), id;
      for (id in this.agents) {
        var s = this.agents[id];
        s.w += (s.wT - s.w) * (1 - Math.exp(-dt / 1.3));
        if (s.wT === 0 && s.w < 0.004) { delete this.agents[id]; this.order.splice(this.order.indexOf(id), 1); continue; }
        var tc = this.targetColour(s, now);
        if (!s.col) s.col = tc; else s.col = mix(s.col, tc, 1 - Math.exp(-dt / 0.6));
      }
      this.quiet += (this.quietTarget - this.quiet) * (1 - Math.exp(-dt / 3));
      return now;
    },

    /* ---------- region tint (multiply layer) ---------- */
    paintMap: function (tMs, force) {
      if (!this.geo) return;
      if (!force && tMs - this.lastMapAt < 66) return;
      this.lastMapAt = tMs;
      var t0 = performance.now();
      var secs = this.sectors(), n = secs.length, g = this.geo, d = this.lowImg.data;
      var band = this.mode === "band", TAU = Math.PI * 2, W = this.w, H = this.h;
      var bands = [], i, k;
      for (i = 0; i < n; i++) bands.push({ a0: secs[i].a0 * TAU, a1: secs[i].a1 * TAU, x0: secs[i].a0 * W, x1: secs[i].a1 * W, c: secs[i].s.col || C_IDLE, kind: secs[i].s.kind });
      var FE = band ? 26 : 34;
      var GAIN = TINT_GAIN * (HOOK.backend === "webgl2" ? 0.7 : 1); /* WebGL2 build keeps its denser default grid */
      for (k = 0; k < LOW * LOW; k++) {
        var r = C_VOID[0], gg = C_VOID[1], b = C_VOID[2];
        if (n) {
          var si = 0, edge = 1, prof, hiMix = 0;
          if (band) {
            var x = g.x[k];
            while (si < n - 1 && x > bands[si].x1) si++;
            if (n > 1) edge = smooth(0, FE, Math.min(x - bands[si].x0, bands[si].x1 - x));
            var yy = (Math.floor(k / LOW) + 0.5) / LOW;
            prof = 0.9 * (1 - smooth(0.2, 0.5, Math.abs(yy - 0.45)) * 0.6);
          } else {
            var a = g.ang[k], rr = g.rad[k], e = g.ell[k];
            while (si < n - 1 && a > bands[si].a1) si++;
            if (n > 1) edge = smooth(0, FE, Math.min(a - bands[si].a0, bands[si].a1 - a) * Math.max(rr, 60));
            prof = smooth(CORE_R, CORE_R + 80, rr) * (1 - 0.8 * smooth(0.95, 1.9, e));
            hiMix = smooth(0.4, 1.1, e);
          }
          var c = bands[si].c, f = edge * prof * GAIN;
          if (bands[si].kind === "working") { var lift = 1 + 0.12 * hiMix; r = c[0] * f * lift; gg = c[1] * f * lift; b = c[2] * f * lift; }
          else { r = c[0] * f; gg = c[1] * f; b = c[2] * f; }
          r = Math.max(r, C_VOID[0]); gg = Math.max(gg, C_VOID[1]); b = Math.max(b, C_VOID[2]);
        }
        var p = k * 4;
        d[p] = r; d[p + 1] = gg; d[p + 2] = b; d[p + 3] = 255;
      }
      /* keep the silk out from under the names: soft dark pad behind each label */
      var LB = this.labels || [], sx = LOW / W, sy = LOW / H;
      for (i = 0; i < LB.length; i++) {
        var bx = LB[i].box; if (!bx) continue;
        var i0 = Math.max(0, Math.floor((bx[0] - 14) * sx)), i1 = Math.min(LOW - 1, Math.ceil((bx[2] + 14) * sx));
        var j0 = Math.max(0, Math.floor((bx[1] - 14) * sy)), j1 = Math.min(LOW - 1, Math.ceil((bx[3] + 14) * sy));
        for (var jj = j0; jj <= j1; jj++) for (var ii = i0; ii <= i1; ii++) {
          var px = (ii + 0.5) / sx, py = (jj + 0.5) / sy;
          var ddx = Math.max(bx[0] - px, 0, px - bx[2]), ddy = Math.max(bx[1] - py, 0, py - bx[3]);
          var m = lerp(0.18, 1, smooth(2, 12, Math.max(ddx, ddy)));
          var q = (jj * LOW + ii) * 4;
          d[q] = Math.max(C_VOID[0], d[q] * m); d[q + 1] = Math.max(C_VOID[1], d[q + 1] * m); d[q + 2] = Math.max(C_VOID[2], d[q + 2] * m);
        }
      }
      this.lowCtx.putImageData(this.lowImg, 0, 0);
      var ms = performance.now() - t0, st = this.stats;
      st.mapN++; st.mapAvg += (ms - st.mapAvg) / Math.min(st.mapN, 60); st.mapMax = Math.max(st.mapMax, ms);
    },

    /* Flux colour image = direction lookup. A neutral, slightly warm luminance wheel: lines turning through
       the current catch a little more or less light, like silk. Pushed once. */
    pushSheen: function () {
      var c = document.createElement("canvas");
      c.width = c.height = MAP;
      var x = c.getContext("2d"), img = x.createImageData(MAP, MAP), d = img.data;
      for (var j = 0; j < MAP; j++) for (var i = 0; i < MAP; i++) {
        var u = i / (MAP - 1) - 0.5, v = j / (MAP - 1) - 0.5, r = Math.sqrt(u * u + v * v);
        var ang = Math.atan2(v, u);
        var l = (0.62 + 0.38 * smooth(0.02, 0.5, r)) * (0.86 + 0.14 * Math.cos(ang * 2 + 0.6));
        var p = (j * MAP + i) * 4;
        d[p] = 255 * l; d[p + 1] = 246 * l; d[p + 2] = 236 * l; d[p + 3] = 255;
      }
      x.putImageData(img, 0, 0);
      var self = this;
      createImageBitmap(c).then(function (bmp) { try { self.flux.save_image(bmp); self.sheenApplied = (self.sheenApplied || 0) + 1; } catch (e) { console.log("save_image " + e); } });
    },

    /* Flux re-ramps its noise after every settings write, so a tweened stream of writes starves the field
       (verified: it went black). Push only on a settled state change: calm <-> all quiet, or a mode switch. */
    pushSettings: function (force) {
      if (!this.fluxReady) return;
      var band = this.mode === "band", t = performance.now();
      var want = (this.quietTarget ? "q" : "c") + this.mode;
      if (want !== this.wantKey) { this.wantKey = want; this.wantSince = t; }
      if (!force) {
        if (want === this.pushedKey) return;
        if (t - this.wantSince < 2500 || t - this.lastSettingsAt < 8000) return;
      }
      var quiet = this.quietTarget === 1;
      var nm = quiet ? 0.2 : 0.28;
      var oi = (quiet ? 0.3 : 0.5) * (band ? 0.8 : 1);
      var s = baseSettings();
      s.noiseMultiplier = nm;
      /* the WebGL2 build has no noiseMultiplier field (its schema stops at viewScale + noiseChannels), so fold it in */
      var gl = HOOK.backend === "webgl2";
      for (var i = 0; i < s.noiseChannels.length; i++) {
        s.noiseChannels[i].offsetIncrement *= oi;
        if (gl) s.noiseChannels[i].multiplier *= nm / 0.45;
      }
      if (band) { s.lineLength = 360; s.lineWidth = 5; s.viscosity = 12; }
      try { this.flux.settings = s; } catch (e) { console.log("settings " + e); }
      /* line grid (gridSpacing) is only rebuilt on resize: nudge one after the first write and on mode switches */
      if (force || want.slice(1) !== (this.pushedKey || "").slice(1)) {
        /* resize() takes LOGICAL (CSS) size + ratio and sets the canvas to size*ratio itself: passing canvas.width here
           multiplied the canvas by devicePixelRatio on every call (5760x5760 on a Retina window). */
        try { this.flux.resize(this.w + 1, this.h, G.devicePixelRatio || 1); this.flux.resize(this.w, this.h, G.devicePixelRatio || 1); } catch (e) {}
      }
      this.lastSettingsAt = t; this.pushedKey = want; this.pushCount = (this.pushCount || 0) + 1;
    },

    /* ---------- overlay ---------- */
    wrap: function (ctx, text, maxW, maxLines) {
      var words = text.split(" "), lines = [], cur = "";
      for (var i = 0; i < words.length; i++) {
        var tryS = cur ? cur + " " + words[i] : words[i];
        if (ctx.measureText(tryS).width <= maxW) { cur = tryS; continue; }
        if (cur) lines.push(cur);
        cur = words[i];
        if (lines.length === maxLines) break;
      }
      if (lines.length < maxLines && cur) lines.push(cur);
      var used = lines.join(" ").length;
      var truncated = used < text.length;
      for (var j = 0; j < lines.length; j++) {
        var ln = lines[j];
        var last = j === lines.length - 1;
        if (ctx.measureText(ln).width > maxW || (last && truncated)) {
          while (ln.length > 1 && ctx.measureText(ln + "…").width > maxW) ln = ln.slice(0, -1);
          lines[j] = ln.replace(/\s+$/, "") + "…";
        }
      }
      return lines.slice(0, maxLines);
    },

    drawOverlay: function (tMs) {
      var ctx = this.octx, R = this.ratio, W = this.w, H = this.h;
      if (!ctx) return;
      if (tMs - this.lastOvAt < 66) return;
      this.lastOvAt = tMs;
      var t0 = performance.now();
      ctx.setTransform(R, 0, 0, R, 0, 0);
      ctx.clearRect(0, 0, W, H);
      if (this.mode === "inline") return;
      var secs = this.sectors(), now = this.wallNow(tMs), i, L = [];
      if (this.mode === "band") {
        /* band: one name per sector along the bottom edge, a state dot in front */
        ctx.font = "11px " + MONO;
        ctx.textBaseline = "alphabetic";
        for (i = 0; i < secs.length; i++) {
          var sc = secs[i], s = sc.s, vis = smooth(0.35, 0.9, s.w);
          if (vis <= 0.01) continue;
          var labA = (s.kind === "needs" ? 0.58 : s.kind === "idle" || s.kind === "stuck" ? 0.36 : 0.45) * vis;
          if (s.kind === "done") labA *= 1 - 0.5 * smooth(5000, 5000 + DONE_FADE_MS, now - s.doneAt);
          var dotC = s.kind === "needs" ? C_AMBER : s.kind === "stuck" ? [150, 80, 45] : s.kind === "working" ? C_COPPER_HI : C_CREAM;
          var dotA = (s.kind === "needs" ? 0.75 : s.kind === "idle" ? 0.25 : 0.5) * vis;
          var x0 = sc.a0 * W, x1 = sc.a1 * W;
          var lines = this.wrap(ctx, s.name, Math.max(10, x1 - x0 - 26), 1);
          var bw = lines.length ? ctx.measureText(lines[0]).width : 0;
          L.push({ dot: [x0 + 10, H - 14], x: x0 + 18, y: H - 10, lines: lines, align: "left", a: labA, dc: dotC, da: dotA, box: [x0 + 6, H - 22, x0 + 18 + bw, H - 6], s: s });
        }
        for (i = 0; i < L.length; i++) {
          var l = L[i];
          ctx.fillStyle = rgba(l.dc, l.da);
          ctx.beginPath(); ctx.arc(l.dot[0], l.dot[1], 2, 0, Math.PI * 2); ctx.fill();
          ctx.textAlign = l.align;
          ctx.fillStyle = rgba(C_CREAM, l.a);
          ctx.fillText(l.lines[0] || "", l.x, l.y);
        }
      } else {
        /* ambient (v11): no names, dots or leaders — the stage carries the shared watermark and the clock. Only the faint rim arc
           per sector stays: where a wedge's silk is still, its arc still says whose space it is. No label boxes, so no dark pads */
        var cxa = CX * W, cya = CY * H;
        for (i = 0; i < secs.length; i++) {
          var sa = secs[i], kd = sa.s.kind, visA = smooth(0.35, 0.9, sa.s.w), gap = Math.min(0.012, (sa.a1 - sa.a0) * 0.15);
          if (visA <= 0.01) continue;
          var arcA = kd === "needs" ? 0.26 + 0.1 * Math.sin(now / BREATH_MS * Math.PI * 2) : kd === "working" ? 0.16 : kd === "stuck" ? 0.2 : kd === "done" ? 0.14 * (1 - smooth(5000, 5000 + DONE_FADE_MS, now - sa.s.doneAt)) : 0.06;
          var arcC = kd === "needs" ? C_AMBER : kd === "stuck" ? [150, 80, 45] : kd === "working" ? C_COPPER : C_CREAM;
          ctx.strokeStyle = rgba(arcC, arcA * visA);
          ctx.lineWidth = 1.5;
          ctx.beginPath();
          ctx.ellipse(cxa, cya, RIM_RX, RIM_RY, 0, (sa.a0 + gap) * Math.PI * 2 - Math.PI / 2, (sa.a1 - gap) * Math.PI * 2 - Math.PI / 2);
          ctx.stroke();
        }
      }
      this.labels = L;
      var ms = performance.now() - t0, st = this.stats;
      st.ovN++; st.ovAvg += (ms - st.ovAvg) / Math.min(st.ovN, 60); st.ovMax = Math.max(st.ovMax, ms);
    },

    /* push labels apart vertically where they share horizontal space; >= 16 px line pitch kept by the 2 px gap */
    resolve: function (L, W, H) {
      function xr(l, ctx) { var w = 0; for (var i = 0; i < l.lines.length; i++) w = Math.max(w, ctx.measureText(l.lines[i]).width); return l.align === "left" ? [l.x, l.x + w] : l.align === "right" ? [l.x - w, l.x] : [l.x - w / 2, l.x + w / 2]; }
      var ctx = this.octx, i, j, it;
      for (i = 0; i < L.length; i++) L[i].xr = xr(L[i], ctx);
      for (it = 0; it < 30; it++) {
        var moved = false;
        L.sort(function (p, q) { return p.top - q.top; });
        for (i = 0; i < L.length; i++) for (j = i + 1; j < L.length; j++) {
          var p = L[i], q = L[j];
          if (p.xr[1] + 6 < q.xr[0] || q.xr[1] + 6 < p.xr[0]) continue;
          var over = p.top + p.h + 2 - q.top;
          if (over > 0) { p.top -= over / 2; q.top += over / 2; moved = true; }
        }
        for (i = 0; i < L.length; i++) { L[i].top = clamp(L[i].top, 12, H - 12 - L[i].h); }
        if (!moved) break;
      }
    },

    /* ---------- loop ---------- */
    draw: function (tMs) {
      if (this.mode === "inline") return;
      this.tick(tMs);
      this.paintMap(tMs, false);
      this.pushSettings(false);
      this.drawOverlay(tMs);
    },
    start: function () {
      if (HOOK.paused) { HOOK.pausedTotal += performance.now() - HOOK.pauseAt; HOOK.paused = false; }
      if (this.running) return;
      this.running = true;
      var self = this;
      var loop = function (t) { if (!self.running) return; self.draw(t); self.raf = requestAnimationFrame(loop); };
      this.raf = requestAnimationFrame(loop);
    },
    stop: function () {
      this.running = false;
      cancelAnimationFrame(this.raf);
      if (!HOOK.paused) { HOOK.paused = true; HOOK.pauseAt = performance.now(); }
    },
    pick: function (x, y) {
      var secs = this.sectors(), i;
      if (!secs.length) return null;
      if (this.mode === "band") {
        var u = x / this.w;
        for (i = 0; i < secs.length; i++) if (u >= secs[i].a0 && u <= secs[i].a1) return secs[i].s.id;
        return null;
      }
      var dx = x - CX * this.w, dy = y - CY * this.h;
      if (Math.sqrt(dx * dx + dy * dy) < CORE_R) return null;
      var a = Math.atan2(dx, -dy); if (a < 0) a += Math.PI * 2;
      a /= Math.PI * 2;
      for (i = 0; i < secs.length; i++) if (a >= secs[i].a0 && a <= secs[i].a1) return secs[i].s.id;
      return null;
    }
  };

  (G.BoardAnims = G.BoardAnims || {})[KEY] = A;
})();
</script>
<script id="anim-wing">
(function () {
  "use strict";
  /* THE WING, ALIVE — a silk ribbon bound to live agents.
     Ruling lines of a twisted 3D ribbon (projected obliquely, sheen lobe on the seam, copper LUT,
     soft thread-end fade) flowing into the signet. The ribbon width is split into bundles,
     one per active agent (order = hash of agent.id). Canvas 2D, batched strokes, no per-frame allocation. */
  var REG = (window.BoardAnims = window.BoardAnims || {});
  var SIGNET_D = "M21.77,12.02c-.53-.83-1.09-1.6-1.68-2.33-.01-.02-.03-.03-.04-.05C15.85,4.37,10.21,1.34,4.3.38c-.4-.07-.8-.13-1.2-.18-.08,0-.15-.02-.23-.03C2.27.11,1.67.06,1.07.03.81.02.55,0,.3,0c-.1,0-.2,0-.3,0v1.03c1.07.02,2.15.1,3.23.27.26.05.51.1.77.16,2.87.83,5.58,2.49,7.8,5.1,2.46,2.92,3.66,6.32,3.82,9.69-2.49-2.67-5.69-4.76-9.42-5.92-2.07-.64-4.15-.95-6.19-.99v.96c1.93.08,3.9.42,5.87,1.07,4.02,1.33,7.33,3.86,9.71,7.03-.17,2.02-.69,3.99-1.54,5.81-3.04-4.28-8-7.26-14.03-7.3v1c5.9.18,10.57,3.4,13.22,7.83-2.65,4.43-7.31,7.65-13.22,7.83v1c6.04-.03,10.99-3.02,14.03-7.3.85,1.82,1.38,3.79,1.54,5.81-2.38,3.17-5.69,5.7-9.71,7.03-1.97.65-3.94.99-5.87,1.07v.96c2.04-.04,4.12-.34,6.19-.99,3.74-1.16,6.94-3.25,9.42-5.92-.16,3.37-1.36,6.77-3.82,9.69-2.22,2.62-4.93,4.28-7.8,5.1-.26.06-.51.11-.77.16-1.08.17-2.16.25-3.23.27v1.03c.1,0,.2,0,.3,0,.26,0,.52-.02.77-.03.6-.03,1.2-.07,1.8-.14.08,0,.15-.02.23-.03.4-.05.8-.1,1.2-.17,5.9-.96,11.55-3.99,15.75-9.25.01-.02.03-.03.04-.05.59-.74,1.15-1.51,1.68-2.33,2.76-4.19,4.02-8.97,3.98-13.73.04-4.76-1.23-9.54-3.98-13.73ZM13.74,6.82c.86.86,1.68,1.8,2.43,2.85,2.78,3.91,3.83,8.39,3.48,12.73-.63-1.46-1.43-2.85-2.37-4.14.26-3.88-.8-7.92-3.53-11.44ZM15.02,25.75c.92-1.62,1.58-3.39,1.95-5.22.94,1.64,1.66,3.4,2.12,5.22-.46,1.83-1.18,3.58-2.12,5.22-.37-1.83-1.03-3.6-1.95-5.22ZM13.74,44.67c2.74-3.52,3.8-7.55,3.53-11.44.95-1.29,1.74-2.68,2.37-4.14.35,4.33-.7,8.82-3.48,12.73-.75,1.05-1.57,1.99-2.43,2.85ZM16.4,43.71c.3-.35.6-.7.88-1.08,3.96-5.23,4.88-11.34,3.5-16.89,1.38-5.55.46-11.67-3.5-16.89-.28-.37-.58-.73-.88-1.08,4.87,4.63,7.55,11.29,7.64,17.97-.09,6.68-2.77,13.33-7.64,17.97Z";
  var SIG_W = 25.75, SIG_H = 51.49;

  var STUCK_MS = 180000;      // "working" but silent this long = stuck
  var DONE_MS = 20000;        // a done bundle cools and fades over this
  var MAX_LANES = 14;
  var Q = 9;                  // intensity levels per (lane, zone) stroke bucket
  var ZONES = 3;              // along the ribbon: body / approach / signet end

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { var t = clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); }
  function hashStr(s) {
    var h = 2166136261 >>> 0;
    for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619) >>> 0; }
    h ^= h >>> 13; h = Math.imul(h, 1274126177) >>> 0; h ^= h >>> 16;
    return (h >>> 0) / 4294967296;
  }

  // colour LUT from the original silk (intensity 0..1 -> sRGB 0..255); the preset rebuilds it around its own accent
  var CU = [235, 103, 15], CU2 = [255, 157, 107], CRM = [255, 232, 217], NB = [0.62, 0.50, 0.42];
  var KN = null, LUT = new Float32Array(256 * 3);
  function buildLut() {
    function sc(c, f) { return [c[0] * f, c[1] * f, c[2] * f]; }
    // the needs body: the accent muted towards grey (copper gives the original 0.62 / 0.50 / 0.42)
    NB = [CU[0] / 255 * 0.5 + 0.31, CU[1] / 255 * 0.5 + 0.30, CU[2] / 255 * 0.5 + 0.39];
    var d1 = sc(CU, 0.2), d2 = sc(CU, 0.49), d3 = sc(CU, 0.81), hi = [CRM[0] + (255 - CRM[0]) * 0.6, CRM[1] + (255 - CRM[1]) * 0.6, CRM[2] + (255 - CRM[2]) * 0.6];
    KN = [[0, 0, 0, 0], [0.05, d1[0], d1[1], d1[2]], [0.14, d2[0], d2[1], d2[2]], [0.3, d3[0], d3[1], d3[2]], [0.46, CU[0], CU[1], CU[2]], [0.68, CU2[0], CU2[1], CU2[2]], [0.88, CRM[0], CRM[1], CRM[2]], [1, hi[0], hi[1], hi[2]]];
    for (var k = 0; k < 256; k++) {
      var x = k / 255, j = 0;
      while (j < KN.length - 2 && KN[j + 1][0] < x) j++;
      var a = KN[j], b = KN[j + 1], f = clamp((x - a[0]) / (b[0] - a[0]), 0, 1);
      LUT[k * 3] = a[1] + (b[1] - a[1]) * f; LUT[k * 3 + 1] = a[2] + (b[2] - a[2]) * f; LUT[k * 3 + 2] = a[3] + (b[3] - a[3]) * f;
    }
  }
  buildLut();

  // per-mode geometry, in design px of the mode's own box. labels = the calm, flat start of each lane (the shape);
  // names = whether names ride it. Since v11 ambient draws no names and no signet: the stage carries the shared watermark and the clock.
  // N = ruling lines (threads) along the ribbon, lw = their width, aMin + aGain * intensity = the opacity of one thread (default 0.05 + 0.62).
  // Ambient (19.10): 300 threads of 0.9 px at 5-60% opacity sat ~1.8 device px apart on the module (pageZoom 800/720) and ran into one
  // copper haze once the USB link softened them; 140 threads of 1.4 px (~1.56 device px), ~3.9 device px apart, each one bright enough to stand alone
  var CFG = {
    band: { W: 720, H: 120, N: 210, path: [[-4, 60], [240, 60], [470, 60], [664, 60]], amp: 15, hBase: 40, hStart: 40, hEnd: 27, K: 1.55,
      rampIn: 0.14, endFlat: 1, rampOut: 0.22, sag: 26, lw: 0.85, alpha: 1, signet: { h: 64, cx: 688, cy: 60 }, endFade: 0.35, endFadeW: 0.05, halo: 20, labels: false, pulseMs: 7000, waveK: 1 },
    ambient: { W: 720, H: 720, N: 140, path: [[24, 505], [250, 540], [330, 360], [516, 360]], amp: 20, hBase: 108, hStart: 150, hEnd: 44, K: 0.95,
      rampIn: 0.2, endFlat: 1, rampOut: 0.2, sag: 120, lw: 1.4, alpha: 1, aMin: 0.14, aGain: 0.9, signet: null, endFade: 0.8, endFadeW: 0.2, halo: 44, labels: true, names: false, pulseMs: 8000, waveK: 1 },
    inline: { W: 656, H: 36, N: 170, path: [[0, 18], [218, 18], [438, 18], [656, 18]], amp: 1.5, hBase: 12.5, hStart: 12.5, hEnd: 12.5, K: 3.4,
      rampIn: 0.06, endFlat: 0, rampOut: 0.1, sag: 6, lw: 0.8, alpha: 1, signet: null, endFade: 0.5, endFadeW: 0.06, halo: 16, labels: false, pulseMs: 5200, waveK: 2.2 }
  };

  // light from top-front, as in the original
  var LX1 = -0.45 / 1.1180, LX2 = 1.0 / 1.1180, SIN_THETA = 0.85;

  function sprite(r, g, b) {
    var c = document.createElement("canvas"); c.width = c.height = 128;
    var x = c.getContext("2d"), gr = x.createRadialGradient(64, 64, 0, 64, 64, 64);
    gr.addColorStop(0, "rgba(" + r + "," + g + "," + b + ",1)");
    gr.addColorStop(0.35, "rgba(" + r + "," + g + "," + b + ",0.38)");
    gr.addColorStop(1, "rgba(" + r + "," + g + "," + b + ",0)");
    x.fillStyle = gr; x.fillRect(0, 0, 128, 128);
    return c;
  }

  function create() {
    var S = {
      canvas: null, ctx: null, mode: "band", cfg: CFG.band, cssW: 720, cssH: 120, ratio: 1,
      lanes: [], byId: Object.create(null), order: [], running: false, raf: 0, tmo: 0, lastFrame: -1e9,
      lastT: -1, clock: 0, tau: 0, tauF: 0, speed: 0.12, dim: 0.35, act: 0, quietTarget: true,
      sprites: null, signet: null, endFade: 0.5, endFadeW: 0.06, dirty: true, labelFont: "400 13px \"JetBrains Mono\", ui-monospace, \"SF Mono\", Menlo, monospace",
      seq: 0, overflow: 0, overflowNames: [], tip: null, aggBox: null, aggA: 0, aggTxt: "", hideEvents: 0, placed: [], nL: 0
    };
    // geometry buffers (sized for the largest mode)
    var NMAX = 320;
    var gx = new Float32Array(NMAX), gy = new Float32Array(NMAX), gnx = new Float32Array(NMAX), gny = new Float32Array(NMAX);
    var grx = new Float32Array(NMAX), gry = new Float32Array(NMAX), gh = new Float32Array(NMAX), glit = new Float32Array(NMAX), gu = new Float32Array(NMAX), gfade = new Float32Array(NMAX);
    var SEG_CAP = NMAX * 48;
    var sx0 = new Float32Array(SEG_CAP), sy0 = new Float32Array(SEG_CAP), sx1 = new Float32Array(SEG_CAP), sy1 = new Float32Array(SEG_CAP);
    var sb = new Uint16Array(SEG_CAP), sorder = new Uint32Array(SEG_CAP);
    var NBK = MAX_LANES * ZONES * Q;   // bucket count (NB, the needs-body colour, lives above: the same name here hid it and turned every lane black)
    var bcount = new Uint32Array(NBK), bstart = new Uint32Array(NBK + 1), bfill = new Uint32Array(NBK);
    var laneV0 = new Float32Array(MAX_LANES), laneV1 = new Float32Array(MAX_LANES), laneGain = new Float32Array(MAX_LANES);
    var laneEndX = new Float32Array(MAX_LANES), laneEndY = new Float32Array(MAX_LANES), laneLX = new Float32Array(MAX_LANES), laneLY = new Float32Array(MAX_LANES);
    var SAMP = 24, laneSamp = new Float32Array(MAX_LANES * SAMP * 2);
    // each lane's centre line along the calm left stretch (its name rides on it)
    var NLMAX = 100, NLc = 0, laneCX = new Float32Array(MAX_LANES * NLMAX), laneCY = new Float32Array(MAX_LANES * NLMAX), laneBoost = new Float32Array(MAX_LANES);
    var pulU = new Float32Array(MAX_LANES * 8), pulA = new Float32Array(MAX_LANES * 8), pulN = new Uint8Array(MAX_LANES);
    var colR = new Float32Array(MAX_LANES * ZONES), colG = new Float32Array(MAX_LANES * ZONES), colB = new Float32Array(MAX_LANES * ZONES), colW = new Float32Array(MAX_LANES);

    function newLane(a) {
      var nm = String(a.name || "agent").replace(/\s+/g, " ").trim();
      return { id: a.id, name: nm, label: nm.length > 24 ? nm.slice(0, 23) + "…" : nm, hash: hashStr(String(a.id)),
        w: 0, wT: 1, mix: [0, 0, 0, 0], tgt: [1, 0, 0, 0], prevAge: null, prevWf: null, lastAct: null, doneStart: 0, isDone: false,
        pT: new Float64Array(8), pA: new Float32Array(8), pi: 0, seen: 0,
        seq: S.seq++, lhold: 0, la: 0, lf: 0, lfT: 0, lhome: -1, lhomeT: 0, lang: 0, lcf: 1, lhi: 0, lq: null, lA: 0, ltw: 0, ltext: "", lfor: "", boostAt: -1e9 };
    }
    function pulse(l, amp) { l.pT[l.pi] = S.clock; l.pA[l.pi] = amp; l.pi = (l.pi + 1) & 7; }
    function classify(a) {
      var k = a.detail && a.detail.kind;
      if (a.group !== "needs" && a.group !== "working" && a.group !== "done") return -1;   // idle / terminal: never woven in
      if ((k === "stuck" || k === "error") && a.group !== "done") return 2;
      if (a.group === "working") return (a.ageMs != null && a.ageMs > STUCK_MS) ? 2 : 0;
      if (a.group === "needs") return 1;
      if (a.group === "done") return 3;
      return -1;
    }
    var serial = 0;
    function update(agents, now) {
      serial++;
      if (S.lastT < 0) S.clock = performance.now();
      var list = Array.isArray(agents) ? agents : [];
      var count = 0;
      S.overflow = 0; S.overflowNames = [];
      for (var i = 0; i < list.length; i++) {
        var a = list[i];
        if (!a || a.empty || a.id == null) continue;
        var st = classify(a);
        if (st < 0) continue;
        var l = S.byId[a.id];
        if (!l) {
          if (st === 3 && (a.ageMs || 0) > DONE_MS) continue;   // finished long ago: not in the ribbon
          if (count >= MAX_LANES || S.lanes.length >= MAX_LANES) { S.overflow++; S.overflowNames.push(String(a.name || a.id).replace(/\s+/g, " ").trim()); continue; }
          l = newLane(a); S.byId[a.id] = l; S.lanes.push(l); S.dirty = true;
          if (st === 0) pulse(l, 0.9);                           // a new working agent enters with one pulse
        }
        count++;
        l.seen = serial; l.name = String(a.name || l.name).replace(/\s+/g, " ").trim();
        var tg = l.tgt; tg[0] = tg[1] = tg[2] = tg[3] = 0; tg[st] = 1;
        if (st === 3) {
          if (!l.isDone) { l.isDone = true; l.doneStart = S.clock - Math.min(DONE_MS, a.ageMs || 0); }
          l.wT = (S.clock - l.doneStart) > DONE_MS ? 0 : 1;
        } else { l.isDone = false; l.wT = 1; }
        if (Array.isArray(a.activity)) {
          // real event times: any timestamp newer than the last one we saw is a pulse
          var mx = l.lastAct == null ? -Infinity : l.lastAct, nmx = mx;
          for (var q = 0; q < a.activity.length; q++) { var ta = +a.activity[q]; if (ta > nmx) nmx = ta; }
          if (l.lastAct != null && nmx > mx && st !== 3) pulse(l, st === 0 ? 1 : 0.55);
          if (nmx !== -Infinity) l.lastAct = nmx;
        } else if (l.prevAge != null && a.ageMs != null && a.ageMs < l.prevAge - 400 && st !== 3) {
          // activity = ageMs dropped since the previous poll
          pulse(l, st === 0 ? 1 : 0.55);
        }
        l.prevAge = a.ageMs;
        var wd = 0, wfs = a.workflows || [];
        for (var w = 0; w < wfs.length; w++) wd += wfs[w].done || 0;
        if (l.prevWf != null && wd > l.prevWf) pulse(l, 1.25);  // a workflow child finished
        l.prevWf = wd;
      }
      for (var j = 0; j < S.lanes.length; j++) if (S.lanes[j].seen !== serial) S.lanes[j].wT = 0;
      if (S.dirty) { S.order = S.lanes.slice().sort(function (p, q) { return p.hash - q.hash; }); S.dirty = false; }
      if (!S.running) paint();
    }

    function bez(p, t, k) { var m = 1 - t; return m * m * m * p[0][k] + 3 * m * m * t * p[1][k] + 3 * m * t * t * p[2][k] + t * t * t * p[3][k]; }
    function bezD(p, t, k) { var m = 1 - t; return 3 * m * m * (p[1][k] - p[0][k]) + 6 * m * t * (p[2][k] - p[1][k]) + 3 * t * t * (p[3][k] - p[2][k]); }

    function geometry(t) {
      var c = S.cfg, N = c.N, P = c.path, tf = S.tauF, tt = S.tau;
      var omegaPhase = tt; // already integrated in radians
      for (var i = 0; i < N; i++) {
        var u = (i + 0.5) / N;
        gu[i] = u;
        var bx = bez(P, u, 0), by = bez(P, u, 1), tx = bezD(P, u, 0), ty = bezD(P, u, 1);
        var tl = Math.hypot(tx, ty) || 1; tx /= tl; ty /= tl;
        var nx = -ty, ny = tx;
        var env = sstep(0, 0.16, u) * (1 - sstep(0.62, 1, u));
        var a1 = 6.2832 * (1.05 * c.waveK * u - 0.11 * tf) + 0.8, a2 = 6.2832 * (0.45 * c.waveK * u + 0.09 * tf) + 2.1;
        var off = c.amp * env * (0.64 * Math.sin(a1) + 0.36 * Math.sin(a2));
        var x = bx + nx * off, y = by + ny * off;
        // ribbon frame tilt from the undulation (derivative of the offset)
        var doff = c.amp * env * (0.64 * Math.cos(a1) * 6.2832 * 1.05 * c.waveK + 0.36 * Math.cos(a2) * 6.2832 * 0.45 * c.waveK) / (tl || 1);
        var dx = tx + nx * doff, dy = ty + ny * doff, dl = Math.hypot(dx, dy) || 1; dx /= dl; dy /= dl;
        nx = -dy; ny = dx;
        // twist everywhere; both ends are held flat by blending the ruling vector toward the normal
        // (a held end shows a real half-twist as an edge-on pinch, never a loop)
        var phi = 6.2832 * c.K * u - omegaPhase + 0.6 * Math.sin(6.2832 * (0.6 * u - 0.06 * tf));
        var skew = 0.3 + 0.25 * Math.sin(6.2832 * 0.4 * u + 0.1 * tf);
        var cp = Math.cos(phi), sp = Math.sin(phi);
        var k = sp * SIN_THETA + skew;
        var wF = Math.max(1 - sstep(0, c.rampIn, u), c.endFlat * sstep(1 - c.rampOut, 1, u)), wT = 1 - wF;
        grx[i] = (cp * nx + k * dx) * wT + nx * wF; gry[i] = (cp * ny + k * dy) * wT + ny * wF;
        gx[i] = x; gy[i] = y; gnx[i] = nx; gny[i] = ny;
        var h = c.hBase * (0.88 + 0.12 * Math.sin(6.2832 * 0.3 * u + 1.0));
        h = c.hStart + (h - c.hStart) * sstep(0, c.rampIn * 1.3, u);
        gh[i] = h + (c.hEnd - h) * sstep(0.7, 1, u);
        var ndl = -sp * LX1 + cp * LX2;
        var s5 = sp > 0 ? sp * sp * sp * sp * sp : 0;
        var lit = 0.2 + 0.9 * Math.pow(ndl > 0 ? ndl : 0, 1.5) + 0.2 * (ndl < 0 ? -ndl * ndl * ndl : 0) + 0.95 * s5;
        lit = lit * wT + 0.96 * wF;
        glit[i] = lit > 1.35 ? 1 : lit / 1.35;
        gfade[i] = (c.labels ? 0.45 + 0.55 * sstep(0, 0.12, u) : sstep(0, 0.05, u)) * (1 - c.endFade * sstep(1 - c.endFadeW, 1, u));
      }
    }

    function laneColours() {
      // lane colour per zone = blend of state colours; zone 2 (signet end) turns amber for needs
      var L = S.order;
      for (var li = 0; li < L.length && li < MAX_LANES; li++) {
        var m = L[li].mix, ws = m[0] + m[1] + m[2] + m[3] || 1;
        var w0 = m[0] / ws, w1 = m[1] / ws, w2 = m[2] / ws, w3 = m[3] / ws;
        for (var z = 0; z < ZONES; z++) {
          var amb = w1 * (z === 0 ? 0.12 : z === 1 ? 0.55 : 1);
          var rest = w1 - amb;
          // working: copper (LUT handles brightness), needs body: muted copper-grey, stuck: dusky red, done: cream
          colR[li * 3 + z] = w0 * 1 + rest * NB[0] + amb * 243 / 255 + w2 * 0.95 + w3 * CRM[0] / 255;
          colG[li * 3 + z] = w0 * 1 + rest * NB[1] + amb * 187 / 255 + w2 * 0.42 + w3 * CRM[1] / 255;
          colB[li * 3 + z] = w0 * 1 + rest * NB[2] + amb * 82 / 255 + w2 * 0.37 + w3 * CRM[2] / 255;
        }
        colW[li] = w0;
      }
    }

    // ---------- names ride their own lanes (ambient) ----------
    // Same treatment as the ribbons ambient: a name sits on the calm, still-flat start of its own lane,
    // rotated to the wing's slope there (max 12 deg), led by a small state dot (amber needs you, copper
    // working, rust stuck), 40% cream (60% while active or waiting for you) with a 3 px dark halo.
    // Spatial neighbours are staggered along the lane. Placement runs in arrival order: a later name that
    // would touch an earlier one slides along its own lane (x only, first right, then back toward the start,
    // never through another name) until clear, and glides back when the way is free. A name with no clear
    // spot fades out early and returns once one frees up. In 1.5 s, out 2 s, never a jump.
    var LEAD = 9, HH = 9, PADX = 12, PADY = 4, MAXANG = 12 * Math.PI / 180, QC = new Float64Array(11);
    var CREAM_RGB = "255,232,217", HALO_RGB = "20,19,18";
    function boostOf(l) { var a = performance.now() - l.boostAt; return a < 0 || a > 2000 ? 0 : sstep(0, 150, a) * (1 - sstep(1400, 2000, a)); }
    function labelOf(ctx, l) {
      if (l.lfor === l.name) return l.ltext;
      var s = l.name;
      if (s.length > 24) { var cut = s.slice(0, 24), sp = cut.lastIndexOf(" "); s = (sp >= 12 ? cut.slice(0, sp) : cut.slice(0, 23)).replace(/[\s,.:;·-]+$/, "") + "…"; }
      if (ctx.measureText(s).width > 180) { while (s.length > 2 && ctx.measureText(s + "…").width > 180) s = s.slice(0, -1); s = s.replace(/\s+$/, "") + "…"; }
      l.ltext = s; l.lfor = l.name; l.ltw = ctx.measureText(s).width;
      return s;
    }
    // a name whose dot sits at float sample f of lane li: out[0..7] corners, out[8] angle, out[9..10] anchor
    function laneBox(li, f, tw, ang, out, padX, padY) {
      var b = li * NLMAX, i = Math.floor(f);
      if (i < 0) i = 0; if (i > NLc - 2) i = NLc - 2;
      var u = clamp(f - i, 0, 1), ax = laneCX[b + i] + (laneCX[b + i + 1] - laneCX[b + i]) * u, ay = laneCY[b + i] + (laneCY[b + i + 1] - laneCY[b + i]) * u;
      // the slope of the wing's calm left stretch, shared by every lane (a single lane's own heading
      // swings with the twist and would fan the names across each other)
      if (ang == null) ang = S.lAng;
      var c = Math.cos(ang), s = Math.sin(ang), a0 = -7 - padX, a1 = LEAD + tw + 3 + padX, hh = HH + padY;
      out[0] = ax + c * a0 + s * hh; out[1] = ay + s * a0 - c * hh;
      out[2] = ax + c * a1 + s * hh; out[3] = ay + s * a1 - c * hh;
      out[4] = ax + c * a1 - s * hh; out[5] = ay + s * a1 + c * hh;
      out[6] = ax + c * a0 - s * hh; out[7] = ay + s * a0 + c * hh;
      out[8] = ang; out[9] = ax; out[10] = ay;
      return out;
    }
    function sepAxis(P, Q, k) {
      var nx = P[2 * k + 1] - P[2 * k + 3], ny = P[2 * k + 2] - P[2 * k], pa = 1e9, pb = -1e9, qa = 1e9, qb = -1e9;
      for (var j = 0; j < 4; j++) {
        var p = P[2 * j] * nx + P[2 * j + 1] * ny, q = Q[2 * j] * nx + Q[2 * j + 1] * ny;
        if (p < pa) pa = p; if (p > pb) pb = p; if (q < qa) qa = q; if (q > qb) qb = q;
      }
      return pb < qa || qb < pa;
    }
    function quadsOverlap(P, Q) { return !(sepAxis(P, Q, 0) || sepAxis(P, Q, 1) || sepAxis(Q, P, 0) || sepAxis(Q, P, 1)); }
    function clearOf(q) { for (var j = 0; j < S.placed.length; j++) if (quadsOverlap(q, S.placed[j].q)) return false; return true; }
    function spotClear(li, l, d, px, py) {
      laneBox(li, l.lhome + d, l.ltw, null, QC, px, py);
      // only where the wing runs within 12 deg of level (its calm left stretch, u <= 0.2)
      if (QC[9] < 16 || QC[9] + LEAD + l.ltw > S.cfg.W - 18 || l.lhome + d > S.cfg.N * 0.2) return false;
      return clearOf(QC);
    }
    function wayClear(li, l, from, to) {
      var st = to > from ? 4 : -4;
      for (var f = from + st; st > 0 ? f < to : f > to; f += st) if (!spotClear(li, l, f, 2, 2)) return false;
      return true;
    }
    function wrap(ctx, text, maxW) {
      var words = String(text).split(" "), lines = [], cur = "";
      for (var i = 0; i < words.length; i++) {
        var w = words[i], tryS = cur ? cur + " " + w : w;
        if (ctx.measureText(tryS).width <= maxW) { cur = tryS; continue; }
        if (cur) lines.push(cur);
        cur = w;
        while (ctx.measureText(cur).width > maxW && cur.length > 4) { var k = cur.length - 1; while (k > 4 && ctx.measureText(cur.slice(0, k)).width > maxW) k--; lines.push(cur.slice(0, k)); cur = cur.slice(k); }
      }
      if (cur) lines.push(cur);
      if (lines.length > 2) { var l2 = lines[1]; while (l2.length > 2 && ctx.measureText(l2 + "…").width > maxW) l2 = l2.slice(0, -1); lines = [lines[0], l2.replace(/\s+$/, "") + "…"]; }
      return lines;
    }
    function rrect(ctx, x, y, w, h, r) {
      ctx.beginPath(); ctx.moveTo(x + r, y); ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r);
      ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r); ctx.closePath();
    }
    function drawLabels(ctx, t, dtMs, L, nL, c) {
      var dt = dtMs / 1000, i, j, l, li, i8 = Math.max(2, Math.round(c.N * 0.12));
      // (never descending more than 4 deg: the lowest lanes start just above the footer)
      var aRaw = clamp(Math.atan2(gy[i8] - gy[0], gx[i8] - gx[0]), -MAXANG, 4 * Math.PI / 180);
      S.lAng = S.lAng == null ? aRaw : S.lAng + (aRaw - S.lAng) * (1 - Math.exp(-dt / 1.5));
      ctx.font = S.labelFont; ctx.textAlign = "left"; ctx.textBaseline = "middle"; ctx.lineJoin = "round"; ctx.globalAlpha = 1;
      var list = [];
      for (li = 0; li < nL; li++) list.push(li);
      // names that stay go first (in arrival order); a name on its way out never pushes anyone aside
      list.sort(function (a, b) { var A = L[a], B = L[b]; return (B.wT > 0 ? 1 : 0) - (A.wT > 0 ? 1 : 0) || A.seq - B.seq; });
      S.placed.length = 0;
      var eH = 1 - Math.exp(-dt / 0.8), eHi = 1 - Math.exp(-dt / 1), eA = 1 - Math.exp(-dt / 0.4);
      for (var n = 0; n < list.length; n++) {
        li = list[n]; l = L[li];
        var want = l.wT > 0 && l.w > 0.5, fresh = l.la <= 0;
        l.la = want ? Math.min(1, l.la + dt / 1.5) : Math.max(0, l.la - dt / 2);   // in over 1.5 s, out over 2 s
        if (l.la <= 0 || NLc < 4) { if (l.la <= 0) { l.lf = l.lfT = 0; l.lcf = 1; l.lhome = -1; } l.lA = 0; continue; }
        labelOf(ctx, l);
        // home: the lane's own start, where the wing is still held flat (its lanes converge and cross
        // ~30 px further on); spatial neighbours alternate between two spots 24 px apart along the lane
        var b0 = li * NLMAX, sp = Math.max(0.5, Math.hypot(laneCX[b0 + 8] - laneCX[b0], laneCY[b0 + 8] - laneCY[b0]) / 8);
        l.lhomeT = (4 + (li % 2) * 24) / sp;
        if (l.lhome < 0) l.lhome = l.lhomeT;
        l.lhome += (l.lhomeT - l.lhome) * eH;
        var lastP = -1e12; for (j = 0; j < 8; j++) if (l.pA[j] > 0 && l.pT[j] > lastP) lastP = l.pT[j];
        var hiT = l.mix[1] > 0.5 ? 1 : l.mix[0] > 0.5 && t - lastP < 20000 ? 1 : 0;
        l.lhi += (hiT - l.lhi) * eHi;
        // search along the lane: first to the right of home, then back toward its start; the way from
        // where the name is now must be clear too (a name never glides through another one)
        var tgt = -1, fMax = NLc - 2 - l.lhome, fMin = 1 - l.lhome, jump = fresh || l.lcf < 0.05;
        if (want) for (var d = 0, dir = 1; ; ) {
          if (spotClear(li, l, d, PADX, PADY) && (jump || wayClear(li, l, l.lf, d))) { tgt = d; break; }
          d += 4 * dir;
          if (dir > 0 && d > fMax) { dir = -1; d = -4; }
          if (dir < 0 && d < fMin) break;
        }
        // nowhere clear and reachable: stop here; when another name is closing in, fade out early (0.2 s)
        // and come back at a clear spot once the way is free (an invisible name may start anywhere)
        var cornered = false;
        if (tgt < 0) { tgt = jump ? l.lfT : l.lf; cornered = want && !jump && !spotClear(li, l, l.lf, PADX * 0.5, PADY * 0.5); }
        l.lfT = tgt;
        if (jump) l.lf = tgt;   // not on screen (new, or hidden by the guard): it may start at its clear spot
        l.lf += (tgt - l.lf) * (1 - Math.exp(-dt / (tgt > l.lf ? 0.18 : 0.5)));
        laneBox(li, l.lhome + l.lf, l.ltw, null, QC, 0, 0);
        if (fresh) l.lang = QC[8]; else l.lang += (QC[8] - l.lang) * eA;
        if (!l.lq) l.lq = new Float64Array(11);
        laneBox(li, l.lhome + l.lf, l.ltw, l.lang, l.lq, 0, 0);
        var hit = false;
        for (j = 0; j < S.placed.length; j++) if (S.placed[j].a > 0.004 && quadsOverlap(l.lq, S.placed[j].q)) { hit = true; break; }
        // last resort: never draw two names over each other; a hidden name waits 0.6 s clear before it returns
        if (hit) { if (l.lcf > 0.05) S.hideEvents++; l.lcf = 0; l.lhold = t + 600; }
        else if (cornered) { l.lcf *= Math.exp(-dt / 0.2); if (l.lcf < 0.05) { l.lcf = 0; l.lhold = t + 600; S.softHides = (S.softHides || 0) + 1; } }
        else if (!(t < l.lhold)) l.lcf += (1 - l.lcf) * eA;
        var doneF = l.isDone ? 1 - clamp((t - l.doneStart) / DONE_MS, 0, 1) : 1;
        var a = (0.4 + 0.2 * l.lhi + 0.25 * boostOf(l)) * sstep(0, 1, l.la) * l.lcf * doneF;
        l.lA = a;
        S.placed.push({ q: l.lq, a: sstep(0, 1, l.la) * doneF });
        if (a < 0.004) continue;
        ctx.save();
        ctx.translate(l.lq[9], l.lq[10]); ctx.rotate(l.lang);
        var dc = l.mix[1] > 0.5 ? "243,187,82" : l.mix[2] > 0.5 ? "176,98,78" : l.mix[0] > 0.5 ? (CU[0] | 0) + "," + (CU[1] | 0) + "," + (CU[2] | 0) : null;
        if (dc) {
          ctx.fillStyle = "rgba(" + HALO_RGB + "," + (0.85 * Math.min(1, a * 2.4)).toFixed(3) + ")"; ctx.beginPath(); ctx.arc(0, 0.5, 5.5, 0, 6.2832); ctx.fill();
          ctx.fillStyle = "rgba(" + dc + "," + (0.95 * Math.min(1, a * 1.9)).toFixed(3) + ")"; ctx.beginPath(); ctx.arc(0, 0.5, 2.6, 0, 6.2832); ctx.fill();
        }
        ctx.lineWidth = 6; ctx.strokeStyle = "rgba(" + HALO_RGB + "," + (0.9 * Math.min(1, a * 2.4)).toFixed(3) + ")";
        ctx.strokeText(l.ltext, LEAD, 0.5);
        ctx.fillStyle = "rgba(" + CREAM_RGB + "," + a.toFixed(3) + ")";
        ctx.fillText(l.ltext, LEAD, 0.5);
        ctx.restore();
      }
      // overflow (more agents than lanes): one quiet "+N" in the bottom-right corner
      S.aggA = S.overflow ? Math.min(1, S.aggA + dt / 1.5) : Math.max(0, S.aggA - dt / 2);
      if (S.overflow) S.aggTxt = "+" + S.overflow;
      S.aggBox = null;
      if (S.aggA > 0.004 && S.aggTxt) {
        var ax = c.W - 20, ay = c.H - 20, atw = ctx.measureText(S.aggTxt).width;
        S.aggBox = { x0: ax - atw - 12, y0: ay - 16, x1: ax + 12, y1: ay + 16 };
        ctx.textAlign = "right";
        ctx.fillStyle = "rgba(" + CREAM_RGB + "," + (0.3 * sstep(0, 1, S.aggA)).toFixed(3) + ")";
        ctx.fillText(S.aggTxt, ax, ay + 0.5);
        ctx.textAlign = "left";
      }
      // tap: the full name in a small tooltip near the touch point for 2 s
      var tp = S.tip;
      if (tp) {
        var age = performance.now() - tp.at;
        if (age > 2000) S.tip = null;
        else {
          var ta = sstep(0, 150, age) * (1 - sstep(1500, 2000, age)), mw = 0;
          for (i = 0; i < tp.lines.length; i++) mw = Math.max(mw, ctx.measureText(tp.lines[i]).width);
          var bw = Math.ceil(mw) + 20, bh = tp.lines.length * 16 + 12;
          var bx = clamp(tp.x - bw / 2, 12, c.W - 12 - bw), by = tp.y - bh - 22;
          if (by < 8) by = tp.y + 22;
          if (by + bh > c.H - 8) by = c.H - 8 - bh;
          rrect(ctx, bx + 0.5, by + 0.5, bw, bh, 6);
          ctx.fillStyle = "rgba(32,30,27," + (0.94 * ta).toFixed(3) + ")"; ctx.fill();
          ctx.lineWidth = 1; ctx.strokeStyle = "rgba(" + CREAM_RGB + "," + (0.14 * ta).toFixed(3) + ")"; ctx.stroke();
          ctx.fillStyle = "rgba(" + CREAM_RGB + "," + (0.88 * ta).toFixed(3) + ")";
          for (i = 0; i < tp.lines.length; i++) ctx.fillText(tp.lines[i], bx + 10, by + 14 + i * 16);
        }
      }
    }
    function inLabel(l, x, y, pad) {
      if (!l.lq || l.lA < 0.05) return false;
      var c = Math.cos(l.lang), s = Math.sin(l.lang), dx = x - l.lq[9], dy = y - l.lq[10];
      var al = dx * c + dy * s, pp = -dx * s + dy * c;
      return al >= -7 - pad && al <= LEAD + l.ltw + 3 + pad && Math.abs(pp) <= HH + pad;
    }
    function tapFeedback(l, x, y, text) {
      if (!S.cfg.names || !S.ctx) return;
      if (l) l.boostAt = performance.now();
      S.ctx.font = S.labelFont;
      S.tip = { x: x, y: y, at: performance.now(), lines: wrap(S.ctx, text != null ? text : l.name, 340) };
      if (!S.running) paint();
    }

    function paint() { if (S.ctx) draw(S.lastT < 0 ? performance.now() : S.lastT, true); }

    function draw(t, repaint) {
      var ctx = S.ctx; if (!ctx) return;
      var c = S.cfg, N = c.N;
      var dt = S.lastT < 0 ? 0 : clamp(t - S.lastT, 0, 100);
      if (repaint) dt = 0;
      S.lastT = t; S.clock = t;
      var k15 = 1 - Math.exp(-dt / 1500), k12 = 1 - Math.exp(-dt / 1200), k30 = 1 - Math.exp(-dt / 3000);
      // lanes ease
      var L = S.order, nW = 0, nNeeds = 0, removed = false;
      for (var li = 0; li < L.length; li++) {
        var l = L[li];
        if (l.isDone && (t - l.doneStart) > DONE_MS) l.wT = 0;
        l.w += (l.wT - l.w) * k15;
        for (var s = 0; s < 4; s++) l.mix[s] += (l.tgt[s] - l.mix[s]) * k12;
        if (l.wT > 0 && l.tgt[0] > 0.5) nW++;
        if (l.wT > 0 && l.tgt[1] > 0.5) nNeeds++;
        if (l.wT === 0 && l.w < 0.004) removed = true;
      }
      if (removed) {
        S.lanes = S.lanes.filter(function (x) { if (x.wT === 0 && x.w < 0.004) { delete S.byId[x.id]; return false; } return true; });
        S.order = S.lanes.slice().sort(function (p, q) { return p.hash - q.hash; }); L = S.order;
      }
      var quiet = nW === 0;
      S.speed += ((quiet ? 0.08 : 1) - S.speed) * k30;
      S.dim += ((quiet ? 0.35 : 1) - S.dim) * k30;
      S.act += (Math.min(1, nW / 3) - S.act) * k30;
      // twist: one full seam pass along the ribbon ~ 40 s at full speed
      S.tau += (dt / 1000) * S.speed * (6.2832 * c.K / 40);
      S.tauF += (dt / 1000) * (0.25 + 0.75 * S.speed) * 0.35;

      // lane layout across the ribbon width v in [-1, 1]
      var nL = Math.min(L.length, MAX_LANES), wsum = 0, gsum = 0, GAP = 0.045;
      for (li = 0; li < nL; li++) { wsum += L[li].w; if (li > 0) gsum += GAP * Math.min(L[li].w, L[li - 1].w); }
      var span = 2 - gsum, v = -1;
      for (li = 0; li < nL; li++) {
        if (li > 0) v += GAP * Math.min(L[li].w, L[li - 1].w);
        var wv = wsum > 0 ? span * L[li].w / Math.max(wsum, 1e-6) : 0;
        // a lone growing lane does not snap to full width: scale by its own weight when it is the only one
        if (wsum < 1) wv = span * L[li].w / 1;
        laneV0[li] = v; laneV1[li] = v + wv; v += wv;
        var m = L[li].mix;
        var done = L[li].isDone ? clamp((t - L[li].doneStart) / DONE_MS, 0, 1) : 0;
        var sh = 1;
        laneGain[li] = Math.min(1, L[li].w * 1.4) * (m[0] * 1.0 + m[1] * 0.5 + m[2] * 0.5 + m[3] * 0.85 * (1 - done) * (1 - done));
        pulN[li] = 0;
        for (var p = 0; p < 8; p++) {
          var age = t - L[li].pT[p];
          if (L[li].pA[p] <= 0 || age < 0 || age > c.pulseMs * 1.15) continue;
          var up = age / c.pulseMs;
          pulU[li * 8 + pulN[li]] = up;
          pulA[li * 8 + pulN[li]] = L[li].pA[p] * sstep(0, 0.12, up) * m[0] * (1 - 0.6 * m[2]);
          pulN[li]++;
        }
      }
      if (wsum < 1 && nL > 0) { // centre the partial ribbon
        var shift = -(laneV0[0] + laneV1[nL - 1]) / 2;
        for (li = 0; li < nL; li++) { laneV0[li] += shift; laneV1[li] += shift; }
      }
      laneColours();
      geometry(t);
      NLc = c.labels ? Math.min(NLMAX, Math.ceil(N * 0.24)) : 0;
      for (li = 0; li < nL; li++) laneBoost[li] = boostOf(L[li]);

      // build segments
      var nseg = 0;
      bcount.fill(0);
      var dimG = S.dim, sag = c.sag, lw = c.lw;
      var tsec = t / 1000;
      var sampEvery = Math.max(1, Math.floor(N / SAMP));
      for (var i = 0; i < N; i++) {
        var u = gu[i], cx = gx[i], cy = gy[i], rx = grx[i] * gh[i], ry = gry[i] * gh[i];
        var base = glit[i] * gfade[i];
        var zone = u < 0.6 ? 0 : u < 0.8 ? 1 : 2;
        var sagU = Math.pow(Math.sin(Math.PI * clamp(u * 1.05, 0, 1)), 1.3);
        for (li = 0; li < nL; li++) {
          if (i < NLc) {
            var mc = L[li].mix, vmc = (laneV0[li] + laneV1[li]) * 0.5;
            laneCX[li * NLMAX + i] = cx + vmc * rx + mc[2] * sag * 0.15 * sagU; laneCY[li * NLMAX + i] = cy + vmc * ry + mc[2] * sag * sagU;
          }
          var g = laneGain[li];
          if (g <= 0.003) continue;
          var mm = L[li].mix;
          var v0 = laneV0[li], v1 = laneV1[li];
          if (v1 - v0 < 0.004) continue;
          var oy = mm[2] * sag * sagU, ox = mm[2] * sag * 0.15 * sagU;
          // working shimmer travels slowly toward the signet; needs / stuck hold still
          var shimmer = 1 - 0.22 * mm[0] * (0.5 + 0.5 * Math.sin(6.2832 * (2.1 * u - tsec / 11) + L[li].hash * 6.28));
          var pls = 0, np = pulN[li];
          for (var p2 = 0; p2 < np; p2++) {
            var dx = (u - pulU[li * 8 + p2]) / 0.05;
            if (dx > -3 && dx < 3) pls += pulA[li * 8 + p2] * Math.exp(-dx * dx);
          }
          var I0 = base * g * shimmer * dimG * 0.9 * (1 + 1.1 * mm[1] * sstep(0.5, 1, u) / Math.max(0.3, dimG)) * (1 + 0.8 * laneBoost[li]);
          var laneTone = 0.88 + 0.24 * L[li].hash;
          var pieces = Math.max(2, Math.ceil((v1 - v0) * 5));
          var dv = (v1 - v0) / pieces;
          for (var q = 0; q < pieces; q++) {
            var va = v0 + q * dv, vb = va + dv, vm = (va + vb) * 0.5;
            var av = vm < 0 ? -vm : vm;
            var edge = (0.3 + 0.7 * (1 - sstep(0.5, 1, av))) * (q === 0 || q === pieces - 1 ? 0.72 : 1) * laneTone;
            var I = I0 * edge + pls * (0.55 + 0.45 * edge);
            if (I < 0.025) continue;
            var lev = (I * Q) | 0; if (lev >= Q) lev = Q - 1;
            if (nseg >= SEG_CAP) break;
            sx0[nseg] = cx + va * rx + ox; sy0[nseg] = cy + va * ry + oy;
            sx1[nseg] = cx + vb * rx + ox; sy1[nseg] = cy + vb * ry + oy;
            var b = (li * ZONES + zone) * Q + lev;
            sb[nseg] = b; bcount[b]++; nseg++;
          }
          if (i % sampEvery === 0) {
            var si = (li * SAMP + Math.min(SAMP - 1, (i / sampEvery) | 0)) * 2;
            var vmid = (v0 + v1) * 0.5;
            laneSamp[si] = cx + vmid * rx + ox; laneSamp[si + 1] = cy + vmid * ry + oy;
          }
          if (i === N - 1) { var vm2 = (v0 + v1) * 0.5; laneEndX[li] = cx + vm2 * rx + ox; laneEndY[li] = cy + vm2 * ry + oy; }
          if (i === 0) { var vm3 = (v0 + v1) * 0.5; laneLX[li] = cx + vm3 * rx; laneLY[li] = cy + vm3 * ry; }
        }
      }
      // counting sort by bucket
      var acc = 0;
      for (var bi = 0; bi < NBK; bi++) { bstart[bi] = acc; bfill[bi] = acc; acc += bcount[bi]; }
      bstart[NBK] = acc;
      for (var si2 = 0; si2 < nseg; si2++) sorder[bfill[sb[si2]]++] = si2;

      // ---- paint ----
      var sc = Math.min(S.cssW / c.W, S.cssH / c.H), ox0 = (S.cssW - c.W * sc) / 2, oy0 = (S.cssH - c.H * sc) / 2;
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.globalCompositeOperation = "source-over";
      ctx.globalAlpha = 1;
      ctx.clearRect(0, 0, S.canvas.width, S.canvas.height);
      ctx.setTransform(S.ratio * sc, 0, 0, S.ratio * sc, S.ratio * ox0, S.ratio * oy0);
      ctx.globalCompositeOperation = "lighter";
      ctx.lineWidth = lw;
      ctx.lineCap = "butt";
      for (bi = 0; bi < NBK; bi++) {
        var n0 = bstart[bi], n1 = bstart[bi + 1];
        if (n1 === n0) continue;
        var lev2 = bi % Q, z2 = ((bi / Q) | 0) % ZONES, ln = (bi / (Q * ZONES)) | 0;
        var Iq = (lev2 + 0.5) / Q;
        // working share takes its colour from the silk LUT (brighter = peach -> cream), others from their state colour
        var cw = colW[ln], li3 = (ln * 3 + z2);
        var lk = (clamp(0.34 + 0.62 * Iq, 0, 1) * 255) | 0;
        var r = cw * LUT[lk * 3] * 1 + (colR[li3] - cw) * 255 * (0.55 + 0.45 * Iq);
        var gg = cw * LUT[lk * 3 + 1] + (colG[li3] - cw) * 255 * (0.55 + 0.45 * Iq);
        var bb = cw * LUT[lk * 3 + 2] + (colB[li3] - cw) * 255 * (0.55 + 0.45 * Iq);
        ctx.strokeStyle = "rgb(" + (r > 255 ? 255 : r | 0) + "," + (gg > 255 ? 255 : gg | 0) + "," + (bb > 255 ? 255 : bb | 0) + ")";
        ctx.globalAlpha = clamp((c.aMin != null ? c.aMin : 0.05) + (c.aGain != null ? c.aGain : 0.62) * Iq, 0, 1) * c.alpha;
        ctx.beginPath();
        for (var o = n0; o < n1; o++) { var sidx = sorder[o]; ctx.moveTo(sx0[sidx], sy0[sidx]); ctx.lineTo(sx1[sidx], sy1[sidx]); }
        ctx.stroke();
      }

      // needs: amber halo where the bundle meets the signet (breathes slowly)
      var spr = S.sprites, flare = 0, haloK = 1 / Math.sqrt(Math.max(1, nNeeds));
      for (li = 0; li < nL; li++) {
        var mN = L[li].mix[1] * Math.min(1, L[li].w * 1.3);
        if (mN > 0.01) {
          var br = 0.78 + 0.22 * Math.sin(tsec * 6.2832 / 4.5 + L[li].hash * 6.28);
          var hs = c.halo * (0.9 + 0.1 * br);
          ctx.globalAlpha = 0.5 * mN * br * haloK;
          ctx.drawImage(spr.amber, laneEndX[li] - hs, laneEndY[li] - hs, hs * 2, hs * 2);
          ctx.globalAlpha = 0.85 * mN;
          ctx.drawImage(spr.amber, laneEndX[li] - hs * 0.14, laneEndY[li] - hs * 0.14, hs * 0.28, hs * 0.28);
        }
        // pulses arriving at the signet make it flare
        for (var p3 = 0; p3 < 8; p3++) {
          var arr = t - (L[li].pT[p3] + c.pulseMs);
          if (L[li].pA[p3] > 0 && arr > 0 && arr < 6000) flare += L[li].pA[p3] * Math.exp(-arr / 1500) * (1 - Math.exp(-arr / 250));
        }
      }
      // signet: cream, glow breathes with total activity — ambient: a quiet 20% cream outline, no glow
      if (c.signet && c.signet.outline) {
        var sgo = c.signet, s2o = sgo.h / SIG_H, swo = SIG_W * s2o;
        ctx.globalCompositeOperation = "source-over";
        ctx.save();
        ctx.translate(sgo.cx - swo / 2, sgo.cy - sgo.h / 2);
        ctx.scale(s2o, s2o);
        ctx.globalAlpha = 0.2;
        ctx.strokeStyle = "rgb(" + CREAM_RGB + ")"; ctx.lineWidth = 1 / s2o; ctx.lineJoin = "round";
        ctx.stroke(S.signet);
        ctx.restore();
      } else if (c.signet) {
        var sg = c.signet, s2 = sg.h / SIG_H, sw = SIG_W * s2;
        var breathe = 0.82 + 0.18 * Math.sin(tsec * 6.2832 / 7);
        var glowA = (0.07 + 0.26 * S.act * breathe + 0.3 * Math.min(1.2, flare)) * (0.6 + 0.4 * S.dim);
        var gs = sg.h * 0.52;
        ctx.globalAlpha = clamp(glowA, 0, 1);
        ctx.drawImage(spr.copper, sg.cx - gs, sg.cy - gs, gs * 2, gs * 2);
        ctx.globalCompositeOperation = "source-over";
        ctx.save();
        ctx.translate(sg.cx - sw / 2, sg.cy - sg.h / 2);
        ctx.scale(s2, s2);
        ctx.globalAlpha = 0.72 + 0.2 * S.dim + 0.08 * Math.min(1, flare);
        ctx.fillStyle = "rgb(" + CREAM_RGB + ")";
        ctx.fill(S.signet);
        ctx.restore();
      }
      ctx.globalCompositeOperation = "source-over";
      // names ride their own lanes only where the mode asks for them (no mode does since v11; see CFG and drawLabels)
      S.nL = nL;
      if (c.names) drawLabels(ctx, t, dt, L, nL, c);
      ctx.globalAlpha = 1;
      S.nseg = nseg;
    }

    // rAF drives the loop; a timer backs it up where rAF is not delivered (headless capture, some embeds)
    function schedule() {
      if (S.raf || S.tmo) return;
      S.raf = requestAnimationFrame(loop);
      S.tmo = setTimeout(loop, 40);
    }
    function loop() {
      if (S.raf) cancelAnimationFrame(S.raf);
      if (S.tmo) clearTimeout(S.tmo);
      S.raf = 0; S.tmo = 0;
      if (!S.running || document.hidden) return;   // hidden: stop; visibilitychange resumes
      var now = performance.now();
      if (now - S.lastFrame >= 32) { S.lastFrame = now; draw(now); }
      schedule();
    }
    function onVis() { if (!document.hidden && S.running) schedule(); }

    var api = {
      name: "The wing, alive",
      create: create,
      mount: function (canvas) {
        S.canvas = canvas; S.ctx = canvas.getContext("2d");
        if (!S.sprites) S.sprites = { copper: sprite(CU[0] | 0, CU[1] | 0, CU[2] | 0), amber: sprite(243, 187, 82) };
        if (!S.signet) S.signet = new Path2D(SIGNET_D);
        document.removeEventListener("visibilitychange", onVis);
        document.addEventListener("visibilitychange", onVis);
      },
      resize: function (cssW, cssH, ratio) {
        S.cssW = cssW; S.cssH = cssH; S.ratio = ratio || 1;
        if (S.canvas) { S.canvas.width = Math.max(1, Math.round(cssW * S.ratio)); S.canvas.height = Math.max(1, Math.round(cssH * S.ratio)); }
        paint();
      },
      update: update,
      start: function () {
        if (!S.canvas) return;
        S.ctx = S.canvas.getContext("2d"); S.running = true; S.lastT = -1;
        paint();
        schedule();
      },
      stop: function () { S.running = false; if (S.raf) cancelAnimationFrame(S.raf); if (S.tmo) clearTimeout(S.tmo); S.raf = 0; S.tmo = 0; },
      draw: function (tMs) { draw(tMs); },
      setMode: function (mode) { S.mode = CFG[mode] ? mode : "band"; S.cfg = CFG[S.mode]; paint(); },
      // optional: which agent is under a point (css px of the canvas): the nearest lane; a mode with names also
      // resolves a name on its lane and answers the tap with a tooltip (no mode does since v11)
      pick: function (x, y) {
        var c = S.cfg, sc = Math.min(S.cssW / c.W, S.cssH / c.H), px = (x - (S.cssW - c.W * sc) / 2) / sc, py = (y - (S.cssH - c.H * sc) / 2) / sc;
        var best = null, bd = c.names ? 26 * 26 : 18 * 18, L = S.order, li, nl = Math.min(L.length, MAX_LANES, S.nL || MAX_LANES);
        if (c.names) {
          // the "+N" corner answers with the names it holds (null: the board shows the full list);
          // a name (box + 8 px) resolves its own lane
          var ab = S.aggBox;
          if (ab && S.overflow && px >= ab.x0 && px <= ab.x1 && py >= ab.y0 && py <= ab.y1) { tapFeedback(null, px, py, S.overflowNames.join(" · ")); return null; }
          for (li = 0; li < nl; li++) if (inLabel(L[li], px, py, 8)) { tapFeedback(L[li], px, py); return L[li].id; }
        }
        for (li = 0; li < nl; li++) {
          for (var k = 0; k < SAMP; k++) {
            var sx = laneSamp[(li * SAMP + k) * 2], sy = laneSamp[(li * SAMP + k) * 2 + 1];
            var d = (sx - px) * (sx - px) + (sy - py) * (sy - py);
            if (d < bd) { bd = d; best = L[li]; }
          }
        }
        if (best) tapFeedback(best, px, py);
        return best ? best.id : null;
      },
      stats: function () { return { lanes: S.order.length, segments: S.nseg || 0, speed: S.speed, dim: S.dim }; },
      // the colour preset (rgb arrays): the silk LUT, the working dot, the signet glow and the cream follow it; amber and rust stay
      setTheme: function (cu, cu2, cream) {
        CU = cu.slice(); CU2 = cu2.slice(); CRM = cream.slice();
        buildLut();
        CREAM_RGB = (CRM[0] | 0) + "," + (CRM[1] | 0) + "," + (CRM[2] | 0);
        S.sprites = { copper: sprite(CU[0] | 0, CU[1] | 0, CU[2] | 0), amber: sprite(243, 187, 82) };
        paint();
      },
      // test hook: the name boxes as drawn (corners in design px of the mode box) + the "+N" corner
      labels: function () {
        var out = [], L = S.order;
        for (var li = 0; li < Math.min(L.length, MAX_LANES); li++) { var l = L[li]; if (l.lq && l.lA > 0.004) out.push({ id: l.id, text: l.ltext, alpha: +l.lA.toFixed(3), angle: +(l.lang * 180 / Math.PI).toFixed(2), x: +l.lq[9].toFixed(1), slide: +l.lf.toFixed(1), q: Array.prototype.slice.call(l.lq, 0, 8).map(function (v) { return +v.toFixed(1); }) }); }
        return { labels: out, agg: S.aggBox ? { text: S.aggTxt, box: [S.aggBox.x0, S.aggBox.y0, S.aggBox.x1, S.aggBox.y1] } : null, hideEvents: S.hideEvents, softHides: S.softHides || 0 };
      }
    };
    return api;
  }
  REG.wing = create();
})();
</script>
<script id="anim-threads">
(function () {
  "use strict";
  var SIGNET_D = "M21.77,12.02c-.53-.83-1.09-1.6-1.68-2.33-.01-.02-.03-.03-.04-.05C15.85,4.37,10.21,1.34,4.3.38c-.4-.07-.8-.13-1.2-.18-.08,0-.15-.02-.23-.03C2.27.11,1.67.06,1.07.03.81.02.55,0,.3,0c-.1,0-.2,0-.3,0v1.03c1.07.02,2.15.1,3.23.27.26.05.51.1.77.16,2.87.83,5.58,2.49,7.8,5.1,2.46,2.92,3.66,6.32,3.82,9.69-2.49-2.67-5.69-4.76-9.42-5.92-2.07-.64-4.15-.95-6.19-.99v.96c1.93.08,3.9.42,5.87,1.07,4.02,1.33,7.33,3.86,9.71,7.03-.17,2.02-.69,3.99-1.54,5.81-3.04-4.28-8-7.26-14.03-7.3v1c5.9.18,10.57,3.4,13.22,7.83-2.65,4.43-7.31,7.65-13.22,7.83v1c6.04-.03,10.99-3.02,14.03-7.3.85,1.82,1.38,3.79,1.54,5.81-2.38,3.17-5.69,5.7-9.71,7.03-1.97.65-3.94.99-5.87,1.07v.96c2.04-.04,4.12-.34,6.19-.99,3.74-1.16,6.94-3.25,9.42-5.92-.16,3.37-1.36,6.77-3.82,9.69-2.22,2.62-4.93,4.28-7.8,5.1-.26.06-.51.11-.77.16-1.08.17-2.16.25-3.23.27v1.03c.1,0,.2,0,.3,0,.26,0,.52-.02.77-.03.6-.03,1.2-.07,1.8-.14.08,0,.15-.02.23-.03.4-.05.8-.1,1.2-.17,5.9-.96,11.55-3.99,15.75-9.25.01-.02.03-.03.04-.05.59-.74,1.15-1.51,1.68-2.33,2.76-4.19,4.02-8.97,3.98-13.73.04-4.76-1.23-9.54-3.98-13.73ZM13.74,6.82c.86.86,1.68,1.8,2.43,2.85,2.78,3.91,3.83,8.39,3.48,12.73-.63-1.46-1.43-2.85-2.37-4.14.26-3.88-.8-7.92-3.53-11.44ZM15.02,25.75c.92-1.62,1.58-3.39,1.95-5.22.94,1.64,1.66,3.4,2.12,5.22-.46,1.83-1.18,3.58-2.12,5.22-.37-1.83-1.03-3.6-1.95-5.22ZM13.74,44.67c2.74-3.52,3.8-7.55,3.53-11.44.95-1.29,1.74-2.68,2.37-4.14.35,4.33-.7,8.82-3.48,12.73-.75,1.05-1.57,1.99-2.43,2.85ZM16.4,43.71c.3-.35.6-.7.88-1.08,3.96-5.23,4.88-11.34,3.5-16.89,1.38-5.55.46-11.67-3.5-16.89-.28-.37-.58-.73-.88-1.08,4.87,4.63,7.55,11.29,7.64,17.97-.09,6.68-2.77,13.33-7.64,17.97Z";
  var SIG_W = 25.75, SIG_H = 51.49;
  var COPPER = [235, 103, 15], PEACH = [255, 157, 107], CREAM = [255, 232, 217], AMBER = [243, 187, 82];
  var GREEN = [120, 201, 133], RED = [242, 107, 94], RUST = [196, 92, 70], AGGC = [150, 136, 124];
  var MIN30 = 1800000, TAU = Math.PI * 2;
  var MAX_EV = 360;

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { x = clamp((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
  function hashStr(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } h ^= h >>> 13; h = Math.imul(h, 1274126177); h ^= h >>> 16; return (h >>> 0) / 4294967296; }
  // silk LUT (intensity -> colour), from the original silk
  var KN = [[0, 0, 0, 0], [0.05, 48, 20, 7], [0.14, 115, 59, 21], [0.3, 190, 84, 20], [0.46, 235, 103, 15], [0.68, 255, 157, 107], [0.88, 255, 232, 217], [1, 255, 248, 243]];
  function lut(i) { var j = 0; while (j < KN.length - 2 && KN[j + 1][0] < i) j++; var a = KN[j], b = KN[j + 1], f = clamp((i - a[0]) / (b[0] - a[0]), 0, 1); return [Math.round(a[1] + (b[1] - a[1]) * f), Math.round(a[2] + (b[2] - a[2]) * f), Math.round(a[3] + (b[3] - a[3]) * f)]; }
  // time axis shared with the old pulse chart: 30m..5m -> 0..0.34, 5m..1m -> 0.34..0.67, 1m..now -> 0.67..1
  function frac(ageMs) { var m = ageMs / 60000; if (m < 0) m = 0; if (m >= 5) return 0.34 * (30 - m) / 25; if (m >= 1) return 0.34 + 0.33 * (5 - m) / 4; return 0.67 + 0.33 * (1 - m); }
  function parseColor(s, fb) {
    s = String(s || "").trim(); var m = /^#([0-9a-f]{6})$/i.exec(s);
    if (m) { var n = parseInt(m[1], 16); return [n >> 16 & 255, n >> 8 & 255, n & 255]; }
    m = /^#([0-9a-f]{3})$/i.exec(s);
    if (m) { return [parseInt(m[1][0] + m[1][0], 16), parseInt(m[1][1] + m[1][1], 16), parseInt(m[1][2] + m[1][2], 16)]; }
    m = /rgba?\(\s*(\d+)[ ,]+(\d+)[ ,]+(\d+)/.exec(s);
    if (m) return [+m[1], +m[2], +m[3]];
    return fb;
  }
  function rgba(c, a) { return "rgba(" + (c[0] | 0) + "," + (c[1] | 0) + "," + (c[2] | 0) + "," + (a < 0 ? 0 : a > 1 ? 1 : a).toFixed(3) + ")"; }
  function canvasOf(w, h) { var c = document.createElement("canvas"); c.width = Math.max(1, Math.ceil(w)); c.height = Math.max(1, Math.ceil(h)); return c; }
  function glowSprite(col, R, ratio, core, ring) {
    var px = Math.ceil(R * 2 * ratio) + 2, c = canvasOf(px, px), g = c.getContext("2d"), r = px / 2;
    var gr = g.createRadialGradient(r, r, 0, r, r, r);
    gr.addColorStop(0, "rgba(255,246,238," + core + ")");
    gr.addColorStop(0.16, rgba(col, 0.95));
    gr.addColorStop(0.42, rgba(col, 0.22));
    gr.addColorStop(1, rgba(col, 0));
    g.fillStyle = gr; g.fillRect(0, 0, px, px);
    if (ring) { g.strokeStyle = rgba(PEACH, 0.85); g.lineWidth = Math.max(1, 0.8 * ratio); g.beginPath(); g.arc(r, r, r * 0.5, 0, TAU); g.stroke(); }
    return c;
  }

  function create() {
    var canvas = null, ctx = null, mode = "band", W = 720, H = 120, ratio = 1;
    var running = false, raf = 0, lastFrame = -1e9, lastT = -1;
    var lastNow = Date.now(), lastPerf = (window.performance ? performance.now() : 0);
    var threads = {}, order = [];
    var AGG = newThread({ id: "__agg", name: "" }, 0); AGG.isAgg = true; AGG.members = [];
    var bg = [27, 26, 24], bgStr = "#1b1a18";
    var pulse = 0, impulse = 0, sigPath = null;
    var L = null, SP = null;
    // scratch buffers (no per-frame allocation)
    var SX = new Float32Array(256), CONV = new Float32Array(256), BY = new Float32Array(256), AMP = new Float32Array(256), SN = new Float32Array(256), CS = new Float32Array(256), DENS = new Float32Array(256);
    var BX = new Float32Array(4096), BI = new Int32Array(4096), BT = new Int32Array(4096);
    var NS = 0, INOW = 0;

    function newThread(a, now) {
      var h = hashStr(a.id);
      return { id: a.id, name: a.name || "", label: null, labelMode: "", h: h, h2: hashStr(a.id + "~"), ev: [], lastAt: -1, histMax: -1, wf: {}, st: "working",
        col: COPPER.slice(), a: 0, sag: 0, kA: 0, kR: 0, kG: 0, kC: 0, flow: h * 40, wph: 0, act: 0, vis: 0, reveal: 0, y: 0, ty: 0, placed: false,
        present: true, hidden: false, doneAt: 0, born: now, isAgg: false, members: null };
    }

    function layout() {
      var l = { mode: mode };
      if (mode === "ambient") {
        var sigH = Math.min(176, H * 0.25), sigW = sigH * SIG_W / SIG_H;
        l.nameX = 28; l.nameW = Math.min(170, W * 0.24); l.x0 = l.nameX + l.nameW + 18;
        l.sigX = W - 40 - sigW; l.sigH = sigH; l.sigW = sigW; l.xNow = l.sigX - 46;
        l.top = 72; l.bottom = H - 104; l.gapMax = 48; l.maxLanes = Math.max(1, Math.floor((l.bottom - l.top) / 48) + 1);
        l.F = 6; l.A0 = 1.3; l.A1 = 3.0; l.und = 2.0; l.kTw = TAU / 46; l.lw = 0.8; l.core = 1.6; l.R = 1.3; l.gap = 2.2; l.sag = 16; l.fade = 64; l.axisY = H - 58;
      } else if (mode === "inline") {
        l.x0 = 4; l.xNow = W - 14; l.sigX = W - 4; l.sigW = 0; l.sigH = 0;
        l.top = H / 2; l.bottom = H / 2; l.gapMax = 0; l.maxLanes = 1;
        l.F = 4; l.A0 = 0.7; l.A1 = 1.6; l.und = 0.7; l.kTw = TAU / 30; l.lw = 0.7; l.core = 1.2; l.R = 0.85; l.gap = 1.6; l.sag = 4; l.fade = 40;
      } else {
        var sh = Math.min(H - 24, 96), sw = sh * SIG_W / SIG_H;
        l.x0 = 14; l.sigX = W - 16 - sw; l.sigH = sh; l.sigW = sw; l.xNow = l.sigX - 30;
        l.top = 17; l.bottom = H - 17; l.gapMax = 15; l.maxLanes = 7;
        l.F = 4; l.A0 = 0.75; l.A1 = 1.7; l.und = 1.2; l.kTw = TAU / 34; l.lw = 0.7; l.core = 1.2; l.R = 1; l.gap = 1.6; l.sag = 5; l.fade = 70;
      }
      l.sigY = (l.top + l.bottom) / 2 - l.sigH / 2;
      l.xS = mode === "inline" ? l.xNow : l.sigX + 0.6;
      l.span = l.xNow - l.x0;
      // samples: time region (step ~6 px) then a short bend into the signet
      var step = mode === "ambient" ? 6 : 6, nT = Math.max(8, Math.ceil(l.span / step)), nB = mode === "inline" ? 0 : 8, i;
      NS = Math.min(250, nT + 1 + nB);
      for (i = 0; i <= nT; i++) { SX[i] = l.x0 + l.span * i / nT; CONV[i] = 0; }
      INOW = nT;
      for (i = 1; i <= nB; i++) { var f = i / nB; SX[nT + i] = l.xNow + (l.xS - l.xNow) * f; CONV[nT + i] = f * f * (3 - 2 * f); }
      l.step = l.span / nT;
      L = l;
    }

    function sprites() {
      var r = ratio, R = L.R, s = { bead: [], ring: [] };
      for (var k = 0; k < 8; k++) { var c = lut(0.5 + 0.45 * k / 7); s.bead.push(glowSprite(c, 3.4 * R, r, 0.35 + 0.5 * k / 7, false)); s.ring.push(glowSprite(c, 6 * R, r, 0.8, true)); }
      s.beadR = 3.4 * R; s.ringR = 6 * R;
      s.amber = glowSprite(AMBER, 11 * R, r, 0.9, false); s.amberR = 11 * R;
      s.red = glowSprite(RED, 7 * R, r, 0.35, false); s.redR = 7 * R;
      s.green = glowSprite(GREEN, 6 * R, r, 0.8, false); s.greenR = 6 * R;
      s.copper = glowSprite(PEACH, 5 * R, r, 0.7, false); s.copperR = 5 * R;
      // signet glow + atmosphere (built once per resize; shadowBlur works in WKWebView too)
      if (L.sigH > 0) {
        var pad = 24 * (L.sigH / 96), gw = (L.sigW + 2 * pad) * r, gh = (L.sigH + 2 * pad) * r, gc = canvasOf(gw, gh), g = gc.getContext("2d"), sc = L.sigH / SIG_H * r;
        g.setTransform(sc, 0, 0, sc, pad * r, pad * r);
        g.shadowColor = rgba(COPPER, 1); g.shadowBlur = 10 * (L.sigH / 96) * r; g.fillStyle = rgba(COPPER, 1);
        g.fill(sigPath); g.fill(sigPath);
        s.sig = gc; s.sigPad = pad;
        var ar = L.sigH * 1.25, ac = canvasOf(ar * 2 * r, ar * 2 * r), ag = ac.getContext("2d"), ah = ar * r, agr = ag.createRadialGradient(ah, ah, 0, ah, ah, ah);
        agr.addColorStop(0, rgba(COPPER, 0.16)); agr.addColorStop(0.5, rgba(COPPER, 0.05)); agr.addColorStop(1, rgba(COPPER, 0));
        ag.fillStyle = agr; ag.fillRect(0, 0, ac.width, ac.height); s.atmo = ac; s.atmoR = ar;
      }
      SP = s;
    }

    function fadeGrad() {
      if (!ctx) return null;
      var g = ctx.createLinearGradient(L.x0 - 1, 0, L.x0 + L.fade, 0);
      g.addColorStop(0, rgba(bg, 1)); g.addColorStop(0.45, rgba(bg, 0.55)); g.addColorStop(1, rgba(bg, 0));
      return g;
    }

    function laneMax() { return L ? L.maxLanes : 7; }
    function prio(T) { return T.st === "needs" ? 0 : T.st === "stuck" ? 1 : T.st === "working" ? 2 : 3; }
    function lanes() {
      var vis = [], i, T;
      for (i = 0; i < order.length; i++) { T = threads[order[i]]; if (T && T.present) vis.push(T); }
      var max = laneMax();
      vis.sort(function (a, b) { return prio(a) - prio(b) || b.lastAt - a.lastAt; });
      var shown = vis, agg = [];
      if (vis.length > max) { if (mode === "inline") { shown = vis.slice(0, 1); for (i = 1; i < vis.length; i++) vis[i].hidden = true; } else { shown = vis.slice(0, Math.max(0, max - 1)); agg = vis.slice(Math.max(0, max - 1)); } }
      shown.sort(function (a, b) { return a.h - b.h; });
      var n = shown.length + (agg.length ? 1 : 0), cy = (L.top + L.bottom) / 2, gap = n > 1 ? Math.min(L.gapMax, (L.bottom - L.top) / (n - 1)) : 0;
      for (i = 0; i < shown.length; i++) { T = shown[i]; T.hidden = false; T.ty = cy + (i - (n - 1) / 2) * gap; if (!T.placed) { T.y = T.ty; T.placed = true; } }
      for (i = 0; i < agg.length; i++) { agg[i].hidden = true; if (!agg[i].placed) { agg[i].placed = true; agg[i].y = cy + (n - 1) / 2 * gap; } }
      AGG.members = agg; AGG.present = agg.length > 0; AGG.hidden = false;
      AGG.ty = cy + (n - 1 - (n - 1) / 2) * gap; if (!AGG.placed && AGG.present) { AGG.y = AGG.ty; AGG.placed = true; }
      AGG.name = "+" + agg.length; AGG.label = null;
      L.gapNow = gap || L.gapMax || 16;
    }

    function pushEv(T, t, b, m) {
      var ev = T.ev, n = ev.length;
      if (n && t < ev[n - 1].t) { ev.push({ t: t, b: b, m: m }); ev.sort(function (x, y) { return x.t - y.t; }); }
      else ev.push({ t: t, b: b, m: m });
    }
    function nearEv(T, t, win) { var ev = T.ev; for (var i = ev.length - 1; i >= 0 && i >= ev.length - 8; i--) if (Math.abs(ev[i].t - t) < win) return true; return false; }
    function trim(T, now) {
      var ev = T.ev, cut = 0;
      while (cut < ev.length && now - ev[cut].t > MIN30 + 60000) cut++;
      if (cut) ev.splice(0, cut);
      if (ev.length > MAX_EV) { var half = ev.length >> 1, keep = []; for (var i = 0; i < half; i++) if (i % 2 === 0 || ev[i].m) keep.push(ev[i]); T.ev = keep.concat(ev.slice(half)); }
    }

    function update(list, now) {
      if (!Array.isArray(list)) return;
      if (!Number.isFinite(now)) now = Date.now();
      lastNow = now; lastPerf = window.performance ? performance.now() : 0;
      var seen = {}, i, j, T, fresh = 0;
      for (i = 0; i < list.length; i++) {
        var a = list[i];
        if (!a || a.empty || !a.id || a.kind === "terminal" || a.group === "terminal") continue;
        var age = Number(a.ageMs); if (!Number.isFinite(age) || age < 0) age = 0;
        var lastAt = now - age, g = a.group, dk = a.detail && a.detail.kind;
        T = threads[a.id];
        var st = g === "needs" ? (dk === "error" || dk === "stuck" ? "stuck" : "needs") : g === "working" ? "working" : g === "done" ? "done" : (g === "idle" && T ? "done" : null);
        if (!st) continue;
        if (st === "done") {
          var doneAt = T ? (T.st === "done" ? T.doneAt : now) : lastAt;
          if (now - doneAt > MIN30) continue;
        }
        if (!T) {
          T = newThread(a, now); threads[a.id] = T; order.push(a.id);
          if (now - lastAt < MIN30) pushEv(T, lastAt, now - 10000, 0);
          T.lastAt = lastAt;
          if (Array.isArray(a.workflows)) for (j = 0; j < a.workflows.length; j++) { var w0 = a.workflows[j]; if (w0 && w0.id) T.wf[w0.id] = { d: w0.done | 0, u: Number(w0.updatedAt) || 0 }; }
        } else {
          if (lastAt > T.lastAt + 400) { if (!nearEv(T, lastAt, 300)) { pushEv(T, lastAt, now, 0); fresh++; } T.act = Math.min(1, T.act + 0.26); T.lastAt = lastAt; }
          if (Array.isArray(a.workflows)) for (j = 0; j < a.workflows.length; j++) {
            var w = a.workflows[j]; if (!w || !w.id) continue;
            var d = w.done | 0, u = Number(w.updatedAt) || 0, p = T.wf[w.id];
            if (p) {
              if (d > p.d) { for (var k = 0; k < Math.min(4, d - p.d); k++) pushEv(T, now - k * 300, now + k * 220, 1); fresh += 2; T.act = Math.min(1, T.act + 0.3); }
              else if (u > p.u + 400 && now - u < MIN30 && !nearEv(T, u, 1000)) { pushEv(T, u, now, 0); fresh++; }
            }
            T.wf[w.id] = { d: d, u: u };
          }
        }
        if (Array.isArray(a.activity)) {
          var mx = T.histMax, added = 0;
          for (j = 0; j < a.activity.length; j++) { var ts = Number(a.activity[j]); if (ts > T.histMax && now - ts < MIN30 && ts <= now + 1000) { if (!nearEv(T, ts, 250)) { T.ev.push({ t: ts, b: ts < now - 3000 ? ts : now, m: 0 }); added++; } if (ts > mx) mx = ts; } }
          if (added) T.ev.sort(function (x, y) { return x.t - y.t; });
          T.histMax = mx;
        }
        if (st === "done" && T.st !== "done") T.doneAt = T.born === now ? lastAt : now;
        var nm = String(a.name || a.id).replace(/\s+/g, " ").trim(); if (nm !== T.name) { T.name = nm; T.label = null; } T.st = st; T.present = true; seen[a.id] = 1;
        trim(T, now);
      }
      for (i = 0; i < order.length; i++) { T = threads[order[i]]; if (T && !seen[T.id]) T.present = false; }
      impulse = Math.min(1.2, impulse + 0.16 * fresh);
      if (L) lanes();
    }

    function truncLabel(T, maxW) {
      if (T.label !== null && T.labelMode === mode) return T.label;
      var s = T.name || "";
      if (ctx.measureText(s).width > maxW) { while (s.length > 1 && ctx.measureText(s + "…").width > maxW) s = s.slice(0, -1); s += "…"; }
      T.label = s; T.labelMode = mode; return s;
    }

    // ---- one thread ----
    function drawThread(T, nowD, tSec, dt) {
      var l = L, i, k, isAgg = T.isAgg;
      // targets
      var st = T.st, tc = COPPER, ta = 0.6, tsag = 0, tA = 0, tR = 0, tG = 0, tC = 0, flowV = 0, bm = 1, tau = 1.4;
      var sinceLast = nowD - T.lastAt;
      if (isAgg) { tc = AGGC; ta = 0.3; bm = 0.38; }
      else if (st === "working") {
        var stall = sstep(90000, 600000, sinceLast), act = T.act;
        tc = [COPPER[0] + (PEACH[0] - COPPER[0]) * act * 0.45, COPPER[1] + (PEACH[1] - COPPER[1]) * act * 0.45, COPPER[2] + (PEACH[2] - COPPER[2]) * act * 0.45];
        if (stall > 0) tc = [tc[0] + (RUST[0] - tc[0]) * stall * 0.7, tc[1] + (RUST[1] - tc[1]) * stall * 0.7, tc[2] + (RUST[2] - tc[2]) * stall * 0.7];
        ta = 0.5 + 0.38 * act - 0.22 * stall; tsag = l.sag * 0.7 * stall; flowV = 1.3 * act; tC = 0.2 + 0.65 * act; bm = 1 - 0.35 * stall;
      } else if (st === "needs") { tc = AMBER; ta = 0.42; tA = 1; bm = 0.75; }
      else if (st === "stuck") { tc = RED; ta = 0.3; tsag = l.sag; tR = 0.6; bm = 0.5; }
      else if (st === "done") {
        var sd = nowD - T.doneAt, cool = sstep(0, 180000, sd);
        tc = CREAM; ta = 0.5 - 0.36 * cool; tG = 1 - sstep(20000, 70000, sd); bm = 0.7 - 0.4 * cool; tau = 4.5;
      }
      var e = 1 - Math.exp(-dt / tau), e1 = 1 - Math.exp(-dt / 1.1), e2 = 1 - Math.exp(-dt / 0.8);
      T.col[0] += (tc[0] - T.col[0]) * e; T.col[1] += (tc[1] - T.col[1]) * e; T.col[2] += (tc[2] - T.col[2]) * e;
      T.a += (ta - T.a) * e1; T.sag += (tsag - T.sag) * (1 - Math.exp(-dt / 3));
      T.kA += (tA - T.kA) * e1; T.kR += (tR - T.kR) * e1; T.kG += (tG - T.kG) * e1; T.kC += (tC - T.kC) * e1;
      T.y += (T.ty - T.y) * (1 - Math.exp(-dt / 0.7));
      T.vis += ((T.present && !T.hidden ? 1 : 0) - T.vis) * e2;
      if (T.present && !T.hidden) T.reveal = Math.min(1, T.reveal + dt / 2.6);
      T.act *= Math.exp(-dt / 8);
      T.flow += flowV * dt;
      T.wph += (0.03 + 0.4 * (T.act > 1 ? 1 : T.act)) * dt; // lane wave drifts only while the agent is writing
      if (T.vis < 0.004) return;

      // anchor into the signet edge
      var cy = (l.top + l.bottom) / 2, spanL = Math.max(1, l.bottom - l.top), kA = l.sigH > 0 ? Math.min(1, (l.sigH - 8) / spanL) : 1;
      var ay = cy + (T.y - cy) * kA;
      var rv = T.reveal, rvE = 1 - (1 - rv) * (1 - rv) * (1 - rv), xR = l.xNow - rvE * l.span;
      // beads -> x positions + density
      var nb = 0, ev, ei, en, mem = isAgg ? T.members : null, srcN = isAgg ? mem.length : 1, s;
      for (i = 0; i < NS; i++) DENS[i] = 0;
      for (s = 0; s < srcN; s++) {
        ev = isAgg ? mem[s].ev : T.ev; en = ev.length;
        for (ei = en - 1; ei >= 0 && nb < 4096; ei--) {
          var age = nowD - ev[ei].t;
          if (age > MIN30) break;
          if (nowD < ev[ei].b) continue;
          var x = l.x0 + frac(age) * l.span;
          if (x < xR) break;
          BX[nb] = x; BI[nb] = ei; BT[nb] = s; nb++;
          var fi = (x - l.x0) / l.step, i0 = fi | 0, ff = fi - i0, wgt = 0.3 + 0.7 * Math.exp(-age / 120000);
          if (i0 >= 0 && i0 < NS) DENS[i0] += wgt * (1 - ff);
          if (i0 + 1 < NS) DENS[i0 + 1] += wgt * ff;
        }
      }
      // base line + twist amplitude
      var undA = l.und, ph = T.h * TAU, sag = T.sag;
      var istart = 0; while (istart < INOW && SX[istart + 1] < xR) istart++;
      for (i = 0; i < NS; i++) {
        var c = CONV[i], xx = SX[i], uu = i <= INOW ? (xx - l.x0) / l.span : 1;
        var dd = (i > 0 ? DENS[i - 1] * 0.25 : 0) + DENS[i] * 0.5 + (i + 1 < NS ? DENS[i + 1] * 0.25 : 0);
        BY[i] = T.y + (ay - T.y) * c + undA * (1 - c) * Math.sin(xx * 0.024 + ph + T.wph) + sag * Math.sin(Math.PI * Math.min(1, uu)) * (1 - c);
        AMP[i] = (l.A0 + l.A1 * (dd > 1 ? 1 : dd)) * (i < INOW ? 0.35 + 0.65 * sstep(1, 0.93, uu) : 0.3);
        var th = xx * l.kTw + T.flow; SN[i] = Math.sin(th); CS[i] = Math.cos(th);
      }
      // partial first segment so the spin-out edge is smooth
      var alpha = T.a * T.vis;
      ctx.lineWidth = l.lw;
      for (k = 0; k < l.F; k++) {
        var phi = TAU * k / l.F + (T.h2 - 0.5) * 0.6, cp = Math.cos(phi), sp = Math.sin(phi), fa = 0.75 + 0.25 * Math.sin(k * 2.1 + T.h * 9);
        ctx.strokeStyle = rgba(T.col, alpha * (0.42 + 0.12 * fa));
        ctx.beginPath();
        var y0 = BY[istart] + AMP[istart] * fa * (SN[istart] * cp + CS[istart] * sp);
        ctx.moveTo(Math.max(xR, SX[istart]), y0);
        for (i = istart + 1; i <= INOW; i++) ctx.lineTo(SX[i], BY[i] + AMP[i] * fa * (SN[i] * cp + CS[i] * sp));
        ctx.stroke();
      }
      ctx.lineWidth = l.core; ctx.strokeStyle = rgba(T.col, alpha * 0.2);
      ctx.beginPath(); ctx.moveTo(Math.max(xR, SX[istart]), BY[istart]); for (i = istart + 1; i <= INOW; i++) ctx.lineTo(SX[i], BY[i]); ctx.stroke();
      if (NS > INOW + 1) {
        ctx.lineWidth = l.lw * 1.3; ctx.strokeStyle = rgba(T.col, alpha * 0.7);
        ctx.beginPath(); ctx.moveTo(SX[INOW], BY[INOW]); for (i = INOW + 1; i < NS; i++) ctx.lineTo(SX[i], BY[i]); ctx.stroke();
      }

      // beads (newest first; merge when closer than the gap)
      var lastX = 1e9, sc0 = isAgg ? 0.75 : 1;
      for (var bI = 0; bI < nb; bI++) {
        var bx = BX[bI], evr = (isAgg ? mem[BT[bI]].ev : T.ev)[BI[bI]], m = evr.m;
        if (!m && lastX - bx < l.gap) continue;
        lastX = bx;
        var ageB = nowD - evr.t, heat = 0.85 * Math.exp(-ageB / 30000), lev = Math.min(7, Math.round(heat * 7));
        var bp = (nowD - evr.b) / 750, scl = sc0, flare = 0;
        if (bp < 1) { var eb = 1 - (1 - bp) * (1 - bp); scl *= 0.3 + 0.7 * eb; flare = 1 - bp; }
        var fi2 = (bx - l.x0) / l.step, j0 = fi2 | 0, jf = fi2 - j0, by = j0 + 1 < NS ? BY[j0] + (BY[j0 + 1] - BY[j0]) * jf : BY[NS - 1];
        var ba = (0.32 + 0.68 * Math.exp(-ageB / 300000)) * bm * T.vis * (1 + 0.35 * flare);
        var spr = m ? SP.ring[lev] : SP.bead[lev], R = (m ? SP.ringR : SP.beadR) * scl;
        ctx.globalAlpha = ba > 1 ? 1 : ba;
        ctx.drawImage(spr, bx - R, by - R, R * 2, R * 2);
      }
      ctx.globalAlpha = 1;
      // the living end of the thread (at "now")
      var ky = BY[INOW], kx = l.xNow, v = T.vis;
      if (T.kA > 0.01) { var ka = T.kA * v * (0.9 + 0.1 * Math.sin(tSec * 1.3 + ph)), rA = SP.amberR; ctx.globalAlpha = ka; ctx.drawImage(SP.amber, kx - rA, ky - rA, rA * 2, rA * 2); }
      if (T.kR > 0.01) { var rR = SP.redR; ctx.globalAlpha = T.kR * v; ctx.drawImage(SP.red, kx - rR, ky - rR, rR * 2, rR * 2); }
      if (T.kG > 0.01) { var rG = SP.greenR; ctx.globalAlpha = T.kG * v; ctx.drawImage(SP.green, kx - rG, ky - rG, rG * 2, rG * 2); }
      if (T.kC > 0.01) { var rC = SP.copperR * (0.8 + 0.3 * T.act); ctx.globalAlpha = T.kC * v * 0.8; ctx.drawImage(SP.copper, kx - rC, ky - rC, rC * 2, rC * 2); }
      ctx.globalAlpha = 1;
    }

    function draw(t) {
      if (!ctx || !L || !SP) return;
      if (!Number.isFinite(t)) t = window.performance ? performance.now() : 0;
      var dt = lastT < 0 ? 0.033 : clamp((t - lastT) / 1000, 0, 0.1); lastT = t;
      var nowD = lastNow + clamp(t - lastPerf, 0, 60000), tSec = t / 1000, i, T;
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.globalCompositeOperation = "source-over"; ctx.globalAlpha = 1;
      ctx.fillStyle = bgStr; ctx.fillRect(0, 0, W, H);
      // total activity -> signet pulse
      var sumAct = 0, nAct = 0;
      for (i = 0; i < order.length; i++) { T = threads[order[i]]; if (T && T.present) { sumAct += T.act; nAct++; } }
      impulse *= Math.exp(-dt / 2.2);
      var tp = Math.min(1, (nAct ? Math.min(1, sumAct / Math.max(2, nAct * 0.6)) : 0) * 0.65 + impulse * 0.45);
      pulse += (tp - pulse) * (1 - Math.exp(-dt / 0.9));
      var l = L;
      if (SP.atmo) { var ar = SP.atmoR, cxs = l.sigX + l.sigW * 0.45, cys = l.sigY + l.sigH / 2; ctx.globalAlpha = (mode === "ambient" ? 0.5 : 0.35) * (0.4 + 0.6 * pulse); ctx.drawImage(SP.atmo, cxs - ar, cys - ar, ar * 2, ar * 2); ctx.globalAlpha = 1; }
      // time hairlines
      ctx.fillStyle = "rgba(255,232,217," + (mode === "ambient" ? 0.06 : 0.045) + ")";
      var tick = [frac(300000), frac(60000)], tTop = mode === "ambient" ? l.top - 28 : 4, tBot = mode === "ambient" ? l.axisY - 16 : H - 4;
      for (i = 0; i < 2; i++) ctx.fillRect(Math.round(l.x0 + tick[i] * l.span), tTop, 1 / ratio, tBot - tTop);
      if (mode === "ambient") ctx.fillRect(Math.round(l.xNow), tTop, 1 / ratio, tBot - tTop);
      // threads
      ctx.globalCompositeOperation = "lighter";
      var dead = null;
      for (i = 0; i < order.length; i++) {
        T = threads[order[i]];
        drawThread(T, nowD, tSec, dt);
        if (!T.present && T.vis < 0.004) (dead || (dead = [])).push(T.id);
      }
      if (AGG.present || AGG.vis > 0.004) drawThread(AGG, nowD, tSec, dt);
      if (dead) for (i = 0; i < dead.length; i++) { delete threads[dead[i]]; order.splice(order.indexOf(dead[i]), 1); }
      // past fades into the background
      ctx.globalCompositeOperation = "source-over";
      if (!L.fadeG) L.fadeG = fadeGrad();
      ctx.fillStyle = L.fadeG; ctx.fillRect(l.x0 - 1, 0, l.fade + 1, H);
      // signet
      if (l.sigH > 0) {
        var pad = SP.sigPad;
        ctx.globalCompositeOperation = "lighter"; ctx.globalAlpha = (mode === "ambient" ? 0.1 : 0.14) + 0.5 * pulse;
        ctx.drawImage(SP.sig, l.sigX - pad, l.sigY - pad, l.sigW + 2 * pad, l.sigH + 2 * pad);
        ctx.globalAlpha = 1; ctx.globalCompositeOperation = "source-over";
        var s = l.sigH / SIG_H;
        ctx.setTransform(ratio * s, 0, 0, ratio * s, ratio * l.sigX, ratio * l.sigY);
        ctx.fillStyle = "rgba(255,232,217," + ((mode === "ambient" ? 0.5 : 0.72) + 0.2 * pulse).toFixed(3) + ")";
        ctx.fill(sigPath);
        ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      }
      // labels
      if (mode === "ambient") {
        ctx.font = "400 14px \"JetBrains Mono\", ui-monospace, Menlo, monospace"; ctx.textBaseline = "middle"; ctx.textAlign = "left";
        for (i = 0; i < order.length; i++) {
          T = threads[order[i]]; if (T.vis < 0.02) continue;
          var nc = T.st === "needs" ? AMBER : T.st === "stuck" ? RED : T.st === "done" ? [160, 152, 142] : [196, 189, 180];
          ctx.fillStyle = rgba(nc, T.vis * (T.st === "done" ? 0.7 : 1));
          ctx.fillText(truncLabel(T, l.nameW), l.nameX, T.y);
        }
        if (AGG.vis > 0.02) { ctx.fillStyle = rgba([150, 143, 134], AGG.vis); ctx.fillText(AGG.name + " more", l.nameX, AGG.y); }
        ctx.font = "400 13px \"JetBrains Mono\", ui-monospace, Menlo, monospace"; ctx.fillStyle = "rgba(160,152,142,0.85)"; ctx.textBaseline = "alphabetic";
        var ax = [l.x0, l.x0 + tick[0] * l.span, l.x0 + tick[1] * l.span, l.xNow], at = ["30m", "5m", "1m", "now"];
        for (i = 0; i < 4; i++) { ctx.textAlign = i === 0 ? "left" : "center"; ctx.fillText(at[i], ax[i], l.axisY); }
        ctx.textAlign = "left";
      } else if (mode === "band" && AGG.vis > 0.02) {
        ctx.font = "400 13px \"JetBrains Mono\", ui-monospace, Menlo, monospace"; ctx.textBaseline = "middle"; ctx.textAlign = "left";
        ctx.fillStyle = rgba([170, 160, 150], AGG.vis * 0.9); ctx.fillText(AGG.name, l.x0, AGG.y - 6);
      }
    }

    function loop(t) {
      if (!running) return;
      raf = requestAnimationFrame(loop);
      if (document.hidden) return;
      if (t - lastFrame < 32) return;
      lastFrame = t; draw(t);
    }

    var api = {
      name: "Threads that tell time",
      mount: function (cv) { canvas = cv; ctx = canvas.getContext("2d"); sigPath = new Path2D(SIGNET_D); var cs = getComputedStyle(canvas).getPropertyValue("--bg"); bg = parseColor(cs, bg); bgStr = rgba(bg, 1); },
      resize: function (cssW, cssH, r) {
        W = cssW || W; H = cssH || H; ratio = r || 1;
        if (canvas) { canvas.width = Math.round(W * ratio); canvas.height = Math.round(H * ratio); ctx = canvas.getContext("2d"); }
        if (!sigPath) sigPath = new Path2D(SIGNET_D);
        layout(); sprites(); L.fadeG = null; lanes();
        for (var i = 0; i < order.length; i++) { var T = threads[order[i]]; T.y = T.ty; T.label = null; }
        AGG.y = AGG.ty;
      },
      update: update,
      start: function () { if (!canvas) return; ctx = canvas.getContext("2d"); if (L) L.fadeG = null; lastT = -1; running = true; cancelAnimationFrame(raf); raf = requestAnimationFrame(loop); if (L && SP) draw(window.performance ? performance.now() : 0); },
      stop: function () { running = false; cancelAnimationFrame(raf); },
      draw: draw,
      setMode: function (m) { if (m !== "band" && m !== "ambient" && m !== "inline") return; if (m === mode) return; mode = m; if (L) { layout(); sprites(); lanes(); for (var i = 0; i < order.length; i++) { var T = threads[order[i]]; T.y = T.ty; T.label = null; } AGG.y = AGG.ty; } },
      // optional: which agent is under a point (CSS px inside the canvas) — for tap-to-name in ambient
      pick: function (x, y) {
        if (!L) return null; var best = null, bd = (L.gapNow || 16) / 2 + 2;
        for (var i = 0; i < order.length; i++) { var T = threads[order[i]]; if (T.vis < 0.3) continue; var d = Math.abs(T.y - y); if (d < bd) { bd = d; best = T; } }
        if (AGG.vis > 0.3 && Math.abs(AGG.y - y) < bd) return { id: null, name: AGG.name + " more", ids: AGG.members.map(function (m) { return m.id; }) };
        return best ? { id: best.id, name: best.name, state: best.st } : null;
      },
      create: create
    };
    return api;
  }

  (window.BoardAnims = window.BoardAnims || {}).threads = create();
})();
</script>
<script id="anim-halo">
(function () {
  "use strict";
  var REG = (window.BoardAnims = window.BoardAnims || {});
  var SIG_D = "M21.77,12.02c-.53-.83-1.09-1.6-1.68-2.33-.01-.02-.03-.03-.04-.05C15.85,4.37,10.21,1.34,4.3.38c-.4-.07-.8-.13-1.2-.18-.08,0-.15-.02-.23-.03C2.27.11,1.67.06,1.07.03.81.02.55,0,.3,0c-.1,0-.2,0-.3,0v1.03c1.07.02,2.15.1,3.23.27.26.05.51.1.77.16,2.87.83,5.58,2.49,7.8,5.1,2.46,2.92,3.66,6.32,3.82,9.69-2.49-2.67-5.69-4.76-9.42-5.92-2.07-.64-4.15-.95-6.19-.99v.96c1.93.08,3.9.42,5.87,1.07,4.02,1.33,7.33,3.86,9.71,7.03-.17,2.02-.69,3.99-1.54,5.81-3.04-4.28-8-7.26-14.03-7.3v1c5.9.18,10.57,3.4,13.22,7.83-2.65,4.43-7.31,7.65-13.22,7.83v1c6.04-.03,10.99-3.02,14.03-7.3.85,1.82,1.38,3.79,1.54,5.81-2.38,3.17-5.69,5.7-9.71,7.03-1.97.65-3.94.99-5.87,1.07v.96c2.04-.04,4.12-.34,6.19-.99,3.74-1.16,6.94-3.25,9.42-5.92-.16,3.37-1.36,6.77-3.82,9.69-2.22,2.62-4.93,4.28-7.8,5.1-.26.06-.51.11-.77.16-1.08.17-2.16.25-3.23.27v1.03c.1,0,.2,0,.3,0,.26,0,.52-.02.77-.03.6-.03,1.2-.07,1.8-.14.08,0,.15-.02.23-.03.4-.05.8-.1,1.2-.17,5.9-.96,11.55-3.99,15.75-9.25.01-.02.03-.03.04-.05.59-.74,1.15-1.51,1.68-2.33,2.76-4.19,4.02-8.97,3.98-13.73.04-4.76-1.23-9.54-3.98-13.73ZM13.74,6.82c.86.86,1.68,1.8,2.43,2.85,2.78,3.91,3.83,8.39,3.48,12.73-.63-1.46-1.43-2.85-2.37-4.14.26-3.88-.8-7.92-3.53-11.44ZM15.02,25.75c.92-1.62,1.58-3.39,1.95-5.22.94,1.64,1.66,3.4,2.12,5.22-.46,1.83-1.18,3.58-2.12,5.22-.37-1.83-1.03-3.6-1.95-5.22ZM13.74,44.67c2.74-3.52,3.8-7.55,3.53-11.44.95-1.29,1.74-2.68,2.37-4.14.35,4.33-.7,8.82-3.48,12.73-.75,1.05-1.57,1.99-2.43,2.85ZM16.4,43.71c.3-.35.6-.7.88-1.08,3.96-5.23,4.88-11.34,3.5-16.89,1.38-5.55.46-11.67-3.5-16.89-.28-.37-.58-.73-.88-1.08,4.87,4.63,7.55,11.29,7.64,17.97-.09,6.68-2.77,13.33-7.64,17.97Z";
  var SIG_W = 25.75, SIG_H = 51.49;
  var TAU = Math.PI * 2;
  var NS = 8, SLOTS = 8, STEP = 2, MAXR = 8;
  var RIPPLE_MS = 24000, SWEEP_MS = 2600, COOL_MS = 20000, BREATH_MS = 9000, PULSE_MS = 4800;
  var OMEGA = 0.42;
  var EXIT = [3.6, 8.5, 15.9, 25.2];
  var QUIET = [128, 66, 26], QUIET_HI = [172, 96, 46];
  var WORK = [235, 103, 15], WORK_HI = [255, 157, 107];
  var NEEDS = [243, 187, 82], NEEDS_HI = [255, 222, 150];
  var STUCK = [242, 107, 94], STUCK_HI = [255, 150, 136];
  var CREAM = [255, 232, 217];
  var RANK = { stuck: 0, needs: 0, working: 1, done: 2, idle: 3 };

  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function sstep(a, b, x) { x = clamp((x - a) / (b - a), 0, 1); return x * x * (3 - 2 * x); }
  function hashStr(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } h ^= h >>> 13; h = Math.imul(h, 1274126177); h ^= h >>> 16; return h >>> 0; }
  function h01(h, salt) { var n = Math.imul((h ^ Math.imul(salt, 668265263)) | 0, 374761393); n = Math.imul(n ^ (n >>> 13), 1274126177); n ^= n >>> 16; return (n >>> 0) / 4294967296; }
  var CC = new Array(32768);
  function rgb(r, g, b) {
    r = r < 0 ? 0 : r > 255 ? 255 : r | 0; g = g < 0 ? 0 : g > 255 ? 255 : g | 0; b = b < 0 ? 0 : b > 255 ? 255 : b | 0;
    var k = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3), s = CC[k];
    if (s === undefined) { s = "rgb(" + (((r >> 3) << 3) + 4) + "," + (((g >> 3) << 3) + 4) + "," + (((b >> 3) << 3) + 4) + ")"; CC[k] = s; }
    return s;
  }
  function classify(a) {
    var k = a.detail && a.detail.kind;
    if (k === "stuck" || k === "error") return "stuck";
    if (a.group === "needs") return "needs";
    if (a.group === "working") return "working";
    if (a.group === "done") return "done";
    return "idle";
  }
  function silence(ageMs) { if (!(ageMs > 8000)) return 1; return Math.max(0.06, 1 - 0.94 * (ageMs - 8000) / 52000); }

  function create() {
    var canvas = null, ctx = null, mode = "band", W = 720, H = 120, ratio = 1, bg = "#1b1a18";
    var geoms = [], sig = { x: 0, y: 0, w: 0, h: 0, sc: 1 }, glow = null, body = null, pad = 0;
    var lanes = Object.create(null), prevAge = Object.create(null), prevWf = Object.create(null);
    var lastT = -1, running = false, raf = 0, lastFrame = -1e9, calm = false, flare = 0, clock = 0;
    var NMAX = 240;
    var pts = new Float32Array(NS * NMAX * 2), rip = new Float32Array(NMAX), shn = new Float32Array(NMAX);
    var col = [0, 0, 0], hi = [0, 0, 0];
    var sigPath = null;

    function mkGeom(n) { return { n: n, x: new Float32Array(n), y: new Float32Array(n), nx: new Float32Array(n), ny: new Float32Array(n), s: new Float32Array(n), env: new Float32Array(n), w: new Float32Array(n), K: 2.6, lw: 0.75, halo: 6, lx: 0, ly: 0 }; }
    function normals(g) {
      for (var i = 0; i < g.n; i++) {
        var a = Math.max(0, i - 1), b = Math.min(g.n - 1, i + 1), dx = g.x[b] - g.x[a], dy = g.y[b] - g.y[a], l = Math.hypot(dx, dy) || 1;
        g.nx[i] = -dy / l; g.ny[i] = dx / l;
      }
    }
    function buildBand() {
      var u = H / 120, sigH = H * 0.68, sc = sigH / SIG_H, sw = SIG_W * sc, cy = H / 2;
      sig = { x: W - W * 0.04 - sw, y: cy - sigH / 2, w: sw, h: sigH, sc: sc };
      var xs = sig.x + 0.4, xe = W * 0.03, BUL = [6, 9, 11.5, 13.5], END = [2, 5, 9, 14];
      geoms = [];
      for (var k = 0; k < SLOTS; k++) {
        var lv = k >> 1, side = (k & 1) ? 1 : -1, h0 = EXIT[lv] * sc, n = 120, g = mkGeom(n);
        for (var i = 0; i < n; i++) {
          var s = i / (n - 1), off = h0 + (END[lv] * u - h0) * sstep(0, 1, s) + BUL[lv] * u * Math.sin(Math.PI * Math.pow(s, 0.75));
          g.s[i] = s; g.x[i] = xs + (xe - xs) * s; g.y[i] = cy + side * off;
          g.env[i] = sstep(0, 0.012, s) * (1 - sstep(0.74, 1, s));
          g.w[i] = (1.2 + 1.7 * Math.sin(Math.PI * Math.pow(s, 0.8))) * u * (0.9 + 0.08 * lv);
        }
        normals(g); g.K = 2.6; g.lw = 0.75; g.halo = 9 * u; g.lx = g.x[n - 1]; g.ly = g.y[n - 1];
        geoms.push(g);
      }
    }
    function buildAmbient() {
      var R = Math.min(W, H), cx = W / 2, cy = H / 2, sigH = R * 0.17, sc = sigH / SIG_H, sw = SIG_W * sc;
      sig = { x: cx - sw / 2, y: cy - sigH / 2, w: sw, h: sigH, sc: sc };
      var a0 = -22 * Math.PI / 180, a1 = 274 * Math.PI / 180, u = R / 720;
      geoms = [];
      for (var k = 0; k < SLOTS; k++) {
        var r = R * (0.152 + k * 0.0425), n = 220, g = mkGeom(n);
        for (var i = 0; i < n; i++) {
          var s = i / (n - 1), th = a0 + (a1 - a0) * s;
          g.s[i] = s; g.x[i] = cx + r * Math.cos(th); g.y[i] = cy + r * Math.sin(th);
          g.nx[i] = Math.cos(th); g.ny[i] = Math.sin(th);
          g.env[i] = sstep(0, 0.03, s) * (1 - 0.55 * sstep(0.9, 1, s));
          g.w[i] = (1.6 + 1.9 * Math.sin(Math.PI * Math.pow(s, 0.8))) * u;
        }
        g.K = 3.4; g.lw = 0.85; g.halo = 13 * u; g.lx = g.x[n - 1] + 10 * u; g.ly = g.y[n - 1];
        geoms.push(g);
      }
    }
    function buildInline() {
      var u = H / 36, sigH = H * 0.56, sc = sigH / SIG_H, sw = SIG_W * sc, cy = H / 2;
      sig = { x: W - 8 * u - sw, y: cy - sigH / 2, w: sw, h: sigH, sc: sc };
      var xs = sig.x - 2 * u, xe = 6 * u, n = 110, g = mkGeom(n);
      for (var i = 0; i < n; i++) {
        var s = i / (n - 1);
        g.s[i] = s; g.x[i] = xs + (xe - xs) * s; g.y[i] = cy; g.nx[i] = 0; g.ny[i] = 1;
        g.env[i] = sstep(0, 0.03, s) * (1 - sstep(0.7, 1, s));
        g.w[i] = (1.0 + 1.9 * Math.sin(Math.PI * Math.pow(s, 0.8))) * u;
      }
      g.K = 2.6; g.lw = 0.8; g.halo = 9 * u; g.lx = xe; g.ly = cy;
      geoms = []; for (var k = 0; k < SLOTS; k++) geoms.push(g);
    }
    function buildSprites() {
      if (!sigPath) sigPath = new Path2D(SIG_D);
      pad = sig.h * 0.5;
      var cw = Math.max(2, Math.ceil((sig.w + 2 * pad) * ratio)), ch = Math.max(2, Math.ceil((sig.h + 2 * pad) * ratio)), k = sig.sc * ratio;
      glow = document.createElement("canvas"); glow.width = cw; glow.height = ch;
      var g = glow.getContext("2d");
      g.setTransform(k, 0, 0, k, pad * ratio - 10000, pad * ratio);
      g.shadowOffsetX = 10000; g.fillStyle = "#000";
      g.shadowBlur = sig.h * 0.26 * ratio; g.shadowColor = "rgba(235,103,15,0.75)"; g.fill(sigPath);
      g.shadowBlur = sig.h * 0.08 * ratio; g.shadowColor = "rgba(255,157,107,0.55)"; g.fill(sigPath);
      body = document.createElement("canvas"); body.width = cw; body.height = ch;
      var b = body.getContext("2d");
      b.setTransform(k, 0, 0, k, pad * ratio, pad * ratio); b.fillStyle = "#ffe8d9"; b.fill(sigPath);
    }
    function rebuild() {
      if (mode === "ambient") buildAmbient(); else if (mode === "inline") buildInline(); else buildBand();
      if (canvas) buildSprites();
    }

    function newLane(id, a) {
      var h = hashStr(id), L = { id: id, h: h, slot: -1, name: "", label: "", labelFor: "", cls: "idle", agg: 0,
        vis: 0, tVis: 1, wWork: 0, wNeeds: 0, wStuck: 0, tWork: 0, tNeeds: 0, tStuck: 0, motion: 0, tMotion: 0,
        phase: h01(h, 3) * TAU, seedMs: h01(h, 9) * PULSE_MS, doneAge: -1, wfFrac: 0, wfFracT: 0, wfOn: 0, wfOnT: 0,
        rip: new Float32Array(MAXR * 2), nR: 0, D: new Float32Array(NS), F: new Float32Array(NS), want: true };
      for (var j = 0; j < NS; j++) { L.D[j] = -1 + 2 * (j + 0.5) / NS + (h01(h, 20 + j) - 0.5) * 0.18; L.F[j] = (h01(h, 40 + j) - 0.5) * 0.45; }
      lanes[id] = L;
      return L;
    }
    function addRipple(L, amp) {
      flare = Math.min(0.35, flare + 0.1);
      if (L.nR > 0 && L.rip[(L.nR - 1) * 2] < 900) { L.rip[(L.nR - 1) * 2 + 1] = Math.min(1.8, L.rip[(L.nR - 1) * 2 + 1] + 0.5 * amp); return; }
      if (L.nR >= MAXR) { for (var r = 1; r < MAXR; r++) { L.rip[(r - 1) * 2] = L.rip[r * 2]; L.rip[(r - 1) * 2 + 1] = L.rip[r * 2 + 1]; } L.nR--; }
      L.rip[L.nR * 2] = 0; L.rip[L.nR * 2 + 1] = amp; L.nR++;
    }
    function applyState(L, c, a, fresh) {
      L.tWork = c === "working" ? 1 : 0; L.tNeeds = c === "needs" ? 1 : 0; L.tStuck = c === "stuck" ? 1 : 0;
      L.tMotion = c === "working" ? silence(a ? a.ageMs : 0) : 0;
      if (c === "done") { if (L.cls !== "done" || fresh) { var age = a && isFinite(a.ageMs) ? a.ageMs : 0; L.doneAge = fresh && age > 4000 ? SWEEP_MS + age : 0; } }
      else L.doneAge = -1;
      var wf = a && a.workflows ? a.workflows : [], run = null;
      for (var i = 0; i < wf.length; i++) if (wf[i] && wf[i].state === "running" && wf[i].total > 0) { run = wf[i]; break; }
      if (run) { L.wfFracT = clamp(run.done / run.total, 0, 1); L.wfOnT = 1; if (fresh) { L.wfFrac = L.wfFracT; } }
      else L.wfOnT = 0;
      if (fresh) { L.wWork = L.tWork; L.wNeeds = L.tNeeds; L.wStuck = L.tStuck; L.motion = L.tMotion; L.wfOn = L.wfOnT; }
      L.cls = c;
    }
    function takeSlot(L, used, reserved) {
      if (mode === "inline") { L.slot = 0; return; }
      var pref = L.h % SLOTS;
      for (var k = 0; k < SLOTS; k++) { var s = (pref + k) % SLOTS; if (s !== reserved && !used[s]) { L.slot = s; used[s] = L; return; } }
      var victim = -1, vv = 2;
      for (var q = 0; q < SLOTS; q++) if (q !== reserved && used[q] && !used[q].want && used[q].vis < vv) { vv = used[q].vis; victim = q; }
      if (victim >= 0) { delete lanes[used[victim].id]; L.slot = victim; used[victim] = L; }
    }

    function update(agents, now) {
      var list = [], i, a, id, L;
      agents = Array.isArray(agents) ? agents : [];
      for (i = 0; i < agents.length; i++) { a = agents[i]; if (!a || a.empty || !a.id) continue; if (a.group === "terminal" || a.kind === "terminal") continue; list.push(a); }
      if (mode === "inline") list = list.slice(0, 1);
      var cls = {};
      for (i = 0; i < list.length; i++) cls[list[i].id] = classify(list[i]);
      list.sort(function (x, y) { return RANK[cls[x.id]] - RANK[cls[y.id]] || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0); });
      var indiv = list, rest = [];
      if (list.length > SLOTS) { indiv = list.slice(0, SLOTS - 1); rest = list.slice(SLOTS - 1); }
      var act = {}, nextAge = Object.create(null), nextWf = Object.create(null);
      for (i = 0; i < list.length; i++) {
        a = list[i]; id = a.id;
        var p = prevAge[id];
        if (p != null && isFinite(a.ageMs) && a.ageMs + 250 < p) act[id] = 1;
        nextAge[id] = a.ageMs;
        var wd = 0, wf = a.workflows || [];
        for (var w = 0; w < wf.length; w++) if (wf[w]) wd += wf[w].done || 0;
        if (prevWf[id] != null && wd > prevWf[id]) act[id] = 1;
        nextWf[id] = wd;
      }
      prevAge = nextAge; prevWf = nextWf;
      for (id in lanes) lanes[id].want = false;
      var used = new Array(SLOTS), reserved = rest.length ? SLOTS - 1 : -1;
      for (id in lanes) { L = lanes[id]; if (L.slot >= 0 && L.vis > 0.02 && !used[L.slot]) used[L.slot] = L; }
      var fresh = [];
      for (i = 0; i < indiv.length; i++) {
        a = indiv[i]; L = lanes[a.id];
        var isNew = !L;
        if (!L) L = newLane(a.id, a);
        L.want = true; L.tVis = 1; L.agg = 0; L.name = String(a.name || a.id).replace(/\s+/g, " ").trim();
        if (isNew || L.slot < 0 || L.slot === reserved || (used[L.slot] && used[L.slot] !== L)) { if (used[L.slot] === L) used[L.slot] = null; fresh.push(L); L.slot = -1; }
        else used[L.slot] = L;
        applyState(L, cls[a.id], a, isNew);
        if (act[a.id] && !isNew) addRipple(L, 1);
      }
      for (i = 0; i < fresh.length; i++) takeSlot(fresh[i], used, reserved);
      if (rest.length) {
        L = lanes.__more || newLane("__more", null);
        var newAgg = L.slot !== SLOTS - 1;
        L.want = true; L.tVis = 1; L.slot = SLOTS - 1; L.agg = rest.length; L.name = "+" + rest.length + " more";
        var best = "idle", anyAct = false, ag = null;
        for (i = 0; i < rest.length; i++) { var c = cls[rest[i].id]; if (RANK[c] < RANK[best]) { best = c; ag = rest[i]; } if (act[rest[i].id]) anyAct = true; }
        applyState(L, best === "done" ? "idle" : best, ag, newAgg);
        if (anyAct) addRipple(L, 0.7);
      }
      for (id in lanes) { L = lanes[id]; if (!L.want) { L.tVis = 0; L.tMotion = 0; } }
    }

    function advance(dt) {
      var kC = 1 - Math.exp(-dt / 900), kM = 1 - Math.exp(-dt / 1600), kV = 1 - Math.exp(-dt / 800), moving = false;
      flare *= Math.exp(-dt / 900);
      for (var id in lanes) {
        var L = lanes[id];
        L.wWork += (L.tWork - L.wWork) * kC; L.wNeeds += (L.tNeeds - L.wNeeds) * kC; L.wStuck += (L.tStuck - L.wStuck) * kC;
        L.motion += (L.tMotion - L.motion) * kM; L.vis += (L.tVis - L.vis) * kV;
        L.wfFrac += (L.wfFracT - L.wfFrac) * kC; L.wfOn += (L.wfOnT - L.wfOn) * kC;
        L.phase += dt * 0.001 * OMEGA * L.motion;
        if (L.doneAge >= 0) L.doneAge += dt;
        var r = 0;
        while (r < L.nR) {
          L.rip[r * 2] += dt;
          if (L.rip[r * 2] > RIPPLE_MS) { for (var q = r + 1; q < L.nR; q++) { L.rip[(q - 1) * 2] = L.rip[q * 2]; L.rip[(q - 1) * 2 + 1] = L.rip[q * 2 + 1]; } L.nR--; }
          else r++;
        }
        if (!L.want && L.vis < 0.004) { delete lanes[id]; continue; }
        if (L.nR || L.motion > 0.02 || L.wNeeds > 0.02 || Math.abs(L.tVis - L.vis) > 0.01 || (L.doneAge >= 0 && L.doneAge < SWEEP_MS + COOL_MS) || Math.abs(L.tWork - L.wWork) > 0.01 || Math.abs(L.wfFracT - L.wfFrac) > 0.005) moving = true;
      }
      calm = !moving && flare < 0.01;
    }

    function mix3(o, a, b, t) { o[0] = a[0] + (b[0] - a[0]) * t; o[1] = a[1] + (b[1] - a[1]) * t; o[2] = a[2] + (b[2] - a[2]) * t; }

    function strandRun(n, i0, i1, style, a) {
      ctx.strokeStyle = style;
      for (var grp = 0; grp < 2; grp++) {
        ctx.globalAlpha = Math.min(1, a * (grp ? 1.25 : 0.7));
        ctx.beginPath();
        for (var j = 0; j < NS; j++) {
          var core = j >= 2 && j <= NS - 3;
          if ((grp === 1) !== core) continue;
          var o = (j * n + i0) * 2; ctx.moveTo(pts[o], pts[o + 1]);
          for (var i = i0 + 1; i <= i1; i++) { o = (j * n + i) * 2; ctx.lineTo(pts[o], pts[o + 1]); }
        }
        ctx.stroke();
      }
    }

    function drawLane(L, g, t) {
      var n = g.n, i, j, r, c;
      var nr = L.nR;
      for (i = 0; i < n; i++) rip[i] = 0;
      for (r = 0; r < nr; r++) {
        var age = L.rip[r * 2], sr = age / RIPPLE_MS;
        var amp = L.rip[r * 2 + 1] * Math.min(1, age / 300) * Math.pow(1 - sr, 0.9);
        var wr = 0.014 + 0.02 * sr, inv = 1 / wr;
        var i0 = Math.max(0, Math.floor((sr - 3 * wr) * (n - 1))), i1 = Math.min(n - 1, Math.ceil((sr + 3 * wr) * (n - 1)));
        for (i = i0; i <= i1; i++) { var d = (g.s[i] - sr) * inv; rip[i] += amp * Math.exp(-d * d); }
      }
      var ph = L.phase, K = g.K, D = L.D, F = L.F;
      for (i = 0; i < n; i++) {
        var phi = TAU * K * g.s[i] + ph, cs = Math.cos(phi), sn = Math.sin(phi);
        shn[i] = sn > 0 ? sn * sn * sn * sn : 0;
        var ww = g.w[i] * (1 + 0.9 * Math.min(1.2, rip[i])), bx = g.x[i], by = g.y[i], nx = g.nx[i], ny = g.ny[i];
        for (j = 0; j < NS; j++) { var off = ww * (D[j] * cs + F[j]), o = (j * n + i) * 2; pts[o] = bx + nx * off; pts[o + 1] = by + ny * off; }
      }
      var wW = L.wWork, wN = L.wNeeds, wS = L.wStuck;
      mix3(col, QUIET, WORK, wW); mix3(col, col, NEEDS, wN); mix3(col, col, STUCK, wS);
      mix3(hi, QUIET_HI, WORK_HI, wW); mix3(hi, hi, NEEDS_HI, wN); mix3(hi, hi, STUCK_HI, wS);
      var pulse = 0.5 - 0.5 * Math.cos(TAU * (t + L.seedMs) / PULSE_MS);
      var laneA = L.vis * (0.15 + wW * (0.12 + 0.12 * L.motion) + wN * (0.5 + 0.22 * pulse) + wS * 0.08);
      if (L.agg) laneA *= 0.8;
      var fillS = -1, fillI = 0;
      if (L.doneAge >= 0) {
        if (L.doneAge < SWEEP_MS) { var x = L.doneAge / SWEEP_MS; fillS = (1 - Math.pow(1 - x, 3)) * 1.1; fillI = 1; }
        else { fillS = 2; fillI = Math.pow(Math.max(0, 1 - (L.doneAge - SWEEP_MS) / COOL_MS), 1.6); }
      } else if (L.wfOn > 0.01) { fillS = L.wfFrac; fillI = 0.5 * L.wfOn; }
      if (!g.len) { var ln = 0; for (i = 1; i < n; i++) ln += Math.hypot(g.x[i] - g.x[i - 1], g.y[i] - g.y[i - 1]); g.len = ln; }
      // needs halo (under the strands): wide soft amber band, one run per alpha level
      if (wN > 0.01) {
        ctx.strokeStyle = rgb(NEEDS[0], NEEDS[1], NEEDS[2]);
        for (var pass = 0; pass < 2; pass++) {
          ctx.lineWidth = pass ? g.halo * 0.4 : g.halo;
          var base = L.vis * wN * (pass ? 0.06 + 0.12 * pulse : 0.03 + 0.07 * pulse), hs0 = -1, hA = -1;
          for (i = 0; i <= n; i++) {
            var ha = i < n ? Math.round(base * g.env[i] * 96) : -2;
            if (ha !== hA || i === n) {
              if (hs0 >= 0 && hA > 0 && i - 1 > hs0) { ctx.globalAlpha = hA / 96; ctx.beginPath(); ctx.moveTo(g.x[hs0], g.y[hs0]); for (j = hs0 + 1; j < i; j++) ctx.lineTo(g.x[j], g.y[j]); if (i < n) ctx.lineTo(g.x[i], g.y[i]); ctx.stroke(); }
              hs0 = i; hA = ha;
            }
          }
        }
      }
      // strands: per chunk style, merged into runs of identical style so the body is one stroke
      ctx.lineWidth = g.lw;
      var nc = Math.ceil((n - 1) / STEP), dashK = g.len / 11, runS = -1, runE = -1, runC = "", runA = 0;
      var tone = 0.22 * wW + 0.15 * wN;
      var br = col[0] + (hi[0] - col[0]) * tone, bgc = col[1] + (hi[1] - col[1]) * tone, bb0 = col[2] + (hi[2] - col[2]) * tone;
      for (c = 0; c <= nc; c++) {
        var cs0 = -1, cs1 = -1, cst = "", ca = 0;
        if (c < nc) {
          var c0 = c * STEP, c1 = Math.min(n - 1, c0 + STEP), im = (c0 + c1) >> 1, s = g.s[im], env = g.env[im];
          var a = laneA * env;
          if (wS > 0.01 && (((s * dashK) | 0) & 1)) a *= 1 - 0.95 * wS;
          var f = fillI > 0 ? fillI * clamp((fillS - s) / 0.08 + 0.5, 0, 1) : 0;
          var rr = br, gg = bgc, bb = bb0;
          if (f > 0) { rr += (CREAM[0] - rr) * f; gg += (CREAM[1] - gg) * f; bb += (CREAM[2] - bb) * f; a *= 1 + 1.1 * f; }
          ca = Math.round(Math.min(1, a) * 160) / 160;
          if (ca > 0.003) { cs0 = c0; cs1 = c1; cst = rgb(rr, gg, bb); }
        }
        if (cs0 >= 0 && runS >= 0 && cst === runC && ca === runA && cs0 === runE) { runE = cs1; continue; }
        if (runS >= 0) strandRun(n, runS, runE, runC, runA);
        runS = cs0; runE = cs1; runC = cst; runA = ca;
      }
      // ripples: extra light where a write is travelling
      if (nr) {
        ctx.strokeStyle = rgb(hi[0] + (CREAM[0] - hi[0]) * 0.45, hi[1] + (CREAM[1] - hi[1]) * 0.45, hi[2] + (CREAM[2] - hi[2]) * 0.45);
        for (i = 0; i < n - 1; i += 2) {
          var i2 = Math.min(n - 1, i + 2), rv = 0.5 * (rip[i] + rip[i2]); if (rv < 0.03) continue;
          var ra = L.vis * rv * g.env[i + 1] * 0.5; if (ra < 0.004) continue;
          ctx.globalAlpha = ra > 1 ? 1 : ra;
          ctx.beginPath();
          for (j = 0; j < NS; j++) { var q = (j * n + i) * 2; ctx.moveTo(pts[q], pts[q + 1]); ctx.lineTo(pts[q + 2], pts[q + 3]); if (i2 > i + 1) ctx.lineTo(pts[q + 4], pts[q + 5]); }
          ctx.stroke();
        }
      }
    }

    function labelOf(L, maxW) {
      if (L.labelFor === L.name) return L.label;
      var s = L.name || "";
      if (ctx.measureText(s).width > maxW) { while (s.length > 1 && ctx.measureText(s + "…").width > maxW) s = s.slice(0, -1); s += "…"; }
      L.label = s; L.labelFor = L.name; return s;
    }

    function draw(t) {
      if (!ctx) return;
      if (!isFinite(t)) t = performance.now();
      var dt = lastT < 0 ? 16 : clamp(t - lastT, 0, 1000); lastT = t; clock = t;
      advance(dt);
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.globalCompositeOperation = "source-over"; ctx.globalAlpha = 1;
      ctx.fillStyle = bg; ctx.fillRect(0, 0, W, H);
      ctx.lineCap = "butt"; ctx.lineJoin = "round";
      var id, L;
      for (id in lanes) { L = lanes[id]; if (L.slot < 0 || L.vis < 0.003) continue; drawLane(L, geoms[L.slot], t); }
      // signet
      var breath = 0.5 - 0.5 * Math.cos(TAU * t / BREATH_MS), small = mode === "inline";
      if (glow) {
        ctx.globalCompositeOperation = "lighter";
        var gw = glow.width / ratio, gh = glow.height / ratio;
        ctx.globalAlpha = Math.min(1, (small ? 0.12 : 0.2) + (small ? 0.06 : 0.22) * breath + flare);
        ctx.drawImage(glow, sig.x - pad, sig.y - pad, gw, gh);
        ctx.globalCompositeOperation = "source-over";
        ctx.globalAlpha = small ? 0.42 + 0.08 * breath : 0.86 + 0.1 * breath;
        ctx.drawImage(body, sig.x - pad, sig.y - pad, gw, gh);
      }
      ctx.globalCompositeOperation = "source-over";
      if (mode === "ambient") {
        var u = Math.min(W, H) / 720;
        ctx.font = "400 " + Math.round(14 * u) + "px \"JetBrains Mono\", ui-monospace, Menlo, monospace";
        ctx.textBaseline = "middle";
        for (id in lanes) {
          L = lanes[id]; if (L.slot < 0 || L.vis < 0.02) continue;
          var g = geoms[L.slot], fillHot = L.doneAge >= 0 ? Math.max(0, 1 - Math.max(0, L.doneAge - SWEEP_MS) / COOL_MS) : 0;
          var c = L.wNeeds > 0.5 ? NEEDS : L.wStuck > 0.5 ? STUCK : null;
          if (c) ctx.fillStyle = rgb(c[0], c[1], c[2]);
          else if (L.wWork > 0.5 || fillHot > 0.2) ctx.fillStyle = "#ffe8d9";
          else ctx.fillStyle = "#8f877c";
          ctx.globalAlpha = L.vis * (c ? 0.95 : L.wWork > 0.5 || fillHot > 0.2 ? 0.78 : 0.6);
          ctx.fillText(labelOf(L, 280 * u), g.lx, g.ly);
        }
      } else if (mode === "band") {
        for (id in lanes) {
          L = lanes[id]; if (!L.agg || L.slot < 0) continue;
          var gb = geoms[L.slot], ub = H / 120;
          ctx.font = "400 " + Math.round(11 * ub) + "px \"JetBrains Mono\", ui-monospace, Menlo, monospace";
          ctx.textBaseline = "middle"; ctx.fillStyle = "#8f877c"; ctx.globalAlpha = 0.85 * L.vis;
          ctx.fillText("+" + L.agg, gb.x[Math.floor(gb.n * 0.86)], gb.y[Math.floor(gb.n * 0.86)] + 9 * ub);
        }
      }
      ctx.globalAlpha = 1;
    }

    function frame(t) {
      raf = 0;
      if (!running) return;
      if (!document.hidden) {
        var gap = calm ? 66 : 33;
        if (t - lastFrame >= gap - 2) { lastFrame = t; draw(t); }
      }
      raf = requestAnimationFrame(frame);
    }
    function onVis() { if (!running) return; if (document.hidden) { if (raf) cancelAnimationFrame(raf); raf = 0; } else if (!raf) { raf = requestAnimationFrame(frame); } }

    var api = {
      name: "Halo",
      mount: function (c) {
        canvas = c; ctx = c.getContext("2d");
        try { var v = getComputedStyle(c).getPropertyValue("--anim-bg") || getComputedStyle(c).getPropertyValue("--bg"); if (v && v.trim()) bg = v.trim(); } catch (e) {}
        rebuild();
      },
      resize: function (cssW, cssH, r) {
        W = cssW || W; H = cssH || H; ratio = r || 1;
        if (canvas) { canvas.width = Math.max(1, Math.round(W * ratio)); canvas.height = Math.max(1, Math.round(H * ratio)); canvas.style.width = W + "px"; canvas.style.height = H + "px"; ctx = canvas.getContext("2d"); }
        rebuild();
        if (ctx) draw(clock || performance.now());
      },
      update: update,
      start: function () {
        if (!canvas) return;
        ctx = canvas.getContext("2d"); lastT = -1;
        draw(performance.now());
        if (running) return;
        running = true; document.addEventListener("visibilitychange", onVis);
        raf = requestAnimationFrame(frame);
      },
      stop: function () { running = false; if (raf) cancelAnimationFrame(raf); raf = 0; document.removeEventListener("visibilitychange", onVis); },
      draw: draw,
      setMode: function (m) { mode = m === "ambient" || m === "inline" ? m : "band"; rebuild(); },
      pick: function (x, y) {
        var best = null, bd = mode === "ambient" ? 16 : 10;
        for (var id in lanes) {
          var L = lanes[id]; if (L.slot < 0 || L.vis < 0.3) continue;
          var g = geoms[L.slot];
          for (var i = 0; i < g.n; i += 2) { var d = Math.hypot(g.x[i] - x, g.y[i] - y); if (d < bd) { bd = d; best = L; } }
        }
        return best ? { id: best.id === "__more" ? null : best.id, name: best.name, more: best.agg || 0 } : null;
      }
    };
    return api;
  }
  REG.halo = create();
  REG.halo.create = create;
})();
</script>
<script>
(function () {
  "use strict";
  var $ = function (id) { return document.getElementById(id); };

  /* ---------- surfaces (K0-29, WP1-F1): moduleONE.app injects window.__mo = {surface: "module" | "window", lang, build} before this script
     (spec D3 §3.5, D1 §7.7). moHost() is the one test for the host, SURFACE the one value the stylesheet (html[data-surface]) and the code
     read. Without the host a browser test may pass ?surface=module|window; neither = the module board as it always was (no attribute) ---------- */
  function moHost() { return !!(window.__mo && window.__mo.surface); }
  var SURFACE = (function () {
    var s = moHost() ? String(window.__mo.surface) : ((/[?&]surface=(module|window)\b/.exec(location.search) || [])[1] || "");
    return s === "module" || s === "window" ? s : "";
  })();
  // the app's CFBundleVersion (X.Y.Z.N, K0-08), shown in the Settings footer next to the board's own build
  var MO_BUILD = moHost() && typeof window.__mo.build === "string" && /^[0-9A-Za-z.+-]{1,32}$/.test(window.__mo.build) ? window.__mo.build : "";
  if (SURFACE) document.documentElement.setAttribute("data-surface", SURFACE);
  // under the host the viewer lease is the host's (POST /api/viewer, spec D3 §3.6): the board only reads, so a hidden window keeps no viewer (W11)
  var AGENTS_URL = moHost() ? "/api/agents?monitor=1" : "/api/agents";
  // the demo (see "demo" near the end): ?demo=1 starts it with the page, Settings → Demo at any time — under the host too, but only ever on
  // request, never by itself. &voice=script plays the sample take even when the host has a voice, &loop=1 replays it (a stand)
  var DEMO_URL = /[?&]demo=1(&|$)/.test(location.search);
  // &real=1: the demo at the real board's sizes (no large rows, no large overview) — what the owner sees on the desk, for the "Teraz" shots
  var DEMO_REAL = /[?&]real=1(&|$)/.test(location.search);
  var demo = { on: false, t0: 0, run: "", ans: null, done: {}, timer: 0, leak: 0, ls: {}, saved: null, settings: null, master: null, commander: null,
    real: null, wrapped: null, voice: /[?&]voice=script(&|$)/.test(location.search) ? "script" : "", loop: /[?&]loop=1(&|$)/.test(location.search) };
  // this script's one way to the network (a function, so every literal fetch(...) below — the reads, post and postJ — takes it): the daemon,
  // or in the demo its local stand-in (demoFetch), which never passes a request on except the owner's pets
  function fetch(u, init) { return demo.on ? demoFetch(String(u), init || {}) : window.fetch(u, init); }
  // every write of the board's own localStorage keys (the look, the saver, the reports) goes through here: the demo keeps its writes in memory
  function lsSet(k, v) {
    if (demo.on) { demo.ls[k] = v; return; }
    try { if (v == null) localStorage.removeItem(k); else localStorage.setItem(k, v); } catch (err) {}
  }

  /* ---------- the host's capabilities (spec D1 §7.7, WP1-F2): __mo also carries voice, voiceInfo, shot, shotInfo and pick, and the host calls
     __moCaps(e) with new values after a permission, a model download or a voice.* change. Read defensively: a missing or malformed field is no
     capability, never an exception (a host that injects only surface, lang and build — WP2-08 before WP5-10 — has no voice); an update
     replaces only the keys it carries. voiceOk() is the one test for dictation on every mic (spec D1 §3.4) ---------- */
  var VOICE_REASONS = ["no-mic", "mic-denied", "speech-denied", "model-missing", "server-consent-missing", "whisper-unavailable", "off", "no-engine"];
  var CAPS_NONE = { voice: false, voiceInfo: { reason: null, maxMs: 60000 }, shot: false, shotInfo: { permission: "unknown", mainIsModule: false, relaunchNeeded: false }, pick: false };
  function capsRead(src, base) {
    var b = base || CAPS_NONE, o = { voice: b.voice, voiceInfo: b.voiceInfo, shot: b.shot, shotInfo: b.shotInfo, pick: b.pick };
    try {
      if (!src || typeof src !== "object") return o;
      var own = function (k) { return Object.prototype.hasOwnProperty.call(src, k); }, v, ms;
      if (own("voice")) o.voice = src.voice === true;
      if (own("voiceInfo")) {
        v = src.voiceInfo && typeof src.voiceInfo === "object" ? src.voiceInfo : {};
        ms = typeof v.maxMs === "number" && isFinite(v.maxMs) ? Math.round(v.maxMs) : 0;
        o.voiceInfo = { reason: VOICE_REASONS.indexOf(v.reason) >= 0 ? v.reason : null, maxMs: ms >= 1000 && ms <= 300000 ? ms : 60000 };
      }
      if (own("shot")) o.shot = src.shot === true;
      if (own("shotInfo")) {
        v = src.shotInfo && typeof src.shotInfo === "object" ? src.shotInfo : {};
        o.shotInfo = { permission: v.permission === "granted" || v.permission === "denied" ? v.permission : "unknown", mainIsModule: v.mainIsModule === true, relaunchNeeded: v.relaunchNeeded === true };
      }
      if (own("pick")) o.pick = src.pick === true;
      return o;
    } catch (err) { return { voice: b.voice, voiceInfo: b.voiceInfo, shot: b.shot, shotInfo: b.shotInfo, pick: b.pick }; }
  }
  var MO_CAPS = capsRead(moHost() ? window.__mo : null, null);
  // the app's microphone (voice: true) under the host; the daemon's whisper (commander.transcription) in a browser, the old module app, the plugin
  function voiceOk() { return moHost() ? MO_CAPS.voice === true : !!mcap().transcription; }

  /* ---------- texts (spec D1 D1-27, D2 R21): every new string goes through tr(key, vars) — one pl/en table shared by this file, the task
     launcher (task.*) and the routines (rt.*, undo); the board's older English strings stay as they are. LANG = the host's __mo.lang, else
     the daemon's language (GET /api/config, K0-14, read once at start), else en. pl and en carry the same keys (dock-page.static.test) ---------- */
  var TR = {
    pl: {
      "ask.waiting": "{p} czeka na Ciebie",
      "voice.reason.no-mic": "Brak mikrofonu. Wpisz polecenie.",
      "voice.reason.mic-denied": "Włącz mikrofon dla moduleONE: Ustawienia systemowe → Prywatność i ochrona → Mikrofon.",
      "voice.reason.speech-denied": "Włącz rozpoznawanie mowy dla moduleONE: Ustawienia systemowe → Prywatność i ochrona → Rozpoznawanie mowy.",
      "voice.reason.model-missing": "Pobierz model mowy (moduleONE → Stan).",
      "voice.reason.server-consent-missing": "Polski na tym Macu rozpoznają tylko serwery Apple — włącz je w Ustawieniach moduleONE.",
      "voice.reason.whisper-unavailable": "Whisper nie działa na tym Macu — zmień silnik mowy w Ustawieniach moduleONE.",
      "voice.reason.off": "Głos jest wyłączony w Ustawieniach moduleONE.",
      "voice.reason.no-engine": "Rozpoznawanie mowy jest niedostępne na tym Macu.",
      "voice.err.busy": "Mikrofon jest używany w drugim oknie.",
      "voice.err.too-long": "Limit {s} s — nagranie zatrzymane.",
      "voice.err.nothing-heard": "Nic nie usłyszałem.",
      "voice.err.engine-failed": "Rozpoznawanie mowy nie zadziałało. Spróbuj ponownie albo wpisz polecenie.",
      "voice.err.disconnected": "Moduł odłączono w trakcie nagrania. Nagranie przepadło.",
      "amb.window": "Ambient w tym oknie",
      "med.hint": "Przytrzymaj, by mówić",
      "med.hint.tap": "Stuknij, by mówić",
      "med.mode.pet": "Mówienie do peta",
      "med.mode.chat": "Mówienie do Mastera",
      "med.hold": "Przytrzymaj",
      "med.tap": "Stuknij",
      "demo.chip": "Demo",
      "demo.group": "Demo",
      "demo.start": "Pokaż demo",
      "demo.replay": "Powtórz demo",
      "demo.stop": "Zakończ demo",
      "demo.foot": "Przykładowe dane. Nic nie trafia do agentów ani do demona.",
      "demo.done": "{name} — gotowe",
      "demo.prev": "{name} — gotowe · {age}",
      "demo.end": "Demo zakończone",
      "demo.leak": "Demo · błąd",
      "ask.voice.hold": "Przytrzymaj i odpowiedz głosem",
      "ask.voice.tap": "Stuknij i odpowiedz głosem",
      "ask.again": "Nagraj jeszcze raz",
      "ask.owl.hold": "Przytrzymaj mnie i odpowiedz",
      "ask.owl.tap": "Stuknij mnie i odpowiedz",
      "ask.owl.again": "Przytrzymaj mnie, by powtórzyć",
      "ask.owl.again.tap": "Stuknij mnie, by powtórzyć",
      "ask.send": "Wyślij",
      "ask.next": "Dalej"
    },
    en: {
      "ask.waiting": "{p} is waiting for you",
      "voice.reason.no-mic": "No microphone. Type the command.",
      "voice.reason.mic-denied": "Allow the microphone for moduleONE: System Settings → Privacy & Security → Microphone.",
      "voice.reason.speech-denied": "Allow speech recognition for moduleONE: System Settings → Privacy & Security → Speech Recognition.",
      "voice.reason.model-missing": "Download the speech model (moduleONE → Status).",
      "voice.reason.server-consent-missing": "On this Mac only Apple's servers recognise this language — turn them on in moduleONE Settings.",
      "voice.reason.whisper-unavailable": "Whisper does not work on this Mac — change the speech engine in moduleONE Settings.",
      "voice.reason.off": "Voice is turned off in moduleONE Settings.",
      "voice.reason.no-engine": "Speech recognition is not available on this Mac.",
      "voice.err.busy": "The microphone is in use in another window.",
      "voice.err.too-long": "{s} s limit — recording stopped.",
      "voice.err.nothing-heard": "I didn't hear anything.",
      "voice.err.engine-failed": "Speech recognition did not work. Try again or type the command.",
      "voice.err.disconnected": "The module was disconnected during the recording. The recording is lost.",
      "amb.window": "Ambient in this window",
      "med.hint": "Hold to talk",
      "med.hint.tap": "Tap to talk",
      "med.mode.pet": "Talk to the pet",
      "med.mode.chat": "Talk to Master",
      "med.hold": "Hold",
      "med.tap": "Tap",
      "demo.chip": "Demo",
      "demo.group": "Demo",
      "demo.start": "Show demo",
      "demo.replay": "Replay demo",
      "demo.stop": "End demo",
      "demo.foot": "Sample data. Nothing reaches your agents or the daemon.",
      "demo.done": "{name} — done",
      "demo.prev": "{name} — done · {age}",
      "demo.end": "Demo finished",
      "demo.leak": "Demo · error",
      "ask.voice.hold": "Hold to answer by voice",
      "ask.voice.tap": "Tap to answer by voice",
      "ask.again": "Record again",
      "ask.owl.hold": "Hold me to answer",
      "ask.owl.tap": "Tap me to answer",
      "ask.owl.again": "Hold me to say it again",
      "ask.owl.again.tap": "Tap me to say it again",
      "ask.send": "Send",
      "ask.next": "Next"
    }
  };
  function langOk(l) { return l === "pl" || l === "en"; }
  var LANG_HOST = moHost() && langOk(window.__mo.lang), LANG = LANG_HOST ? window.__mo.lang : "en";
  document.documentElement.setAttribute("data-lang", LANG);
  function tr(k, v) {
    var own = Object.prototype.hasOwnProperty, t = own.call(TR[LANG], k) ? TR[LANG][k] : own.call(TR.pl, k) ? TR.pl[k] : k;
    return v ? t.replace(/\{(\w+)\}/g, function (m, n) { return v[n] != null ? String(v[n]) : m; }) : t;
  }
  // the fallback: the language in the daemon's settings.json. A refusal (the peer guard, the plugin's embedded server: 501) or no answer keeps en
  function langFetch() {
    fetch("/api/config", { cache: "no-store", headers: { "X-MC-Dock": "1" } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (j) {
        if (!j || !langOk(j.language) || j.language === LANG) return;
        LANG = j.language; document.documentElement.setAttribute("data-lang", LANG);
        askBanRefresh(); render();
      })
      .catch(function () {});
  }

  var stage = $("stage"), listEl = $("list"), dotsEl = $("dots"), toastEl = $("toast"), chatEl = $("chat"), agentsEl = $("agents");
  var LIST_H = 466, SV_H = 28;   // the list's budget ends at the medallion's ridge (y 586): a page or a card never runs under it
  // list geometry (design px): rows and every control are 68 px tap targets (iPhone scale); a decision card shrinks its preview to share a page with its row, and scrolls inside only when it cannot fit a page alone
  var BTN = 68, ROW_H = 74, SH_H = 30, NU_H = 92, DC_FIX = 24, DH_H = 20, DIFF_MIN = 44, DIFF_MAX = 120, PLAN_MIN = 69, PLAN_MAX = 161, CARD_MIN = 120, DOTS_GAP = 6;
  var BUILD = "__MC_DOCK_BUILD__";
  var ORDER = ["needs", "working", "done", "idle", "terminal"];
  var LABEL = { needs: "Needs input", working: "Working", done: "Completed", idle: "Idle", terminal: "Terminals", closed: "Closed" };
  var SPIN = ["·", "✢", "✳", "✶", "✻", "✽", "✻", "✶", "✳", "✢"];
  var STALE = 20 * 60000, FRESH = 10 * 60000, AWAY = 20 * 60000, OUTAGE_SHOW = 30 * 60000;
  var AMB_DEFAULT = 1800000, AMB_MAX = 10800000;   /* the picker goes up to 3 h; the server accepts up to 24 h */
  var AMB_KEYS = ["ribbons", "wing", "staff", "currents", "wells", "sectors"], FLUX_KEYS = { currents: 1, wells: 1, sectors: 1 };   /* tide is out of the picker (19.10): its soft round pools break into rings on the module; ?anim=tide still shows it */
  var ambientAfter = AMB_DEFAULT, ambientSetAt = 0;
  try { var sv0 = localStorage.getItem("mc-dock-ambient-after"); if (sv0 != null) { ambientAfter = sv0 === "never" ? null : (+sv0 > 0 ? +sv0 : AMB_DEFAULT); ambientSetAt = 1; } } catch (err0) {}
  // the Mac window has no saver by default (spec D1 §6.3, K0-29b): "Ambient after" stays the board's shared setting (the module keeps it and
  // nothing is posted); the window follows it only once switched on in its own Settings — a per-surface choice kept in this browser, like D1-42
  var AMB_WIN_KEY = "mc-dock-ambient:window", ambWin = false;
  try { ambWin = localStorage.getItem(AMB_WIN_KEY) === "1"; } catch (errAW) {}
  function ambAuto() { return SURFACE !== "window" || ambWin; }
  var ambKey = null;
  try { ambKey = localStorage.getItem("mc-dock-ambient-key") || null; } catch (err1) {}
  var fluxOn = true, fluxSetAt = 0;
  try { var fx0 = localStorage.getItem("mc-dock-flux"); if (fx0 != null) { fluxOn = fx0 !== "0"; fluxSetAt = 1; } } catch (err2) {}
  var data = null, page = 0, pages = [], fails = 0, lastTouch = Date.now(), lastNeeds = 0, scale = 1;
  var ordered = [], laneSet = [], archived = {}, archivedReq = {}, ambient = false, sheetId = null, sheetHold = false, nextStepId = null;
  var tab = "agents";
  // the home screen: the Agents tab at rest shows the overview (every agent as a named lane); the list sits under it and the board
  // comes back home after a minute without a touch. ?view=list starts in the list (previews)
  var home = !/[?&]view=list/.test(location.search), viewMode = "band", HOME_AFTER = 60000;
  // decisions: drafts per request id, pending = answered (until the poll drops the request), sending = in flight
  var drafts = {}, pending = {}, sending = {}, seenReq = {}, toldReq = {}, netDismissed = 0, netRetried = 0;
  var qp = /[?&]page=(\d+)/.exec(location.search);
  if (qp) { page = +qp[1]; lastNeeds = 1e9; }
  var hueDrag = false;
  // test hooks: ?idle=MS overrides owner.idleMs; ?judge=1 (checking now) / ?judge=2 (idle); ?net=off simulates a lost connection; ?tab=master|settings opens a tab
  var HOOK_IDLE = (function () { var m = /[?&]idle=(\d+)/.exec(location.search); return m ? +m[1] : null; })();
  var HOOK_JUDGE = (function () { var m = /[?&]judge=(\d)/.exec(location.search); return m ? +m[1] : 0; })();
  var HOOK_NET = (function () { var m = /[?&]net=(off|ok)/.exec(location.search); return m ? m[1] : null; })();
  var HOOK_TAB = (function () { var m = /[?&]tab=(agents|master|settings)/.exec(location.search); return m ? m[1] : null; })();
  // ?still=1: screenshots of the end states (no transitions, no animations; WP-FOCUS F2)
  if (/[?&]still=1(&|$)/.test(location.search)) document.documentElement.classList.add("still");
  function applyHooks(j) {
    if (!j || !Array.isArray(j.agents)) return;
    if (HOOK_IDLE != null) j.owner = { idleMs: HOOK_IDLE };
    if (HOOK_NET === "off") j.net = { online: false, checkedAt: j.now, outages: [{ from: j.now - 120000, to: null }], stalled: (j.net && j.net.stalled) || [] };
    if (HOOK_JUDGE) {
      var run = HOOK_JUDGE === 1, k = 0;
      j.judge = { queued: run ? 1 : 0, running: run ? 1 : 0, callsLastHour: run ? 7 : 3, capPerHour: 60, lastAt: j.now - (run ? 120000 : 840000) };
      j.agents.forEach(function (a) {
        if (!a.verdict) return;
        k++;
        var lastAct = j.now - (a.ageMs || 0);
        a.verdictAt = k % 2 ? Math.min(j.now - 30000, lastAct + 60000) : lastAct - 300000;
        if (run && a.id === "p:0:297") { a.judging = true; }
      });
    }
  }

  function focusQuiet(el) { if (!el) return; try { el.focus({ preventScroll: true }); } catch (err) { try { el.focus(); } catch (err2) {} } window.scrollTo(0, 0); }
  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }
  function fmtAge(ms) {
    if (ms == null || ms < 0) return "";
    var s = Math.floor(ms / 1000);
    if (s < 60) return "now";
    var m = Math.floor(s / 60);
    if (m < 60) return m + "m";
    var h = Math.floor(m / 60);
    if (h < 48) return h + "h";
    return Math.floor(h / 24) + "d";
  }
  function fmtEl(ms) {
    var s = Math.max(0, Math.floor(ms / 1000));
    var m = Math.floor(s / 60), h = Math.floor(m / 60);
    if (h) return h + "h " + ("0" + (m % 60)).slice(-2) + "m";
    if (m) return m + "m " + ("0" + (s % 60)).slice(-2) + "s";
    return s + "s";
  }
  function fmtAgo(ms) {
    if (ms == null || ms < 60000) return "just now";
    var m = Math.floor(ms / 60000);
    if (m < 60) return m + " m ago";
    var h = Math.floor(m / 60);
    if (h < 48) return h + " h ago";
    return Math.floor(h / 24) + " d ago";
  }
  function fmtSpan(ms) {
    var m = Math.floor(ms / 60000);
    if (m < 60) return m + " m";
    var h = Math.floor(m / 60);
    return h < 48 ? h + " h" : Math.floor(h / 24) + " d";
  }
  function ownerIdle() { return data && data.owner && data.owner.idleMs != null && isFinite(data.owner.idleMs) ? data.owner.idleMs : null; }
  // unknown presence = assume he is here (the plain 20-minute rule applies)
  function ownerPresent() { var i = ownerIdle(); return i == null || i < AWAY; }
  function checkState(a) {
    if (!data) return null;
    var lastAct = data.now - (a.ageMs == null ? 0 : a.ageMs);
    var has = a.verdictAt != null && isFinite(a.verdictAt);
    return { has: has, at: has ? a.verdictAt : null, stale: has && a.verdictAt < lastAct - 5000, kind: a.verdict ? String(a.verdict).replace(/_/g, " ") : null };
  }
  function agentById(id) {
    if (!data) return null;
    for (var i = 0; i < data.agents.length; i++) if (data.agents[i].id === id) return data.agents[i];
    return null;
  }
  // a decision the board may answer: only a live hook request (the bridge owns the shapes)
  function hookReq(a) { return a && a.request && a.request.id && a.request.via === "hook" ? a.request : null; }
  function netState() { return data && data.net ? data.net : null; }
  function judgeShown() { return !!(data && data.judge); }
  function availH() { return LIST_H - (judgeShown() ? SV_H : 0); }

  /* ---------- layout ---------- */
  function fit() {
    // WebKit at pageZoom 800/720 (the module) reports innerWidth/innerHeight 719 for its 720 css viewport (float rounding; clientWidth
    // says 720): scaled by 719/720 the whole stage and every canvas on it was resampled by a hair and the thin lines went soft
    var de = document.documentElement, vw = Math.max(innerWidth, de.clientWidth || 0), vh = Math.max(innerHeight, de.clientHeight || 0);
    scale = Math.min(vw / 720, vh / 720);
    stage.style.transform = "translate(" + (vw - 720 * scale) / 2 + "px," + (vh - 720 * scale) / 2 + "px) scale(" + scale + ")";
    Anim.resize(scale);
    ClockFace.resize(scale);
  }
  function toStage(e) {
    var r = stage.getBoundingClientRect();
    return { x: (e.clientX - r.left) / scale, y: (e.clientY - r.top) / scale };
  }

  /* ---------- rows ---------- */
  var PREFIX = {
    answer: ["answer:", "pa"], confirm: ["confirm:", "pa"], asked: ["asked:", "pq"], decide: ["decide:", "pa"],
    stuck: ["stuck:", "pe"], error: ["error:", "pe"], doing: ["⎿", "pw"], done: ["done:", "pd"],
    claimed: ["done?", "pq"], start: ["start:", "pi"], shell: ["$", "pi"]
  };
  function glyph(a) {
    if (a.group === "working") return '<span class="spin">✻</span>';
    if (a.group === "needs") return a.detail.kind === "error" || a.detail.kind === "stuck" ? '<span class="ge">✕</span>' : '<span class="gn">✱</span>';
    if (a.group === "done") return '<span class="gd">●</span>';
    if (a.group === "terminal") return '<span class="gt">$</span>';
    return '<span class="gi">○</span>';
  }
  function detailParts(a) {
    var pf = PREFIX[a.detail.kind] || ["", ""];
    var text = a.detail.text || "";
    if (a.detail.kind === "error" && /rate.?limit|usage limit/i.test(text)) { pf = ["rate limited —", "pe"]; text = text.replace(/^API Error:?\s*/i, ""); }
    return { pf: pf, text: text };
  }
  // needs-input older than 20 min is demoted only while the owner is at the Mac and could have reacted; a live decision never is
  // the daemon's tidy model (16.11) flags an old question in a session without a live terminal (stale): always demoted
  function isStale(a) { return a.group === "needs" && !hookReq(a) && !a.pendingCodexAction && ((a.stale === true) || (a.ageMs != null && a.ageMs > STALE && ownerPresent())); }
  // a session that was closed somewhere else (the board remembers it): a dark dot, a dimmed name, "closed · 2 h ago"; a tap opens the sheet with Resume
  function closedRowHtml(a) {
    var at = a.closedAt != null && isFinite(a.closedAt) ? Math.round(a.closedAt / 10000) * 10000 : null;
    return '<div class="r g-closed" data-id="' + esc(a.id) + '"><div class="arch">archive</div><div class="rw">' +
      '<div class="g"><span class="gx"></span></div>' +
      '<div class="n">' + nameMark(a) + '<span class="t">' + esc(a.name) + "</span></div>" +
      '<div class="rt">' + (a.resumable ? '<span class="ic rs">resume</span>' : '<span class="ic">closed</span>') + "</div>" +
      '<div class="d">' + (at != null ? '<span data-ago="' + at + '" data-pre="closed · "></span>' : "closed") + "</div></div></div>";
  }
  // before the name: the plugin's own glyph, else the mark of the tool the agent's data names (BoardBrands: Claude Code, Codex, …), else nothing
  function nameMark(a) {
    if (a.glyphSvg) return '<span class="sg">' + a.glyphSvg + "</span>";
    var bb = window.BoardBrands, t = bb ? bb.of(a) : "";
    return t ? '<span class="sg br" title="' + esc(bb.name(t)) + '">' + bb.svg(t) + "</span>" : "";
  }
  // K0-54: Hide (today's archive) and Close behind a short swipe on a live agent's row (a terminal keeps the plain swipe)
  var RV_HTML = '<div class="rv"><span class="rvb hide" data-rv="hide" role="button">Hide</span><span class="rvb cls" data-rv="close" role="button">Close</span></div>';
  function rowHtml(a) {
    if (a.closed) return closedRowHtml(a);
    var d = detailParts(a), stale = isStale(a), next = a.id === nextStepId, ck = checkState(a), r = hookReq(a);
    var at = Math.round((data.now - (a.ageMs == null ? 0 : a.ageMs)) / 10000) * 10000;
    // a done row says when it was checked ("✓ just now") and nothing else about time: no age next to the check
    var jtShown = ck && ck.has && !a.judging, doneJt = a.group === "done" && jtShown;
    var right = a.group === "working" && a.elapsedMs != null
      ? '<span class="age el" data-el="' + (Math.round((data.now - a.elapsedMs) / 10000) * 10000) + '"></span>'
      : doneJt ? ""
      : '<span class="age" data-at="' + (a.ageMs == null ? "" : at) + '"' + (a.group === "needs" ? ' data-needs="1"' : "") + '></span>';
    // the agent's task list, quietly next to the time (K0-57: only from two items up)
    var tk = tasksOf(a);
    if (tk) right = '<span class="ta"><span class="tk">' + tk.done + "/" + tk.total + "</span>" + right + "</span>";
    var badges = [];
    if (rowClosing[a.id]) badges.push('<span class="bd closing">closing</span>');
    if (next) badges.push('<span class="bd next">next step</span>'); else if (stale) badges.push('<span class="bd stale">stale?</span>');
    if (r) badges.push('<span class="bd ask">' + (pending[r.id] ? "sent" : "decision") + "</span>");
    if (a.networkError) badges.push('<span class="bd hollow">no network</span>');
    if (a.judging) {
      badges.push('<span class="bd judging"><i></i>checking</span>');
    } else if (ck && ck.stale) {
      badges.push('<span class="bd hollow">stale check</span>');
    } else if (a.verdict && a.group === "done") {
      badges.push(a.certainty === "certain" ? '<span class="bd verified">verified</span>' : '<span class="bd unverified">unverified</span>');
    } else if (a.certainty && (a.group === "done" || a.certainty !== "certain")) {
      badges.push('<span class="bd ' + a.certainty + '">' + { certain: "confirmed", probable: "likely", guess: "guess" }[a.certainty] + "</span>");
    }
    var badge = badges.join("");
    // the "checked N m ago" note fits next to at most one badge at 15 px; with more it would only ellipsize, so it stays in the preview sheet
    // (a done row whose age gave way to it keeps it whatever the badges: it is the row's only time)
    if (jtShown && (badges.length <= 1 || doneJt)) badge += '<span class="jt" data-ago="' + (Math.round(ck.at / 10000) * 10000) + '" data-pre="' + (ck.stale ? "checked " : "✓ ") + '"></span>';
    if (badge) right += '<span class="bl">' + badge + "</span>";
    right += rowWatch[a.id] ? '<span class="ic wch">following</span>'
      : a.active ? '<span class="ic here">on screen</span>'
      : a.inPlugin ? '<span class="ic">obsidian</span>'
      : a.kind === "background" ? '<span class="ic">background</span>' : "";   // an agent outside Obsidian has no mark (no EXTERNAL)
    return '<div class="r g-' + a.group + (a.active ? " here" : "") + (stale ? " st" : "") + (next ? " nx" : "") + (r ? " rq" : "") + '" data-id="' + esc(a.id) + '">' +
      '<div class="arch">archive</div>' + (a.group === "terminal" ? "" : RV_HTML) + '<div class="rw">' +
      '<div class="g">' + glyph(a) + "</div>" +
      '<div class="n">' + nameMark(a) + '<span class="t">' + esc(a.name) + "</span></div>" +
      '<div class="rt">' + right + "</div>" +
      '<div class="d">' + (d.pf[0] ? '<span class="p ' + d.pf[1] + '">' + esc(d.pf[0]) + "</span>" : "") + esc(d.text) + "</div>" +
      "</div></div>";
  }

  /* ---------- decision cards: question / permission / plan, posting to /api/respond ---------- */
  function draftOf(r) { var d = drafts[r.id]; if (!d) d = drafts[r.id] = { index: 0, answers: {}, sel: {}, text: {}, feedback: "", fbOpen: false }; return d; }
  // clamp = the card is taller than a whole page: it gets that height and scrolls inside (never clips a control)
  function cardShell(a, r, kind, head, body, clamp) {
    return '<div class="dc ' + kind + (sending[r.id] ? " busy" : "") + (pending[r.id] ? " done" : "") + (clamp ? " ovf" : "") + '" data-rid="' + esc(a.id) + '" data-req="' + esc(r.id) + '"' +
      (clamp ? ' style="max-height:' + (clamp - 6) + 'px"' : "") + '>' +
      '<div class="dh"><i></i>' + kind + (head ? '<span class="k">' + head + "</span>" : "") + "</div>" + body + "</div>";
  }
  // rough line counts for the pagination budget (the boxes clip anyway): 20 px sans ~ 58 chars, 17 px mono ~ 60 chars per 632 px
  function linesOf(text, per, max) { return Math.max(1, Math.min(max, Math.ceil(String(text || "").length / per))); }
  // 68 px option buttons: two columns from three options up, three from five (labels clamp to two lines)
  function optCols(q) {
    var n = (q.options || []).length;
    if (n >= 5) return 3;
    if (n >= 3) return 2;
    if (n < 2) return 1;
    var longest = 0;
    q.options.forEach(function (o) { longest = Math.max(longest, String(o.label || "").length); });
    return longest <= 30 ? 2 : 1;
  }
  // the overlay's Dictate button (ask = the card is rendered in the decision overlay, where a typed answer can be spoken)
  function micHtml() { return '<span class="amic' + (voiceOk() ? "" : " dim") + '"' + micTitle() + ' data-aact="mic" role="button" aria-label="Dictate"><i><svg viewBox="0 0 24 24"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3M9 21h6"/></svg></i></span>'; }
  // the module's voice answer: Glauka in the card's foot (#perch, placed by perchPlace) and one line beside her — the same .amic gestures (hold =
  // talk, a short tap latches); the line follows the medallion's Hold/Tap setting, says "again" once a transcript is in and carries the take's
  // caption while it runs (askMicApply). Without a pet sheet (perchCan) the round mic stands in her place and the line drops the "me"
  var MIC_SVG = '<svg viewBox="0 0 24 24"><rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3M9 21h6"/></svg>', WAVE_HTML = '<span class="wv" aria-hidden="true"><b></b><b></b><b></b><b></b><b></b><b></b><b></b><b></b><b></b></span>';
  function voiceBtn(said) {
    var tap = medMode === "tap", owl = perchCan();
    var lb = tr(owl ? (said ? (tap ? "ask.owl.again.tap" : "ask.owl.again") : tap ? "ask.owl.tap" : "ask.owl.hold") : said ? "ask.again" : tap ? "ask.voice.tap" : "ask.voice.hold");
    return '<span class="amic avb' + (voiceOk() ? "" : " dim") + '"' + micTitle() + ' data-aact="mic" data-owl="' + (owl ? 1 : 0) + '" role="button" aria-label="' + esc((owl ? perchName() + " · " : "") + lb) + '"><i>' + MIC_SVG + "</i>" + WAVE_HTML +
      '<span class="lb" data-lb="' + esc(lb) + '">' + esc(lb) + "</span></span>";
  }
  function questionCard(a, r, d, ask) {
    var qs = r.questions || [], q = qs[d.index];
    if (!q) return { h: DC_FIX + DH_H + 4 + 25, kind: "question", head: "", body: '<div class="dq">Open the question in the terminal.</div>' };
    var cols = optCols(q), n = q.options.length, rows = Math.ceil(n / cols), sel = d.sel[d.index] || [];
    var head = (qs.length > 1 ? (d.index + 1) + " of " + qs.length : "") + (q.header ? (qs.length > 1 ? " · " : "") + esc(q.header) : "");
    var ops = '<div class="og" style="grid-template-columns:repeat(' + cols + ',minmax(0,1fr))">';
    q.options.forEach(function (o, i) {
      var on = sel.indexOf(i) >= 0;
      ops += '<div class="op' + (on ? " on" : "") + '" data-dact="opt" data-i="' + i + '">' + (q.multiSelect ? '<i class="mk"></i>' : "") +
        '<span class="ol">' + esc(o.label) + (o.description ? '<span class="od">' + esc(o.description) + "</span>" : "") + "</span></div>";
    });
    ops += "</div>";
    var back = d.index > 0 ? '<span class="bt" data-dact="qback">Back</span>' : "", tx, extra = 0;
    if (SURFACE === "window") {
      // the Mac window has a keyboard: in the overlay the typed answer is a textarea that grows with its text, so a dictated sentence can be
      // read whole before Send
      var ph = q.multiSelect ? "Add your own answer" : "Or type your own answer";
      tx = '<div class="tx">' + (ask ? micHtml() + '<textarea class="grow" data-draft="text" maxlength="2000" rows="1" placeholder="' + ph + '"></textarea>' : '<input type="text" data-draft="text" maxlength="2000" placeholder="' + ph + '">') +
        back + '<span class="bt pri" data-dact="qsend">' + (d.index + 1 < qs.length ? "Next" : "Send") + "</span></div>";
    } else {
      // the module (with the host or without it, as today): no text field — an option, or the voice button in the overlay; a
      // transcript reads back in the card (avt) and waits for Send; Send/Next shows only when there is something to send by it
      var said = String(d.text[d.index] || "").trim(), send = q.multiSelect || !!said;
      var row = (ask ? voiceBtn(said) : "") + back + (send ? '<span class="bt pri" data-dact="qsend">' + tr(d.index + 1 < qs.length ? "ask.next" : "ask.send") + "</span>" : "");
      tx = (said ? '<div class="avt">' + esc(said) + "</div>" : "") + (row ? '<div class="tx">' + row + "</div>" : "");
      if (said) extra += 10 + 26 * linesOf(said, 52, 6);
      if (ask) extra += 96 - BTN;   // Glauka's row is 96 px high (the buttons keep 68 at its foot)
      if (!row) extra -= 8 + BTN;
    }
    if (q.multiSelect) head = "select all that apply" + (head ? " · " + head : "");
    // layout cost = margin 6 + border 2 + padding 16, header 20, question (25 px lines), option grid (68 px buttons, 6 px gaps), text row 68
    var ql = linesOf(q.question, 58, 2), h = DC_FIX + DH_H + 4 + 25 * ql + 8 + rows * BTN + (rows - 1) * 6 + 8 + BTN + extra;
    return { h: h, kind: "question", head: head, body: '<div class="dq">' + esc(q.question) + "</div>" + ops + tx };
  }
  // room = the card height the page can still give (null = natural size); the diff preview gives way first, down to DIFF_MIN
  function permissionCard(a, r, room) {
    var sl = linesOf(r.summary, 60, 2), one = false, h = DC_FIX + DH_H + 4 + 22 * sl + 8 + BTN;
    if (r.diff) {
      var lines = String(r.diff.preview || "").split("\n"), full = 8 + lines.length * 18, dh = Math.min(DIFF_MAX, full);
      // sharing a page: a one-line summary keeps a two-line preview; after that the preview shrinks down to DIFF_MIN
      if (room != null && sl > 1 && h + 38 + DIFF_MIN > room) { sl = 1; one = true; h = DC_FIX + DH_H + 4 + 22 + 8 + BTN; }
      if (room != null && h + 30 + 8 + dh > room) dh = Math.max(DIFF_MIN, room - h - 38);
    }
    var body = '<div class="ds' + (one ? " one" : "") + '">' + esc(r.summary || "Allow this operation?") + "</div>";
    if (r.diff) {
      body += '<div class="df"><span class="f">' + esc(r.diff.file || "changes") + '</span><span class="pm">+' + (isFinite(+r.diff.added) ? +r.diff.added : 0) + '</span><span class="mn2">−' + (isFinite(+r.diff.removed) ? +r.diff.removed : 0) + "</span></div>" +
        '<div class="diff' + (full > dh ? " fade" : "") + '" style="max-height:' + dh + 'px">' +
        lines.map(function (l) { var c = l.charAt(0) === "+" ? " a" : l.charAt(0) === "-" ? " d" : ""; return '<span class="ln' + c + '">' + esc(l) + "</span>"; }).join("") + "</div>";
      h += 30 + 8 + dh;
    }
    body += '<div class="br"><span class="bt" data-dact="deny">Deny</span><span class="bt pri" data-dact="allow">Allow</span></div>';
    return { h: h, kind: "permission", head: esc(r.tool || ""), body: body };
  }
  // Escape the complete source first, then recognise a small Markdown subset. The plan text itself is never changed.
  function renderPlan(source) {
    var lines = esc(source || "").split("\n"), html = [], para = [], list = null, title = null, fence = null, code = [];
    function flushP() { if (para.length) { html.push("<p>" + para.join("\n") + "</p>"); para = []; } }
    function closeL() { if (list) { html.push("</" + list + ">"); list = null; } }
    function flushC() { html.push("<pre>" + code.join("\n") + "</pre>"); code = []; }
    lines.forEach(function (line) {
      var marker = /^\s{0,3}(\x60{3,}|~{3,})(.*)$/.exec(line);
      if (fence) {
        if (marker && marker[1].charAt(0) === fence.charAt(0) && marker[1].length >= fence.length && !marker[2].trim()) { flushC(); fence = null; }
        else code.push(line);
        return;
      }
      if (marker) { flushP(); closeL(); fence = marker[1]; return; }
      var heading = /^(#{1,6})\s+(.+)$/.exec(line);
      if (heading) {
        flushP(); closeL();
        if (heading[1].length === 1 && title === null) title = heading[2];
        else html.push("<h3>" + heading[2] + "</h3>");
        return;
      }
      if (!line.trim()) { flushP(); closeL(); return; }
      var ol = /^\s*(\d+)[.)]\s+(.+)$/.exec(line), ul = /^\s*[-+*]\s+(.+)$/.exec(line);
      if (ol || ul) {
        flushP();
        var kind = ol ? "ol" : "ul";
        if (list !== kind) { closeL(); html.push("<" + kind + ">"); list = kind; }
        html.push("<li" + (ol ? ' value="' + ol[1] + '"' : "") + ">" + (ol ? ol[2] : ul[1]) + "</li>");
        return;
      }
      closeL(); para.push(line);
    });
    if (fence) flushC();
    flushP(); closeL();
    return { title: title, body: html.join("") };
  }
  function planCard(a, r, d, room, ask) {
    // Keep planning opens a typed note: the Mac window only (decision 19, the module has no text fields); on the module the plan is
    // approved here or changed in the terminal
    var body, h, note = SURFACE === "window";
    if (d.fbOpen && note) {
      body = '<div class="ds">What should change in the plan?</div><textarea data-draft="feedback" maxlength="8000" placeholder="Your note to the agent"></textarea>' +
        '<div class="br">' + (ask ? micHtml() : "") + '<span class="bt" data-dact="fbclose">Back</span><span class="bt pri" data-dact="fbsend">Send note</span></div>';
      h = DC_FIX + DH_H + 4 + 22 + 8 + 112 + 8 + BTN;
    } else {
      var src = r.plan || "The plan is available in the terminal.", pl = renderPlan(src), nl = src.split("\n").length, ph = Math.min(PLAN_MAX, Math.max(PLAN_MIN, nl * 23));
      var base = DC_FIX + DH_H + 8 + 8 + BTN;
      if (room != null && base + ph > room) ph = Math.max(PLAN_MIN, room - base);
      body = '<div class="pl" style="max-height:' + ph + 'px">' + (pl.title ? "<h3>" + pl.title + "</h3>" : "") + pl.body + "</div>" +
        '<div class="br">' + (note ? '<span class="bt" data-dact="fbopen">Keep planning</span>' : "") + '<span class="bt pri" data-dact="allow">Approve</span></div>';
      h = base + ph;
    }
    return { h: h, kind: "plan", head: "", body: body };
  }
  function sentCard(a, r) {
    return { h: DC_FIX + DH_H + 4 + 25, kind: r.type, head: "sent", body: '<div class="dq sent">Sent · waiting for the agent to continue</div>' };
  }
  // room = card budget on the page (null = natural size). Returns null without a decision, false when the card cannot fit the room
  // (the packer then tries the next page), and with force the card takes the room and scrolls inside. ask = rendered in the decision overlay.
  function decisionItem(a, room, force, ask) {
    var r = hookReq(a);
    if (!r) return null;
    var d = draftOf(r), c;
    if (pending[r.id]) c = sentCard(a, r);
    else if (r.type === "question") c = questionCard(a, r, d, ask);
    else if (r.type === "permission") c = permissionCard(a, r, room);
    else if (r.type === "plan") c = planCard(a, r, d, room, ask);
    else return null;
    var clamp = 0;
    if (room != null && c.h > room) {
      if (!force) return false;
      clamp = Math.max(CARD_MIN, room); c.h = clamp;
    }
    return { key: "q:" + a.id + ":" + r.id, h: c.h, html: cardShell(a, r, c.kind, c.head, c.body, clamp) };
  }
  // typed text lives in the draft, never in the html, so a poll cannot re-create the field under the finger (the list and the decision overlay alike)
  var akBody = $("ak-body");
  function restoreDrafts() {
    [listEl, akBody].forEach(function (host) {
      Array.prototype.forEach.call(host.querySelectorAll(".dc[data-req]"), function (card) {
        var d = drafts[card.dataset.req];
        if (!d) return;
        Array.prototype.forEach.call(card.querySelectorAll("[data-draft]"), function (f) {
          var v = f.dataset.draft === "text" ? d.text[d.index] || "" : d.feedback || "";
          if (f.value !== v) f.value = v;
          if (f.classList.contains("grow")) growField(f);
        });
      });
      Array.prototype.forEach.call(host.querySelectorAll(".dc .pl, .dc .diff"), function (box) {
        box.classList.toggle("fade", box.scrollHeight > box.clientHeight + 2);
      });
    });
  }
  // the overlay's answer field: 68 px (one line) up to 164 px (five lines), then it scrolls inside
  function growField(f) { f.style.height = "auto"; f.style.height = Math.min(164, Math.max(68, f.scrollHeight + 2)) + "px"; }
  function bindDraftHost(host) {
    host.addEventListener("input", function (e) {
      var el = e.target, card = el.closest ? el.closest(".dc[data-req]") : null;
      if (!card || !el.dataset.draft) return;
      if (el.classList.contains("grow")) growField(el);
      var d = drafts[card.dataset.req];
      if (!d) return;
      if (el.dataset.draft === "text") d.text[d.index] = el.value;
      else if (el.dataset.draft === "feedback") d.feedback = el.value;
    });
    // a card that was held back while its field had focus catches up when the focus leaves it
    host.addEventListener("focusout", function (e) {
      var card = e.target && e.target.closest ? e.target.closest(".dc[data-k]") : null;
      if (!card || !card._pending) return;
      setTimeout(function () {
        if (!card.isConnected || !card._pending || card.contains(document.activeElement)) return;
        var html = card._pending; card._pending = null;
        var t = document.createElement("template"); t.innerHTML = html;
        var n = t.content.firstElementChild; n.dataset.k = card.dataset.k; n._h = html;
        card.replaceWith(n); restoreDrafts(); tick();
        if (host === akBody) askMicApply();
      }, 60);
    });
  }
  bindDraftHost(listEl); bindDraftHost(akBody);
  // the overlay's typed answer is a textarea (it grows for a dictated sentence), but Enter from the Mac keyboard sends it (Next / Send)
  // as Enter does in the chat; Shift+Enter is a new line. The plan's note stays multi-line. The field lets go of the focus first (a focused
  // card is never redrawn, so "Next" would keep the old question on screen), and the next question's field takes it back for more typing
  akBody.addEventListener("keydown", function (e) {
    if (e.key !== "Enter" || e.shiftKey || e.isComposing || !e.target.matches || !e.target.matches('textarea[data-draft="text"]')) return;
    e.preventDefault();
    var b = akBody.querySelector('[data-dact="qsend"]');
    if (!b) return;
    var rid = askCur ? askCur.rid : null;
    try { e.target.blur(); } catch (err) {}
    b.click();
    // the same card still asks (Next, or "Pick an answer first"): its field keeps the keyboard; a sent answer leaves the focus alone
    var nt = rid && askCur && askCur.rid === rid && !sending[rid] && !pending[rid] ? akBody.querySelector('textarea[data-draft="text"]') : null;
    if (nt) focusQuiet(nt);
  });
  function questionNext(a, r, d) {
    var qs = r.questions || [], q = qs[d.index];
    if (!q) return;
    var sel = d.sel[d.index] || [], vals = sel.slice().sort(function (x, y) { return x - y; }).map(function (i) { return q.options[i] ? q.options[i].label : ""; }).filter(Boolean);
    var custom = (d.text[d.index] || "").trim();
    if (custom) { if (!q.multiSelect) vals = []; vals.push(custom); }
    if (!vals.length) { toast("Pick an answer first"); return; }
    d.answers[q.question] = vals.join(", ");
    if (d.index + 1 < qs.length) { d.index++; render(); return; }
    var answers = {};
    qs.forEach(function (qq) { answers[qq.question] = d.answers[qq.question] || ""; });
    respond(a, r, "answer", { answers: answers });
  }
  // a field inside the card keeps the card from being redrawn; drop its focus before a state change
  function blurCard(reqId) {
    var ae = document.activeElement, card = ae && ae.closest ? ae.closest(".dc[data-req]") : null;
    if (card && card.dataset.req === reqId) { try { ae.blur(); } catch (err) {} }
  }
  function respond(a, r, action, extra) {
    if (sending[r.id] || pending[r.id]) return;
    blurCard(r.id);
    sending[r.id] = true; render();
    var body = { id: a.id, requestId: r.id, action: action };
    if (extra && extra.answers) body.answers = extra.answers;
    if (extra && extra.feedback) body.feedback = extra.feedback;
    postJ("/api/respond", body, function (st, j) {
      delete sending[r.id];
      var over = false;
      if (st === 200 && j && j.ok) { pending[r.id] = true; over = true; toast(action === "deny" ? "Denied" : action === "feedback" ? "Note sent" : action === "answer" ? "Answer sent" : "Allowed"); }
      else if (st === 409) { over = true; toast(j && j.error === "answered in terminal" ? "Answered in terminal" : j && j.error === "closed in terminal" ? "Closed in terminal" : "Request is no longer open"); delete drafts[r.id]; }
      else if (st < 0) toast("Obsidian is not reachable");
      else toast(j && j.error ? String(j.error).slice(0, 64) : "Not sent");
      // answered (or gone): the overlay card closes and the board stays where it was; the next waiting decision follows once the toast has been read
      if (over && askCur && askCur.rid === r.id) askClose();
      render();
      setTimeout(poll, 150);
    });
  }
  function decisionAct(el) {
    var card = el.closest(".dc[data-req]");
    if (!card) return;
    var a = agentById(card.dataset.rid), r = hookReq(a);
    if (!a || !r || r.id !== card.dataset.req || pending[r.id] || sending[r.id]) return;
    if (el.classList.contains("dis")) return;
    var d = draftOf(r), act = el.dataset.dact;
    press(el);
    if (act === "opt") {
      var q = (r.questions || [])[d.index];
      if (!q) return;
      var i = +el.dataset.i, sel = d.sel[d.index] || [];
      if (q.multiSelect) { var at = sel.indexOf(i); if (at >= 0) sel.splice(at, 1); else sel.push(i); d.sel[d.index] = sel; blurCard(r.id); render(); }
      else { d.sel[d.index] = [i]; d.text[d.index] = ""; questionNext(a, r, d); }
    }
    else if (act === "qsend") questionNext(a, r, d);
    else if (act === "qback") { d.index = Math.max(0, d.index - 1); render(); }
    else if (act === "allow" || act === "deny") respond(a, r, act, null);
    else if (act === "fbopen") { if (SURFACE !== "window") return; d.fbOpen = true; render(); focusQuiet((el.closest("#ask") ? akBody : listEl).querySelector('.dc[data-req="' + r.id.replace(/"/g, "") + '"] textarea')); }
    else if (act === "fbclose") { blurCard(r.id); d.fbOpen = false; render(); }
    else if (act === "fbsend") { var fb = (d.feedback || "").trim(); if (!fb) { toast("Write a note first"); return; } respond(a, r, "feedback", { feedback: fb }); }
  }

  /* ---------- decision overlay: the moment an agent asks, its card opens over everything (the saver, another tab, the home screen) ----------
     askQueue holds every live request not shown here yet; a card waits while the owner records, a take is being transcribed, a plan is in
     flight or the colour slider is held, and — for at most 30 s without a touch — while he types or the pet's plan waits for Send; an open
     task launcher (#task) holds it for 2 min after the last input there, then the card waits behind a banner over the launcher. The next
     one follows an answer or a dismissal after a short pause (the toast reads on the board, not over the next card); the board stays where
     it was. A dismissed request stays in the list. */
  var askEl = $("ask"), askCur = null, askQueue = [], askSeen = {}, askMic = { state: "", cap: "" }, askHold = 0, ASK_GAP = 1500, ASK_WAIT = 30000, ASK_TASK_WAIT = 120000;
  // the task launcher is the element #task with class "on" (WP1-F3 builds it): its last input — a touch, a key, a wheel, typed text — counts
  // from the moment it opened; a programmatic change (a dictated text) calls taskTouched()
  var taskInAt = 0, taskWasOpen = false, banEl = $("askban"), banRid = null;
  function taskOpen() { var t = $("task"); return !!(t && t.classList.contains("on")); }
  function taskTouched() { taskInAt = Date.now(); }
  function taskHeld() {
    var on = taskOpen();
    if (on && !taskWasOpen) taskTouched();
    taskWasOpen = on;
    return on && Date.now() - taskInAt < ASK_TASK_WAIT;
  }
  ["pointerdown", "keydown", "input", "wheel"].forEach(function (k) {
    document.addEventListener(k, function (e) { var t = $("task"); if (t && e.target && t.contains(e.target)) taskTouched(); }, { capture: true, passive: true });
  });
  // the banner stays up once it came, while the launcher is open and a card waits (the next one, when the first is answered in the terminal)
  function askFirst() {
    for (var i = 0; i < askQueue.length; i++) { var a = askAgentOf(askQueue[i]); if (a && !pending[askQueue[i]]) return { rid: askQueue[i], a: a }; }
    return null;
  }
  // askPump runs every second: the text is written only when it changes (DirectUSB snapshots the page on every change, K0-36)
  function askBanSet(f) {
    banRid = f ? f.rid : null;
    banEl.classList.toggle("on", !!f);
    var tx = f ? tr("ask.waiting", { p: f.a.name || f.a.id }) : null, el = $("askban-t");
    if (tx != null && el.textContent !== tx) el.textContent = tx;
  }
  function askBanRefresh() { askBanSet(banRid && taskOpen() && !askCur ? askFirst() : null); }
  function askAgentOf(rid) {
    if (!data) return null;
    for (var i = 0; i < data.agents.length; i++) { var r = hookReq(data.agents[i]); if (r && r.id === rid) return data.agents[i]; }
    return null;
  }
  function askQueued() { return askQueue.filter(function (rid) { return !!askAgentOf(rid) && !pending[rid]; }).length; }
  function askPump() {
    var held = taskHeld();
    if (askCur || !askQueue.length || Date.now() < askHold || mbusy || rec || transcribing || hueDrag) { askBanRefresh(); return; }
    // the task launcher holds the card while the owner works in it, but for at most 2 min after his last input there (D1-48); then the card
    // announces itself as a banner over the launcher instead of covering the draft
    if (taskOpen()) { if (held) askBanRefresh(); else askBanSet(askFirst()); return; }
    askBanRefresh();
    // typed text or the pet's open plan hold the card back only while the owner is at the board: after 30 s without a touch it opens anyway
    // (the text stays in its field, the plan in its bubble; askOpen takes the focus off the hidden field)
    if ((typing() || petLive()) && Date.now() - lastTouch < ASK_WAIT) return;
    while (askQueue.length) {
      var rid = askQueue.shift(), a = askAgentOf(rid);
      if (a && !pending[rid]) { askOpen(a, rid); return; }
    }
  }
  function askOpen(a, rid) {
    askCur = { aid: a.id, rid: rid };
    if (ambient) wake();
    closeSheet();
    // a field the card now hides must not keep the focus: the Mac keyboard would go on typing into it unseen (typing() kept the card back
    // while that field held text, so an empty or abandoned one is all this drops)
    var ae = document.activeElement;
    if (ae && ae !== document.body && !askEl.contains(ae)) { try { ae.blur(); } catch (err) {} }
    askEl.classList.add("on"); stage.classList.add("asking");
    renderAsk();
  }
  // the card goes away (answered, dismissed, or the request moved on in the terminal): the board stays where the owner was (a card that
  // woke the saver already brought it home), and the next waiting card follows after a short pause
  function askClose() {
    if (!askCur) return;
    askCur = null;
    if (rec && micFor === "ask") recDiscard();
    askMic.state = ""; askMic.cap = "";
    askEl.classList.remove("on"); stage.classList.remove("asking");
    sync(akBody, []);
    perchPlace();
    askHold = Date.now() + ASK_GAP;
    setTimeout(askPump, ASK_GAP + 50);
  }
  function renderAsk() {
    if (!askCur) return;
    var a = agentById(askCur.aid), r = hookReq(a), it = a && r && r.id === askCur.rid ? decisionItem(a, null, false, true) : null;
    if (!it) { askClose(); return; }
    var bb = window.BoardBrands, bt = bb ? bb.of(a) : "", gh = glyph(a) + (bt ? '<span class="br">' + bb.svg(bt) + "</span>" : "");
    if ($("ak-g").innerHTML !== gh) $("ak-g").innerHTML = gh;
    $("ak-name").textContent = a.name || a.id;
    $("ak-where").textContent = a.where || a.meta || "";
    var qn = askQueued(), hp = demo.on ? askPrev() : "";
    $("ak-q").textContent = qn ? "+" + qn + " waiting" : "";
    if ($("ak-prev").innerHTML !== hp) $("ak-prev").innerHTML = hp;
    sync(akBody, [it]);
    askMicApply();
  }
  // Dictate on the card: the mic's state survives a re-render, the caption lives in the field's placeholder
  function askMicUI(state, cap) { askMic.state = state; askMic.cap = cap; askMicApply(); }
  function askMicApply() {
    var m = akBody.querySelector(".amic"), f = akBody.querySelector("input[data-draft],textarea[data-draft]");
    if (m) { m.classList.toggle("rec", askMic.state === "rec"); m.classList.toggle("busy", askMic.state === "busy"); }
    var lb = m && m.querySelector(".lb");
    if (lb) { var lt = askMic.cap || lb.getAttribute("data-lb"); if (lb.textContent !== lt) lb.textContent = lt; }
    if (f) { if (f.dataset.ph == null) f.dataset.ph = f.placeholder; f.placeholder = askMic.cap || f.dataset.ph; }
    perchPlace();
  }
  // the transcript joins the typed answer (a question) or the note (a plan) of the card it was spoken on — never another one that opened
  // while the Mac was still transcribing (rid = the request the take belongs to); the draft keeps it through re-renders
  function askTranscript(text, rid) {
    if (!askCur || askCur.rid !== rid) { toast("That question is closed"); return; }
    var card = akBody.querySelector(".dc[data-req]"), d = card && card.dataset.req === rid ? drafts[rid] : null, f = d ? card.querySelector("[data-draft]") : null;
    // the module's question card has no field: the take replaces the spoken answer, which the card reads back above Send
    if (d && !f && card.querySelector(".amic.avb")) { d.text[d.index] = String(text).slice(0, 2000); render(); return; }
    if (!d || !f) { toast("Nothing to answer"); return; }
    if (f.dataset.draft === "feedback") d.feedback = [d.feedback, text].filter(Boolean).join(" ").slice(0, 8000);
    else d.text[d.index] = [d.text[d.index], text].filter(Boolean).join(" ").slice(0, 2000);
    restoreDrafts();
  }
  // the owner asks for a card again (a lane on the home screen): it opens now, whatever he was doing
  function askReopen(id) {
    var a = agentById(id), r = hookReq(a);
    if (!r || pending[r.id] || sending[r.id] || askCur) return false;
    askQueue = askQueue.filter(function (x) { return x !== r.id; });
    askOpen(a, r.id);
    return true;
  }
  // a drag on the overlay with nothing to scroll under the finger (the header, the dim, a short card) is swallowed here: the module's
  // app would otherwise fall back to the list hidden under the card. The card's body and a long typed answer still scroll
  function askScrolls(el) {
    for (var n = el; n && n !== askEl; n = n.parentElement) {
      if (n.scrollHeight > n.clientHeight + 1 && /(auto|scroll)/.test(getComputedStyle(n).overflowY)) return true;
    }
    return false;
  }
  askEl.addEventListener("wheel", function (e) { if (!askScrolls(e.target)) e.preventDefault(); }, { passive: false });
  function askAct(el) {
    if (el.dataset.aact === "close") { press(el); askClose(); }
    else if (el.dataset.aact === "ban") {
      // the banner over the launcher: the card opens now; the launcher and its draft stay under it
      press(el);
      var f = banRid ? askFirst() : null;
      askBanSet(null);
      if (f && !askCur) { askQueue = askQueue.filter(function (x) { return x !== f.rid; }); askOpen(f.a, f.rid); }
    }
  }

  /* ---------- network: a lost API connection, and agents that stopped during an outage ---------- */
  function lastOutage(net) {
    var out = (net && net.outages) || [];
    for (var i = out.length - 1; i >= 0; i--) if (out[i] && out[i].to != null) return out[i];
    return null;
  }
  function stalledAgents(net) { return ((net && net.stalled) || []).map(agentById).filter(Boolean); }
  function netCard() {
    var net = netState();
    if (!net || net.online !== true) return null;
    var last = lastOutage(net);
    if (!last || data.now - last.to > OUTAGE_SHOW || netDismissed === last.to) return null;
    var st = stalledAgents(net);
    if (!st.length) return null;
    var can = st.some(function (a) { return a.canRetry; }) && netRetried !== last.to;
    var names = st.map(function (a) { return esc(a.name); }).join(" · ");
    return { key: "net:" + last.to, h: NU_H, html: '<div class="nu nc" data-net="' + last.to + '"><div class="nt"><i></i>Back online · <b>' + st.length + (st.length === 1 ? " agent" : " agents") + " stopped</b></div>" +
      '<div class="nb"><span class="btn stop' + (can ? "" : " dis") + '" data-ract="all">' + (netRetried === last.to ? "Retried" : "Retry all") + '</span><span class="btn now" data-ract="later">Later</span></div>' +
      '<div class="nl">' + names + "</div></div>" };
  }
  // a supervisor countdown ("types „kontynuuj” in N s · Stop") or the "back online" card lives only at the top of the list: the home screen
  // yields to it once per alert (alertSeen: the keys already brought up), and the board does not fold back home while one is up
  function codexActionKey(a) {
    if (!a.pendingCodexAction || a.closed || a.group !== "needs" || archHidden(a)) return "";
    return "codex-action:" + a.id + ":" + a.pendingCodexAction;
  }
  function codexActionCard(a) {
    var label = a.certainty === "probable" ? "Check in Codex" : "Action needed in Codex";
    return { key: codexActionKey(a), h: NU_H, html: '<div class="r codex-action" data-id="' + esc(a.id) + '"><div class="arch">archive</div>' + RV_HTML + '<button type="button" class="nu rw" data-mact="agent" data-aid="' + esc(a.id) + '"><span class="nt">' + label + ' · <b>' + esc(a.name) + '</b></span><span class="nl">' + esc(a.detail.text) + '</span></button></div>' };
  }
  var alertSeen = {};
  function listAlerts() {
    if (!data) return [];
    var nc = netCard(), ks = nc ? [nc.key] : [];
    data.agents.forEach(function (a) { var key = codexActionKey(a); if (key) ks.push(key); });
    data.agents.forEach(function (a) { if (a.nudge && !archived[a.id] && !hookReq(a)) ks.push("n:" + a.id + ":" + a.nudge.fireAt); });
    return ks;
  }
  function listAlert() {
    var ks = listAlerts();
    // under the saver or a decision card the alert waits: it is brought up (and marked seen) once the board is back in front of the owner
    if (ks.length && (ambient || askCur)) return;
    var fresh = ks.some(function (k) { return !alertSeen[k]; });
    alertSeen = {};
    ks.forEach(function (k) { alertSeen[k] = 1; });
    if (fresh && (isHome() || (ks.some(function (k) { return k.indexOf("codex-action:") === 0; }) && tab === "agents" && !sheetId && !projId))) {
      setHome(false); page = 0; listEl.scrollTop = 0;
    }
  }
  function retryAll(card) {
    var net = netState(), to = +card.dataset.net;
    var ids = stalledAgents(net).filter(function (a) { return a.canRetry; }).map(function (a) { return a.id; });
    if (!ids.length) { toast("Nothing to retry — open the terminals"); return; }
    postJ("/api/retry", { ids: ids }, function (st, j) {
      var res = j && Array.isArray(j.results) ? j.results : [];
      var okN = res.filter(function (x) { return x && x.ok; }).length;
      if (st === 200 && res.length) {
        if (okN > 0) { netRetried = to; toast(okN === res.length ? "Retried " + okN : "Retried " + okN + " of " + res.length); }
        else toast(res[0] && res[0].error ? String(res[0].error).slice(0, 64) : "Retry failed");
      }
      else if (st < 0) toast("Obsidian is not reachable");
      else toast(j && j.error ? String(j.error).slice(0, 64) : "Retry failed");
      render();
      setTimeout(poll, 150);
    });
  }

  /* ---------- workflow blocks ---------- */
  var TRACK_W = 654 - 46 - 20;
  function wfHeight(w) {
    if (w.state !== "running") return 33;
    var n = Math.min(3, w.running.length) + (w.running.length > 3 ? 1 : 0);
    return 1 + 30 + 56 + 22 * n + 8;
  }
  function wfHtml(w) {
    if (w.state !== "running") {
      return '<div class="wf fin"><div class="wfh"><span class="wfg">◆</span><b>' + esc(w.name) + '</b><span class="k">' +
        w.done + "/" + w.total + " agents · " + (w.state === "stopped" ? "stopped" : "finished") + '</span><span class="age" data-at="' + w.updatedAt + '"></span></div></div>';
    }
    var ph = w.phases.length ? w.phases : [{ title: "agents", total: w.total, done: w.done, running: w.total - w.done }];
    var n = ph.length, W = TRACK_W, y = 11;
    var xs = ph.map(function (_, i) { return n === 1 ? W - 6 : 6 + (i * (W - 12)) / (n - 1); });
    var act = -1;
    ph.forEach(function (p, i) { if (act < 0 && p.running > 0) act = i; });
    if (act < 0) ph.forEach(function (p, i) { if (p.total > 0) act = i; });
    if (act < 0) act = 0;
    var svg = '<svg width="' + W + '" height="22" viewBox="0 0 ' + W + ' 22">';
    var x0 = 6, xa = xs[act];
    if (n === 1) {
      var p0 = ph[0], frac = p0.total ? p0.done / p0.total : 0;
      xa = x0 + (W - 12) * frac;
      svg += '<line class="tb" x1="' + x0 + '" y1="' + y + '" x2="' + xs[0] + '" y2="' + y + '"/>';
      if (frac > 0) svg += '<line class="td" x1="' + x0 + '" y1="' + y + '" x2="' + xa + '" y2="' + y + '"/>';
      ["", " b", " c"].forEach(function (c, k) {
        svg += '<line class="tr' + c + '" x1="' + xa + '" y1="' + (y - 3 + 3 * k) + '" x2="' + xs[0] + '" y2="' + (y - 3 + 3 * k) + '"/>';
      });
    } else {
      svg += '<line class="tb" x1="' + xs[0] + '" y1="' + y + '" x2="' + xs[n - 1] + '" y2="' + y + '"/>';
      if (act > 0) {
        if (act > 1) svg += '<line class="td" x1="' + xs[0] + '" y1="' + y + '" x2="' + xs[act - 1] + '" y2="' + y + '"/>';
        ["", " b", " c"].forEach(function (c, k) {
          svg += '<line class="tr' + c + '" x1="' + xs[act - 1] + '" y1="' + (y - 3 + 3 * k) + '" x2="' + xs[act] + '" y2="' + (y - 3 + 3 * k) + '"/>';
        });
      }
    }
    var labels = "";
    ph.forEach(function (p, i) {
      var done = p.total > 0 && p.done === p.total, on = p.running > 0;
      var cls = done ? "nd" : on ? "nr" : "np";
      if (on) svg += '<circle class="nh" cx="' + xs[i] + '" cy="' + y + '" r="6"/>';
      svg += '<circle class="' + cls + '" cx="' + xs[i] + '" cy="' + y + '" r="' + (on ? 6 : 5) + '"/>';
      var room = n === 1 ? 40 : Math.max(6, Math.floor((W / n) / 8));
      var t = p.title.length > room ? p.title.slice(0, room - 1) + "…" : p.title;
      var pos = n === 1 ? " last" : i === 0 ? " first" : i === n - 1 ? " last" : "";
      labels += '<div class="lb' + pos + (on ? " on" : done ? " ok" : "") + '" style="left:' + (i === 0 && n > 1 ? 0 : xs[i] + (i === n - 1 ? 6 : 0)) + 'px">' +
        esc(t) + "<i>" + (p.total ? p.done + "/" + p.total : "–") + "</i></div>";
    });
    svg += "</svg>";
    var sweep = xa - x0 > 30 ? '<div class="sw" style="left:' + x0 + "px;width:" + (xa - x0) + 'px"></div>' : "";
    var agents = w.running.slice(0, 3).map(function (r) {
      return '<div class="wfa"><span class="spin">✻</span><b>' + esc(r.label || r.phase || "agent") + "</b><i>" + esc(r.tool) + "</i></div>";
    }).join("");
    if (w.running.length > 3) agents += '<div class="wfa more">+' + (w.running.length - 3) + " more running</div>";
    return '<div class="wf"><div class="wfh"><span class="wfg">◇</span><b>' + esc(w.name) + '</b><span class="k">' +
      w.done + "/" + w.total + " agents · " + w.running.length + ' running</span><span class="age el" data-el="' + w.startedAt + '"></span></div>' +
      '<div class="wft">' + svg + sweep + labels + "</div>" + agents + "</div>";
  }

  /* ---------- pages ---------- */
  // an archived row stays hidden only while its group and its open decision are the ones it was archived with
  function archHidden(a) {
    if (!archived[a.id]) return false;
    var r = hookReq(a);
    if (archived[a.id] !== a.group || (r && archivedReq[a.id] !== r.id)) { delete archived[a.id]; delete archivedReq[a.id]; return false; }
    return true;
  }
  function lastActiveOf(a) { return a.lastActive != null && isFinite(a.lastActive) ? +a.lastActive : data.now - (a.ageMs == null ? 0 : a.ageMs); }
  /* the time window of the lanes (the band and the home screen, one filter for both): an agent that works or waits for a decision
     always has its lane; any other live session only with a sign of life inside the window (Settings › Timeline: the last 3 hours, or
     today since local midnight, and never less than the last 3 hours). Older sessions leave the lanes entirely (no line, no "N idle", no group caption); LIST › keeps them */
  var LANE_3H = 3 * 3600000;
  function laneSince(now) {
    if (cfg.laneWindow !== "today") return now - LANE_3H;
    var d = new Date(now); d.setHours(0, 0, 0, 0); return Math.min(d.getTime(), now - LANE_3H);   // "today" never shows less than the last 3 h: just after midnight it keeps the evening
  }
  // the newest sign of life: lastActive, now - ageMs, or the newest transcript event, whichever is latest (-Infinity when none is known)
  function lastSignOf(a, now) {
    var t = a.lastActive != null && isFinite(a.lastActive) ? +a.lastActive : -Infinity, i, v;
    if (a.ageMs != null && isFinite(a.ageMs)) t = Math.max(t, now - a.ageMs);
    if (Array.isArray(a.activity)) for (i = 0; i < a.activity.length; i++) { v = +a.activity[i]; if (v > t) t = v; }
    return t;
  }
  // a quiet session with no known time at all (no lastActive, no ageMs, no activity: -Infinity) counts as outside the window; the
  // daemon falls back to startedAt for lastActive, so this is rare, and LIST › still has it
  function laneAgents(list, now) {
    var since = laneSince(now);
    return list.filter(function (a) { return !a.closed && (a.group === "needs" || a.group === "working" || !!hookReq(a) || lastSignOf(a, now) >= since); });
  }
  function listScroll() { return cfg.list.layout !== "pages"; }
  function build() {
    var L = cfg.list, scrolling = listScroll(), AVAIL = availH() - DOTS_GAP;   // the dot indicator overlays the last 6 px of the list
    var groups = {}, live = [], all = [];
    ORDER.concat(["closed"]).forEach(function (g) { groups[g] = []; });
    // the tidy model (16.11): with the daemon's mine.rules the list and the home screen show mine.visible; the rest of "mine" folds into
    // "Recent"; anything else live (an empty terminal, a session gone quiet) is not a row. Shells and closed sessions follow the list
    // settings as before, and an unresolved Codex action keeps its card at the top
    var mn = mineTidy(), recentArr = [];
    data.agents.forEach(function (a) {
      if (a.empty || archHidden(a)) return;
      var closed = !!a.closed, g = closed ? "closed" : a.group;
      if (!groups[g]) return;
      if (closed && !L.showClosed) return;
      if (!closed && g === "terminal" && !L.showTerminals) return;
      if (mn && !closed && g !== "terminal" && !mn.vis[a.id] && !codexActionKey(a)) { if (mn.rec[a.id]) recentArr.push(a); return; }
      a._stale = isStale(a);
      groups[g].push(a); all.push(a);
      if (!closed) live.push(a);
    });
    nextStepId = null;
    if (!ownerPresent() && groups.needs.length) {
      var cand = groups.needs.slice().sort(function (x, y) { return (y.ageMs == null ? -1 : y.ageMs) - (x.ageMs == null ? -1 : x.ageMs); });
      nextStepId = cand[0].id;
    }
    var byRecent = function (x, y) { return lastActiveOf(y) - lastActiveOf(x) || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0); };
    ORDER.forEach(function (g) {
      groups[g].sort(function (x, y) {
        if (g === "needs") {
          var xr = hookReq(x) ? 0 : 1, yr = hookReq(y) ? 0 : 1;   // a live decision leads the group
          if (xr !== yr) return xr - yr;
          if (nextStepId && x !== y) { if (x.id === nextStepId) return -1; if (y.id === nextStepId) return 1; }
          var xs0 = isStale(x) ? 1 : 0, ys0 = isStale(y) ? 1 : 0; if (xs0 !== ys0) return xs0 - ys0;
        }
        if (x.active !== y.active) return x.active ? -1 : 1;
        var xs = x.detail.kind === "start" ? 1 : 0, ys = y.detail.kind === "start" ? 1 : 0;
        if (xs !== ys) return xs - ys;
        return (x.ageMs == null ? 1e15 : x.ageMs) - (y.ageMs == null ? 1e15 : y.ageMs);
      });
    });
    groups.closed.sort(byRecent);
    var srt = listSort(), recent = srt === "recent" ? all.filter(function (a) { return !codexActionKey(a); }).sort(byRecent) : null;
    // the lanes take the live sessions grouped by state, whatever order the list uses: ambient all of them, the band and the home
    // screen only the ones inside the time window (laneAgents)
    ordered = [];
    ORDER.forEach(function (g) { ordered = ordered.concat(groups[g]); });
    laneSet = laneAgents(ordered, data.now);
    // the home screen names its window, and when nobody is inside it, says how many sessions the list below still holds
    window.BoardHome = { closed: groups.closed.length, total: all.length, win: cfg.laneWindow === "today" ? "today" : "3h", endMark: !!(window.BoardHome && window.BoardHome.endMark) };
    var units = [];
    rowWatch = {}; watchedIds().forEach(function (id) { rowWatch[id] = 1; });
    rowClosing = closingMap();
    // K0-57: the idle sessions leave their place and fold into one row at the foot of the list ("4 idle ›"); a tap unfolds them under it
    function idleUnits(arr) {
      if (!arr.length) return;
      units.push({ g: "idle", items: [{ key: "i:idle", h: IR_H, html: '<div class="ir' + (idleOpen ? " open" : "") + '" data-idle="1" role="button"><span class="gi">○</span><span>' + arr.length + " idle</span><em>›</em></div>" }] });
      if (idleOpen) arr.forEach(function (a) { units.push({ g: "idle", items: rowUnit(a, null, false), a: hookReq(a) ? a : null }); });
    }
    // "Recent · N ›" folded at the foot (a tap unfolds it in the daemon's order), then "Clear finished" when it would hide anything
    function recentUnits() {
      if (!mn) return;
      if (recentArr.length) {
        recentArr.sort(function (x, y) { return mn.rec[x.id] - mn.rec[y.id]; });
        var wait = recentArr.some(function (a) { return a.group === "needs" && !a.stale; });
        units.push({ g: "idle", items: [{ key: "i:recent", h: IR_H, html: '<div class="ir rc' + (recentOpen ? " open" : "") + '" data-recent="1" role="button"><span class="gi">○</span><span>Recent · ' + recentArr.length + "</span>" + (wait ? '<i class="rw"></i>' : "") + "<em>›</em></div>" }] });
        if (recentOpen) recentArr.forEach(function (a) {
          var items = rowUnit(a, null, false);
          if (items && items[0]) items[0].html = items[0].html.replace('<div class="r ', '<div class="r rcn ');
          units.push({ g: "idle", items: items, a: hookReq(a) ? a : null });
        });
      }
      if (mn.tidyable > 0) units.push({ g: "idle", items: [{ key: "i:tidy", h: IR_H, html: '<div class="ir tdy" data-tidy="1" role="button"><span>Clear finished</span><span class="c">' + mn.tidyable + "</span></div>" }] });
    }
    groups.needs.forEach(function (a) { if (codexActionKey(a)) units.push({ g: "needs", items: [codexActionCard(a)] }); });
    var nc = netCard();
    if (nc) units.push({ g: "needs", items: [nc] });
    data.agents.forEach(function (a) {
      if (!a.nudge || archived[a.id] || hookReq(a)) return;
      units.push({ g: "needs", items: [{ key: "n:" + a.id + ":" + a.nudge.fireAt, h: NU_H, html:
        '<div class="nu" data-nid="' + esc(a.id) + '"><div class="nt">supervisor → <b>' + esc(a.name) + "</b></div>" +
        '<div class="nb"><span class="btn stop" data-nact="cancel">Stop</span><span class="btn now" data-nact="now">Send now</span></div>' +
        '<div class="nl">types <q>„' + esc(a.nudge.text) + '”</q> in <span class="cd" data-cd="' + a.nudge.fireAt + '"></span></div></div>' }] });
    });
    if (srt === "project") projUnits(units, groups.closed);
    else if (recent) {
      recent.forEach(function (a) { if (!a.closed && a.group === "idle") return; units.push({ g: a.closed ? "closed" : a.group, items: rowUnit(a, null, false), a: hookReq(a) ? a : null }); });
      idleUnits(recent.filter(function (a) { return !a.closed && a.group === "idle"; }));
    } else {
      ORDER.concat(["closed"]).forEach(function (g) {
        var arr = groups[g].filter(function (a) { return !codexActionKey(a); });
        if (!arr.length || g === "idle") return;
        units.push({ hdr: true, g: g, items: [{ key: "h:" + g, h: SH_H, html: '<div class="sh ' + g + '">' + LABEL[g] + '<span class="c">' + arr.length + "</span></div>" }] });
        arr.forEach(function (a) { units.push({ g: g, items: rowUnit(a, null, false), a: hookReq(a) ? a : null }); });
      });
      idleUnits(groups.idle);
    }
    recentUnits();
    // scroll layout: everything in one list, natural heights, no pager
    if (scrolling) {
      var flat = [];
      units.forEach(function (u) { u.items.forEach(function (it) { flat.push(it); }); });
      return [flat];
    }
    var out = [[]], used = 0;
    function sum(items) { return items.reduce(function (s, it) { return s + it.h; }, 0); }
    units.forEach(function (u) {
      var h = sum(u.items), need = u.hdr ? h + ROW_H : h, cur = out[out.length - 1];
      // a row with a decision first tries a shorter preview to stay on this page next to its header
      if (u.a && used + need > AVAIL && cur.length) {
        var alt = rowUnit(u.a, AVAIL - used, false);
        if (alt) { u.items = alt; h = sum(alt); need = h; }
      }
      if (used + need > AVAIL && cur.length) {
        var tail = cur[cur.length - 1], carry = null;
        // never leave a group header alone at the foot of a page: it moves with its first unit
        if (!u.hdr && tail && tail.key.indexOf("h:") === 0 && tail.key.indexOf(":cont") < 0) { carry = cur.pop(); if (!cur.length) cur.push(carry), carry = null; }
        out.push([]); used = 0;
        if (carry) { out[out.length - 1].push(carry); used += carry.h; }
        else if (!u.hdr && u.cont) { out[out.length - 1].push(u.cont); used += u.cont.h; }   // Projects: the project's header again, "cont."
        else if (!u.hdr && srt === "state") {
          var cont = { key: "h:" + u.g + ":cont", h: SH_H, html: '<div class="sh ' + u.g + '">' + LABEL[u.g] + '<span class="c">cont.</span></div>' };
          out[out.length - 1].push(cont); used += SH_H;
        }
      }
      // alone on its page and still too tall: the card takes what is left and scrolls inside
      if (u.a && used + h > AVAIL) { u.items = rowUnit(u.a, AVAIL - used, true); h = sum(u.items); }
      u.items.forEach(function (it) { out[out.length - 1].push(it); });
      used += h;
    });
    return out;
  }
  // one row + its decision card + its workflow blocks; room = the unit's whole budget (null = natural), force = clamp rather than refuse
  function rowUnit(a, room, force) {
    var items = [{ key: "r:" + a.id, h: ROW_H, html: rowHtml(a) }];
    var wfs = a.workflows.map(function (w) { return { key: "w:" + w.id, h: wfHeight(w), html: wfHtml(w) }; });
    var wfH = wfs.reduce(function (s, it) { return s + it.h; }, 0);
    var dc = decisionItem(a, room == null ? null : room - ROW_H - wfH, force);
    if (dc === false) return null;
    if (dc) items.push(dc);
    return items.concat(wfs);
  }

  function sync(container, items) {
    var have = {};
    Array.prototype.forEach.call(container.children, function (el) { if (el.dataset.k) have[el.dataset.k] = el; });
    var nodes = items.map(function (it) {
      var el = have[it.key];
      if (el) {
        delete have[it.key];
        if (el._h === it.html) return el;
        if ((gesture && gesture.row === el) || el === revealRow) { el._pending = it.html; return el; } // never re-create the row being touched or opened
        if (el.contains(document.activeElement) && el.classList.contains("dc")) { el._pending = it.html; return el; } // nor a card being typed into
        el.remove();
      }
      var t = document.createElement("template");
      t.innerHTML = it.html;
      var n = t.content.firstElementChild;
      n.dataset.k = it.key;
      n._h = it.html;
      return n;
    });
    Object.keys(have).forEach(function (k) { if (have[k] === revealRow) revealRow = null; if (!(gesture && gesture.row === have[k])) have[k].remove(); });
    Array.prototype.forEach.call(container.querySelectorAll(":scope > :not([data-k])"), function (el) { el.remove(); });
    nodes.forEach(function (n, i) {
      if (container.children[i] !== n) container.insertBefore(n, container.children[i] || null);
    });
    restoreDrafts();
    tick();
  }

  // the daemon's tidy sets (16.11): vis = mine.visible, rec = id → 1-based place in Recent; null = an older daemon (the board as before)
  function mineTidy() {
    var m = data && data.mine;
    if (!m || !m.rules || !Array.isArray(m.visible)) return null;
    var vis = {}, rec = {};
    m.visible.forEach(function (id) { vis[id] = 1; });
    (Array.isArray(m.others) ? m.others : []).forEach(function (id, i) { rec[id] = i + 1; });
    return { vis: vis, rec: rec, tidyable: typeof m.tidyable === "number" ? m.tidyable : 0 };
  }
  function tidyNow(el) {
    if (Date.now() - busy < 600) return;
    busy = Date.now();
    if (el) press(el);
    post("/api/tidy", { scope: "finished" }, function (j) { toast(j && j.ok ? (j.hidden ? "Cleared · " + j.hidden : "Nothing to clear") : "Could not clear"); });
  }
  function counts() {
    var c = { needs: 0, working: 0, done: 0, idle: 0, terminal: 0, stuck: 0, empty: 0 };
    if (!data) return c;
    var mn = mineTidy();
    data.agents.forEach(function (a) {
      if (a.empty) { c.empty++; return; }
      if (a.closed || archHidden(a)) return;
      // tidy model: only the agents of "mine" count (an empty terminal counts as empty), and a stale question no longer waits;
      // a working agent always counts (the daemon never tidies one away)
      if (mn && a.group !== "terminal" && a.group !== "working" && !mn.vis[a.id] && !mn.rec[a.id] && !codexActionKey(a)) {
        if (/^p:/.test(a.id) && a.detail && (a.detail.kind === "start" || a.detail.kind === "shell")) c.empty++;
        return;
      }
      if (a.stale === true && a.group === "needs") { c.idle++; return; }
      c[a.group] = (c[a.group] || 0) + 1;
      if (a.verdict === "stuck" || (a.detail && (a.detail.kind === "stuck" || a.detail.kind === "error"))) c.stuck++;
    });
    return c;
  }
  function render() {
    if (!data) return;
    var c = counts();
    supervisorLine();
    if (c.needs > lastNeeds) { page = 0; listEl.scrollTop = 0; }
    lastNeeds = c.needs;
    medLook();   // whisper on the Mac (no host) and the pet's planner come with each read
    listEl.classList.toggle("scroll", listScroll());
    $("tab-dot").classList.toggle("on", c.needs > 0 && tab !== "agents");

    pages = build();
    if (page >= pages.length) page = pages.length - 1;
    if (page < 0) page = 0;
    if (!pages[0].length && !data.agents.some(function (x) { return !x.empty; })) {
      listEl.innerHTML = '<div class="empty"><b>No agents yet</b>start Claude in Obsidian or with claude --bg</div>';
    } else {
      if (listEl.querySelector(".empty")) listEl.innerHTML = "";
      sync(listEl, pages[page]);
    }
    var dots = "";
    for (var i = 0; i < pages.length; i++) dots += '<i class="' + (i === page ? "on" : "") + '"></i>';
    dotsEl.innerHTML = pages.length > 1 ? dots : "";
    Array.prototype.forEach.call(document.querySelectorAll(".pz"), function (b) {
      var d = +b.dataset.pg;
      b.classList.toggle("show", pages.length > 1 && page + d >= 0 && page + d < pages.length);
    });
    Anim.update();
    endUpdate(); viewFollow(); renderFocus(); renderAlarm(); renderEndMark();
    if (sheetId) fillSheet(agentById(sheetId));
    if (projId) renderProj();
    if (spawnCur) renderSpawn();
    harvestReports();
    if (tab === "master") { renderChat(false); petCaption(); }
    if (tab === "settings") renderSettings();
    if (askCur) renderAsk();
  }

  /* ---------- supervisor line (28 px at the top of the list; tap opens the Master tab) ---------- */
  function supervisorLine() {
    var j = data.judge || null, m = data.master || { judge: true, nudges: false };
    agentsEl.classList.toggle("sv", !!j);
    if (!j) return;
    var anyJudging = data.agents.some(function (a) { return a.judging; });
    var running = j.running > 0 || anyJudging, txt;
    var cap = j.capPerHour > 0 ? j.capPerHour : 60, n = j.callsLastHour > 0 ? j.callsLastHour : 0;
    if (m.judge === false) txt = "supervisor · off";
    else txt = "supervisor · " + (running ? "checking" : j.lastAt ? "checked " + fmtAgo(data.now - j.lastAt) : "not checked yet") + " · " + n + "/" + cap;
    var svt = $("svt"), svd = $("svd");
    if (svt.textContent !== txt) svt.textContent = txt;
    svd.className = running && m.judge !== false ? "on" : "";
  }

  /* ---------- tabs ---------- */
  function setTab(k) {
    if (k !== "agents" && k !== "master" && k !== "settings") return;
    var was = tab;
    if (was === "settings" && k !== "settings") commitDrums();
    tab = k;
    stage.classList.remove("t-agents", "t-master", "t-settings");
    stage.classList.add("t-" + k);
    applyView();
    Array.prototype.forEach.call(document.querySelectorAll(".tab"), function (t) { t.classList.toggle("on", t.dataset.tab === k); });
    // leaving the Master tab: a recording in progress is stopped and discarded, the pet's write field closes
    if (k !== "master") { try { $("m-in").blur(); } catch (err) {} if (was === "master") { recDiscard(); writeClose(); } }
    if (k === "master") { if (was !== "master" && !petActive()) addSummary(); renderChat(true); petCaption(); if (petActive()) petTick(); }
    if (k === "settings") renderSettings();
    clockThumbs();
    if (k === "agents" && data) render();
    $("tab-dot").classList.toggle("on", counts().needs > 0 && k !== "agents");
  }

  /* ---------- master chat: reports from verdicts, a summary on open, the owner's commands → plan → send ---------- */
  var RING_KEY = "mc-dock-master-ring", RING_MAX = 30, ring = [], ephem = [], mbusy = false, chatSeen = {};
  try { var r0 = JSON.parse(localStorage.getItem(RING_KEY) || "[]"); if (Array.isArray(r0)) ring = r0.filter(function (m) { return m && typeof m.k === "string" && isFinite(m.t) && typeof m.kind === "string"; }); } catch (err3) { ring = []; }
  function saveRing() { lsSet(RING_KEY, JSON.stringify(ring)); }
  function ringGet(k) { for (var i = 0; i < ring.length; i++) if (ring[i].k === k) return ring[i]; return null; }
  function ringAdd(m) {
    if (ringGet(m.k)) return false;
    ring.push(m);
    ring.sort(function (a, b) { return a.t - b.t; });
    if (ring.length > RING_MAX) ring.splice(0, ring.length - RING_MAX);
    saveRing();
    return true;
  }
  function verdictTone(a) {
    var v = String(a.verdict || "");
    if (v === "stuck" || (a.detail && (a.detail.kind === "error" || a.detail.kind === "stuck"))) return "stuck";
    if (/^needs/.test(v)) return "needs";
    if (/^done/.test(v)) return "done";
    return "";
  }
  // every fresh verdict (agent + verdictAt) becomes one report bubble; the ring keeps the last 30 across reloads
  function harvestReports() {
    if (!data) return;
    var added = false;
    data.agents.forEach(function (a) {
      if (a.empty || !a.verdict || a.verdictAt == null || !isFinite(a.verdictAt)) return;
      var k = "r:" + a.id + ":" + Math.round(a.verdictAt), text = a.detail && a.detail.text ? String(a.detail.text) : "", verdict = String(a.verdict).replace(/_/g, " ");
      if (ringGet(k)) return;
      // the same verdict re-stamped within two minutes (clock jitter, a re-check that changed nothing) is not a new report
      for (var i = ring.length - 1; i >= 0; i--) { var m = ring[i]; if (m.kind === "report" && m.agentId === a.id && m.verdict === verdict && m.text === text && Math.abs(m.t - a.verdictAt) < 120000) return; }
      added = ringAdd({ k: k, t: Math.round(a.verdictAt), who: "master", kind: "report", agentId: a.id, agentName: String(a.name || a.id), verdict: verdict,
        text: text, tone: verdictTone(a) }) || added;
    });
    if (added && tab === "master") renderChat(true);
  }
  function addSummary() {
    if (!data) return;
    var c = counts(), parts = [];
    if (c.needs) parts.push(c.needs + " need you");
    if (c.working) parts.push(c.working + " working");
    if (c.stuck) parts.push(c.stuck + " stuck");
    if (c.done) parts.push(c.done + " completed");
    if (!parts.length) parts.push("all quiet");
    var next = null;
    for (var i = 0; i < ordered.length; i++) if (ordered[i].group === "needs") { next = ordered[i]; break; }
    var text = parts.join(" · ") + (next ? " — next step: " + next.name : "");
    ephem = ephem.filter(function (m) { return m.kind !== "summary"; });
    ephem.push({ k: "sum:" + Date.now(), t: Date.now(), who: "master", kind: "summary", text: text, groups: summaryGroups() });
  }
  // the needs-you and stuck agents as chip groups (three names + "+N") under the summary bubble (chat mode only)
  function summaryGroups() {
    function isStuck(a) { return a.verdict === "stuck" || !!(a.detail && (a.detail.kind === "stuck" || a.detail.kind === "error")); }
    return [["needs", "need you"], ["stuck", "stuck"]].map(function (g) {
      var list = ordered.filter(function (a) { return !a.empty && !archHidden(a) && (g[0] === "stuck" ? isStuck(a) : a.group === "needs" && !isStuck(a)); });
      return { g: g[0], label: g[1], n: list.length, names: list.slice(0, 3).map(function (a) { return { id: a.id, name: String(a.name || a.id) }; }) };
    }).filter(function (g) { return g.n > 0; });
  }
  function groupsHtml(groups) {
    return (groups || []).map(function (g) {
      return '<div class="sg ' + esc(g.g) + '"><div class="sgl">' + esc(g.label) + " · " + g.n + '</div><div class="chips">' + g.names.map(function (a) { return chipHtml(a.id, a.name); }).join("") +
        (g.n > g.names.length ? '<span class="chip pl"><span class="cn">+' + (g.n - g.names.length) + "</span></span>" : "") + "</div></div>";
    }).join("");
  }
  // the supervisor writes markdown-ish text: everything is escaped first, then **bold**, code spans, "- " lists and blank-line paragraphs
  var BT = String.fromCharCode(96), reCode = new RegExp(BT + "([^" + BT + "\n]+)" + BT, "g"), reBold = /\*\*([^*\n]+)\*\*/g, richOpen = {};
  function inl(s) { return esc(s).replace(reCode, "<code>$1</code>").replace(reBold, "<b>$1</b>"); }
  function rich(s) {
    var out = [], para = [], list = [];
    function flushP() { if (para.length) { out.push("<p>" + inl(para.join(" ")) + "</p>"); para = []; } }
    function flushL() { if (list.length) { out.push("<ul>" + list.map(function (x) { return "<li>" + inl(x) + "</li>"; }).join("") + "</ul>"); list = []; } }
    String(s == null ? "" : s).replace(/\r/g, "").split("\n").forEach(function (raw) {
      var t = raw.trim(), li = /^(?:[-*\u2022]|\d+[.)])\s+(.*)$/.exec(t), h = /^#{1,6}\s+(.*)$/.exec(t);
      if (!t) { flushP(); flushL(); return; }
      if (li) { flushP(); list.push(li[1]); return; }
      flushL(); para.push(h ? "**" + h[1] + "**" : t);
    });
    flushP(); flushL();
    return out.join("");
  }
  // agents named in a reply (case-insensitive, whitespace-normalised), in the order they appear; skip = ids already listed as deliveries.
  // The tidy model (16.11): a chip only for an agent of "mine" (the main list or Recent), never a stale question or the history tail
  function mentioned(text, skip) {
    var out = [], low = String(text || "").toLowerCase().replace(/\s+/g, " ");
    if (!data || !low) return out;
    var mn = mineTidy();
    data.agents.forEach(function (a) {
      if (a.empty || a.closed || (skip && skip[a.id])) return;
      if (mn && (a.stale === true || (!mn.vis[a.id] && !mn.rec[a.id]))) return;
      var n = String(a.name || "").trim().toLowerCase().replace(/\s+/g, " "), i = n.length >= 4 ? low.indexOf(n) : -1;
      if (i >= 0) out.push({ a: a, i: i });
    });
    out.sort(function (x, y) { return x.i - y.i; });
    return out.map(function (x) { return x.a; });
  }
  function chipHtml(id, label) { return '<span class="chip" data-mact="agent" data-aid="' + esc(id) + '"><span class="cn">' + esc(label) + "</span><em>›</em></span>"; }
  function chipsHtml(agents) { return agents.length ? '<div class="chips">' + agents.map(function (a) { return chipHtml(a.id, String(a.name || a.id)); }).join("") + "</div>" : ""; }
  // "Edit docs/…", "Bash", "AskUserQuestion": a tool name with at most one path-like token is not a sentence
  function toolish(t) { var w = String(t).trim().split(/\s+/); return /^[A-Z][A-Za-z]{2,}$/.test(w[0]) && (w.length === 1 || (w.length === 2 && /[\/\\.:_]/.test(w[1]))); }
  // a reply longer than six lines (190 px at 22/1.4) collapses to four behind Show more; measured once per rendered html, only while visible
  // (root = the chat log, or the pet's bubble)
  function fitRich(root) {
    Array.prototype.forEach.call((root || chatEl).querySelectorAll(".mb[data-k]"), function (b) {
      if (!b.clientWidth) return;
      Array.prototype.forEach.call(b.querySelectorAll(".chips"), function (c) { c.classList.toggle("ov", c.scrollWidth > c.clientWidth + 2); });
      var rt = b.querySelector(".rt"), more = b.querySelector(".more");
      if (!rt || !more || rt._fit === b._h) return;
      rt._fit = b._h;
      rt.classList.remove("clp");
      var tall = rt.scrollHeight > 190, open = !!richOpen[b.dataset.k];
      more.classList.toggle("on", tall);
      if (tall) more.parentNode.classList.add("on");
      if (tall && !open) rt.classList.add("clp");
      more.textContent = open ? "Show less" : "Show more";
    });
  }
  function mcap() { return (data && data.commander) || {}; }
  function plannerOk() { return mcap().plannerAvailable === true && fails <= 1; }
  function bubbleHtml(m) {
    var ago = '<span data-ago="' + Math.round(m.t) + '" data-pre=""></span>';
    if (m.kind === "report") {
      var ag = agentById(m.agentId), tx = m.text ? String(m.text) : "";
      return '<div class="mb mas rep' + (m.tone ? " t-" + m.tone : "") + '" data-mact="agent" data-aid="' + esc(m.agentId) + '">' +
        '<div class="ml">' + esc(m.verdict || "report") + " · " + ago + "</div>" +
        '<div class="mt">' + esc(m.agentName) + "</div>" +
        (tx ? '<div class="' + (toolish(tx) ? "mb2" : "mm") + '">' + esc(tx) + "</div>" : "") +
        chipHtml(m.agentId, ag && ag.where ? ag.where : "Open agent") + "</div>";
    }
    if (m.kind === "summary") return '<div class="mb mas sum"><div class="ml">summary · ' + ago + '</div><div class="mt">' + esc(m.text) + "</div>" + groupsHtml(m.groups) + "</div>";
    if (m.kind === "busy") return '<div class="mb mas busy"><div class="mt"><span class="spin">✻</span> ' + esc(m.text) + "</div></div>";
    if (m.kind === "text") return '<div class="mb ' + (m.who === "owner" ? "own" : "mas") + (m.tone ? " t-" + m.tone : "") + '"><div class="mt">' + esc(m.text) + '</div><div class="ml">' + (m.who === "owner" ? "you" : "supervisor") + " · " + ago + "</div></div>";
    if (m.kind === "plan") {
      var expired = Date.now() >= m.expiresAt, sel = m.sel || [], open = m.state === "open";
      var dv = (m.deliveries || []).map(function (d, i) {
        return '<div class="dv' + (sel[i] !== false ? " on" : "") + (open && !expired ? "" : " dis") + '" data-mact="dv" data-i="' + i + '"><i class="mk"></i><div class="dvb"><div class="dvn">→ ' + esc(d.agentName) + '</div><div class="dvp">' + esc(d.prompt) + "</div></div></div>";
      }).join("");
      var foot, n = (m.deliveries || []).length, inDv = {};
      (m.deliveries || []).forEach(function (d) { inDv[d.agentId] = 1; });
      if (open && !expired && n) foot = '<div class="mbr"><span class="bt" data-mact="cancel">Cancel</span><span class="bt pri' + (mbusy ? " dis" : "") + '" data-mact="send">Send</span></div>';
      else if (!n) foot = "";
      else foot = '<div class="mn">' + (m.state === "sent" ? "Sent" : m.state === "cancelled" ? "Cancelled" : m.state === "replaced" ? "Replaced by a narrower plan" : "Expired — ask again") + "</div>";
      var spc = m.spawn && !n ? '<div class="chips"><span class="chip" data-mact="spawn" role="button"><span class="cn">New agent · ' + esc(m.spawn.label || "project") + "</span><em>›</em></span></div>" : "";
      return '<div class="mb mas plan" data-pk="' + esc(m.k) + '"><div class="ml">' + (n ? "plan · " + n + (n === 1 ? " prompt" : " prompts") : "supervisor") + " · " + ago + "</div>" +
        '<div class="rt">' + rich(m.reply) + '</div><div class="mfr' + (n ? "" : " on") + '">' + (n ? "" : '<span class="mn">' + (m.spawn ? "Starts only with Start" : "Answer only · no prompts to send") + "</span>") + '<span class="more" data-mact="more">Show more</span></div>' +
        chipsHtml(mentioned(m.reply, inDv)) + spc + (dv ? '<div class="dvs">' + dv + "</div>" : "") + foot + "</div>";
    }
    if (m.kind === "result") {
      var okN = (m.results || []).filter(function (r) { return r.ok; }).length;
      return '<div class="mb mas res"><div class="ml">sent ' + okN + " of " + (m.results || []).length + " · " + ago + "</div>" +
        (m.results || []).map(function (r) { return '<div class="rr' + (r.ok ? "" : " bad") + '"><div class="dvn">' + esc(r.agentName) + "<em>" + (r.ok ? "sent" : "failed") + '</em></div><div class="mt">' + esc(r.message || (r.ok ? "Delivered to the terminal." : "No confirmation came back.")) + "</div></div>"; }).join("") +
        (m.text ? '<div class="mn">' + esc(m.text) + "</div>" : "") + "</div>";
    }
    return "";
  }
  function renderChat(scroll) {
    // pet mode shows no log at all: only the current exchange in the pet's bubble
    if (petActive()) { renderPet(); return; }
    var all = ring.concat(ephem).sort(function (a, b) { return a.t - b.t; });
    var items = all.map(function (m) { return { key: m.k, h: 0, html: bubbleHtml(m) }; }).filter(function (it) { return !!it.html; });
    var fresh = false;
    items.forEach(function (it) { if (!chatSeen[it.key]) { chatSeen[it.key] = 1; fresh = true; } });
    sync(chatEl, items);
    fitRich();
    if (scroll || fresh) chatEl.scrollTop = chatEl.scrollHeight;
    var cap = mcap(), inp = $("m-in"), ok = plannerOk();
    inp.disabled = !ok || mbusy;
    inp.placeholder = ok ? "Tell the supervisor what to do" : cap.plannerAvailable === true ? "Obsidian is not reachable" : "Supervisor planner unavailable in this session";
    inp.maxLength = cap.maxMessageChars > 0 ? cap.maxMessageChars : 4000;
    micDim();
    $("m-send").classList.toggle("dis", !ok || mbusy || !inp.value.trim());
  }
  $("m-in").addEventListener("input", function () { $("m-send").classList.toggle("dis", !plannerOk() || mbusy || !$("m-in").value.trim()); });
  $("m-in").addEventListener("keydown", function (e) { if (e.key === "Enter") { e.preventDefault(); say(); } });
  function planFail(st, j) {
    return st === -2 ? "The supervisor took too long. Nothing was sent." : st < 0 ? "Obsidian is not reachable." : (j && j.error) ? String(j.error) : "The supervisor did not return a usable plan. Nothing was sent.";
  }
  // POST /api/commander/plan {message, mode:"model", agentIds?} — the exact body the S2 page used; the reply becomes a plan bubble
  // (in the chat ring, or — pet mode — in the pet's one-exchange bubble, never the ring)
  function requestPlan(message, agentIds) {
    if (mbusy) return;
    mbusy = true;
    // the module's conversation (GLAUKA-ROZMOWA §8): the pending question is CONV.pend, the answer lands in the thread (convLand)
    var pet = petActive(), cv = pet && convOn() && CONV.pend ? CONV.pend : null, busy = { k: "busy:" + Date.now(), t: Date.now(), who: "master", kind: "busy", text: pet ? "Thinking…" : "Drafting prompts…" };
    if (cv) { petHold(7); cv.think = true; renderConv(); }
    else if (pet) { petHold(7); petSay(busy); } else { ephem.push(busy); renderChat(true); }
    var ex = pex;   // the exchange this plan belongs to: if the interface changed meanwhile, the reply goes to the chat ring instead
    var body = { message: message, mode: "model" };
    if (agentIds && agentIds.length) body.agentIds = agentIds;
    // the pet is Glauka (§5.1): her brain on a new daemon (an old one ignores the field); the thread and the surface only where the daemon has them
    if (pet) body.persona = "glauka";
    if (cv && mcap().glauka) { body.conversationId = CONV.id; body.surface = "module"; }
    postJ("/api/commander/plan", body, function (st, j) {
      mbusy = false;
      ephem = ephem.filter(function (m) { return m.kind !== "busy"; });
      var p = j && j.plan;
      var valid = st === 200 && j && j.ok === true && p && typeof p.id === "string" && Array.isArray(p.deliveries) && isFinite(p.expiresAt) &&
        !p.deliveries.some(function (d) { return !d || typeof d.agentId !== "string" || typeof d.agentName !== "string" || typeof d.prompt !== "string"; });
      // K0-58: the actions the daemon already took (close, watch) show as a toast with Undo; a plan of actions alone is a plain reply
      var act = st === 200 && j && j.ok !== false ? planActions(p, j) : null;
      var amsg = null;
      if (act && !(valid && p.deliveries.length)) {
        // the model's reply was written before the daemon acted: when something was left, the chat says what really happened
        var said = actionSay(act), rep = p && typeof p.reply === "string" && p.reply ? p.reply : j && typeof j.reply === "string" && j.reply ? j.reply : "";
        amsg = { k: "a:" + Date.now(), t: Date.now(), who: "master", kind: "text", text: said.ok && rep ? rep : said.text || rep || "Done." };
        if (!said.ok) amsg.tone = "stuck";
        valid = true;
      }
      var msg = amsg ? amsg : valid ? { k: "p:" + p.id, t: Date.now(), who: "master", kind: "plan", planId: p.id, reply: typeof p.reply === "string" ? p.reply : "", message: message, expiresAt: +p.expiresAt, state: "open",
          deliveries: p.deliveries.map(function (d) { return { agentId: d.agentId, agentName: d.agentName, prompt: d.prompt }; }), sel: p.deliveries.map(function () { return true; }) }
        : { k: "e:" + Date.now(), t: Date.now(), who: "master", kind: "text", tone: "stuck", text: planFail(st, j) };
      // K.7: the supervisor only proposes a start; the reply stays in the bubble and the start card opens filled in, Start is the owner's
      var psp = msg.kind === "plan" && p && p.spawn && typeof p.spawn === "object" && pidOk(p.spawn.project) ? p.spawn : null;
      if (psp) {
        msg.spawn = { project: psp.project, label: typeof psp.projectLabel === "string" ? psp.projectLabel : "", prompt: typeof psp.prompt === "string" ? psp.prompt : "", provider: psp.provider === "codex" ? "codex" : "claude" };
        spawnOpen({ project: msg.spawn.project, label: msg.spawn.label, prompt: msg.spawn.prompt, provider: msg.spawn.provider, from: "plan" });
      }
      if (cv) {
        petHold(null);
        if (convOn()) { if (CONV.pend === cv) convLand(cv, msg, p); else if (cv.gen === CONV.gen) { CONV.pend = null; renderConv(); } return; }
        CONV.pend = null;
        if (cv.you) ringAdd({ k: "o:" + Date.now(), t: Date.now(), who: "owner", kind: "text", text: cv.you });   // the interface changed mid-flight
      } else if (pet) {
        petHold(null); pwSendState();
        if (petActive()) { if (pex === ex) { if (valid) petSay(msg); else petErr(msg.text); } return; }
        if (ex && ex.you) ringAdd({ k: "o:" + Date.now(), t: Date.now(), who: "owner", kind: "text", text: ex.you });   // switched to chat mid-flight: the whole exchange lands in the ring
      }
      ringAdd(msg);
      renderChat(true);
    }, 70000);
  }
  function say() {
    var inp = $("m-in"), text = inp.value.trim();
    if (!text || !plannerOk() || mbusy) return;
    var cap = mcap();
    if (text.length > (cap.maxMessageChars || 4000)) { toast("Message is too long"); return; }
    inp.value = "";
    try { inp.blur(); } catch (err) {}
    ringAdd({ k: "o:" + Date.now(), t: Date.now(), who: "owner", kind: "text", text: text });
    requestPlan(text, null);
  }
  // POST /api/commander/send {planId}; a subset of deliveries re-plans with agentIds instead (send carries only the plan id)
  function sendPlan(m) {
    if (mbusy || m.state !== "open") return;
    if (Date.now() >= m.expiresAt) { saveRing(); renderChat(false); note("The plan expired — ask again"); return; }
    var chosen = m.deliveries.filter(function (d, i) { return m.sel[i] !== false; });
    if (!chosen.length) { toast("Pick at least one agent"); return; }
    if (chosen.length < m.deliveries.length) {
      m.state = "replaced"; saveRing();
      requestPlan(m.message, chosen.map(function (d) { return d.agentId; }));
      return;
    }
    mbusy = true;
    var pet = petActive(), busy = { k: "busy:" + Date.now(), t: Date.now(), who: "master", kind: "busy", text: "Sending to the terminals…" };
    if (pet) petSay(busy); else { ephem.push(busy); renderChat(true); }
    var ex = pex;
    postJ("/api/commander/send", { planId: m.planId }, function (st, j) {
      mbusy = false;
      pwSendState();
      ephem = ephem.filter(function (x) { return x.kind !== "busy"; });
      var res = j && Array.isArray(j.results) ? j.results : null, now = Date.now(), msg;
      if (res) {
        m.state = "sent"; saveRing();
        msg = { k: "s:" + m.planId + ":" + now, t: now, who: "master", kind: "result", results: m.deliveries.map(function (d) {
          var f = null; res.forEach(function (r) { if (r && r.agentId === d.agentId) f = r; });
          return f ? { agentName: d.agentName, ok: f.ok === true, message: typeof f.message === "string" ? f.message : "" } : { agentName: d.agentName, ok: false, message: "No confirmation came back." };
        }) };
      } else if (st === 409) {
        m.state = "expired"; saveRing();
        msg = { k: "e:" + now, t: now, who: "master", kind: "text", tone: "stuck", text: "The plan is no longer open — ask again." };
      } else {
        msg = { k: "e:" + now, t: now, who: "master", kind: "text", tone: "stuck", text: st === -2 ? "No confirmation — check the agents before sending again." : st < 0 ? "Obsidian is not reachable." : (j && j.error) ? String(j.error) : "The send was not confirmed." };
      }
      // pet mode: the result (or the error) replaces the plan in the bubble and fades out 20 s later (the ring, if the interface changed meanwhile)
      if (pet && petActive() && pex === ex) { if (msg.kind === "result") { petSay(msg); petFadeLater(); } else petErr(msg.text); }
      else { ringAdd(msg); renderChat(true); }
      setTimeout(poll, 150);
    }, 20000);
  }
  // a plan by key: the chat ring, or the pet's current exchange
  function planGet(k) { var m = ringGet(k); return m || (pex && pex.msg && pex.msg.k === k ? pex.msg : null); }
  // a short notice: a toast in chat mode and under an open decision, a quiet line in the pet's bubble
  function note(t) { if (petActive() && !askCur && !convOn()) petErr(t); else toast(t, null, convOn() ? 3200 : 0); }
  function masterAct(el) {
    var act = el.dataset.mact;
    if (act === "say") { if (el.classList.contains("dis")) return; press(el); say(); return; }
    if (act === "agent") { press(el); if (agentById(el.dataset.aid)) openSheet(el.dataset.aid, false); else toast("That agent is gone"); return; }
    if (act === "more") {
      var bb = el.closest(".mb[data-k]"), rt = bb ? bb.querySelector(".rt") : null;
      if (!rt) return;
      press(el);
      var on = !richOpen[bb.dataset.k];
      richOpen[bb.dataset.k] = on;
      rt.classList.toggle("clp", !on);
      el.textContent = on ? "Show less" : "Show more";
      return;
    }
    var bub = el.closest(".mb[data-pk]"), m = bub ? planGet(bub.dataset.pk) : null;
    if (!m || m.kind !== "plan") return;
    if (act === "spawn") { if (m.spawn && pidOk(m.spawn.project)) { press(el); spawnOpen({ project: m.spawn.project, label: m.spawn.label, prompt: m.spawn.prompt, provider: m.spawn.provider, from: "plan" }); } return; }
    if (act === "dv") { if (m.state !== "open" || Date.now() >= m.expiresAt) return; press(el); var i = +el.dataset.i; m.sel[i] = m.sel[i] === false; saveRing(); renderChat(false); return; }
    if (act === "cancel") { press(el); m.state = "cancelled"; saveRing(); renderChat(false); if (petActive()) petFadeLater(); return; }
    if (act === "send") { if (el.classList.contains("dis")) return; press(el); sendPlan(m); }
  }
  // dictation (CONTRACT R6): hold the mic to talk (pointerdown starts MediaRecorder, pointerup stops), a short tap (< 300 ms) toggles recording on/off;
  // stop → POST /api/commander/transcribe {audio, mimeType}. Chat mode: the text is appended to the field and the field focused, nothing is sent by itself.
  // Pet mode: the pill's waveform is the mic, the owl listens (row 6) and then works (row 7); the transcript becomes the owner's line and goes straight
  // to the planner — delivery still needs the explicit Send in the plan. Both mics are siblings of the owl, so a tap on them never waves.
  var rec = null, micDown = null, transcribing = 0, micEl = $("m-mic"), micCap = $("m-cap"), pmicEl = $("p-mic"), medEl = $("med");
  function micCaption(s) {
    var on = !!s, hasText = !!$("m-in").value;
    micCap.textContent = s || ""; micCap.classList.toggle("on", on); micCap.classList.toggle("end", on && hasText);
    $("mrow").classList.toggle("cap", on && !hasText); $("mrow").classList.toggle("capr", on && hasText);
  }
  // one mic state for the three surfaces: "" | "rec" | "busy" + a caption (inside the chat field, the line under the pill, or the decision card's field).
  // micFor names the surface that opened the take: "ask" = the decision overlay; otherwise the master tab's current interface (chat or pet)
  var micFor = "chat";
  function micUI(state, caption) {
    var sp = micFor === "task", ask = micFor === "ask", pet = !ask && !sp && petActive(), chat = !ask && !sp && !pet;
    spawnMic(sp ? state : "", sp ? caption : "");
    micEl.classList.toggle("rec", chat && state === "rec"); micEl.classList.toggle("busy", chat && state === "busy"); micCaption(chat ? caption : "");
    pillEl.classList.toggle("rec", pet && state === "rec"); pillEl.classList.toggle("busy", pet && state === "busy"); petCap(pet ? caption : "");
    askMicUI(ask ? state : "", ask ? caption : "");
    medState(ask || (sp && perchCan()) ? "" : state);   // Glauka on the start card listens there; the medallion does not do it twice
    petHold(state === "rec" ? 6 : state === "busy" ? 7 : CONV && CONV.pend ? 7 : null);
    if (CONV && pet && convOn()) convTake(state, caption); else if (!state) medEl.classList.remove("fol");
  }
  function micIdle() { micUI("", ""); }
  function fmtSec(ms) { var s = Math.max(0, Math.floor(ms / 1000)); return Math.floor(s / 60) + ":" + (s % 60 < 10 ? "0" : "") + (s % 60); }
  /* ---------- dictation under moduleONE.app (spec D1 §3.4, §7.7; K0-22, K0-22a, WP1-F2): the app records and recognises (AVAudioEngine and an
     Apple engine or whisper) and hands the page the finished text, on both surfaces; WKWebView's own microphone is refused there, so under the
     host the page never calls getUserMedia. One take per app: {voice:"start", rid, which, lang, context} → __moVoice({rid, state: rec | partial
     | busy | text | error | idle, …}); release → {voice:"stop", rid}; a take thrown away → {voice:"cancel", rid}. rec = {native: true, rid,
     which, startedAt, ask} keeps the old guards working unchanged (askPump, setTab → recDiscard, the caption, home and the saver); after "stop"
     the take waits in vpend and counts as transcribing (askPump holds the card, as for whisper) until its text, an error, idle, or 2 min ---------- */
  var vpend = null, VOICE_FINISH_MS = 120000;
  // refusals of the bridge itself (spec D1 §11): the host logs a class, the owner sees nothing
  var VOICE_SILENT = { "no-gesture": 1, "untrusted-server": 1, "not-author": 1 };
  function voiceWhy() { return moHost() ? tr("voice.reason." + (MO_CAPS.voiceInfo.reason || "no-engine")) : "Dictation needs whisper on the Mac"; }
  function voiceErr(code) {
    if (VOICE_REASONS.indexOf(code) >= 0) return tr("voice.reason." + code);
    if (code === "busy") return tr("voice.err.busy");
    if (code === "nothing-heard") return tr("voice.err.nothing-heard");
    if (code === "too-long") return tr("voice.err.too-long", { s: Math.round(MO_CAPS.voiceInfo.maxMs / 1000) });
    return tr("voice.err.engine-failed");
  }
  // a dimmed mic says why: a tap shows it as a note (micDownOn), the Mac window also as a tooltip; the plain board keeps its old note only
  function micWhy() { return voiceOk() || !moHost() ? "" : voiceWhy(); }
  function micTitle() { var t = micWhy(); return t ? ' title="' + esc(t) + '"' : ""; }
  function micDim() {
    var ok = voiceOk(), t = micWhy(), m = $("m-mic"), ab = $("ak-body");
    if (m) { m.classList.toggle("dim", !ok); m.title = t; }
    if (ab) Array.prototype.forEach.call(ab.querySelectorAll(".amic"), function (el) { el.classList.toggle("dim", !ok); el.title = t; });
    medLook();
  }
  /* ---------- the medallion's take (#med, the Master tab in the bottom bar): its look, the level rings, the timer, the sent fold, the red flash ---------- */
  var MED_MODE_KEY = "mc-dock-med-mode", MED_HINT_KEY = "mc-dock-med-hint", MED_HOLD = 220, MED_SLIDE = 90;
  var medMode = "hold", medHintAt = 0, medHintT = 0, medG = null, medFlashT = {};
  try { medMode = localStorage.getItem(MED_MODE_KEY) === "tap" ? "tap" : "hold"; medHintAt = +localStorage.getItem(MED_HINT_KEY) || 0; } catch (errMM) {}
  var MEDM = { state: "", at: 0, lv: 0, raf: 0, ac: null, an: null, buf: null, halo: medEl.querySelector(".halo"), ring: medEl.querySelector(".lv"), tm: $("med-t") };
  // the look follows the voice gate (and, with the pet, its planner): .dim greys the badge; the face is the owl once its sheet is in, else the arcs
  function medLook() {
    if (!medEl) return;
    var ds = demoScript(), t = ds ? "" : micWhy(), pet = petActive(), on = MEDM.state === "rec";
    var l = (pet ? petName(petById(cfg.pet)) : "Supervisor") + " · " + tr(medTapMode() ? "med.hint.tap" : "med.hint");
    stage.classList.toggle("demovs", ds);   // the demo's sample take stands in for a missing voice: the mics look live (the card's too, by CSS)
    medEl.classList.toggle("dim", !(voiceOk() || ds) || (pet && !plannerOk()));
    medEl.classList.toggle("pet", pet && PET.ok);
    if (medEl.title !== t) medEl.title = t;
    if (medEl.getAttribute("aria-label") !== l) medEl.setAttribute("aria-label", l);
    if (medEl.getAttribute("aria-pressed") !== (on ? "true" : "false")) medEl.setAttribute("aria-pressed", on ? "true" : "false");
  }
  // a class for one run of its animation (restarted if it is still on)
  function medFlash(cls, ms) {
    clearTimeout(medFlashT[cls]); medEl.classList.remove(cls);
    void medEl.offsetWidth;
    medEl.classList.add(cls);
    medFlashT[cls] = setTimeout(function () { medEl.classList.remove(cls); }, ms);
  }
  // a take of the chat or the pet failed: a red flash on the medallion for a moment, next to the note
  function medErr(which) { if (which !== "ask") medFlash("err", 750); }
  // "" | "rec" | "busy" for the master tab's take (micUI): rec grows the medallion and starts the rings and the timer, rec → busy folds a ring in
  function medState(state) {
    var was = MEDM.state;
    if (was === state) { if (state === "rec") medTimer(); return; }
    MEDM.state = state;
    medEl.classList.toggle("rec", state === "rec"); medEl.classList.toggle("busy", state === "busy");
    if (state === "rec") {
      MEDM.at = Date.now(); MEDM.lv = 0; medTimer(); medTip(false);
      if (!PET_REDUCED && !MEDM.raf) MEDM.raf = requestAnimationFrame(medFrame);
    } else {
      cancelAnimationFrame(MEDM.raf); MEDM.raf = 0; medMeterOff();
      MEDM.halo.style.transform = MEDM.halo.style.opacity = MEDM.ring.style.transform = MEDM.ring.style.opacity = "";
    }
    if (was === "rec" && state === "busy") medFlash("sent", 600);
    medLook();
  }
  function medTimer() { var t = fmtSec(Date.now() - MEDM.at); if (MEDM.tm.textContent !== t) MEDM.tm.textContent = t; }
  // the level: the page's own take reads its recorder's stream (an AnalyserNode on the same microphone, no second one); under the host the
  // page gets no audio, so a soft speech-like swell stands in. Smoothed fast up, slow down; rings and glow follow it (transform, opacity)
  function medMeter(stream) {
    if (MEDM.state !== "rec" || MEDM.an) return;
    try {
      var AC = window.AudioContext || window.webkitAudioContext;
      if (!AC || !stream) return;
      var ac = new AC(), an = ac.createAnalyser();
      an.fftSize = 512; ac.createMediaStreamSource(stream).connect(an);
      MEDM.ac = ac; MEDM.an = an; MEDM.buf = new Uint8Array(an.fftSize);
    } catch (err) { medMeterOff(); }
  }
  function medMeterOff() { var ac = MEDM.ac; MEDM.ac = null; MEDM.an = null; MEDM.buf = null; if (ac) try { ac.close(); } catch (err) {} }
  function medFrame(ts) {
    MEDM.raf = 0;
    if (MEDM.state !== "rec") return;
    var target, i, n, sum = 0;
    if (MEDM.an) {
      MEDM.an.getByteTimeDomainData(MEDM.buf);
      for (i = 0, n = MEDM.buf.length; i < n; i++) { var v = (MEDM.buf[i] - 128) / 128; sum += v * v; }
      target = Math.min(1, Math.sqrt(sum / n) * 5);
    } else {
      var t = ts / 1000;
      target = Math.max(0, Math.min(1, .2 + .55 * Math.abs(Math.sin(t * 2.2) * Math.sin(t * 5.3 + 2 * Math.sin(t * .8))) + (Math.random() - .5) * .14));
    }
    MEDM.lv += (target - MEDM.lv) * (target > MEDM.lv ? .45 : .12);
    var lv = MEDM.lv;
    MEDM.halo.style.opacity = (.3 + lv * .7).toFixed(3); MEDM.halo.style.transform = "scale(" + (.84 + lv * .4).toFixed(3) + ")";
    MEDM.ring.style.opacity = (.4 + lv * .6).toFixed(3); MEDM.ring.style.transform = "scale(" + (1 + lv * .15).toFixed(3) + ")";
    MEDM.raf = requestAnimationFrame(medFrame);
  }
  // Glauka at the card (#perch, the pet section): the level while she listens — the glow behind her and the line's nine bars (transform and opacity only); at rest and with reduced motion
  // the stylesheet's still values
  function perchLevel() {
    var on = !!PERCH.wave && !PET_REDUCED;
    if (on) { if (!PERCH.raf) PERCH.raf = requestAnimationFrame(perchFrame); return; }
    cancelAnimationFrame(PERCH.raf); PERCH.raf = 0; PERCH.lv = 0;
    var gl = PERCH.el && PERCH.el.querySelector(".gl");
    if (gl) gl.style.opacity = gl.style.transform = "";
  }
  function perchFrame(ts) {
    PERCH.raf = 0;
    var slot = PERCH.wave;
    if (!slot || !slot.isConnected) return;
    var t = ts / 1000, target = Math.max(0, Math.min(1, .2 + .55 * Math.abs(Math.sin(t * 2.2) * Math.sin(t * 5.3 + 2 * Math.sin(t * .8))) + (Math.random() - .5) * .14));
    PERCH.lv += (target - PERCH.lv) * (target > PERCH.lv ? .45 : .12);
    var lv = PERCH.lv, gl = PERCH.slot === slot ? PERCH.el.querySelector(".gl") : null, bars = slot.querySelectorAll(".wv b");
    if (gl) { gl.style.opacity = (.35 + lv * .65).toFixed(3); gl.style.transform = "scale(" + (.85 + lv * .35).toFixed(3) + ")"; }
    for (var i = 0; i < bars.length; i++) bars[i].style.transform = "scaleY(" + Math.max(.15, Math.min(1, lv * (.55 + .45 * Math.sin(t * 7 + i * 1.3)) + .12)).toFixed(3) + ")";
    PERCH.raf = requestAnimationFrame(perchFrame);
  }
  // the tip over the medallion ("Hold to talk"): once on the first run, then at most once a day, only on an awake board without a card
  function medTip(on) {
    var el = $("med-tip");
    if (!on) { clearTimeout(medHintT); medHintT = 0; el.classList.remove("on"); return; }
    $("med-tipt").textContent = tr(medTapMode() ? "med.hint.tap" : "med.hint");
    el.classList.add("on");
    clearTimeout(medHintT); medHintT = setTimeout(function () { medHintT = 0; el.classList.remove("on"); }, 4500);
  }
  function medHint() {
    // never during the demo: it is recorded, and the tip would sit on the demo's toasts
    if (!data || ambient || askCur || rec || dtake || medHintT || convShown() || stage.classList.contains("demo") || Date.now() - medHintAt < 86400000) return;
    medHintAt = Date.now(); lsSet(MED_HINT_KEY, String(medHintAt));
    medTip(true);
  }
  function voiceRid() { var s = ""; while (s.length < 16) s += Math.random().toString(36).slice(2); return s.slice(0, 16); }
  function voiceLang() { return LANG === "en" ? "en-US" : "pl-PL"; }
  // the recogniser's hint words (D1-06: project labels, the owner's name, recent task titles — the task launcher brings them, WP1-F3):
  // at most 100, each one line of at most 64 characters, no repeats
  function voiceContext(list) {
    var out = [], seen = Object.create(null);
    (Array.isArray(list) ? list : []).forEach(function (s) {
      if (typeof s !== "string" || out.length >= 100) return;
      s = s.replace(/\s+/g, " ").trim().slice(0, 64).trim();
      if (s && !seen[s]) { seen[s] = 1; out.push(s); }
    });
    return out;
  }
  // the one way to the app: the "ekranik" handler (spec D3 §3.5); without it (a browser) false, never an exception
  function moPost(m) { try { window.webkit.messageHandlers.ekranik.postMessage(m); return true; } catch (err) { return false; } }
  // a transcript lands where the owner spoke it: a take from the decision card answers that card only (askRid), a master-tab take follows the
  // interface as it is now (the pet, or the chat field) — nothing is sent by itself
  function voiceText(which, askRid, text) {
    if (which === "ask") { askTranscript(text, askRid); return; }
    if (which === "task") { spawnText(text); return; }   // the start card (NOC-B): the app's "task" take
    if (petActive()) { petAsk(text); return; }
    var inp = $("m-in");
    // the module has no field to read it back in and no Send: the take goes to the supervisor as it is, like the pet's — it
    // only asks for a plan, and a plan still waits for its own Send
    if (SURFACE !== "window") {
      if (mbusy) { toast("Still on the last message — say it again in a moment"); return; }
      if (!plannerOk()) { toast(plannerDown()); return; }
      inp.value = String(text || "").slice(0, inp.maxLength); say(); return;
    }
    inp.value = [inp.value, text].filter(Boolean).join(" ").slice(0, inp.maxLength);
    renderChat(false);
    // no focus under an open decision card (the Mac keyboard would type into the hidden chat field); never scroll a clipped ancestor
    if (!askCur) { try { inp.focus({ preventScroll: true }); } catch (err) {} }
  }
  // auto (GLAUKA-ROZMOWA §7.3): the follow-up take after Glauka spoke — started without a gesture, ended by the app on silence, a quiet end
  function recStartNative(auto) {
    if (vpend) return;   // the app records one take at a time and is still recognising the last one (its mic shows busy)
    if (!auto) convHush();   // R4: a take silences her (the app does it too)
    var me = rec = { native: true, rid: voiceRid(), which: micFor, startedAt: Date.now(), ask: micFor === "ask" && askCur ? askCur.rid : null, timer: 0, tick: 0, auto: !!auto };
    if (auto) {
      // in the conversation's language; a host that refuses it (an old app, the loop's guard) ends it quietly
      var al = CONV.ex.length && CONV.ex[CONV.ex.length - 1].lang === "en" ? "en-US" : "pl-PL";
      if (!moPost({ voice: "start", rid: me.rid, which: me.which, lang: al, context: voiceContext([]), auto: true })) { rec = null; return; }
    } else if (!moPost({ voice: "start", rid: me.rid, which: me.which, lang: voiceLang(), context: voiceContext([]) })) { rec = null; note(tr("voice.err.engine-failed")); return; }
    var capOf = function () { return me.auto ? "" : "Listening… " + fmtSec(Date.now() - me.startedAt); };
    micUI("rec", capOf());
    me.tick = setInterval(function () { if (rec === me) micUI("rec", capOf()); }, 250);
    // the app stops at its own limit (voiceInfo.maxMs) and answers; this only closes a take the app never closed
    me.timer = setTimeout(function () { if (rec === me) recStop(); }, MO_CAPS.voiceInfo.maxMs + 3000);
  }
  // "stop" sent, or the app says it is finishing (its own limit): the take leaves rec and waits for its text
  function voicePending(me) {
    clearTimeout(me.timer); clearInterval(me.tick);
    if (rec === me) rec = null;
    if (vpend === me) return;
    vpend = me; transcribing++;
    micUI("busy", "Transcribing…");
    me.timer = setTimeout(function () { if (vpend === me) { voiceCancel(me); note(tr("voice.err.engine-failed")); } }, VOICE_FINISH_MS);
  }
  function voiceEnd(me) {
    clearTimeout(me.timer); clearInterval(me.tick);
    if (rec === me) rec = null;
    if (vpend === me) { vpend = null; transcribing = Math.max(0, transcribing - 1); }
  }
  // a take thrown away (tab switch, the card closed, no answer from the app): the app drops it without a result
  function voiceCancel(me) { moPost({ voice: "cancel", rid: me.rid }); voiceEnd(me); micIdle(); }
  // host → page (spec D1 §7.7): only this page's take counts; anything else (another rid, a malformed event) is ignored, never thrown
  window.__moVoice = function (e) {
    try {
      if (!moHost() || !e || typeof e !== "object" || typeof e.rid !== "string") return;
      // K0-29c: the module was unplugged mid-take — the app tells the Mac window with the module's rid (one take per app, so never this page's own)
      if (e.state === "error" && e.error === "disconnected" && !(rec && rec.rid === e.rid) && !(vpend && vpend.rid === e.rid)) { note(tr("voice.err.disconnected")); return; }
      var me = rec && rec.native && rec.rid === e.rid ? rec : vpend && vpend.rid === e.rid ? vpend : null;
      if (!me) return;   // not this page's take: cancelled, finished, from before a reload, or another view's
      if (e.state === "busy") { if (me === rec) voicePending(me); return; }
      // the words so far (an Apple engine; whisper has none): the conversation shows them live (GLAUKA-ROZMOWA §8)
      if (e.state === "partial") { if (me.which === "pet" && convOn() && typeof e.text === "string") { CONV.words = e.text.replace(/\s+/g, " ").trim().slice(-240); CONV.heard = Date.now(); renderConv(); } return; }
      if (e.state === "text") {
        var text = typeof e.text === "string" ? e.text.trim() : "";
        voiceEnd(me); micIdle();
        if (text) voiceText(me.which, me.ask, text); else if (!me.auto) note(tr("voice.err.nothing-heard"));
        // the app's own limit cut the take: the text is in, the owner learns why it ends there (a toast — note() would replace the pet's plan bubble)
        if (text && e.error === "too-long") toast(voiceErr("too-long"));
        return;
      }
      if (e.state === "error" || e.state === "idle") {
        voiceEnd(me); micIdle();
        // the follow-up take ends quietly: nothing heard, the loop's guard, a refusal — the answer stays on the screen
        if (e.state === "error" && !me.auto && !Object.prototype.hasOwnProperty.call(VOICE_SILENT, e.error)) { note(voiceErr(e.error)); medErr(me.which); }
      }
      // "rec" (the app is recording) and "partial" (the words so far: only the task launcher shows them, WP1-F3) change nothing here
    } catch (err) {}
  };
  window.__moCaps = function (e) {
    try {
      if (!moHost() || !e || typeof e !== "object") return;
      MO_CAPS = capsRead(e, MO_CAPS);
      micDim();
    } catch (err) {}
  };
  function recStart() {
    if (rec) return;
    if (!voiceOk()) { note(voiceWhy()); return; }
    if (moHost()) { recStartNative(); return; }   // under the app the page never opens a microphone of its own (K0-22a)
    if (!navigator.mediaDevices || typeof MediaRecorder !== "function") { note("No microphone in this browser"); return; }
    var me = rec = { recorder: null, stream: null, timer: 0, tick: 0, at: 0, stopWanted: false, discard: false, which: micFor, rid: micFor === "ask" && askCur ? askCur.rid : null };
    micUI("rec", "Listening… 0:00");
    navigator.mediaDevices.getUserMedia({ audio: true }).then(function (stream) {
      if (rec !== me) { stream.getTracks().forEach(function (tr) { tr.stop(); }); return; }
      var mime = ["audio/webm;codecs=opus", "audio/mp4", "audio/ogg;codecs=opus"].filter(function (x) { return MediaRecorder.isTypeSupported(x); })[0];
      me.stream = stream;   // before the recorder exists, so a failing constructor or start() still releases the microphone below
      if (me.which !== "ask") medMeter(stream);   // the medallion's rings follow this take's level
      var r = new MediaRecorder(stream, mime ? { mimeType: mime } : undefined), chunks = [];
      me.recorder = r; me.at = Date.now();
      me.timer = setTimeout(recStop, 29000);
      me.tick = setInterval(function () { if (rec === me) micUI("rec", "Listening… " + fmtSec(Date.now() - me.at)); }, 250);
      r.ondataavailable = function (ev) { if (ev.data && ev.data.size) chunks.push(ev.data); };
      r.onstop = function () {
        clearTimeout(me.timer); clearInterval(me.tick); stream.getTracks().forEach(function (tr) { tr.stop(); });
        if (rec === me) rec = null;
        var blob = new Blob(chunks, { type: r.mimeType || mime || "audio/webm" });
        if (me.discard) { micIdle(); return; }   // the tab changed mid-take: nothing is transcribed
        if (!blob.size) { micIdle(); note("Nothing was recorded"); return; }
        micUI("busy", "Transcribing…");
        var rd = new FileReader();
        rd.onload = function () {
          var s = String(rd.result || ""), c = s.indexOf(",");
          if (c < 0) { micIdle(); note("Could not read the recording"); return; }
          // while the Mac transcribes, a waiting decision card holds back (askPump): the text lands where the owner spoke it, not under a fresh card
          transcribing++;
          postJ("/api/commander/transcribe", { audio: s.slice(c + 1), mimeType: blob.type.split(";")[0] }, function (st, j) {
            transcribing = Math.max(0, transcribing - 1);
            if (!rec) micIdle(); else { micEl.classList.remove("busy"); pillEl.classList.remove("busy"); if (askMic.state === "busy") askMicUI("", ""); }
            if (st === 200 && j && typeof j.text === "string" && j.text.trim()) voiceText(me.which, me.rid, j.text.trim());
            else { note(st < 0 ? "Obsidian is not reachable" : "Speech was not recognised"); medErr(me.which); }
          }, 120000);
        };
        rd.onerror = function () { micIdle(); note("Could not read the recording"); };
        rd.readAsDataURL(blob);
      };
      r.start();
      if (me.stopWanted) recStop();
    }).catch(function () {
      // permission refused, or the recorder failed after the microphone opened: stop the ticker and release the tracks either way
      clearTimeout(me.timer); clearInterval(me.tick);
      if (me.stream) try { me.stream.getTracks().forEach(function (tr) { tr.stop(); }); } catch (e2) {}
      if (rec === me) { rec = null; micIdle(); }
      note("Microphone is not available");
    });
  }
  function recStop() {
    var me = rec;
    if (!me) return;
    if (me.native) { moPost({ voice: "stop", rid: me.rid }); voicePending(me); return; }
    if (!me.recorder) { me.stopWanted = true; return; }
    try { me.recorder.stop(); }
    catch (err) { clearTimeout(me.timer); clearInterval(me.tick); try { me.stream.getTracks().forEach(function (tr) { tr.stop(); }); } catch (e2) {} if (rec === me) rec = null; micIdle(); }
  }
  // stop and throw the take away (tab switch, interface change)
  function recDiscard() { if (!rec) return; if (rec.native) { voiceCancel(rec); return; } rec.discard = true; recStop(); }
  // which = the surface the mic belongs to ("chat" | "pet" | "ask"); a take that another surface opened is left alone
  function micDownOn(el, e, which) {
    lastTouch = Date.now();
    e.preventDefault();
    try { el.setPointerCapture(e.pointerId); } catch (err) {}
    press(el);
    if (!voiceOk()) { micDown = null; note(voiceWhy()); return; }
    if (which === "pet" && !rec && (mbusy || !plannerOk())) { micDown = null; if (!mbusy) petErr(plannerDown()); return; }
    if (rec && micFor !== which) return;
    micFor = which;
    micDown = { at: Date.now(), was: !!rec };
    if (!rec) recStart();
  }
  function bindMic(el, which) {
    el.addEventListener("pointerdown", function (e) { micDownOn(el, e, which); });
    el.addEventListener("pointerup", micUp);
    el.addEventListener("pointercancel", micUp);
  }
  function micUp() {
    var d = micDown;
    micDown = null;
    if (!d) return;
    if (d.was || Date.now() - d.at >= 300) recStop();   // a tap while latched stops; a hold stops on release; a short tap stays latched
  }
  bindMic(micEl, "chat"); bindMic(pmicEl, "pet");
  /* the medallion (#med), from anywhere: a tap opens the Master tab (the pet or the supervisor); a hold talks to it at once. On the press
     the board goes to Master (the saver wakes into it) — the transcript follows the master tab's interface (voiceText), and a tab switch after
     the start would discard the take. Hold (the default): after MED_HOLD ms of the press the take starts (the host's __mo.voice / __moVoice, or
     the page's own recorder → whisper without the host, or the demo's sample take), the release stops and sends it, a slide far off the
     medallion or pointercancel throws it away; a press while a take runs (latched by the hardware button) ends it. Tap (Settings › Master tab
     › Talk): the chat mic's latch — a short tap starts and the next one stops, a hold talks until release. Without voice a hold says why */
  // "task" = the start card's first message (NOC-B; the app knows task | chat | pet | ask)
  function medWhich() { return spawnCur ? "task" : petActive() ? "pet" : "chat"; }
  // Glauka's owl (GLAUKA-ROZMOWA §8, the owner's "a click starts, the next one ends"): a tap on the medallion talks with her from the dial,
  // the Master tab and after the cross too, not only inside an open conversation (the press still opens Master); the saver only wakes, the
  // start card keeps the Hold setting
  function medTapMode() { return medMode === "tap" || (!spawnCur && convOn()); }
  function medTakeStart(which) {
    if (which === "pet" && (mbusy || !plannerOk())) { if (!mbusy) petErr(plannerDown()); return false; }
    writeClose();
    if (demoScript()) { demoTakeStart(which); return true; }
    micFor = which;
    recStart();
    return !!rec;
  }
  function medTakeStop() { if (dtake) demoTakeStop(); else recStop(); }
  function medDown(e) {
    lastTouch = Date.now();
    if (askCur || (e.button != null && e.button > 0)) return;   // hidden under the card; the card's own mic answers it
    e.preventDefault();
    try { medEl.setPointerCapture(e.pointerId); } catch (err) {}
    press(medEl); medTip(false);
    if (rec && micFor === "ask") return;
    // Glauka's conversation (GLAUKA-ROZMOWA §8): the medallion is the mic under the thumb — a tap starts and the next tap stops, a hold talks
    // until release (the Tap mode's latch); a tap while she speaks silences her and records; a tap in the follow-up window takes it over
    var convTap = medMode !== "tap" && !spawnCur && !ambient && convOn();
    medTapDown = medMode === "tap" || convTap;
    if (convTap && rec && rec.native && rec.auto) voiceCancel(rec);
    // the start card stays where it is: the medallion records its first message (NOC-B)
    if (!spawnCur) { if (ambient) wake("master"); else if (tab !== "master") setTab("master"); }
    var live = voiceOk() || demoScript();
    if (medTapDown) {
      if (!live) { toast(voiceWhy()); return; }
      if (demoScript()) { if (dtake) { if (dtake.which !== "ask") demoTakeStop(); } else if (!rec && !vpend) medTakeStart(medWhich()); return; }
      if (!rec) writeClose();
      micDownOn(medEl, e, medWhich());
      return;
    }
    if (rec || dtake) { medTakeStop(); return; }   // a latched take (the hardware button): this press ends it
    if (vpend) return;   // the last take is still being recognised
    var p = toStage(e);
    medG = { id: e.pointerId, x: p.x, y: p.y, armed: false, live: live, t: setTimeout(medArm, MED_HOLD) };
    if (live) medEl.classList.add("charge");
  }
  function medArm() {
    var g = medG;
    if (!g) return;
    medEl.classList.remove("charge");
    g.armed = true;
    if (!g.live) { medG = null; toast(voiceWhy()); medErr(""); return; }
    if (!medTakeStart(medWhich())) medG = null;
  }
  var medTapDown = false;   // this press follows the Tap mode's latch (the setting, or the conversation)
  function medUp(e) {
    if (medTapDown) { micUp(); return; }
    var g = medG;
    if (!g || e.pointerId !== g.id) return;
    medG = null; clearTimeout(g.t); medEl.classList.remove("charge");
    if (g.armed) medTakeStop();
  }
  function medAbort() {
    var g = medG;
    if (medTapDown) { micUp(); return; }
    if (!g) return;
    medG = null; clearTimeout(g.t); medEl.classList.remove("charge");
    if (g.armed) { if (dtake) demoTakeEnd(); else recDiscard(); }
  }
  medEl.addEventListener("pointerdown", medDown);
  medEl.addEventListener("pointermove", function (e) {
    var g = medG;
    if (!g || e.pointerId !== g.id) return;
    var p = toStage(e), dx = p.x - g.x, dy = p.y - g.y;
    if (dx * dx + dy * dy > MED_SLIDE * MED_SLIDE) medAbort();
  });
  medEl.addEventListener("pointerup", medUp);
  medEl.addEventListener("pointercancel", medAbort);
  setInterval(medHint, 1500);
  // the decision card's mic is re-rendered with the card, so its events are delegated
  akBody.addEventListener("pointerdown", function (e) { var el = e.target.closest ? e.target.closest(".amic") : null; if (el) micDownOn(el, e, "ask"); });
  akBody.addEventListener("pointerup", micUp);
  akBody.addEventListener("pointercancel", micUp);

  /* ---------- look & companion (CONTRACT R6): theme dark|light, a free accent colour, tone (dark only), watermark, list, companion, pet — persisted by the server; localStorage only avoids a flash on load ---------- */
  var PRESETS = [["copper", "#eb670f"], ["amber", "#f2a93b"], ["ivory", "#f3ebe3"], ["mint", "#3ddc97"], ["sky", "#5ab4ff"], ["rose", "#ff6b8a"]], PRESET_HEX = {};
  PRESETS.forEach(function (p) { PRESET_HEX[p[0]] = p[1]; });
  // the live palette (rgb arrays) the canvas engines recolour from: the UI palette of the chosen theme (cream = the ink on light), light flag
  var PALETTE = window.BoardPalette = { cu: [235, 103, 15], cu2: [255, 157, 107], cream: [255, 232, 217], light: false };
  var TONES = {
    warm: { bg: "#141312", stage: "#1b1a18", line: "#2a2825", press: "#2f2c28", here: "#211f1c", sheet: "#201e1b", card: "#262422", card2: "#221f1b" },
    black: { bg: "#000000", stage: "#0a0a0a", line: "#1f1e1d", press: "#232220", here: "#111110", sheet: "#161514", card: "#1a1918", card2: "#141413" },
    graphite: { bg: "#101214", stage: "#17191c", line: "#272b30", press: "#2b3035", here: "#1b1e22", sheet: "#1d2024", card: "#22262b", card2: "#1d2024" }
  };
  var TONE_NAMES = { warm: "Warm black", black: "True black", graphite: "Graphite" };
  // light = a light look on the same dock: cream page, white cards, ink text
  var LIGHT = { bg: "#f1ece0", stage: "#faf7f2", line: "#e5dfd0", press: "#efe9dc", here: "#f4efe4", sheet: "#fffdf9", card: "#ffffff", card2: "#ffffff" };
  var LIST_DEF = { sort: "recent", layout: "scroll", showClosed: true, showTerminals: true };
  // the ambient clock faces (Settings › Appearance › Clock; drawn by ClockFace further down), the stored value is the key
  var CLOCK_KEYS = ["minimal", "flip", "blocks", "particles", "braun", "word"];
  var cfg = { theme: "dark", accent: "#eb670f", tone: "warm", watermark: true, companion: "supervisor", pet: null, laneWindow: "3h", clock: "minimal", list: Object.assign({}, LIST_DEF) }, cfgSetAt = 0, cfgSig = "";
  var RTRANS = false;
  try { RTRANS = !!(window.matchMedia && matchMedia("(prefers-reduced-transparency: reduce)").matches); } catch (errRT) {}
  function hexOk(s) { return typeof s === "string" && /^#[0-9a-fA-F]{6}$/.test(s); }
  function cfgValid(s) {
    var o = {};
    if (!s || typeof s !== "object") return o;
    if (PRESET_HEX[s.theme]) { o.theme = "dark"; o.accent = PRESET_HEX[s.theme]; }   // an old preset name = dark + that preset's colour
    else if (s.theme === "dark" || s.theme === "light") o.theme = s.theme;
    if (hexOk(s.accent)) o.accent = s.accent.toLowerCase();
    if (TONES[s.tone]) o.tone = s.tone;
    if (typeof s.watermark === "boolean") o.watermark = s.watermark;
    if (s.companion === "supervisor" || s.companion === "pet") o.companion = s.companion;
    if (s.pet === null || (typeof s.pet === "string" && /^[a-z0-9][a-z0-9_-]{0,40}$/.test(s.pet))) o.pet = s.pet;
    if (s.laneWindow === "3h" || s.laneWindow === "today") o.laneWindow = s.laneWindow;
    if (typeof s.clock === "string" && CLOCK_KEYS.indexOf(s.clock) >= 0) o.clock = s.clock;
    if (s.list && typeof s.list === "object") {
      var l = {}, q = s.list;
      if (q.sort === "recent" || q.sort === "state" || q.sort === "project") l.sort = q.sort;
      if (q.layout === "scroll" || q.layout === "pages") l.layout = q.layout;
      if (typeof q.showClosed === "boolean") l.showClosed = q.showClosed;
      if (typeof q.showTerminals === "boolean") l.showTerminals = q.showTerminals;
      for (var lk in l) { o.list = l; break; }
    }
    return o;
  }
  function mergeCfg(o) { for (var k in o) { if (k === "list") cfg.list = Object.assign({}, cfg.list, o.list); else cfg[k] = o[k]; } }
  try { mergeCfg(cfgValid(JSON.parse(localStorage.getItem("mc-dock-cfg") || "null"))); } catch (err5) {}
  function rgbMix(a, b, f) { return [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f].map(Math.round); }
  function hex2rgb(h) { return [parseInt(h.substr(1, 2), 16), parseInt(h.substr(3, 2), 16), parseInt(h.substr(5, 2), 16)]; }
  function rgb2hex(a) { return "#" + a.map(function (v) { v = Math.max(0, Math.min(255, Math.round(v))); return (v < 16 ? "0" : "") + v.toString(16); }).join(""); }
  function hsl2rgb(h, s, l) {
    h = ((h % 360) + 360) % 360 / 360;
    function f(p, q, tt) { if (tt < 0) tt += 1; if (tt > 1) tt -= 1; if (tt < 1 / 6) return p + (q - p) * 6 * tt; if (tt < 1 / 2) return q; if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6; return p; }
    var q = l < .5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
    return [f(p, q, h + 1 / 3), f(p, q, h), f(p, q, h - 1 / 3)].map(function (v) { return Math.round(v * 255); });
  }
  function rgb2hue(c) {
    var r = c[0] / 255, g = c[1] / 255, b = c[2] / 255, mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn, h = 0;
    if (d > 0) { if (mx === r) h = ((g - b) / d) % 6; else if (mx === g) h = (b - r) / d + 2; else h = (r - g) / d + 4; h *= 60; if (h < 0) h += 360; }
    return h;
  }
  function relLum(c) { var v = c.map(function (x) { x /= 255; return x <= .03928 ? x / 12.92 : Math.pow((x + .055) / 1.055, 2.4); }); return .2126 * v[0] + .7152 * v[1] + .0722 * v[2]; }
  function contrast(a, b) { var x = relLum(a), y = relLum(b); return (Math.max(x, y) + .05) / (Math.min(x, y) + .05); }
  var INK = [33, 30, 23], CREAM_PAGE = [250, 247, 242];
  // dark: cu = the accent, cu2 = a lighter tint, cream = a warm white tinted by the accent. light: cu2 = the accent darkened until it reads on the cream page, cream = the ink
  function palette(accent, light) {
    var cu = hex2rgb(accent);
    if (!light) return { cu: cu, cu2: rgbMix(cu, [255, 255, 255], .38), cream: rgbMix([255, 255, 255], cu, .16) };
    var t2 = cu, i;
    for (i = 0; i < 12 && contrast(t2, CREAM_PAGE) < 4.5; i++) t2 = rgbMix(t2, [0, 0, 0], .1);
    return { cu: cu, cu2: t2, cream: INK.slice() };
  }
  function applyCfg() {
    var light = cfg.theme === "light", sig = cfg.theme + "|" + cfg.accent + "|" + cfg.tone;
    $("wm").classList.toggle("off", !cfg.watermark);
    ClockFace.setStyle(cfg.clock);
    if (sig === cfgSig) return;
    cfgSig = sig;
    var pd = palette(cfg.accent, false), pl = palette(cfg.accent, true), th = light ? pl : pd, tn = light ? LIGHT : (TONES[cfg.tone] || TONES.warm);
    var root = document.documentElement, s = root.style;
    function set(k, v) { s.setProperty("--" + k, v); }
    root.setAttribute("data-theme", light ? "light" : "dark");
    set("cu", "rgb(" + th.cu.join(",") + ")"); set("cu2", "rgb(" + th.cu2.join(",") + ")"); set("cream", "rgb(" + th.cream.join(",") + ")");
    set("cu-rgb", th.cu.join(",")); set("cu2-rgb", th.cu2.join(",")); set("cream-rgb", th.cream.join(","));
    set("spin", "rgb(" + rgbMix(th.cu, th.cu2, .45).join(",") + ")");
    set("cu3", light ? "rgb(" + th.cu2.join(",") + ")" : "rgb(" + rgbMix(th.cu2, [185, 177, 168], .35).join(",") + ")");
    set("wk", "rgb(" + (light ? th.cu2 : rgbMix(th.cu, th.cu2, .5).map(function (v) { return Math.round(v); })).join(",") + ")");
    ["bg", "stage", "line", "press", "here", "sheet", "card", "card2"].forEach(function (k) { set(k, tn[k]); });
    set("ambbg", light ? TONES.warm.bg : tn.bg);
    set("ambcream", "rgb(" + pd.cream.join(",") + ")");   // the ambient clock and watermark: the dark palette's cream, as the engines paint it
    // the accent as a FILL (buttons, toggles, selected segments): on light a pale accent (ivory) would vanish on white, so the fill is the darkened cu2 there
    var fill = light && contrast(th.cu, [255, 255, 255]) < 1.6 ? th.cu2 : th.cu;
    set("accf", "rgb(" + fill.join(",") + ")");
    // the on-screen row: an accent tint over the glass (the watermark stays visible), not an opaque card
    set("here", "rgba(" + th.cu.join(",") + (light ? ",.07)" : ",.08)"));
    // text on the accent fill: white or ink, whichever reads better
    var whiteOn = contrast(fill, [255, 255, 255]) >= contrast(fill, INK);
    set("onacc", whiteOn ? "#ffffff" : "#211e17");
    set("micfg", contrast(fill, [255, 241, 230]) >= 2.2 ? "#fff1e6" : "#211e17");   // the mic glyph: warm cream on a deep accent (copper, rose), ink on a pale one (amber, mint, sky, ivory)
    if (light) {
      set("tx", "#211e17"); set("tx2", "#4a4538"); set("dim", "#6f6854"); set("faint", "#a69f8a"); set("idle", "#6f6854");
      set("amber", "#996608"); set("green", "#2a7a3c"); set("red", "#c8372b");
      set("glass", "rgba(255,255,255,.55)"); set("glassbd", "rgba(0,0,0,.08)"); set("glassin", "inset 0 1px 0 rgba(255,255,255,.9)"); set("sheetg", "rgba(255,253,249,.84)");
      set("glassfill", "#fffdf9"); set("btn", "rgba(255,255,255,.75)"); set("btnbd", "rgba(0,0,0,.12)"); set("code", "#efe9dc");
      set("cname", "#5a5442"); set("cdot", "#2b2820"); set("cdotbd", "rgba(0,0,0,.28)"); set("archbg", "#e9e3d4"); set("toast", "#ffffff"); set("clockbg", "rgba(250,247,242,.8)"); set("hi", "#211e17");
      set("tneed", "#8a5d08"); set("tstuck", "#b8362b"); set("tdone", "#2f7d43"); set("twarn", "#8a5d08"); set("tok", "#2a7a3c"); set("ph", "#9b947f"); set("swoff", "#d6cfbc"); set("rowsep", "rgba(0,0,0,.08)");
    } else {
      set("tx", "#f2ece5"); set("tx2", "#b9b1a8"); set("dim", "#948e86"); set("faint", "#46423d"); set("idle", "#8b857e");
      set("amber", "#f3bb52"); set("green", "#78c985"); set("red", "#f26b5e");
      set("glass", "rgba(255,255,255,.06)"); set("glassbd", "rgba(255,255,255,.14)"); set("glassin", "inset 0 1px 0 rgba(255,255,255,.22)"); set("sheetg", "rgba(" + hex2rgb(tn.sheet).join(",") + ",.8)");
      set("glassfill", tn.sheet); set("btn", "rgba(255,255,255,.08)"); set("btnbd", "rgba(255,255,255,.14)"); set("code", "#1b1917");
      set("cname", "#9d968d"); set("cdot", "#2a2724"); set("cdotbd", "rgba(255,255,255,.32)"); set("archbg", "#151413"); set("toast", "#2c2926"); set("clockbg", "rgba(" + hex2rgb(tn.stage).join(",") + ",.78)"); set("hi", "#fff6ec");
      set("tneed", "#c99b48"); set("tstuck", "#c46b60"); set("tdone", "#6aa475"); set("twarn", "#e9c070"); set("tok", "#8fd29a"); set("ph", "#6d665e"); set("swoff", "#3b3632"); set("rowsep", "rgba(255,255,255,.09)");
    }
    if (RTRANS) { set("glass", tn.card); set("blur", "none"); set("glassin", "none"); set("sheetg", tn.sheet); }
    else set("blur", "blur(24px) saturate(1.3)");
    Anim.theme(pd, th, light);
    ClockFace.theme(pd.cream, pd.cu, hex2rgb(light ? TONES.warm.bg : tn.bg));
  }
  function setCfg(patch) {
    var body = cfgValid(patch);
    mergeCfg(body);
    cfgSetAt = Date.now();
    lsSet("mc-dock-cfg", JSON.stringify(cfg));
    applyCfg(); companionChanged();
    post("/api/settings", body);
  }
  // the server's persisted values win unless something was changed here in the last 10 s
  function adoptCfg(s) {
    if (!s || Date.now() - cfgSetAt < 10000) return;
    var v = cfgValid(s), ch = false, k, lk;
    for (k in v) {
      if (k === "list") { for (lk in v.list) if (cfg.list[lk] !== v.list[lk]) { cfg.list[lk] = v.list[lk]; ch = true; } }
      else if (cfg[k] !== v[k]) { cfg[k] = v[k]; ch = true; }
    }
    if (!ch) return;
    lsSet("mc-dock-cfg", JSON.stringify(cfg));
    applyCfg(); companionChanged();
    if (tab === "settings" && !hueDrag) renderSettings();
  }

  /* pets: ~/.codex/pets via GET /api/pets; the sprite sheet is the whole interface (8 columns, cell 192x208: atlas v2 has 11 rows,
     v1 — Petdex pets — 9; rows 0-8 mean the same in both, so the row count follows from the sheet's height) */
  var pets = null, petsAt = 0, petsBusy = false;
  function loadPets(cb) {
    if (petsBusy) return;
    if (pets && Date.now() - petsAt < 30000) { if (cb) cb(); return; }
    petsBusy = true;
    fetch("/api/pets", { cache: "no-store" })
      .then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); })
      .then(function (j) { pets = Array.isArray(j.pets) ? j.pets.filter(function (p) { return p && typeof p.id === "string" && typeof p.sheet === "string" && p.sheet.indexOf("/assets/pet/") === 0; }) : []; petsAt = Date.now(); petsBusy = false; if (cb) cb(); })
      .catch(function () { petsBusy = false; if (!pets) pets = []; petsAt = Date.now() - 20000; if (cb) cb(); });
  }
  function petName(p) { return p && typeof p.displayName === "string" && p.displayName.trim() ? p.displayName.trim() : (p ? p.id : ""); }
  function petById(id) { if (!pets || !id) return null; for (var i = 0; i < pets.length; i++) if (pets[i].id === id) return pets[i]; return null; }
  function petActive() { return cfg.companion === "pet" && !!cfg.pet && !!petById(cfg.pet); }
  var PET_ROWS = {
    0: [280, 110, 110, 140, 140, 320], 1: [120, 120, 120, 120, 120, 120, 120, 120], 2: [120, 120, 120, 120, 120, 120, 120, 120],
    3: [140, 140, 140, 280], 4: [140, 140, 140, 140, 280], 5: [140, 140, 140, 140, 140, 140, 140, 240],
    6: [150, 150, 150, 150, 150, 260], 7: [120, 120, 120, 120, 120, 220], 8: [150, 150, 150, 150, 150, 280]
  };
  var PET_STATE = { 0: "Resting", 1: "Walking", 2: "Walking", 3: "Hello", 4: "Done", 5: "Stuck", 6: "Waiting for you", 7: "Working", 8: "Ready for review", 9: "Looking around", 10: "Looking around" };
  // rows the medallion may draw (heads only: idle, failed, running, review and the two gaze rows); never 1, 2, 3, 4 or 6 — their meaning is the body
  var MED_ROWS = [0, 5, 7, 8, 9, 10];
  var PET = { img: null, id: null, ok: false, row: -1, col: 0, timer: 0, once: null, prev: null, hold: null, rows: 9, crop: null, greet: false, ck: "" };
  var PET_W = 288, PET_H = 312;   // the owl's css box at rest (1.5x the cell); .talk shows the same backing store at 1x
  var petEl = $("pet"), petCv = $("pet-c"), pillEl = $("pill"), pwIn = $("pw-in"), bubEl = $("pet-bub"), biEl = $("pet-bi"), petCapEl = $("pet-cap");
  var PET_REDUCED = false, PET_RMQ = null;
  try { PET_RMQ = window.matchMedia ? matchMedia("(prefers-reduced-motion: reduce)") : null; PET_REDUCED = !!(PET_RMQ && PET_RMQ.matches); } catch (err8) {}
  // test hooks: ?petfast=1 makes the director's gaps (life, glances, the walk's quiet minute) ten times shorter, frame times stay;
  // ?demo=1&companion=pet&pet=<id> picks the pet before the demo clones cfg (nothing is stored)
  var PET_FAST = /[?&]petfast=1(&|$)/.test(location.search) ? 0.1 : 1;
  (function () {
    if (!DEMO_URL) return;
    var c = /[?&]companion=(pet|supervisor)(&|$)/.exec(location.search), p = /[?&]pet=([a-z0-9][a-z0-9_-]{0,40})(&|$)/.exec(location.search);   // the same id rule as cfgValid
    if (c) cfg.companion = c[1];
    if (p) cfg.pet = p[1];
  })();
  // device pixels per css px of the stage (the stage is scaled to the window): the canvases draw at this ratio, capped at 3
  function petDpr() { return Math.min(3, Math.max(1, (window.devicePixelRatio || 1) * (scale || 1))); }

  /* ---------- the pet's director (K0-66): two surfaces, two clocks, two choreographies ----------
     The big owl (#pet-c, the Master tab) plays whole-body rows; the medallion (#med-pet, the bottom bar) plays heads only, framed on the head of
     each cell, about 1.3x slower, and on the Master tab looks up at the big owl. Each surface has its own base state, a queue of reactions
     (priority: plan-error 3, done-verified and needs-new 2, the rest 1; a reaction never cuts a higher one), its own life schedule and its own
     random generator, so the two never fall into step. Life = discrete moves taken from the atlas (a blink, a look around, a stroll), never a
     breathing loop. petEvent(kind, o) is the one way in for the rest of the page. Reduced motion: frame 0 of the base row, nothing else.
     The medallion's gaze lives in the sky (MED_SKY: up, up-left, up-right — the module stands on the desk below the owner's eyes and the board
     is above it, so "up" is at you and at the work): it never glances down (directions 5-11 are the glowering rows 10,0-3 and 9,5-7) and never
     blinks with row 0 (its half-lids read as a look down); its micro-moves are head tilts within the sky, its turns go over the top (pfTurnSky),
     and a raised head is drawn lower in the circle (MED_LIFT), so the gaze has room above it. The big owl keeps the front and the sides */
  function petRng(seed) {
    var a = seed >>> 0;
    return function () { a = (a + 0x6D2B79F5) >>> 0; var t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  }
  function petSurf(seed) { return { rnd: petRng(seed), clip: null, q: [], base: "", bcol: 0, lifeAt: 0, lookAt: 0, walkAt: -1e12, calm: Date.now(), key: "", side: 0 }; }
  var PETD = { big: petSurf(Date.now() ^ 0x5bd1e995), med: petSurf((Date.now() * 7) ^ 0x27d4eb2f) };
  // the night follows the board clock (ClockFace.now: the system clock, or the ?clockAt= test hook, so screenshots and tries do not depend on the hour)
  function petNight() { var h = new Date(typeof ClockFace !== "undefined" && ClockFace ? ClockFace.now() : Date.now()).getHours(); return h >= 22 || h < 6; }
  function petRand(s, a, b) { return a + (b - a) * s.rnd(); }
  // a gap of the director: x0.1 with ?petfast=1, x1.6 at night (22:00-6:00: a sleepier owl)
  function petGap(s, a, b) { return petRand(s, a, b) * PET_FAST * (petNight() ? 1.6 : 1); }
  // frames {r, c, ms[, xf][, fx]}: a row as the atlas times it (mul slows it), a gaze direction d (0 up, 4 right, 8 down, 12 left; rows 9-10),
  // a head turn d0 → d1 one atlas step per frame (never across "up", so the head turns over the front), and the row-0 blink (0 → 2 → 3 → 4)
  function pfRow(r, mul) { var d = PET_ROWS[r] || PET_ROWS[0], out = []; for (var i = 0; i < d.length; i++) out.push({ r: r, c: i, ms: Math.round(d[i] * (mul || 1)) }); return out; }
  function pfDir(d, ms) { d = ((d % 16) + 16) % 16; return PET.rows < 11 ? { r: 0, c: 0, ms: ms } : { r: 9 + (d >> 3), c: d & 7, ms: ms }; }
  function pfTurn(d0, d1, step, hold) {
    var out = [], sg = d1 > d0 ? 1 : -1;
    for (var d = d0 + sg; sg > 0 ? d < d1 : d > d1; d += sg) out.push(pfDir(d, step));
    out.push(pfDir(d1, hold));
    return out;
  }
  function pfBlink(mul) { mul = mul || 1; return [{ r: 0, c: 2, ms: Math.round(110 * mul) }, { r: 0, c: 3, ms: Math.round(110 * mul) }, { r: 0, c: 4, ms: Math.round(140 * mul) }]; }
  // the medallion's sky: up-left 14, 15, up 0, up-right 1, 2; a turn between two directions over the top (never over the front, unlike pfTurn),
  // a direction pushed out of the lower half (5-11) to the nearest side (4 or 12), and a tilt: up → aside in the sky → back up
  var MED_SKY = [14, 15, 0, 1, 2];
  function pfTurnSky(d0, d1, step, hold) {
    var a = d0 > 8 ? d0 - 16 : d0, b = d1 > 8 ? d1 - 16 : d1, out = [], sg = b > a ? 1 : -1;
    for (var d = a + sg; sg > 0 ? d < b : d > b; d += sg) out.push(pfDir(d, step));
    out.push(pfDir(b, hold));
    return out;
  }
  function medSky(d) { d = ((d % 16) + 16) % 16; return d >= 5 && d <= 11 ? (d < 8 ? 4 : 12) : d; }
  function pfTilt(side, mul) { mul = mul || 1; return PET.rows < 11 ? pfBlink(mul) : [pfDir(side, Math.round(260 * mul)), pfDir(0, Math.round(180 * mul))]; }   // a v1 sheet has no gaze rows: it blinks
  function petPick(s, list) { return list[Math.floor(s.rnd() * list.length) % list.length]; }
  // a look around: n directions over the front (start jumps, then turns), each held a while; turn = pfTurnSky turns over the top instead,
  // from = the direction it starts from (it turns from there rather than jumping)
  function pfLook(s, n, dirs, step, h0, h1, turn, from) {
    var out = [], prev = from == null ? -1 : from;
    for (var i = 0; i < n; i++) {
      var d = petPick(s, dirs);
      if (d === prev) d = dirs[(dirs.indexOf(d) + 1) % dirs.length];
      var hold = Math.round(petRand(s, h0, h1));
      out = out.concat(prev < 0 ? [pfDir(d, hold)] : (turn || pfTurn)(prev, d, step, hold));
      prev = d;
    }
    return out;
  }
  // the big owl's stroll: out by dx px (row 1 to the right, row 2 to the left) and back the other way; the canvas slides with the steps (transform only)
  function pfWalk(dx) {
    var out = [], i, ro = dx < 0 ? 2 : 1, rb = dx < 0 ? 1 : 2;
    if (petEl.classList.contains("talk") || petEl.classList.contains("write")) return [];
    for (i = 0; i < 8; i++) out.push({ r: ro, c: i, ms: 120, xf: "translateX(" + Math.round(dx * (i + 1) / 8) + "px)" });
    for (i = 0; i < 8; i++) out.push({ r: rb, c: i, ms: 120, xf: i === 7 ? "" : "translateX(" + Math.round(dx * (7 - i) / 8) + "px)" });
    return out;
  }
  // the jump of a finished job: squat (scaleY .94), take-off and the top (translateY -14), landing; each stage within 220 ms
  function pfJump(sparks) {
    var f = pfRow(4);
    f[0].xf = "scaleY(.94)"; f[1].xf = "translateY(-14px)"; f[2].xf = "translateY(-14px)"; f[3].xf = ""; f[4].xf = "";
    if (sparks) f[2].fx = "sparks";
    return f;
  }
  function petClip(kind, pri, frames, cap) { return frames && frames.length ? { kind: kind, pri: pri, frames: frames, cap: cap == null ? frames[0].r : cap, i: 0, at: Date.now() } : null; }
  // the direction from a point (client px) to a tap, with a dead zone (css px of the stage) inside which the pet keeps its front
  function petDirTo(rect, fy, o, dz) {
    if (!o || !isFinite(o.x) || !isFinite(o.y) || !rect.width) return -1;
    var cx = rect.left + rect.width / 2, cy = rect.top + rect.height * fy, dx = o.x - cx, dy = o.y - cy;
    if (Math.sqrt(dx * dx + dy * dy) < dz * (scale || 1)) return -1;   // client px = stage px x the stage's scale
    var a = Math.atan2(dx, -dy) * 180 / Math.PI;
    return Math.round(((a % 360) + 360) % 360 / 22.5) % 16;
  }
  function petBigReact(kind, o) {
    var f, d;
    switch (kind) {
      case "needs-new": return petClip(kind, 2, pfRow(3).concat(pfRow(6)), 3);
      case "done-verified": return petClip(kind, 2, pfJump(true), 4);
      case "plan-error": f = pfRow(5); f[0].fx = "bang"; return petClip(kind, 3, f, 5);
      case "plan-sent": return petClip(kind, 1, pfJump(false), 4);
      case "spawned": return petClip(kind, 1, pfRow(3).concat(pfWalk(petPick(PETD.big, [60, -60]))), 3);
      case "interrupted": return petClip(kind, 1, pfRow(6), 6);
      case "alarm-ack": case "wake": case "companion-changed": case "touch-owl": return petClip(kind, 1, pfRow(3), 3);
      case "touch-stage":
        d = petDirTo(petCv.getBoundingClientRect(), 0.5, o, 40);
        return petClip(kind, 1, [d < 0 ? { r: 0, c: 0, ms: 1200 } : pfDir(d, 1200)], d < 0 ? 0 : 9);
      case "net-down": return petClip(kind, 1, pfRow(5), 5);
    }
    return null;
  }
  function petMedReact(kind, o) {
    var f, d;
    switch (kind) {
      case "needs-new": f = [pfDir(0, 500)].concat(pfTilt(1, 1.3), pfTilt(15, 1.3)); f[0].fx = "halo"; return petClip(kind, 2, f);   // looks up, tilts both ways
      case "done-verified": f = pfRow(8, 1.3); f[0].fx = "ok"; return petClip(kind, 2, f);
      case "plan-error": f = pfRow(5, 1.3); f[0].fx = "bang"; return petClip(kind, 3, f);
      case "plan-sent": return petClip(kind, 1, pfRow(8));
      case "spawned": return petClip(kind, 1, pfTurnSky(0, 12, 90, 1000));   // towards the Agents tab, the head turning over the top
      case "net-down": return petClip(kind, 1, pfRow(5, 1.3));
      case "alarm-ack": case "wake": case "companion-changed": return petClip(kind, 1, [pfDir(0, 700)].concat(pfTilt(1, 1.3)));   // looks up at you
      case "interrupted": case "touch-owl": return petClip(kind, 1, pfTilt(15, 1.3));
      case "touch-stage":
        d = petDirTo(medCv.getBoundingClientRect(), 0.5, o, 40);
        return d < 0 ? null : petClip(kind, 1, [pfDir(medSky(d), 1200)]);
    }
    return null;
  }
  // the base: the mic outranks everything on the big owl (listening 6, working 7), then the board's state; life only at rest (0, 8) or working (7)
  function petBigBase() {
    if (PET.hold != null) return { key: "h" + PET.hold, loop: pfRow(PET.hold), row: PET.hold, hold: true };
    var c = counts(), r = c.stuck ? 5 : c.needs ? 6 : c.working ? 7 : c.done ? 8 : 0;
    return { key: "b" + r, loop: pfRow(r), row: r, life: r === 0 || r === 8 ? "rest" : r === 7 ? "work" : "" };
  }
  function petRowNow() { return petBigBase().row; }
  function petBigOn() { return tab === "master" && !document.hidden && !ambient && petActive() && PET.ok; }
  // the medallion's base: listening looks up at you (0), recognising and planning work faster (7 x0.8); with the big owl on screen it looks up at
  // her (0); else the board's state as a head — idle: looks up (0), working 7, waiting = glances up and aside (0, 1, 0, 15), review 8, stuck 5
  // (all ~1.3x slower)
  function petMedBase() {
    var c = counts();
    if (MEDM.state === "rec" || PET.hold === 6) return { key: "hear", loop: [pfDir(0, 600)] };
    if (MEDM.state === "busy" || PET.hold === 7) return { key: "busy", loop: pfRow(7, 0.8) };
    if (petBigOn()) return { key: "up", loop: [pfDir(0, 500)], life: "up" };
    if (c.stuck) return { key: "stuck", loop: pfRow(5, 1.3) };
    if (c.needs) return { key: "needs", loop: [pfDir(0, 600), pfDir(1, 600), pfDir(0, 600), pfDir(15, 600)], life: "needs" };
    if (c.working) return { key: "work", loop: pfRow(7, 1.3), life: "work" };
    if (c.done) return { key: "done", loop: pfRow(8, 1.3) };
    return { key: "idle", loop: [pfDir(0, 700)], life: "idle" };
  }
  function petBigLife(s, b, now) {
    if (now < s.lifeAt) return null;
    if (b.life === "work") {   // a glance aside, alternating sides, two frames
      s.lifeAt = now + petGap(s, 8000, 12000); s.side = s.side === 4 ? 12 : 4;
      return petClip("glance", 0, [pfDir(s.side === 4 ? 5 : 11, 160), pfDir(s.side, 320)], 7);
    }
    s.lifeAt = now + petGap(s, 6000, 14000);
    var x = s.rnd(), walk = b.row === 0 && now - s.calm >= 60000 * PET_FAST && now - s.walkAt >= 120000 * PET_FAST;
    if (walk && x < 0.6) { var w = pfWalk(90); if (w.length) { s.walkAt = now; return petClip("walk", 0, w, b.row); } }
    if (petNight() && x < 0.4) return petClip("doze", 0, [{ r: 0, c: 2, ms: Math.round(petRand(s, 1600, 2600)) }, { r: 0, c: 3, ms: 110 }, { r: 0, c: 4, ms: 140 }], b.row);
    if (x < 0.55 || PET.rows < 11) return petClip("blink", 0, pfBlink(1), b.row);
    return petClip("look", 0, pfLook(s, 3 + Math.floor(s.rnd() * 3), [3, 4, 5, 7, 8, 9, 11, 12, 13], 60, 300, 500), b.row);
  }
  // the medallion's life, all in the sky: a slow look around over the top (idle), a glance up and aside from the work row, a tilt otherwise
  function petMedLife(s, b, now) {
    if (b.life === "idle" && PET.rows >= 11 && now >= s.lookAt) {   // a slow look around now and then
      s.lookAt = now + petGap(s, 12000, 25000);
      var lk = pfLook(s, 2 + Math.floor(s.rnd() * 2), MED_SKY, 110, 700, 1000, pfTurnSky, 0), e = lk[lk.length - 1];
      return petClip("look", 0, lk.concat(pfTurnSky((e.r - 9) * 8 + e.c, 0, 110, 400)));   // and back to straight up, over the top
    }
    if (now < s.lifeAt) return null;
    s.side = s.side === 1 ? 15 : 1;
    if (b.life === "work") { s.lifeAt = now + petGap(s, 7000, 11000); return petClip("glance", 0, [pfDir(0, 200), pfDir(s.side, 420)]); }
    if (b.life === "up") { s.lifeAt = now + petGap(s, 4000, 9000); return petClip("tilt", 0, pfTilt(s.side, 1)); }
    s.lifeAt = now + petGap(s, 3000, 7000);
    return petClip("tilt", 0, pfTilt(s.side, 1.3));
  }
  // one step of a surface: the base (a new base resets life), then a reaction from the queue (stale ones, > 4 s, dropped), then life, else the loop
  function petdNext(s, b, life) {
    var now = Date.now(), f;
    if (b.key !== s.base) { s.base = b.key; s.bcol = 0; s.calm = now; s.lifeAt = now + petGap(s, 2500, 6000); if (!s.lookAt) s.lookAt = now + petGap(s, 6000, 12000); }
    if (b.hold) { s.clip = null; s.q.length = 0; }
    if (s.clip && s.clip.i >= s.clip.frames.length) s.clip = null;
    while (!s.clip && s.q.length) { var n = s.q.shift(); if (now - n.at < 4000) { s.clip = n; n.i = 0; s.calm = now; } }
    if (!s.clip && b.life) s.clip = life(s, b, now);
    if (s.clip) { f = s.clip.frames[s.clip.i++]; return f; }
    f = b.loop[s.bcol % b.loop.length]; s.bcol++;
    return f;
  }
  // a reaction for one surface: a higher priority replaces what plays (life always gives way), an equal or lower one waits (one of a kind, 3 at most)
  function petdPush(s, re, kick) {
    if (!re) return;
    var cur = s.clip && s.clip.i < s.clip.frames.length ? s.clip : null;
    if (!cur || cur.pri === 0 || re.pri > cur.pri) { s.clip = re; re.i = 0; s.calm = Date.now(); kick(); return; }
    for (var i = 0; i < s.q.length; i++) if (s.q[i].kind === re.kind) { s.q[i] = re; return; }
    s.q.push(re); s.q.sort(function (a, b) { return b.pri - a.pri; });
    if (s.q.length > 3) s.q.length = 3;
  }
  function petdReset() { [PETD.big, PETD.med].forEach(function (s) { s.clip = null; s.q.length = 0; s.base = ""; s.key = ""; }); petXf(""); medXf(""); }
  // the one way in: needs-new, done-verified, plan-error, plan-sent, spawned, interrupted, alarm-ack, wake, touch-owl, touch-stage {x, y},
  // net-down, companion-changed. The big owl reacts only on screen (and never over the mic); the medallion whenever it is not frozen
  function petEvent(kind, o) {
    if (!petActive()) return;
    if (!PET.ok) { if (kind === "companion-changed") PET.greet = true; return; }
    if (PET_REDUCED) return;
    var big = petBigOn() && PET.hold == null ? petBigReact(kind, o) : null, med = ambient || document.hidden ? null : petMedReact(kind, o);
    if (big) { petdPush(PETD.big, big, petTick); if (kind !== "touch-stage") medHop(); }
    if (med) petdPush(PETD.med, med, medTick);
  }
  if (PET_FAST !== 1) window.__petEvent = petEvent;   // test hook, only with ?petfast=1 (scripts/t-noc-glauka.mjs)
  function petXf(t) { if (petCv.style.transform !== t) petCv.style.transform = t; }
  function medXf(t) { if (medCv && medCv.style.transform !== t) medCv.style.transform = t; }
  // the medallion's nod to the big owl's reaction: up 3 px for 160 ms
  var medHopT = 0;
  function medHop() { if (PET_REDUCED || !medCv) return; clearTimeout(medHopT); medXf("translateY(-3px)"); medHopT = setTimeout(function () { medXf(""); }, 160); }
  // effects, on the frame that carries them: amber sparks around the big owl, a "!" (red) or a check (green) badge, the medallion's halo once
  var petFxT = [];
  function petFx(fx, where) {
    if (PET_REDUCED) return;
    if (fx === "sparks") return petSparks();
    if (fx === "halo") { if (MEDM.state) return; var h = MEDM.halo; h.style.transition = "opacity .2s"; h.style.opacity = ".5"; setTimeout(function () { if (MEDM.state) return; h.style.opacity = ""; setTimeout(function () { if (!MEDM.state) h.style.transition = ""; }, 220); }, 300); return; }
    if (where === "big") return petBadge(petBdg(), "!", "", petCv.offsetLeft + petCv.offsetWidth * 0.74, petCv.offsetTop + petCv.offsetHeight * 0.1);
    petBadge(medBdg(), fx === "ok" ? "✓" : "!", fx === "ok" ? "pbd" : "pbd err");
  }
  function petBdg() { var e = $("pet-bdg"); if (!e) { e = document.createElement("b"); e.id = "pet-bdg"; e.setAttribute("aria-hidden", "true"); petEl.appendChild(e); } return e; }
  function medBdg() { var w = medEl.querySelector(".mw"), e = w && w.querySelector(".pbd"); if (!e && w) { e = document.createElement("b"); e.className = "pbd"; e.setAttribute("aria-hidden", "true"); w.appendChild(e); } return e; }
  // in 160 ms, held, out in 160 ms: 680 ms in all
  function petBadge(e, txt, base, x, y) {
    if (!e) return;
    clearTimeout(e._t); e.textContent = txt;
    if (x != null) { e.style.left = Math.round(x) + "px"; e.style.top = Math.round(y) + "px"; }
    e.className = base; void e.offsetWidth; e.className = (base + " on").trim();
    e._t = setTimeout(function () { e.className = base; }, 520);
  }
  // 6-8 amber dots (7-10 px, full shapes, read after JPEG q60) burst from the owl's chest past her outline in three stages of 180 ms: out, further, gone
  function petSparks() {
    var box = $("pet-fx");
    if (!box) { box = document.createElement("div"); box.id = "pet-fx"; box.setAttribute("aria-hidden", "true"); petEl.appendChild(box); }
    petFxT.forEach(clearTimeout); petFxT = [];
    var s = PETD.big, n = 6 + Math.floor(s.rnd() * 3), dots = [], html = "";
    box.style.left = Math.round(petCv.offsetLeft + petCv.offsetWidth / 2) + "px"; box.style.top = Math.round(petCv.offsetTop + petCv.offsetHeight * 0.42) + "px";
    for (var i = 0; i < n; i++) { var z = 7 + Math.floor(s.rnd() * 4); html += '<i style="width:' + z + "px;height:" + z + 'px"></i>'; }
    box.innerHTML = html;
    Array.prototype.forEach.call(box.children, function (e, i) {
      var a = (i / n) * 2 * Math.PI + petRand(s, -0.3, 0.3) - Math.PI / 2, r = petRand(s, 120, 160), cx = Math.cos(a), cy = Math.sin(a);
      dots.push({ e: e, x: cx, y: cy, r: r });
      e.style.transform = "translate(" + Math.round(cx * r * 0.45) + "px," + Math.round(cy * r * 0.45) + "px) scale(.5)";
    });
    void box.offsetWidth;
    dots.forEach(function (d) { d.e.style.opacity = "1"; d.e.style.transform = "translate(" + Math.round(d.x * d.r * 0.75) + "px," + Math.round(d.y * d.r * 0.75) + "px)"; });
    petFxT.push(setTimeout(function () { dots.forEach(function (d) { d.e.style.transform = "translate(" + Math.round(d.x * d.r) + "px," + Math.round(d.y * d.r) + "px)"; }); }, 180));
    petFxT.push(setTimeout(function () { dots.forEach(function (d) { d.e.style.opacity = "0"; d.e.style.transform = "translate(" + Math.round(d.x * d.r * 1.15) + "px," + Math.round(d.y * d.r * 1.15 + 6) + "px) scale(.7)"; }); }, 360));
    petFxT.push(setTimeout(function () { box.innerHTML = ""; }, 560));
  }
  /* the medallion's frame: once per sheet, the head box of every cell it may draw (pixels with alpha > 16 in the top 60 % of the cell), then a square
     of max(132, 1.15 x the widest head) round each head's centre, kept inside the cell — one size for all, so a blink or a turn never zooms.
     A sheet the page may not read (tainted, file://) keeps the fixed bust: the 132 px square from (30, 8) */
  function petCropScan() {
    var im = PET.img;
    PET.crop = null;
    if (!im) return;
    try {
      var cw = im.naturalWidth / 8, ch = cw * 208 / 192, u = 192 / cw, hgt = Math.max(1, Math.floor(ch * 0.6)), w = Math.max(1, Math.floor(cw));
      var cv = document.createElement("canvas"), g, heads = [], side = 132, out = {};
      cv.width = im.naturalWidth; cv.height = im.naturalHeight;
      g = cv.getContext("2d", { willReadFrequently: true });
      g.drawImage(im, 0, 0);
      MED_ROWS.forEach(function (r) {
        if (r >= PET.rows) return;
        for (var c = 0; c < 8; c++) {
          var px = g.getImageData(Math.round(c * cw), Math.round(r * ch), w, hgt).data, x0 = 1e9, x1 = -1, y0 = 1e9, y1 = -1, x, y;
          for (y = 0; y < hgt; y++) for (x = 0; x < w; x++) if (px[(y * w + x) * 4 + 3] > 16) { if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y; }
          if (x1 < 0) continue;
          heads.push({ k: r + "," + c, cx: (x0 + x1 + 1) / 2 * u, cy: (y0 + y1 + 1) / 2 * u });
          side = Math.max(side, Math.min(192, (x1 - x0 + 1) * u * 1.15));
        }
      });
      heads.forEach(function (h) { out[h.k] = [Math.max(0, Math.min(192 - side, h.cx - side / 2)), Math.max(0, Math.min(208 - side, h.cy - side / 2)), side]; });
      PET.crop = out;
    } catch (errC) { PET.crop = null; }
    PETD.med.key = "";
  }
  function petLoad(p) {
    if (PET.id === p.id && PET.img) return;
    PET.id = p.id; PET.ok = false; PET.row = -1; PET.crop = null;
    var im = new Image();
    PET.img = im;
    im.onload = function () {
      if (PET.img !== im) return;
      PET.rows = Math.max(1, Math.floor(im.naturalHeight / (im.naturalWidth / 8 * 208 / 192) + 0.01));
      PET.ok = true; petdReset(); petTick(); medTick(); medLook();
      setTimeout(function () { if (PET.img === im) { petCropScan(); medTick(); } }, 0);
      if (PET.greet) { PET.greet = false; petEvent("companion-changed"); }
    };
    im.onerror = function () { if (PET.img === im) PET.ok = false; };
    im.src = p.sheet;
  }
  function petStop() { clearTimeout(PET.timer); PET.timer = 0; clearTimeout(MEDP.timer); MEDP.timer = 0; PET.ok = false; PET.img = null; PET.id = null; PET.hold = null; PET.crop = null; petdReset(); medLook(); }
  // a frame onto a canvas, unless it is already there (the board's snapshot only moves when the picture does); dy lowers it (the medallion's lift)
  function petPaint(cv, s, sx, sy, sw, sh, W, H, key, dy) {
    if (cv.width !== W || cv.height !== H) { cv.width = W; cv.height = H; s.key = ""; }
    if (s.key === key) return;
    s.key = key;
    var g = cv.getContext("2d");
    g.clearRect(0, 0, W, H);
    g.imageSmoothingEnabled = true; g.imageSmoothingQuality = "high";
    g.drawImage(PET.img, sx, sy, sw, sh, 0, dy || 0, W, H);
  }
  // the big owl: the whole cell; stands still off the Master tab, on a hidden page and in the saver (as before)
  function petTick() {
    clearTimeout(PET.timer); PET.timer = 0;
    if (!PET.ok || !petActive()) return;
    var s = PETD.big;
    if (!petBigOn()) { s.clip = null; s.q.length = 0; petXf(""); PET.timer = setTimeout(petTick, 400); return; }
    var b = petBigBase(), f;
    if (PET_REDUCED) { s.clip = null; s.q.length = 0; s.base = b.key; f = { r: b.loop[0].r, c: 0, ms: 1000 }; }
    else f = petdNext(s, b, petBigLife);
    var cap = s.clip && s.clip.pri > 0 ? s.clip.cap : b.row;
    if (cap !== PET.row) { PET.row = cap; petCaption(); }
    var im = PET.img, cw = im.naturalWidth / 8, ch = cw * 208 / 192, r = f.r < PET.rows ? f.r : 0, c = f.r < PET.rows ? f.c : 0;
    var k = petDpr(), W = Math.round(PET_W * k), H = Math.round(PET_H * k);
    petXf(PET_REDUCED ? "" : f.xf || "");
    petPaint(petCv, s, c * cw, r * ch, cw, ch, W, H, PET.id + ":" + r + ":" + c);
    if (f.fx && !PET_REDUCED) petFx(f.fx, "big");
    PET.timer = setTimeout(petTick, PET_REDUCED ? 1000 : f.ms);
  }
  /* the medallion's face (#med-pet, on every tab): its own choreography of heads (MED_ROWS), framed on the head of each cell. Frame 0 of its
     base, once a second, in the saver, on a hidden page or with reduced motion. A head raised to the sky (MED_SKY, rows 9-10) is drawn
     MED_LIFT of the circle lower, so it looks up into room rather than at the rim: in full up to one step off "up", easing out to none at the
     sides (4, 12) so a turn never jumps */
  var MEDP = { timer: 0 }, medCv = $("med-pet"), MED_LIFT = 0.09;
  function medLift(f) {
    if (f.r < 9) return 0;
    var d = (f.r - 9) * 8 + f.c, a = d > 8 ? 16 - d : d;
    return a <= 1 ? 1 : a >= 4 ? 0 : (4 - a) / 3;
  }
  function medTick() {
    clearTimeout(MEDP.timer); MEDP.timer = 0;
    if (!PET.ok || !PET.img || !petActive()) return;
    var s = PETD.med, still = PET_REDUCED || ambient || document.hidden, b = petMedBase(), f;
    if (still) { s.clip = null; s.q.length = 0; s.base = ""; medXf(""); f = { r: b.loop[0].r, c: b.loop[0].c, ms: 1000 }; }
    else f = petdNext(s, b, petMedLife);
    if (MED_ROWS.indexOf(f.r) < 0 || f.r >= PET.rows) f = { r: 0, c: 0, ms: f.ms };   // never a body row in the medallion
    var im = PET.img, k = petDpr(), n = Math.round(116 * k), cw = im.naturalWidth / 8, ch = cw * 208 / 192, u = cw / 192;
    var cr = (PET.crop && PET.crop[f.r + "," + f.c]) || [30, 8, 132];
    var dy = Math.round(n * MED_LIFT * medLift(f));
    petPaint(medCv, s, f.c * cw + cr[0] * u, f.r * ch + cr[1] * u, cr[2] * u, cr[2] * u, n, n, PET.id + ":" + f.r + ":" + f.c + ":" + cr.join(",") + ":" + dy, dy);
    if (f.fx && !still) petFx(f.fx, "med");
    MEDP.timer = setTimeout(medTick, f.ms);
  }
  // reduced motion can change while the board runs (the Mac's setting): both surfaces settle on frame 0 of their base, or come back to life
  function petReduced(on) {
    if (PET_REDUCED === on) return;
    PET_REDUCED = on; petdReset();
    if (PET.ok && petActive()) { petTick(); medTick(); }
    perchLevel(); if (PERCH.slot) perchTick();
  }
  try { if (PET_RMQ && PET_RMQ.addEventListener) PET_RMQ.addEventListener("change", function (e) { petReduced(!!e.matches); }); else if (PET_RMQ && PET_RMQ.addListener) PET_RMQ.addListener(function (e) { petReduced(!!e.matches); }); } catch (err9) {}
  function petHold(row) { if (PET.hold === row) return; PET.hold = row; if (PET.ok && petActive()) { petTick(); medTick(); } }
  /* ---------- Glauka at the card (#perch: a better place for Glauka than the wide voice bar) ----------
     The director's third surface (K0-66): the pet's whole body in the foot of the question card and on the start card, where she is the hold
     target of the card's voice. Its own clock, generator and states: at rest the front (row 0) with a blink or a glance up at the question now
     and then (discrete moves, never a breathing loop); listening = the head raised (gaze row 9 col 0; a v1 sheet has no gaze rows: row 6), a
     copper glow behind her and the line's wave following the level (simulated: under the host the page gets no audio); recognising = the
     work row (7, as the medallion); a transcript that arrives = one nod (row 8), then rest. She comes up out of the medallion's place when a
     card opens (perchin, ≤ 220 ms). Whose body: the board's pet (cfg.pet), else Glauka from ~/.codex/pets; no sheet = the round mic stays.
     Reduced motion: frame 0 of the state, no entry, the glow and the wave at rest */
  var PERCH = { el: $("perch"), cv: null, img: null, id: "", ok: false, rows: 9, timer: 0, raf: 0, lv: 0, s: petSurf((Date.now() * 13) ^ 0x1b873593), slot: null, wave: null, card: "", st: "", said: false, key: "", inT: 0, rdT: 0 };
  PERCH.cv = PERCH.el ? PERCH.el.querySelector("canvas") : null;
  function perchPet() { return petActive() ? petById(cfg.pet) : petById("glauka"); }
  function perchName() { var p = perchPet(); return p ? petName(p) : "Glauka"; }
  function perchCan() { if (!PERCH || !PERCH.el) return false; var p = perchPet(); return !!p && PERCH.ok && PERCH.id === p.id; }
  function perchLoad(p) {
    if (PERCH.id === p.id && PERCH.img) return;
    PERCH.id = p.id; PERCH.ok = false; PERCH.key = "";
    if (PET.id === p.id && PET.img && PET.ok) { PERCH.img = PET.img; PERCH.rows = PET.rows; PERCH.ok = true; return; }   // the board's own pet: the sheet is in already
    var im = new Image();
    PERCH.img = im;
    im.onload = function () { if (PERCH.img !== im) return; PERCH.rows = Math.max(1, Math.floor(im.naturalHeight / (im.naturalWidth / 8 * 208 / 192) + 0.01)); PERCH.ok = true; perchRedraw(); };
    im.onerror = function () { if (PERCH.img === im) PERCH.ok = false; };
    im.src = p.sheet;
  }
  // the open card renders again (its line gains the "me", the round mic gives way to her) — once the sheet or the pets' list is in
  function perchRedraw() { if (askCur) renderAsk(); if (spawnCur) renderSpawn(); }
  function perchSlot() { return askCur ? akBody.querySelector(".amic.avb") : spawnCur && spwEl ? spwEl.querySelector("#spw-f .amic.avb") : null; }
  function perchDir(d, ms) { d = ((d % 16) + 16) % 16; return PERCH.rows < 11 ? { r: 0, c: 0, ms: ms } : { r: 9 + (d >> 3), c: d & 7, ms: ms }; }
  // after every render of the card's voice row (askMicApply, renderSpawn) and when a card closes: where she stands, what she does
  function perchPlace() {
    if (!PERCH || !PERCH.el) return;
    var slot = perchSlot(), st = slot ? (slot.classList.contains("rec") ? "rec" : slot.classList.contains("busy") ? "busy" : "") : "";
    PERCH.wave = st === "rec" ? slot : null; perchLevel();   // the wave follows a take on any voice row, with her or with the round mic
    var p = slot ? perchPet() : null;
    if (slot && !p && !pets) loadPets(perchRedraw);   // the pets' list is read for the pet companion only; the card wants Glauka too
    if (p) perchLoad(p);
    var can = !!slot && perchCan();
    // the row was drawn before the sheet came in (or the other way round): draw it again, once, after this turn
    if (slot && can !== (slot.getAttribute("data-owl") === "1") && !PERCH.rdT) PERCH.rdT = setTimeout(function () { PERCH.rdT = 0; perchRedraw(); }, 0);
    if (!can) { perchPark(); return; }
    var card = askCur ? "a:" + askCur.rid : "s:" + spawnCur.project, fresh = card !== PERCH.card, said = askCur ? !!(slot.closest(".dc") && slot.closest(".dc").querySelector(".avt")) : $("spw-f").classList.contains("said");
    if (PERCH.el.parentNode !== slot) slot.insertBefore(PERCH.el, slot.firstChild);
    slot.classList.add("ow");
    PERCH.slot = slot;
    if (fresh) {
      PERCH.card = card; PERCH.said = said; PERCH.st = st; PERCH.s.clip = null; PERCH.s.q.length = 0; PERCH.s.base = "";
      if (!PET_REDUCED) { clearTimeout(PERCH.inT); PERCH.el.classList.remove("in"); void PERCH.el.offsetWidth; PERCH.el.classList.add("in"); PERCH.inT = setTimeout(function () { PERCH.el.classList.remove("in"); }, 260); }
      perchTick();
      return;
    }
    var kick = st !== PERCH.st;
    PERCH.st = st;
    if (said && !PERCH.said && !st && !PET_REDUCED) { petdPush(PERCH.s, petClip("nod", 1, pfRow(8)), perchTick); kick = false; }   // the words are in: one nod
    PERCH.said = said;
    if (kick || !PERCH.timer) perchTick();
  }
  function perchPark() {
    clearTimeout(PERCH.timer); PERCH.timer = 0; clearTimeout(PERCH.inT);
    if (PERCH.slot) PERCH.slot.classList.remove("ow");
    PERCH.slot = null; PERCH.card = ""; PERCH.st = ""; PERCH.said = false;
    PERCH.el.classList.remove("in");
    if (PERCH.el.parentNode !== stage) stage.appendChild(PERCH.el);
  }
  function perchBase() {
    if (PERCH.st === "rec") return { key: "hear", loop: [PERCH.rows < 11 ? { r: 6, c: 0, ms: 600 } : perchDir(0, 600)] };
    if (PERCH.st === "busy") return { key: "busy", loop: pfRow(7, 0.8) };
    return { key: "rest", loop: [{ r: 0, c: 0, ms: 900 }], life: "rest" };
  }
  // her life at rest: mostly a blink; else a glance up at the question and aside, back to the front
  function perchLife(s, b, now) {
    if (now < s.lifeAt) return null;
    s.lifeAt = now + petGap(s, 4000, 9000);
    if (PERCH.rows < 11 || s.rnd() < 0.6) return petClip("blink", 0, pfBlink(1));
    s.side = s.side === 1 ? 15 : 1;
    return petClip("look", 0, [perchDir(0, 520), perchDir(s.side, 420), { r: 0, c: 0, ms: 300 }]);
  }
  function perchTick() {
    clearTimeout(PERCH.timer); PERCH.timer = 0;
    if (!PERCH.slot || !PERCH.ok || !PERCH.img || !PERCH.cv) return;
    var s = PERCH.s, b = perchBase(), f;
    if (PET_REDUCED || document.hidden) { s.clip = null; s.q.length = 0; s.base = ""; f = { r: b.loop[0].r, c: b.loop[0].c, ms: 1000 }; }
    else f = petdNext(s, b, perchLife);
    var im = PERCH.img, cw = im.naturalWidth / 8, ch = cw * 208 / 192, r = f.r < PERCH.rows ? f.r : 0, c = f.r < PERCH.rows ? f.c : 0, k = petDpr();
    var W = Math.round(96 * k), H = Math.round(104 * k), cv = PERCH.cv, key = PERCH.id + ":" + r + ":" + c;
    if (cv.width !== W || cv.height !== H) { cv.width = W; cv.height = H; PERCH.key = ""; }
    if (PERCH.key !== key) {
      PERCH.key = key;
      var g = cv.getContext("2d");
      g.clearRect(0, 0, W, H); g.imageSmoothingEnabled = true; g.imageSmoothingQuality = "high";
      g.drawImage(im, c * cw, r * ch, cw, ch, 0, 0, W, H);
    }
    PERCH.timer = setTimeout(perchTick, f.ms);
  }
  // after each read: a NEW needs-input event, a new verified completion, the board going offline (the first read only records the baseline)
  function petWatch() {
    if (!data) return;
    var c = counts(), dv = 0, net = netState(), nd = !!net && (net.online === false || ((net.outages || []).some(function (o) { return o && o.to == null; })));
    data.agents.forEach(function (a) { if (!a.empty && a.verdict === "done_verified") dv++; });
    if (PET.prev && petActive()) {
      if (c.needs > PET.prev.needs) petEvent("needs-new");
      if (dv > PET.prev.dv) petEvent("done-verified");
      if (nd && !PET.prev.nd) petEvent("net-down");
    }
    PET.prev = { needs: c.needs, dv: dv, nd: nd };
  }
  // nothing is printed next to the owl — its state is only its accessible name ("Glauka · Working")
  function petCaption() {
    if (!petActive()) return;
    var p = petById(cfg.pet), row = PET.row >= 0 ? PET.row : petRowNow(), s = petName(p) + " · " + (PET_STATE[row] || "");
    if (petCv.getAttribute("aria-label") !== s) petCv.setAttribute("aria-label", s);
  }
  function companionChanged() {
    var on = !!petActive(), was = $("master").classList.contains("pet");
    $("master").classList.toggle("pet", on);
    stage.classList.toggle("pet", on);   // hides the watermark behind the owl (#wm sits before #master in the DOM, so a sibling selector cannot)
    if (cfg.companion === "pet" && !pets) loadPets(function () { companionChanged(); if (tab === "settings") renderSettings(); });
    if (on) { petLoad(petById(cfg.pet)); petCaption(); pwIn.placeholder = "Tell " + petName(petById(cfg.pet)) + " what to do"; }
    else { petStop(); if (was) { recDiscard(); writeClose(); petClear(); } }   // only the pet → chat switch throws the pet's take and exchange away; any other settings change leaves a chat dictation alone
    if (tab === "master") renderChat(false);
    if (typeof perchRedraw === "function" && PERCH) perchRedraw();   // Glauka at an open card follows the pet
    medLook(); medTick();
    if (on && cfg.pet !== PET.ck) petEvent("companion-changed");   // a new pet (or the first one) says hello; other settings changes do not
    PET.ck = on ? cfg.pet : "";
  }
  // a tap on the owl waves (the pill and the bubble are its siblings, so dictation and the plan controls never reach this handler);
  // a tap elsewhere on the Master stage turns her head towards it for a moment
  petCv.addEventListener("pointerdown", function () { lastTouch = Date.now(); if (petActive()) petEvent("touch-owl"); });
  $("master").addEventListener("pointerdown", function (e) { if (petActive() && !(e.target && e.target.closest && e.target.closest("#pet-c,#pill,#pet-bub"))) petEvent("touch-stage", { x: e.clientX, y: e.clientY }); });

  /* the pet's exchange: one owner line + one reply (busy → plan, or an error line; the plan → sent/cancelled), never the chat ring.
     pex = null means no bubble. Closed with the cross, a tap outside the bubble and the pill, or 20 s after the plan ended */
  var pex = null, pexFadeT = 0;
  function petCap(s) { petCapEl.textContent = s || ""; petCapEl.classList.toggle("on", !!s); }
  function plannerDown() { return mcap().plannerAvailable === true ? "Obsidian is not reachable." : "The supervisor planner is unavailable in this session."; }
  // an exchange in flight or a plan still waiting for Send keeps the board awake
  function petLive() { return convLive() || (!!pex && (mbusy || (pex.msg && pex.msg.kind === "plan" && pex.msg.state === "open" && Date.now() < pex.msg.expiresAt))); }
  function petSay(msg) {
    clearTimeout(pexFadeT); pexFadeT = 0; if (!pex) pex = { you: null, msg: null }; pex.msg = msg; renderPet();
    if (msg && msg.kind === "result") petEvent("plan-sent");
  }
  function petErr(text) {
    if (convOn()) { toast(text, null, 3200); petEvent("plan-error"); return; }   // the conversation screen has no bubble: a toast, the owl's "!"
    petSay({ k: "pe:" + Date.now(), t: Date.now(), kind: "err", text: text }); petFadeLater();
    petEvent("plan-error");
  }
  function petFadeLater() { clearTimeout(pexFadeT); pexFadeT = setTimeout(petClear, 20000); }
  function petClear() { clearTimeout(pexFadeT); pexFadeT = 0; if (!pex) return; pex = null; renderPet(); }
  function petDismiss() {
    if (!pex || mbusy) return;
    var m = pex.msg;
    if (m && m.kind === "plan" && m.state === "open") m.state = "cancelled";   // out of sight = not sendable; the server lets it expire
    petClear();
  }
  function petAsk(text) {
    if (!text) return;
    if (convOn()) { convAsk(text); return; }   // the module: Glauka's conversation (GLAUKA-ROZMOWA §8)
    // a plan is being drafted or sent (Send tapped while the take was transcribing): the words wait in the write field instead of vanishing
    if (mbusy) {
      // the module has no write field to keep them in: say so instead of losing them silently
      if (SURFACE !== "window") { toast("Still on the last message — say it again in a moment"); return; }
      pwIn.value = [pwIn.value, text].filter(Boolean).join(" "); petEl.classList.add("write"); pwSendState(); return;
    }
    if (!plannerOk()) { petErr(plannerDown()); return; }
    if (text.length > (mcap().maxMessageChars || 4000)) { petErr("Message is too long"); return; }
    clearTimeout(pexFadeT); pexFadeT = 0;
    pex = { you: text, msg: null };
    requestPlan(text, null);
  }
  function renderPet() {
    if (!petActive()) return;
    pillEl.classList.toggle("dim", !plannerOk());
    medLook();
    var items = [];
    if (pex) {
      if (pex.you) items.push({ key: "you", h: 0, html: '<div class="you">' + esc(pex.you) + "</div>" });
      var m = pex.msg;
      if (m) items.push({ key: m.k, h: 0, html: m.kind === "err" ? '<div class="err">' + esc(m.text) + "</div>" : bubbleHtml(m) });
    }
    sync(biEl, items);
    var mb = biEl.querySelector(".mb");
    if (mb) mb.classList.toggle("foot", !!mb.querySelector(".mbr"));   // a plan with Send / Cancel: the sticky row is the bubble's foot
    petEl.classList.toggle("talk", !!pex);
    bubEl.classList.toggle("on", !!pex);
    fitRich(biEl);
  }
  // write: the pill morphs into a slim field (the module's app brings the Mac keyboard on focus); Enter or the arrow plans, the cross or an empty blur closes
  function writeOpen() {
    if (!petActive()) return;
    if (!plannerOk()) { petErr(plannerDown()); return; }
    if (mbusy || rec || pillEl.classList.contains("busy")) return;   // one request at a time: not while a take records or transcribes, nor while a plan is in flight
    petEl.classList.add("write");
    pwSendState();
    setTimeout(function () { try { pwIn.focus({ preventScroll: true }); } catch (err) {} }, 60);
  }
  function writeClose() { petEl.classList.remove("write"); try { pwIn.blur(); } catch (err) {} }
  function pwSendState() { $("pw-snd").classList.toggle("dis", !pwIn.value.trim() || !plannerOk() || mbusy); }
  function pwGo() {
    var text = pwIn.value.trim();
    if (!text || mbusy || !plannerOk()) return;
    pwIn.value = ""; writeClose();
    petAsk(text);
  }
  pwIn.addEventListener("input", pwSendState);
  pwIn.addEventListener("keydown", function (e) { if (e.key === "Enter") { e.preventDefault(); pwGo(); } else if (e.key === "Escape") { pwIn.value = ""; writeClose(); } });
  pwIn.addEventListener("blur", function () { setTimeout(function () { if (petEl.classList.contains("write") && !pwIn.value.trim() && document.activeElement !== pwIn) writeClose(); }, 80); });
  // the field's buttons keep the focus in the field (no blur before their click)
  pillEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); if (e.target.closest && e.target.closest(".pwb")) e.preventDefault(); });
  function petAct(el) {
    var act = el.dataset.pact;
    press(el);
    if (act === "write") writeOpen();
    else if (act === "pw-send") pwGo();
    else if (act === "pw-close") { pwIn.value = ""; writeClose(); }
    else if (act === "dismiss") petDismiss();
  }

  /* ---------- Glauka's conversation (WP-GLAUKA-ROZMOWA §6.4, §7.3, §8; the module and the plain board, never the Mac window) ----------
     The owner talks to the medallion; the answer stays on screen as a whole (nothing folds, a long one pans inside), with 1-3 actions under it
     from the daemon's glauka.suggestions (open, follow, answer, send, stop, ask) and their result line in the conversation's language. A
     thread (conversationId c_ + 12 hex, ≤ 8 exchanges, 20 min) lives in the page and in sessionStorage; a swipe right / left shows the
     previous / next exchange. Nothing fades by itself: the conversation closes with the cross, a swipe down on its header, or 3 min without a
     touch and without speech. Send, answer and stop run on a tap, or after a whole consent phrase (CONFIRM_WORDS) and a 3 s countdown with
     Cancel. Under the app the short say is read aloud through the bridge ({say:{rid, text, lang}} → __moSay), then the mic stays open for
     a moment ({voice:"start", auto:true}: the app ends it on silence and counts the loop's guards). An old daemon (no commander.glauka): the
     reply as it comes, actions only from its deliveries (Send / Cancel) and the agents it names */
  var CONFIRM_WORDS = ["tak", "tak wyślij", "wyślij", "dawaj", "yes", "send", "send it", "do it"];
  var DECLINE_WORDS = ["nie", "anuluj", "no", "cancel", "stop"];
  var CONV_TTL = 1200000, CONV_MAX = 8, CONV_IDLE = 180000, CONV_WORD_MS = 120000, CONV_COUNT_MS = 3000, CONV_LINE_MS = 6000, CONV_KEY = "mc-dock-glauka-conv";
  // the result lines speak the conversation's language (glauka.lang); the labels of the pills come from the daemon (English)
  var CVT = {
    en: { sending: "Sending to {n}…", sent: "Sent to {n}.", sendFail: "Couldn't send — {n} is busy. Open it?", answering: "Answering {n}…", answered: "Answered {n}: {o}.",
      stopping: "Stopping {n}…", stopped: "Stopped {n}.", opening: "Opening {n}…", opened: "Opened {n}.", following: "Following {n}.", cancelled: "Cancelled.",
      expired: "That plan expired — ask again.", gone: "{n} is no longer waiting for that.", failed: "That didn't work. Open {n}?", noAgent: "That agent is gone.",
      listening: "Listening", goOn: "Go on…", transcribing: "Transcribing…", thinking: "Thinking…", latest: "Latest", open: "Open {n}", speaking: "Speaking · tap to interrupt" },
    pl: { sending: "Wysyłam do {n}…", sent: "Wysłałam do {n}.", sendFail: "Nie wysłałam — {n} jest zajęty. Otworzyć?", answering: "Odpowiadam {n}…", answered: "Odpowiedziałam {n}: {o}.",
      stopping: "Zatrzymuję {n}…", stopped: "Zatrzymałam {n}.", opening: "Otwieram {n}…", opened: "Otworzyłam {n}.", following: "Obserwuję {n}.", cancelled: "Anulowane.",
      expired: "Ten plan wygasł — zapytaj jeszcze raz.", gone: "{n} już na to nie czeka.", failed: "Nie wyszło. Otworzyć {n}?", noAgent: "Tego agenta już nie ma.",
      listening: "Listening", goOn: "Mów dalej…", transcribing: "Transcribing…", thinking: "Thinking…", latest: "Latest", open: "Open {n}", speaking: "Mówię · stuknij, by przerwać" }
  };
  var CONV = { id: "", at: 0, ex: [], cur: -1, open: false, pend: null, cap: "", capSt: "", words: "", say: null, mute: false, cd: null, heard: 0, gen: 0, sw: null, swAt: 0, lineT: 0 };
  var cvEl = $("cv"), cvA = $("cv-a"), cvX = $("cv-x"), cvQ = $("cv-q"), cvN = $("cv-n"), cvH = $("cv-h");
  function convOn() { return SURFACE !== "window" && petActive(); }
  function convShown() { return !!CONV && convOn() && CONV.open && CONV.ex.length > 0; }
  // the conversation keeps the board awake (no home fold, no saver) while it is open, up to CONV_IDLE without a touch or speech (convTick)
  function convLive() { return convShown() || (!!CONV && convOn() && (!!CONV.pend || !!CONV.cd || !!CONV.say)); }
  function cvt(lang, key, v) { var s = (CVT[lang] || CVT.en)[key] || CVT.en[key] || ""; return s.replace("{n}", v && v.n != null ? v.n : "").replace("{o}", v && v.o != null ? v.o : ""); }
  function convHex() {
    var s = "";
    try { var a = new Uint8Array(6); crypto.getRandomValues(a); for (var i = 0; i < 6; i++) s += (a[i] < 16 ? "0" : "") + a[i].toString(16); } catch (err) { s = ""; }
    while (s.length < 12) s += Math.floor(Math.random() * 16).toString(16);
    return s.slice(0, 12);
  }
  function convSave() { try { sessionStorage.setItem(CONV_KEY, JSON.stringify({ id: CONV.id, at: CONV.at, mute: CONV.mute, ex: CONV.ex })); } catch (err) {} }
  (function () {
    try {
      var o = JSON.parse(sessionStorage.getItem(CONV_KEY) || "null");
      if (o && typeof o.id === "string" && /^c_[0-9a-f]{12}$/.test(o.id) && isFinite(o.at) && Date.now() - o.at < CONV_TTL && Array.isArray(o.ex)) {
        CONV.id = o.id; CONV.at = +o.at; CONV.mute = o.mute === true;
        CONV.ex = o.ex.filter(function (x) { return x && typeof x.k === "string" && typeof x.say === "string" && Array.isArray(x.sug); }).slice(-CONV_MAX);
        CONV.ex.forEach(function (x) { x.sug.forEach(function (s) { s.busy = false; }); });
        CONV.cur = CONV.ex.length - 1;
      }
    } catch (err) {}
  })();
  // a thread older than 20 min (the daemon's TTL, §4) starts again; "New chat" starts one at once
  function convThread(fresh) {
    if (!fresh && CONV.id && Date.now() - CONV.at < CONV_TTL) return;
    convCdStop(); convHush();
    CONV.id = "c_" + convHex(); CONV.at = Date.now(); CONV.ex = []; CONV.cur = -1; CONV.mute = false; CONV.gen++;
    convSave();
  }
  // the question's language (the daemon's detectLang; the old daemon's answer has none): Polish letters or words → pl, English words → en, else the board's
  function convLang(t) {
    var s = " " + String(t || "").toLowerCase().replace(/[^a-ząćęłńóśźż0-9]+/g, "  ") + " ";
    if (/[ąćęłńóśźż]/.test(s) || /\s(co|czy|jak|jest|dzis|dzisiaj|wczoraj|powiedz|tak|nie|teraz|czeka|mnie|go|tego)\s/.test(s)) return "pl";
    if (/\s(what|the|did|is|are|we|today|yesterday|tell|send|open|stop|how|why|now|it)\s/.test(s)) return "en";
    return LANG === "en" ? "en" : "pl";
  }
  // a consent phrase is the whole utterance: lower case, without punctuation and outer spaces
  function convNorm(t) { return String(t || "").toLowerCase().replace(/[.,!?;:…"'„”“«»()\[\]\-–—]+/g, " ").replace(/\s+/g, " ").trim(); }
  function convStr(v, max) { return typeof v === "string" ? v.replace(/\s+/g, " ").trim().slice(0, max) : ""; }
  // the daemon validated the suggestions (§5.2); the page only refuses what it cannot run
  function convSug(list, ex) {
    var out = [], K = { open: 1, follow: 1, answer: 1, send: 1, stop: 1, ask: 1 };
    (Array.isArray(list) ? list : []).forEach(function (s) {
      if (out.length >= 3 || !s || typeof s !== "object" || !K[s.kind]) return;
      var o = { id: typeof s.id === "string" && /^s[1-3]$/.test(s.id) ? s.id : "s" + (out.length + 1), kind: s.kind, label: convStr(s.label, 40),
        run: s.run === "now" || s.run === "confirm" ? s.run : "tap", agentId: convStr(s.agentId, 200), agentName: convStr(s.agentName, 80) };
      if (s.confirmText) o.confirmText = convStr(s.confirmText, 60);
      if (s.kind === "answer") { o.requestId = convStr(s.requestId, 160); o.option = typeof s.option === "number" && isFinite(s.option) ? Math.floor(s.option) : -1; if (!o.requestId || o.option < 0) return; o.run = "confirm"; }
      if (s.kind === "send") { o.planId = convStr(s.planId, 120) || (ex.plan ? ex.plan.id : ""); if (!o.planId) return; o.run = "confirm"; }
      if (s.kind === "stop") o.run = "confirm";
      if (s.kind === "ask") { o.text = convStr(s.text, 300); if (!o.text) return; o.run = "tap"; }
      if (s.kind !== "ask" && !o.agentId) return;
      if (!o.label) o.label = s.kind === "ask" ? "Tell me more" : cvt("en", "open", { n: o.agentName || "agent" });
      out.push(o);
    });
    return out;
  }
  // the old daemon: Send / Cancel from its deliveries, then the agents its reply names (the chips' place)
  function convOldSug(ex) {
    var out = [], dv = ex.plan ? ex.plan.dv : [], inDv = {};
    if (dv.length) {
      var nm = dv.length === 1 ? dv[0].agentName : dv.length + " agents";
      out.push({ id: "s1", kind: "send", label: "Send to " + nm, run: "confirm", planId: ex.plan.id, agentId: dv.length === 1 ? dv[0].agentId : "", agentName: nm, confirmText: "Sending to " + nm });
      out.push({ id: "s2", kind: "cancel", label: "Cancel", run: "tap" });
      dv.forEach(function (d) { inDv[d.agentId] = 1; });
    }
    mentioned(ex.say, inDv).forEach(function (a) { if (out.length < 3) out.push({ id: "s" + (out.length + 1), kind: "open", label: "Open " + String(a.name || a.id), run: "tap", agentId: a.id, agentName: String(a.name || a.id) }); });
    return out;
  }
  // the old daemon's reply read aloud: the first sentences up to 200 characters, without markdown
  function convShort(t) {
    var s = String(t || "").replace(/[*_#>]+/g, "").replace(/\x60/g, "").replace(/^\s*[-•]\s+/gm, "").replace(/\s+/g, " ").trim(), out = "";
    (s.match(/[^.!?]+[.!?]*/g) || []).some(function (x) { if ((out + x).length > 200) return true; out += x; return false; });
    return (out || s.slice(0, 200)).trim();
  }
  function convAsk(text) {
    text = String(text || "").trim();
    if (!text) return;
    lastTouch = Date.now(); CONV.heard = Date.now();
    // a whole consent or refusal phrase right after a reply with exactly one action to confirm (§6.4): never sent to the planner
    var pc = convPendConfirm(), w = convNorm(text);
    if (pc && CONFIRM_WORDS.indexOf(w) >= 0) { convCount(pc.ex, pc.s); return; }
    if (pc && DECLINE_WORDS.indexOf(w) >= 0) { pc.s.gone = true; convLine(pc.ex, cvt(pc.ex.lang, "cancelled"), ""); return; }
    convCdStop();
    if (mbusy || CONV.pend) { toast("Still on the last message — say it again in a moment"); return; }
    if (!plannerOk()) { petErr(plannerDown()); return; }
    if (text.length > (mcap().maxMessageChars || 4000)) { petErr("Message is too long"); return; }
    convThread(false);
    CONV.open = true; CONV.cur = CONV.ex.length - 1;
    CONV.pend = { you: text, at: Date.now(), gen: CONV.gen, think: false };
    renderConv();
    requestPlan(text, null);
  }
  // the newest exchange, less than 2 min old, with exactly one action waiting for a confirmation
  function convPendConfirm() {
    var ex = CONV.ex[CONV.ex.length - 1];
    // the old daemon's plan never went through the "never alone" list: a tap only, never a spoken "yes"
    if (!ex || ex.old || Date.now() - ex.t > CONV_WORD_MS) return null;
    var c = ex.sug.filter(function (s) { return s.run === "confirm" && !s.done && !s.gone && !s.busy; });
    return c.length === 1 ? { ex: ex, s: c[0] } : null;
  }
  // the planner answered (requestPlan): the exchange lands in the thread, "now" actions run, the say is read aloud
  function convLand(cv, msg, p) {
    if (cv.gen !== CONV.gen) return;   // New chat meanwhile: the answer belongs to a thread that is gone
    CONV.pend = null;
    var g = msg.kind === "plan" && p && p.glauka && typeof p.glauka === "object" ? p.glauka : null, now = Date.now();
    var ex = { k: "x" + now.toString(36), t: now, you: cv.you, lang: "", say: "", pts: [], sug: [], plan: null, err: false, old: !g, intent: "", line: null };
    if (msg.kind === "plan") ex.plan = { id: msg.planId, exp: msg.expiresAt, dv: msg.deliveries || [], state: "open" };
    if (g) {
      ex.say = convStr(g.say, 400) || convStr(msg.reply, 600);
      ex.pts = (Array.isArray(g.points) ? g.points : []).map(function (x) { return convStr(x, 200); }).filter(Boolean).slice(0, 6);
      ex.lang = g.lang === "en" || g.lang === "pl" ? g.lang : convLang(cv.you);
      ex.intent = convStr(g.intent, 16);
      ex.sug = convSug(g.suggestions, ex);
      if (typeof g.conversationId === "string" && /^c_[0-9a-f]{12}$/.test(g.conversationId)) CONV.id = g.conversationId;
    } else {
      ex.say = String(msg.kind === "plan" ? msg.reply || "" : msg.text || "").slice(0, 4000);
      ex.err = msg.tone === "stuck";
      ex.lang = convLang(cv.you);
      ex.sug = ex.err ? [] : convOldSug(ex);
    }
    CONV.ex.push(ex);
    if (CONV.ex.length > CONV_MAX) CONV.ex.splice(0, CONV.ex.length - CONV_MAX);
    CONV.cur = CONV.ex.length - 1; CONV.at = now;
    // the chat's ring keeps the exchange too (the owner's line and the answer), so the chat interface shows the history
    ringAdd({ k: "o:" + now, t: now - 1, who: "owner", kind: "text", text: cv.you });
    ringAdd({ k: "g:" + now, t: now, who: "master", kind: "text", text: [ex.say].concat(ex.pts).join("\n"), tone: ex.err ? "stuck" : undefined });
    convSave(); renderConv();
    if (ex.err) { petEvent("plan-error"); return; }
    ex.sug.forEach(function (s) { if (s.run === "now" && (s.kind === "open" || s.kind === "follow")) convRun(ex, s); });
    convSpeak(ex);
  }

  /* the actions: open = the row's click (POST /api/focus), follow, answer {by:"module"}, send {planId}, stop (/api/interrupt), ask = the next
     question; afterwards POST /api/glauka/did (only when the daemon has it) */
  function convName(s) { var a = s.agentId ? agentById(s.agentId) : null; return s.agentName || (a ? String(a.name || a.id) : "") || "the agent"; }
  function convLine(ex, text, tone, act, sid) {
    clearTimeout(CONV.lineT);
    ex.line = { text: text, tone: tone || "", act: act || null, t: Date.now(), sid: sid || "" };
    if (!act && tone !== "busy") CONV.lineT = setTimeout(function () { if (ex.line && !ex.line.act && ex.line.tone !== "busy") { ex.line = null; renderConv(); } }, CONV_LINE_MS);
    convSave(); renderConv();
  }
  function convDid(ex, s, ok) {
    var gc = mcap().glauka;
    if (!gc || gc.did !== true || ex.old || s.kind === "ask" || s.kind === "cancel") return;
    var b = { conversationId: CONV.id, kind: s.kind, ok: !!ok };
    if (/^s[1-3]$/.test(s.id)) b.suggestionId = s.id;
    if (s.agentId) b.agentId = s.agentId;
    if (s.kind === "answer" && s.label) b.label = s.label.slice(0, 80);
    postJ("/api/glauka/did", b, function () {}, 8000);
  }
  function convRun(ex, s) {
    if (!ex || !s || s.busy || s.gone || (s.done && s.kind !== "open" && s.kind !== "follow")) return;
    lastTouch = Date.now();
    convHush();   // a button while she speaks: she stops, the action runs
    var L = ex.lang, n = convName(s);
    if (s.kind === "ask") { CONV.cur = CONV.ex.length - 1; convAsk(s.text); return; }
    if (s.kind === "cancel") { if (ex.plan) ex.plan.state = "cancelled"; ex.sug.forEach(function (x) { if (x.kind === "send" || x.kind === "cancel") x.gone = true; }); convLine(ex, cvt(L, "cancelled"), ""); return; }
    if (s.kind !== "send" && s.agentId && !agentById(s.agentId)) { convLine(ex, cvt(L, "noAgent"), "bad"); return; }
    if (s.kind === "send" && ex.plan && Date.now() >= ex.plan.exp) { s.gone = true; convLine(ex, cvt(L, "expired"), "bad"); return; }
    s.busy = true;
    var openAct = s.agentId ? { kind: "open", agentId: s.agentId, agentName: n, label: cvt(L, "open", { n: n }) } : null;
    function fin(ok, text, act) {
      s.busy = false;
      if (ok) s.done = true;
      convDid(ex, s, ok);
      if (ok) petEvent(s.kind === "send" ? "plan-sent" : "touch-owl");
      convLine(ex, text, ok ? "ok" : "bad", ok ? null : act, s.id);
    }
    if (s.kind === "open") {
      convLine(ex, cvt(L, "opening", { n: n }), "busy", null, s.id);
      postJ("/api/focus", { id: s.agentId, resume: true }, function (st, j) {
        var r = j && j.result, ok = st === 200 && (r === "focused" || r === "opened" || r === "host-opened");
        fin(ok, ok ? cvt(L, "opened", { n: n }) : (j && (WHY[j.reason] || MSG[r])) || "Could not open", null);
      });
      return;
    }
    if (s.kind === "follow") {
      postJ("/api/follow", { id: s.agentId, on: true }, function (st, j) { fin(st === 200 && !(j && j.ok === false), st === 200 ? cvt(L, "following", { n: n }) : cvt(L, "failed", { n: n }), openAct); });
      return;
    }
    if (s.kind === "answer") {
      convLine(ex, cvt(L, "answering", { n: n }), "busy", null, s.id);
      postJ("/api/answer", { id: s.agentId, requestId: s.requestId, option: s.option, by: "module" }, function (st, j) {
        if (st === 200 && j && j.ok !== false) ex.sug.forEach(function (x) { if (x.kind === "answer" && x.requestId === s.requestId && x !== s) x.gone = true; });
        fin(st === 200 && !(j && j.ok === false), st === 200 ? cvt(L, "answered", { n: n, o: s.label }) : st === 409 ? cvt(L, "gone", { n: n }) : cvt(L, "failed", { n: n }), openAct);
        setTimeout(poll, 150);
      });
      return;
    }
    if (s.kind === "stop") {
      convLine(ex, cvt(L, "stopping", { n: n }), "busy", null, s.id);
      postJ("/api/interrupt", { id: s.agentId }, function (st, j) { fin(st === 200 && !(j && j.ok === false), st === 200 ? cvt(L, "stopped", { n: n }) : cvt(L, "failed", { n: n }), openAct); setTimeout(poll, 150); });
      return;
    }
    if (s.kind === "send") {
      if (mbusy) { s.busy = false; toast("Still on the last message — say it again in a moment"); return; }
      mbusy = true;
      convLine(ex, cvt(L, "sending", { n: n }), "busy", null, s.id);
      postJ("/api/commander/send", { planId: s.planId }, function (st, j) {
        mbusy = false;
        var res = j && Array.isArray(j.results) ? j.results : null, ok = !!res && res.length > 0 && res.every(function (r) { return r && r.ok === true; });
        if (res && ex.plan) ex.plan.state = "sent";
        if (st === 409) { s.gone = true; s.busy = false; convLine(ex, cvt(L, "expired"), "bad"); return; }
        if (ok) ex.sug.forEach(function (x) { if (x.kind === "cancel") x.gone = true; });
        fin(ok, ok ? cvt(L, "sent", { n: n }) : cvt(L, "sendFail", { n: n }), openAct);
        setTimeout(poll, 150);
      }, 20000);
    }
  }
  // the countdown after a consent phrase (§6.4): the confirmText, the seconds left and Cancel; it runs the action after 3 s
  function convCount(ex, s) {
    convCdStop(); convHush();
    CONV.cur = CONV.ex.length - 1;
    var cd = CONV.cd = { k: ex.k, sid: s.id, t0: Date.now(), timer: 0 };
    cd.timer = setInterval(function () {
      if (CONV.cd !== cd) return;
      if (Date.now() - cd.t0 >= CONV_COUNT_MS) { convCdStop(); convRun(ex, s); return; }
      convActions();
    }, 200);
    renderConv();
  }
  function convCdStop() { if (CONV.cd) { clearInterval(CONV.cd.timer); CONV.cd = null; } }

  /* the voice: the say through the app (§7.3), then the follow-up mic ({voice:"start", auto:true}); the app counts the loop's guards */
  function convSpeak(ex) {
    if (!moHost() || CONV.mute || ex.err) return;
    var text = (ex.old ? convShort(ex.say) : ex.say).slice(0, 200);
    if (!text) return;
    var rid = voiceRid(), sp = CONV.say = { rid: rid, k: ex.k, state: "sent", lang: ex.lang };
    if (!moPost({ say: { rid: rid, text: text, lang: ex.lang === "en" ? "en" : "pl" } })) { CONV.say = null; return; }
    setTimeout(function () { if (CONV.say === sp && sp.state === "sent") { CONV.say = null; convMood(); } }, 15000);   // a host that never answers
  }
  // silence her (a new take, the cross, New chat, the speaker); the app also silences on any take (R4)
  function convHush() {
    if (!CONV || !CONV.say) return;
    CONV.say = null;
    moPost({ say: "stop" });
    convMood();
  }
  window.__moSay = function (e) {
    try {
      if (!moHost() || !e || typeof e !== "object" || typeof e.rid !== "string" || !CONV.say || CONV.say.rid !== e.rid) return;
      CONV.heard = Date.now();
      if (e.state === "speaking") { CONV.say.state = "speaking"; convMood(); return; }
      if (e.state === "done" || e.state === "error") {
        CONV.say = null; convMood();
        if (e.state === "done" && e.engine !== "off") convFollow();
      }
    } catch (err) {}
  };
  function convFollow() {
    if (!convShown() || tab !== "master" || ambient || askCur || rec || vpend || mbusy || CONV.cd || CONV.pend || CONV.mute) return;
    if (!voiceOk()) return;
    micFor = "pet";
    recStartNative(true);
  }
  // her mood in the header (the big owl's director): listening 6, thinking 7, speaking 3; the medallion shows her voice (.say)
  function convMood() {
    medEl.classList.toggle("say", !!(CONV.say && CONV.say.state === "speaking"));
    if (convShown()) convActions();   // "Speaking · tap to interrupt" beside the pills
    if (rec || vpend || mbusy || CONV.pend) return;   // micUI and requestPlan hold her rows meanwhile
    petHold(CONV.say && CONV.say.state === "speaking" ? 3 : null);
  }
  // the take's state from micUI: "" | "rec" | "busy" and its caption; the words so far from the app's partial results
  function convTake(state, caption) {
    CONV.capSt = state; CONV.cap = caption || "";
    if (!state) CONV.words = "";
    if (state) convHush();
    medEl.classList.toggle("fol", state === "rec" && !!(rec && rec.auto));
    renderConv();
  }

  /* the screen */
  function convPts(list) {
    if (!list.length) return "";
    var TM = /^(\d{1,2}:\d{2}(?:\s*[–-]\s*\d{1,2}:\d{2})?)\s+(.+)$/, any = list.some(function (p) { return TM.test(p); });
    return '<ul class="pts' + (any ? "" : " nt") + '">' + list.map(function (p) {
      var m = TM.exec(p);
      return m ? '<li><span class="h' + (m[1].length > 5 ? " w" : "") + '">' + esc(m[1].replace(/\s+/g, "")) + '</span><span class="t">' + esc(m[2]) + "</span></li>"
        : '<li><span class="b">–</span><span class="t">' + esc(p) + "</span></li>";
    }).join("") + "</ul>";
  }
  function convAnswerHtml(ex) {
    var h = ex.old && !ex.err ? '<div class="say">' + rich(ex.say) + "</div>" : '<div class="say' + (ex.err ? " err" : "") + '">' + esc(ex.say) + "</div>";
    h += convPts(ex.pts);
    // what Send would deliver, so the owner sees what he confirms
    var live = ex.sug.filter(function (s) { return s.kind === "send" && !s.gone; }), dv = ex.plan ? ex.plan.dv : [];
    if (live.length && dv.length) h += dv.filter(function (d) { return !live[0].agentId || d.agentId === live[0].agentId || dv.length > 1; }).map(function (d) {
      return '<div class="dlv"><span class="dn">→ ' + esc(d.agentName) + '</span><span class="dp">' + esc(d.prompt) + "</span></div>";
    }).join("");
    return h;
  }
  function convStatus() {
    var lang = CONV.ex.length ? CONV.ex[CONV.ex.length - 1].lang : convLang(CONV.pend ? CONV.pend.you : "");
    if (CONV.capSt === "rec") {
      var auto = !!(rec && rec.auto);
      return { k: auto ? (CONV.words ? cvt(lang, "listening") : "") : cvt(lang, "listening") + (CONV.cap.indexOf("…") > 0 ? " · " + CONV.cap.split("…")[1].trim() : ""), w: CONV.words ? "…" + CONV.words.slice(-90) : auto ? cvt(lang, "goOn") : "" };
    }
    if (CONV.capSt === "busy") return { k: cvt(lang, "transcribing"), w: "" };
    if (CONV.pend) return { k: cvt(lang, "thinking"), w: "" };
    return null;
  }
  function convActions() {
    var shown = convShown(), ex = shown ? CONV.ex[CONV.cur] : null, last = CONV.cur === CONV.ex.length - 1, h = "", st = convStatus();
    if (!ex) { if (cvX.innerHTML) cvX.innerHTML = ""; return; }
    if (st) h = '<div class="cvs"><span class="k">' + esc(st.k) + '</span><span class="w"><bdi>' + esc(st.w) + "</bdi></span></div>";
    else if (CONV.cd && last && CONV.cd.k === ex.k) {
      var cs = ex.sug.filter(function (x) { return x.id === CONV.cd.sid; })[0], left = Math.max(1, Math.ceil((CONV_COUNT_MS - (Date.now() - CONV.cd.t0)) / 1000));
      h = '<div class="cvl cd">' + esc((cs && cs.confirmText ? cs.confirmText + "…" : cvt(ex.lang, "sending", { n: cs ? convName(cs) : "" })) + " " + left) + '</div><div class="cvp sm" data-vact="cd-cancel" role="button"><span>Cancel</span></div>';
    } else if (!last) h = '<div class="cvl"></div><div class="cvp sm" data-vact="latest" role="button"><span>' + esc(cvt(ex.lang, "latest")) + " ›</span></div>";
    else {
      // the order the daemon gave (confirm → tap/open → ask); what ran or was refused leaves. The result line ("Opened Docs.") and her
      // speaking hint sit at the left of the pills — the pills that have not run yet stay under the thumb (17.11: no 6 s blackout)
      var ln = ex.line, spk = !ln && CONV.say && CONV.say.state === "speaking" && CONV.say.k === ex.k;
      var pills = ex.sug.filter(function (s) { return !s.gone && !(s.done && s.kind !== "open" && s.kind !== "follow") && !(ln && ln.sid && ln.sid === s.id); });
      var lh = ln ? '<div class="cvl sl' + (ln.tone === "ok" ? " ok" : ln.tone === "bad" ? " bad" : "") + '">' + esc(ln.text) + "</div>"
        : spk ? '<div class="cvl sl spk">' + esc(cvt(ex.lang, "speaking")) + "</div>" : "";
      if (ln && ln.act) lh += '<div class="cvp sm" data-vact="line" role="button"><span>' + esc(ln.act.label) + "</span></div>";
      h = lh + pills.slice(0, lh ? (ln && ln.act ? 1 : 2) : 3).map(function (s) {
        return '<div class="cvp' + (s.run === "confirm" ? " cf" : "") + '" data-vact="s" data-sid="' + esc(s.id) + '" role="button"><span>' + esc(s.label) + "</span></div>";
      }).join("");
    }
    if (cvX._h !== h) { cvX._h = h; cvX.innerHTML = h; }
  }
  function renderConv() {
    if (!petEl || !cvEl) return;
    var on = convShown(), st = convStatus(), live = convOn() && !on && !!st;
    petEl.classList.toggle("cv", on);
    petEl.classList.toggle("live", live);
    if (live) {
      var lk = $("cv-lk"), lw = $("cv-lw");
      if (lk.textContent !== st.k) lk.textContent = st.k;
      var lwt = CONV.pend && !CONV.capSt ? CONV.pend.you : st.w;
      if (lw.textContent !== lwt) lw.textContent = lwt;
    }
    if (!on) { cvX._h = ""; cvX.innerHTML = ""; return; }
    medTip(false);   // "Hold to talk" would sit on the actions; here a tap talks too
    if (CONV.cur < 0 || CONV.cur >= CONV.ex.length) CONV.cur = CONV.ex.length - 1;
    var ex = CONV.ex[CONV.cur], last = CONV.cur === CONV.ex.length - 1, pend = CONV.pend && last;
    var n = CONV.ex.length > 1 || pend ? (CONV.cur + 1) + "/" + (CONV.ex.length + (pend ? 1 : 0)) : "";
    if (pend) n = (CONV.ex.length + 1) + "/" + (CONV.ex.length + 1);
    if (cvN.textContent !== n) cvN.textContent = n;
    var q = pend ? CONV.pend.you : ex.you;
    if (cvQ.textContent !== q) cvQ.textContent = q;
    $("cv-mute").classList.toggle("off", CONV.mute);
    $("cv-mute").setAttribute("aria-label", CONV.mute ? "Voice off" : "Voice on");
    var key = ex.k + "|" + ex.sug.map(function (s) { return s.id + (s.gone ? "g" : "") + (s.done ? "d" : ""); }).join(",");
    if (cvA._k !== key) {
      var same = cvA._ex === ex.k;
      cvA._k = key; cvA._ex = ex.k;
      cvA.innerHTML = convAnswerHtml(ex);
      if (!same) cvA.scrollTop = 0;
    }
    cvA.classList.toggle("old", !!pend);
    cvA.classList.toggle("more", cvA.scrollHeight > cvA.clientHeight + 2 && cvA.scrollTop + cvA.clientHeight < cvA.scrollHeight - 4);
    convActions();
  }
  cvA.addEventListener("scroll", function () { lastTouch = Date.now(); cvA.classList.toggle("more", cvA.scrollTop + cvA.clientHeight < cvA.scrollHeight - 4); }, { passive: true });
  function convGo(i) {
    if (i < 0 || i >= CONV.ex.length || i === CONV.cur) return;
    CONV.cur = i; renderConv();
  }
  // gestures: a swipe right / left on the answer = the previous / next exchange; a swipe down on the header closes
  function convSwDown(e) { lastTouch = Date.now(); CONV.sw = { id: e.pointerId, x: e.clientX, y: e.clientY, el: e.currentTarget }; }
  function convSwUp(e) {
    var g = CONV.sw;
    CONV.sw = null;
    if (!g || g.id !== e.pointerId) return;
    var k = scale || 1, dx = (e.clientX - g.x) / k, dy = (e.clientY - g.y) / k;
    if (g.el === cvA && Math.abs(dx) > 70 && Math.abs(dx) > 1.5 * Math.abs(dy)) { CONV.swAt = Date.now(); convGo(CONV.cur + (dx > 0 ? -1 : 1)); }
    else if (g.el === cvH && dy > 70 && dy > 1.5 * Math.abs(dx)) { CONV.swAt = Date.now(); convClose(); }
  }
  // the end of the gesture may be anywhere (a finger leaves the header downwards): read on the window, no pointer capture (the buttons keep their clicks)
  cvA.addEventListener("pointerdown", convSwDown);
  cvH.addEventListener("pointerdown", function (e) { if (!(e.target.closest && e.target.closest(".cvb"))) convSwDown(e); });
  window.addEventListener("pointerup", convSwUp);
  window.addEventListener("pointercancel", function () { CONV.sw = null; });
  function convClose() {
    convCdStop(); convHush();
    if (rec && rec.auto) recDiscard();
    CONV.open = false;
    renderConv();
    foldHome();
  }
  function convAct(el) {
    if (Date.now() - CONV.swAt < 400) return;   // the click that ends a swipe
    var act = el.dataset.vact, ex = CONV.ex[CONV.cur];
    lastTouch = Date.now();
    press(el);
    if (act === "close") { convClose(); return; }
    if (act === "new") { convThread(true); CONV.open = false; CONV.pend = null; renderConv(); petEvent("touch-owl"); return; }
    if (act === "mute") { CONV.mute = !CONV.mute; if (CONV.mute) convHush(); convSave(); renderConv(); return; }
    if (act === "latest") { convGo(CONV.ex.length - 1); return; }
    if (act === "cd-cancel") { convCdStop(); if (ex) convLine(ex, cvt(ex.lang, "cancelled"), ""); return; }
    if (!ex) return;
    if (act === "line" && ex.line && ex.line.act) { var la = ex.line.act; ex.line = null; convRun(ex, { id: "x", kind: la.kind, agentId: la.agentId, agentName: la.agentName, label: la.label, run: "tap" }); return; }
    if (act === "s") { convCdStop(); convRun(ex, ex.sug.filter(function (s) { return s.id === el.dataset.sid; })[0]); }
  }
  document.addEventListener("keydown", function (e) { if (e.key === "Escape" && convShown() && tab === "master") convClose(); });
  // once a second (the board's housekeeping): 3 min without a touch or speech closes the conversation (the thread stays for 20 min)
  function convTick() {
    if (!convShown()) return;
    if (rec || vpend || mbusy || CONV.pend || CONV.cd || CONV.say) return;
    if (Date.now() - Math.max(lastTouch, CONV.heard) > CONV_IDLE) { CONV.open = false; renderConv(); if (tab === "master" && !ambient) foldHome(); }
  }

  /* ---------- settings tab: grouped inset lists (Apple Settings style) + two sub-views: the ambient engine list and the ambient-after timer picker ---------- */
  var slEl = $("sl"), slMain = $("sl-main"), slSub = $("sl-sub"), sview = null, pkT = 0, pkNever = false;
  var CHEV = '<svg class="chev" viewBox="0 0 12 20"><path d="M2 2l8 8-8 8"/></svg>';
  var CHECK = '<svg class="chk" viewBox="0 0 24 24"><path d="M4 12.5l5 5L20 7"/></svg>';
  function fmtAfter(ms) {
    if (ms == null) return "Never";
    var m = Math.round(ms / 60000), h = Math.floor(m / 60);
    m = m % 60;
    if (!h) return m + " min";
    return h + " h" + (m ? " " + m + " min" : "");
  }
  function clockOf(ts) { var d = new Date(ts); return ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2); }
  function swHtml(on) { return '<div class="sw' + (on ? " on" : "") + '"></div>'; }
  function segRow(label, set, opts, cur) {
    return '<div class="srow"><div class="lb">' + esc(label) + '</div><div class="seg">' + opts.map(function (o) {
      return '<div class="sgb' + (o[0] === cur ? " on" : "") + '" data-set="' + set + '" data-v="' + esc(o[0]) + '">' + esc(o[1]) + "</div>";
    }).join("") + "</div></div>";
  }
  function backRow() { return '<div class="srow back" data-set="back"><svg class="chev l" viewBox="0 0 12 20"><path d="M10 2l-8 8 8 8"/></svg><div class="lb">Settings</div></div>'; }
  function renderSettings() {
    var reg = window.BoardAnims || {}, m = (data && data.master) || { judge: true, nudges: false }, cur = Anim.ambientKey(), j = data && data.judge;
    // the interface of the master tab comes first, visible without scrolling: a pet (voice + a note) or the classic chat
    var html = demoRows(true) + '<div class="sgh">Master tab</div><div class="sg">' +
      '<div class="srow" data-set="sub-interface"><div class="lb">Interface</div><div class="vl">' + esc(petActive() ? petName(petById(cfg.pet)) : "Chat") + "</div>" + CHEV + "</div>" +
      segRow(tr(petActive() ? "med.mode.pet" : "med.mode.chat"), "medmode", [["hold", tr("med.hold")], ["tap", tr("med.tap")]], medMode) + "</div>";
    html += '<div class="sgh">Appearance</div><div class="sg">' +
      '<div class="srow" data-set="sub-ambient"><div class="lb">Ambient</div><div class="vl">' + esc((reg[cur] || {}).name || cur || "none") + "</div>" + CHEV + "</div>" +
      '<div class="srow" data-set="sub-clock"><div class="lb">Clock</div><div class="vl">' + esc(ClockFace.name(cfg.clock)) + "</div>" + CHEV + "</div>" +
      '<div class="srow" data-set="sub-after"><div class="lb">Ambient after</div><div class="vl">' + esc(fmtAfter(ambientAfter)) + "</div>" + CHEV + "</div>" +
      (SURFACE === "window" ? '<div class="srow" data-set="ambwin"><div class="lb">' + esc(tr("amb.window")) + "</div>" + swHtml(ambWin) + "</div>" : "") +
      '<div class="srow" data-set="flux"><div class="lb">Flux ambient (GPU)</div>' + swHtml(fluxOn) + "</div>" +
      '<div class="srow" data-set="sub-colours"><div class="lb">Colours</div><span class="sx" style="background:' + esc(cfg.accent) + '"></span><div class="vl">' + esc((cfg.theme === "light" ? "Light" : "Dark") + " \u00b7 " + cfg.accent) + "</div>" + CHEV + "</div></div>";
    html += '<div class="sgh">Timeline</div><div class="sg">' +
      segRow("Agents from", "lwin", [["3h", "Last 3 hours"], ["today", "Today"]], cfg.laneWindow === "today" ? "today" : "3h") + "</div>" +
      '<div class="sfoot">Which agents the timeline at the top and the home screen show. Working or waiting agents always show; LIST › has every session</div>';
    html += '<div class="sgh">List</div><div class="sg">' +
      segRow("Sort", "lsort", [["recent", "Recent"], ["state", "By state"]].concat(projsOn() ? [["project", "Projects"]] : []), listSort()) +
      segRow("Layout", "llayout", [["scroll", "Scroll"], ["pages", "Pages"]], cfg.list.layout) +
      '<div class="srow" data-set="lclosed"><div class="lb">Show closed sessions</div>' + swHtml(cfg.list.showClosed) + "</div>" +
      '<div class="srow" data-set="lterm"><div class="lb">Show terminals</div>' + swHtml(cfg.list.showTerminals) + "</div></div>";
    html += '<div class="sgh">Supervisor</div><div class="sg">' +
      '<div class="srow" data-set="judge"><div class="lb">Supervisor</div>' + swHtml(m.judge !== false) + "</div>" +
      '<div class="srow" data-set="nudges"><div class="lb">Nudges</div>' + swHtml(!!m.nudges) + "</div>" +
      (j ? '<div class="srow"><div class="lb">Checks</div><div class="vl dim">' + esc((j.callsLastHour > 0 ? j.callsLastHour : 0) + " of " + (j.capPerHour > 0 ? j.capPerHour : 60) + " this hour" + (j.lastAt ? " · last " + fmtAgo(data.now - j.lastAt) : "")) + "</div></div>" : "") + "</div>";
    var net = netState(), ctext, cls = " dim";
    if (fails > 1) { ctext = "Obsidian offline"; cls = " bad"; }
    else if (!net) ctext = "Unknown";
    else if (net.online === false) { var o = (net.outages || []).filter(function (x) { return x && x.to == null; })[0]; ctext = "Offline" + (o ? " since " + clockOf(o.from) : ""); cls = " bad"; }
    else { var lo = lastOutage(net); ctext = "Online"; if (lo) ctext += " · last outage " + fmtAgo(data.now - lo.to); }
    html += '<div class="sgh">Connection</div><div class="sg"><div class="srow"><div class="lb">Claude API</div><div class="vl' + cls + '">' + esc(ctext) + "</div></div></div>";
    var nArch = Math.max(Object.keys(archived).length, (data && +data.hidden) || 0), c = counts();
    html += '<div class="sgh">Archive</div><div class="sg"><div class="srow"><div class="lb">Archived</div><div class="vl dim">' + (nArch ? nArch + " hidden" : "None hidden") + (c.empty ? " · " + c.empty + " empty" : "") + "</div></div>" +
      '<div class="srow act' + (nArch ? "" : " dis") + '" data-set="unhide"><div class="lb">Show all</div></div></div>';
    html += demoRows(false);
    html += '<div class="sfoot">modularOS agent board' + (BUILD.indexOf("__") === 0 ? "" : " · v" + esc(BUILD)) + (MO_BUILD ? " · moduleONE " + esc(MO_BUILD) : "") + "</div>";
    if (slMain._h !== html) { slMain.innerHTML = html; slMain._h = html; }
    if (sview === "ambient") renderSubAmbient(); else if (sview === "colours") renderSubColours(); else if (sview === "interface") renderSubInterface(); else if (sview === "clock") renderSubClock();
  }
  // the clock faces: six tiles, each a live thumbnail drawn by the same ClockFace code as the saver; a tap picks the face
  function renderSubClock() {
    var cur = cfg.clock;
    var html = backRow() + '<div class="sgh">Clock</div><div class="sg"><div class="cgrid">' + CLOCK_KEYS.map(function (k) {
      return '<div class="ctile' + (k === cur ? " on" : "") + '" data-set="clock" data-v="' + k + '"><canvas data-clock="' + k + '"></canvas><div class="cl">' + esc(ClockFace.name(k)) + (k === cur ? CHECK : "") + "</div></div>";
    }).join("") + "</div></div>" +
      '<div class="sfoot">The big clock on the ambient screen</div>';
    if (slSub._h !== html) { slSub.innerHTML = html; slSub._h = html; ClockFace.bindThumbs(slSub); }
    clockThumbs();
  }
  // the thumbnails run only while their sub-view is on screen
  function clockThumbs() { ClockFace.thumbs(tab === "settings" && sview === "clock" && !ambient); }
  function renderSubAmbient() {
    var reg = window.BoardAnims || {}, cur = Anim.ambientKey(), keys = Anim.ambientKeys();
    var html = backRow() + '<div class="sgh">Ambient</div><div class="sg">' + (keys.length ? keys.map(function (k) {
      return '<div class="srow" data-set="ambkey" data-v="' + esc(k) + '"><div class="lb">' + esc((reg[k] || {}).name || k) + "</div>" + (k === cur ? CHECK : "") + "</div>";
    }).join("") : '<div class="srow"><div class="lb">No ambient engines in this build</div></div>') + "</div>" +
      '<div class="sfoot">Full-screen animation while the board is idle</div>';
    if (slSub._h !== html) { slSub.innerHTML = html; slSub._h = html; }
  }
  function renderSubColours() {
    if (hueDrag) return;
    var light = cfg.theme === "light", hue = rgb2hue(hex2rgb(cfg.accent));
    var html = backRow() + '<div class="sgh">Theme</div><div class="sg">' + segRow("Theme", "theme", [["dark", "Dark"], ["light", "Light"]], cfg.theme) + "</div>" +
      '<div class="sgh">Accent</div><div class="sg"><div class="hueRow"><div class="hue" id="hue"><div class="th2" id="hue-th" style="left:calc(22px + (100% - 44px) * ' + (hue / 360).toFixed(4) + ');background:' + esc(cfg.accent) + '"></div></div></div>' +
      '<div class="sws">' + PRESETS.map(function (p) { var sw = hex2rgb(p[1]), onSw = contrast(sw, [255, 255, 255]) >= contrast(sw, INK) ? "#fff" : "#211e17"; return '<div class="swc' + (p[1] === cfg.accent ? " on" : "") + '" data-set="accent" data-v="' + p[1] + '"><i style="background:' + p[1] + ';color:' + onSw + '">' + CHECK.replace('class="chk"', "") + "</i></div>"; }).join("") + "</div>" +
      '<div class="srow"><div class="lb">Accent</div><div class="vl hexv" id="hex-v">' + esc(cfg.accent) + "</div></div></div>";
    if (!light) {
      html += '<div class="sgh">Background</div><div class="sg">' + Object.keys(TONES).map(function (k) {
        return '<div class="srow" data-set="tone" data-v="' + k + '"><span class="sx sq" style="background:' + TONES[k].stage + '"></span><div class="lb">' + TONE_NAMES[k] + "</div>" + (k === cfg.tone ? CHECK : "") + "</div>";
      }).join("") + "</div>";
    }
    html += '<div class="sgh">Signet</div><div class="sg"><div class="srow" data-set="wm"><div class="lb">Watermark</div>' + swHtml(cfg.watermark) + "</div></div>" +
      '<div class="sfoot">Drag the colour bar or pick a swatch. The accent recolours the band and the ambient animations; Flux keeps its copper map</div>';
    if (slSub._h !== html) { slSub.innerHTML = html; slSub._h = html; }
  }
  // the accent slider: live while dragging (no re-render, so the pointer stays captured), saved on release
  function hueSet(e) {
    var tr = $("hue"); if (!tr) return;
    var r = tr.getBoundingClientRect(), k = scale || 1, f = Math.max(0, Math.min(1, (e.clientX - r.left - 22 * k) / Math.max(1, r.width - 44 * k)));
    var hex = rgb2hex(hsl2rgb(f * 360, .9, .49));
    if (hex !== cfg.accent) { cfg.accent = hex; applyCfg(); }
    var th = $("hue-th"); if (th) { th.style.left = "calc(22px + (100% - 44px) * " + f.toFixed(4) + ")"; th.style.background = hex; }
    var hv = $("hex-v"); if (hv) hv.textContent = hex;
    Array.prototype.forEach.call(slSub.querySelectorAll(".swc"), function (s) { s.classList.toggle("on", s.dataset.v === hex); });
  }
  slSub.addEventListener("pointerdown", function (e) {
    lastTouch = Date.now();
    if (!e.target.closest || !e.target.closest("#hue")) return;
    hueDrag = true;
    try { $("hue").setPointerCapture(e.pointerId); } catch (err) {}
    hueSet(e);
  });
  slSub.addEventListener("pointermove", function (e) { if (hueDrag) { lastTouch = Date.now(); hueSet(e); } });
  function hueEnd() {
    if (!hueDrag) return;
    hueDrag = false;
    setCfg({ accent: cfg.accent });
    renderSettings();
  }
  slSub.addEventListener("pointerup", hueEnd);
  slSub.addEventListener("pointercancel", hueEnd);
  // one list: every installed pet (thumbnail, name, one quiet line) and the classic chat; the stored values stay companion pet|supervisor + pet id
  function renderSubInterface() {
    var cur = petActive() ? petById(cfg.pet) : null;
    var html = backRow() + '<div class="sgh">Interface</div><div class="sg">' + (pets === null ? '<div class="srow"><div class="lb">Loading…</div></div>' : pets.map(function (p) {
        var nm = esc(petName(p)), id = esc(p.id);
        return '<div class="srow" data-set="iface" data-v="' + id + '"><div class="th" style="background-image:url(' + esc(p.sheet) + ');background-size:512px 762.667px"></div>' +
          '<div class="lb2"><div class="lb">' + nm + '</div><div class="ds">Pet · talk by voice or a short note</div></div>' + (cur && cur.id === p.id ? CHECK : "") + "</div>";
      }).join("")) +
      '<div class="srow" data-set="iface" data-v="chat"><div class="th ic"><svg viewBox="0 0 24 24"><path d="M1.22 20A11.5 11.5 0 1 1 22.78 20"/><path d="M5.07 20A8 8 0 1 1 18.93 20"/><path d="M9.94 20A4.5 4.5 0 1 1 14.06 20"/></svg></div>' +
      '<div class="lb2"><div class="lb">Chat</div><div class="ds">Supervisor · supervisor reports and a chat log</div></div>' + (cur ? "" : CHECK) + "</div></div>" +
      '<div class="sfoot">Pets come from your Codex pets folder. Hatch one in Codex and it shows up here.</div>';
    if (slSub._h !== html) { slSub.innerHTML = html; slSub._h = html; }
  }
  function renderSubAfter() {
    pkNever = ambientAfter == null;
    var ms = ambientAfter == null ? AMB_DEFAULT : Math.min(AMB_MAX, ambientAfter);
    var tot = Math.round(ms / 60000), h = Math.min(3, Math.floor(tot / 60)), mi = tot - h * 60, i, hs = "", mn = "";
    if (mi > 59) mi = 59;
    for (i = 0; i <= 3; i++) hs += '<div class="it' + (i === h ? " on" : "") + '">' + i + "</div>";
    for (i = 0; i < 60; i++) mn += '<div class="it' + (i === mi ? " on" : "") + '">' + i + "</div>";
    slSub.innerHTML = backRow() + '<div class="sgh">Ambient after</div><div class="sg' + (pkNever ? " off" : "") + '" id="pkg">' +
      '<div class="srow" data-set="never"><div class="lb">Never</div>' + swHtml(pkNever) + "</div>" +
      '<div class="pk"><div class="pkc"><div class="drum" id="pk-h"><div class="pad"></div>' + hs + '<div class="pad"></div></div><div class="un" id="pk-hu">' + (h === 1 ? "hour" : "hours") + '</div></div>' +
      '<div class="pkc"><div class="drum" id="pk-m"><div class="pad"></div>' + mn + '<div class="pad"></div></div><div class="un">min</div></div></div></div>' +
      '<div class="sfoot">The board goes ambient on its own after this idle time, up to 3 h</div>';
    slSub._h = null;
    $("pk-h").scrollTop = h * 56;
    $("pk-m").scrollTop = mi * 56;
    $("pk-h").addEventListener("scroll", onDrum);
    $("pk-m").addEventListener("scroll", onDrum);
  }
  function onDrum(e) {
    lastTouch = Date.now();
    var d = e.target, i = Math.round(d.scrollTop / 56), its = d.querySelectorAll(".it");
    for (var k = 0; k < its.length; k++) its[k].classList.toggle("on", k === i);
    if (d.id === "pk-h") { var hu = $("pk-hu"); if (hu) hu.textContent = i === 1 ? "hour" : "hours"; }
    clearTimeout(pkT);
    pkT = setTimeout(commitDrums, 600);
  }
  function drumIdx(id) { var d = $(id); return d ? Math.round(d.scrollTop / 56) : 0; }
  function syncNever() {
    var g = $("pkg"); if (!g) return;
    g.classList.toggle("off", pkNever);
    var s = g.querySelector(".srow .sw"); if (s) s.classList.toggle("on", pkNever);
  }
  // the picker commits 600 ms after the last scroll and when the sub-view or the tab is left; 0 h 0 min is not a time, it means Never
  function commitDrums() {
    clearTimeout(pkT); pkT = 0;
    if (sview !== "after" || !$("pk-h")) return;
    var v = pkNever ? null : Math.min(AMB_MAX, (Math.min(3, drumIdx("pk-h")) * 60 + Math.min(59, drumIdx("pk-m"))) * 60000);
    if (v === 0) { v = null; pkNever = true; syncNever(); }
    if (v !== ambientAfter) { setAmbientAfter(v); renderSettings(); }
  }
  function openSub(name) {
    sview = name;
    if (name === "ambient") renderSubAmbient();
    else if (name === "colours") renderSubColours();
    else if (name === "interface") { renderSubInterface(); loadPets(function () { if (sview === "interface") renderSubInterface(); }); }
    else if (name === "clock") renderSubClock();
    else renderSubAfter();
    slSub.scrollTop = 0;
    slEl.classList.add("sub");
    clockThumbs();
  }
  function closeSub() {
    if (sview === "after") commitDrums();
    sview = null;
    slEl.classList.remove("sub");
    clockThumbs();
    renderSettings();
  }
  slEl.addEventListener("pointerdown", function () { lastTouch = Date.now(); });
  function setAmbientAfter(v) {
    ambientAfter = v;
    ambientSetAt = Date.now();
    lsSet("mc-dock-ambient-after", v == null ? "never" : String(v));
    post("/api/settings", { ambientAfterMs: v });
  }
  function settingsAct(el) {
    var set = el.dataset.set, v = el.dataset.v;
    if (el.classList.contains("dis")) return;
    press(el);
    if (set === "demo-start" || set === "demo-replay") { demoStart(set === "demo-start" ? "settings" : "replay"); return; }
    if (set === "demo-stop") { demoStop(); return; }
    if (set === "sub-ambient" || set === "sub-after" || set === "sub-colours" || set === "sub-interface" || set === "sub-clock") { openSub(set.slice(4)); return; }
    if (set === "clock" && CLOCK_KEYS.indexOf(v) >= 0) { setCfg({ clock: v }); renderSettings(); return; }
    if (set === "theme" && (v === "dark" || v === "light")) { setCfg({ theme: v }); renderSettings(); return; }
    if (set === "accent" && hexOk(v)) { setCfg({ accent: v }); renderSettings(); return; }
    if (set === "lsort" && v === "project") {
      if (projsOn()) { setListSort(v); page = 0; listEl.scrollTop = 0; renderSettings(); if (data) render(); }
      return;
    }
    if (set === "lsort" || set === "llayout" || set === "lclosed" || set === "lterm") {
      var lp = {};
      if (set === "lsort") lp.sort = v; else if (set === "llayout") lp.layout = v;
      else if (set === "lclosed") lp.showClosed = !cfg.list.showClosed; else lp.showTerminals = !cfg.list.showTerminals;
      setCfg({ list: lp });
      page = 0; listEl.scrollTop = 0;
      renderSettings(); if (data) render();
      return;
    }
    // how the medallion talks (this board's own choice, like the saver key): hold to talk (the default) or tap to start and stop
    if (set === "medmode" && (v === "hold" || v === "tap")) { medMode = v; lsSet(MED_MODE_KEY, v); medLook(); renderSettings(); return; }
    if (set === "lwin" && (v === "3h" || v === "today")) { setCfg({ laneWindow: v }); renderSettings(); if (data) render(); return; }
    if (set === "tone" && TONES[v]) { setCfg({ tone: v }); renderSettings(); return; }
    if (set === "wm") { setCfg({ watermark: !cfg.watermark }); renderSettings(); return; }
    if (set === "iface") {
      if (v === "chat") setCfg({ companion: "supervisor" });
      else { if (!petById(v)) return; setCfg({ companion: "pet", pet: v }); }
      renderSettings(); return;
    }
    if (set === "back") { closeSub(); return; }
    if (set === "never") {
      pkNever = !pkNever;
      if (!pkNever && drumIdx("pk-h") === 0 && drumIdx("pk-m") === 0) $("pk-m").scrollTop = 30 * 56;
      syncNever(); commitDrums(); renderSettings();
      return;
    }
    if (set === "ambkey") {
      ambKey = v;
      lsSet("mc-dock-ambient-key", v);
      Anim.setAmbientKey(v);
      toast("Ambient: " + (((window.BoardAnims || {})[v] || {}).name || v));
    } else if (set === "judge" || set === "nudges") {
      var cur = (data && data.master) || { judge: true, nudges: false }, body = {};
      body[set] = set === "judge" ? cur.judge === false : !cur.nudges;
      post("/api/master", body, function (j) {
        if (data && j && j.master) data.master = j.master;
        else if (data) { data.master = Object.assign({}, cur, body); }
        toast(set === "judge" ? (data.master.judge === false ? "Supervisor off" : "Supervisor on") : data.master.nudges ? "Supervisor may type go-aheads" : "Supervisor only watches");
        renderSettings();
      });
      return;
    } else if (set === "ambwin") {
      // the window's own saver switch, kept in this browser: the shared "Ambient after" (POST /api/settings) stays as it is
      ambWin = !ambWin;
      try { localStorage.setItem(AMB_WIN_KEY, ambWin ? "1" : "0"); } catch (err) {}
    } else if (set === "flux") {
      fluxOn = !fluxOn; fluxSetAt = Date.now();
      lsSet("mc-dock-flux", fluxOn ? "1" : "0");
      post("/api/settings", { fluxAmbient: fluxOn });
      if (!fluxOn && ambKey && FLUX_KEYS[ambKey]) { ambKey = null; lsSet("mc-dock-ambient-key", null); Anim.setAmbientKey(Anim.ambientKey()); }
    } else if (set === "unhide") {
      if (!Math.max(Object.keys(archived).length, (data && +data.hidden) || 0)) return;
      archived = {}; archivedReq = {};
      post("/api/unarchive", {});
      toast("Archived rows are back");
      render();
    }
    renderSettings();
  }

  /* ---------- live text ---------- */
  var spinTick = 0;
  function tick() {
    var now = Date.now();
    document.querySelectorAll("[data-at]").forEach(function (el) {
      var at = el.getAttribute("data-at");
      el.textContent = at ? fmtAge(now - +at) : "";
      if (el.hasAttribute("data-needs")) el.classList.toggle("fresh", !!at && now - +at < FRESH);
    });
    document.querySelectorAll("[data-ago]").forEach(function (el) {
      el.textContent = el.getAttribute("data-pre") + fmtAgo(now - +el.getAttribute("data-ago"));
    });
    document.querySelectorAll("[data-cd]").forEach(function (el) {
      el.textContent = Math.max(0, Math.ceil((+el.getAttribute("data-cd") - now) / 1000)) + " s";
    });
    document.querySelectorAll("[data-el]").forEach(function (el) {
      el.textContent = fmtEl(now - +el.getAttribute("data-el"));
    });
  }
  // the corner clock and the big ambient clock show the same time (ClockFace.now: the system clock, or the test hook __clockAt);
  // the ambient one adds a date line ("MON 19 OCT")
  function clock() {
    var d = new Date(ClockFace.now()), t = ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2);
    $("clock-t").textContent = t;
    $("aclock-t").textContent = t;
    $("aclock-d").textContent = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"][d.getDay()] + " " + d.getDate() + " " + ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"][d.getMonth()];
  }
  setInterval(function () {
    spinTick++;
    document.querySelectorAll(".spin").forEach(function (el, i) { el.textContent = SPIN[(spinTick + i * 3) % SPIN.length]; });
  }, 110);
  setInterval(function () {
    tick(); clock(); focusTick(); endTick(); convTick();
    if ((page || (listScroll() && listEl.scrollTop > 4)) && Date.now() - lastTouch > 45000 && !typing() && !sheetId) { page = 0; listEl.scrollTop = 0; render(); }
    // a decision that waited for the owner to finish typing, recording or planning opens as soon as he has
    askPump();
    // the list and the other tabs fold back to the home screen after a minute without a touch — never under an open decision or sheet, a take,
    // a plan in flight, typed text, or while a supervisor countdown or the "back online" card (list-only) is up
    // (FOCUS-WF 14.11: while a watched workflow runs or waits for OK, the home screen folds back to its dial too)
    if (!ambient && (!isHome() || focusWf()) && !isFocus() && !askCur && !sheetId && !mbusy && !rec && !typing() && !petLive() && !hueDrag && !listAlerts().length && !cfmIds && !revealRow && Date.now() - lastTouch > HOME_AFTER) foldHome();
    // no saver while recording, typing, planning, with a decision open, or while the pet's plan still waits for Send — nor on its own in the
    // Mac window unless switched on there (ambAuto); the demo has none ("Never") and puts the saver up itself (demoTick)
    if (!ambient && ambAuto() && !focusHold() && !askCur && !sheetId && !mbusy && !rec && !typing() && !petLive() && data && ambientAfter != null && Date.now() - lastTouch > ambientAfter) setAmbient(true);
    // the pet's open plan ran out: the bubble says so and fades
    if (pex && pex.msg && pex.msg.kind === "plan" && pex.msg.state === "open" && Date.now() >= pex.msg.expiresAt) { pex.msg.state = "expired"; renderPet(); petFadeLater(); }
  }, 1000);
  function typing() { var el = document.activeElement; return !!(el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA") && el.value); }

  /* ---------- data ----------
     one read in the chain at a time: every read that ends (the chain's own, or an extra one after a post) replaces the one pending timer, so
     extra reads never fork the chain. pollGen drops a read that was in flight when the demo started or ended (the other side's data), and
     pollBase makes the next read a first one again (the baseline of new requests, the pet's counters) */
  var pollT = 0, pollGen = 0, pollBase = false;
  function poll() {
    var gen = pollGen;
    fetch(AGENTS_URL, { cache: "no-store" })
      .then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); })
      .then(function (j) {
        if (gen !== pollGen) return;
        if (j.build && BUILD.indexOf("__") !== 0 && j.build !== BUILD && !typing() && !mbusy) { location.reload(); return; }
        applyHooks(j);
        var start = !data, first = start || pollBase;
        pollBase = false;
        data = j; fails = 0;
        // an answered request stays "sent" until the agent moves on and the bridge drops it
        var live = {};
        j.agents.forEach(function (a) { var r = hookReq(a); if (r) live[r.id] = 1; });
        // a card shown here that was closed in the agent's terminal: one short note
        // (how=terminal: answered there; how=disconnect: Esc or the agent process went away)
        var told = null;
        (j.settled || []).forEach(function (s) {
          if (s && seenReq[s.requestId] && !live[s.requestId] && !pending[s.requestId] && !toldReq[s.requestId]) {
            toldReq[s.requestId] = 1;
            if (told !== "Answered in terminal") told = s.how === "disconnect" ? "Closed in terminal" : "Answered in terminal";
          }
        });
        if (told) toast(told);
        Object.keys(pending).forEach(function (id) { if (!live[id]) delete pending[id]; });
        Object.keys(drafts).forEach(function (id) { if (!live[id]) delete drafts[id]; });
        // a new decision brings the list to page 0 and joins the overlay queue (a reload shows a still-open one again); one that moved on closes its card
        var fresh = false;
        Object.keys(live).forEach(function (id) { if (!seenReq[id]) { seenReq[id] = 1; if (!first) fresh = true; } if (!askSeen[id]) { askSeen[id] = 1; askQueue.push(id); } });
        if (fresh) { page = 0; listEl.scrollTop = 0; }
        askQueue = askQueue.filter(function (id) { return !!live[id] && !pending[id]; });
        if (askCur && (!live[askCur.rid] || pending[askCur.rid])) askClose();
        // settings: the server's persisted values win unless they were changed here in the last 10 s
        if (j.settings && j.settings.ambientAfterMs !== undefined && Date.now() - ambientSetAt > 10000) {
          var v = j.settings.ambientAfterMs == null ? null : (+j.settings.ambientAfterMs > 0 ? +j.settings.ambientAfterMs : AMB_DEFAULT);
          if (v !== ambientAfter) ambientAfter = v;
        }
        if (j.settings && typeof j.settings.fluxAmbient === "boolean" && Date.now() - fluxSetAt > 10000) fluxOn = j.settings.fluxAmbient;
        adoptCfg(j.settings);
        status(); petWatch(); render();
        if (start && HOOK_TAB) setTab(HOOK_TAB);
        // a (re)load with someone watched opens on the dial, as waking from the saver does (FOCUS-WF: the module app reloads the page
        // when the daemon's build changes — before 14.11 that left the board on the home screen and then the saver's clock)
        else if (start && !demo.on && !ambient && tab === "agents" && dialLive().length) focusEnter(null);
        listAlert();
        askPump();
      })
      .catch(function () { if (gen !== pollGen) return; fails++; status(); if (tab === "master") renderChat(false); if (tab === "settings") renderSettings(); })
      .then(function () { if (gen !== pollGen) return; clearTimeout(pollT); pollT = setTimeout(poll, 1500); });
  }
  function status() { $("clock").classList.toggle("off", fails > 1); }

  /* ---------- toasts & posts ---------- */
  function post(path, body, done) {
    fetch(path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) })
      .then(function (r) { return r.json(); })
      .then(function (j) { if (done) done(j); setTimeout(poll, 250); })
      .catch(function () { toast("Obsidian is not reachable"); });
  }
  // status-aware post for decisions: 409 = the request moved on, 400 = the body was refused, -1 = unreachable
  function postJ(path, body, done, timeoutMs) {
    var ctl = typeof AbortController === "function" ? new AbortController() : null, tm = 0;
    if (ctl) tm = setTimeout(function () { ctl.abort(); }, timeoutMs || 15000);
    fetch(path, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body), signal: ctl ? ctl.signal : undefined })
      .then(function (r) { return r.json().then(function (j) { return { st: r.status, j: j }; }, function () { return { st: r.status, j: null }; }); })
      .then(function (x) { clearTimeout(tm); done(x.st, x.j); })
      .catch(function (err) { clearTimeout(tm); done(err && err.name === "AbortError" ? -2 : -1, null); });
  }
  var MSG = { focused: "Opened in Obsidian", opened: "Attached in a new terminal", elsewhere: "Runs outside Obsidian", gone: "Session has ended", preview: "Reload Obsidian to open terminals from here", "host-opened": "Opened in Obsidian" };
  // KLIK (16.11): klasa wyniku skoku z demona (reason) ma pierwszeństwo przed samym result.
  var WHY = { resumed: "Resuming in Obsidian", "codex-thread": "Opened in Codex", "codex-app": "Opened Codex, not this conversation", background: "Runs in the background, no terminal", "terminal-closed": "Its terminal was closed; the session still runs", automation: "Allow Terminal control in Privacy & Security, Automation", reconnecting: "Obsidian is reconnecting, try again", "transcript-gone": "Cannot resume — the transcript is gone", "agent-caller": "Refused as an agent — reopen modularOS from the Dock or Finder" };
  var toastT = 0, busy = 0, undoFn = null;
  function toast(t, undo, ms) {
    toastEl.textContent = t;
    undoFn = undo || null;
    toastEl.classList.toggle("undo", !!undo);
    if (undo) { var u = document.createElement("span"); u.className = "u"; u.textContent = "Undo"; toastEl.appendChild(u); }
    toastEl.classList.add("on");
    clearTimeout(toastT);
    toastT = setTimeout(function () { toastEl.classList.remove("on"); undoFn = null; }, ms || 1800);
  }
  toastEl.addEventListener("pointerdown", function (e) {
    e.stopPropagation(); lastTouch = Date.now();
    if (undoFn && toastEl.classList.contains("undo")) { var f = undoFn; undoFn = null; toastEl.classList.remove("on"); f(); }
  });
  function press(el) {
    el.classList.add("press");
    setTimeout(function () { el.classList.remove("press"); }, 320);
  }
  function openAgent(id, row) {
    if (Date.now() - busy < 600) return;
    busy = Date.now();
    if (row) press(row);
    post("/api/focus", { id: id, resume: true }, function (j) { toast(WHY[j.reason] || MSG[j.result] || "Could not open"); });
  }
  function archive(id, row) {
    var a = agentById(id);
    archived[id] = a ? a.group : "needs";
    archivedReq[id] = a && hookReq(a) ? hookReq(a).id : null;
    post("/api/archive", { id: id });
    if (row) { row.classList.add("gone"); row.classList.remove("drag"); }
    setTimeout(function () { render(); }, 220);
    // the server hides an archived row from /api/agents, so Undo has to tell it too (the next poll brings the row back)
    toast("Archived · ", function () { delete archived[id]; delete archivedReq[id]; post("/api/unarchive", { id: id }); render(); }, 6000);
  }
  function goTo(id) {
    if (!pages.length) return;
    projClose();   // the row is shown in the list: the project screen steps aside
    var key = "r:" + id;
    if (listScroll()) {
      if (tab !== "agents") setTab("agents");
      var se = listEl.querySelector('.r[data-k="' + key.replace(/"/g, "") + '"]');
      if (se) {
        listEl.scrollTop = Math.max(0, se.offsetTop - 70);
        se.classList.remove("flash"); void se.offsetWidth; se.classList.add("flash"); setTimeout(function () { se.classList.remove("flash"); }, 1500);
      }
      Anim.highlight(id);
      return;
    }
    for (var p = 0; p < pages.length; p++) {
      for (var i = 0; i < pages[p].length; i++) {
        if (pages[p][i].key === key) {
          if (tab !== "agents") setTab("agents");
          if (page !== p) { page = p; render(); }
          var el = listEl.querySelector('.r[data-k="' + key.replace(/"/g, "") + '"]');
          if (el) { el.classList.remove("flash"); void el.offsetWidth; el.classList.add("flash"); setTimeout(function () { el.classList.remove("flash"); }, 1500); }
          Anim.highlight(id);
          return;
        }
      }
    }
  }

  /* ---------- row gestures: tap = open, hold = preview, swipe left = archive (cards are siblings of rows: never a gesture) ---------- */
  var gesture = null;
  function clearGesture() {
    if (!gesture) return;
    clearTimeout(gesture.holdT);
    var g = gesture; gesture = null;
    if (g.row !== revealRow) flushRow(g.row);
  }
  // a row held still by a gesture or an open reveal takes the newest render once it is let go
  function flushRow(row) {
    if (row.isConnected && row._pending) {
      var html = row._pending; row._pending = null;
      var t = document.createElement("template"); t.innerHTML = html;
      var n = t.content.firstElementChild; n.dataset.k = row.dataset.k; n._h = html;
      row.replaceWith(n); tick();
    }
  }
  // the row gestures live on the list and on the project screen's list (NOC-B: the same rows, the same gestures)
  listEl.addEventListener("pointerdown", rowDown);
  function rowDown(e) {
    lastTouch = Date.now();
    if (e.button !== 0 && e.pointerType === "mouse") return;
    // the touch that folded an open reveal back does nothing else; Hide and Close on the reveal are taps (the click handler)
    if (revealEat === e.pointerId) { revealEat = null; return; }
    if (e.target.closest("[data-rv]")) return;
    var row = e.target.closest(".r[data-id]");
    if (!row || gesture) return;
    var p = toStage(e);
    gesture = { row: row, id: row.dataset.id, x0: p.x, y0: p.y, dx: 0, dy: 0, mode: "tap", pid: e.pointerId, t0: Date.now(), holdT: 0 };
    try { row.setPointerCapture(e.pointerId); } catch (err) {}
    gesture.holdT = setTimeout(function () {
      if (!gesture || gesture.mode !== "tap") return;
      gesture.mode = "hold";
      row.classList.add("press");
      var ha = agentById(gesture.id);
      openSheet(gesture.id, !(ha && ha.closed));
    }, 450);
  }
  listEl.addEventListener("pointermove", rowMove);
  function rowMove(e) {
    if (!gesture || e.pointerId !== gesture.pid) return;
    var p = toStage(e), g = gesture;
    g.dx = p.x - g.x0; g.dy = p.y - g.y0;
    if (g.mode === "hold" || g.mode === "cancel") return;
    if (g.mode === "tap") {
      if (Math.abs(g.dy) > 40) { g.mode = "cancel"; clearTimeout(g.holdT); return; }
      if (g.dx < -12 && Math.abs(g.dy) < 40) { g.mode = "swipe"; clearTimeout(g.holdT); g.row.classList.add("drag"); }
      else if (Math.abs(g.dx) > 10) { clearTimeout(g.holdT); }
      else return;
    }
    if (g.mode === "swipe") {
      if (Math.abs(g.dy) > 40 && g.dx > -60) { g.mode = "cancel"; snapBack(g.row); return; }
      var x = Math.max(-240, Math.min(0, g.dx));
      g.row.querySelector(".rw").style.transform = "translateX(" + x + "px)";
      var arch = g.row.querySelector(".arch"), rv = g.row.querySelector(".rv");
      if (rv) {
        // K0-54: Hide and Close come up first; past LONG_X the "archive" label takes over (the long swipe hides, as before)
        var lng = x <= -LONG_X;
        g.row.classList.toggle("long", lng);
        rv.style.opacity = lng ? 0 : Math.min(1, -x / 60);
        arch.style.opacity = lng ? 1 : 0;
        arch.classList.toggle("ready", lng);
      } else {
        arch.style.opacity = Math.min(1, -x / 60);
        arch.classList.toggle("ready", x <= -120);
      }
    }
  }
  function snapBack(row) {
    row.classList.remove("drag", "long");
    var rw = row.querySelector(".rw"); if (rw) rw.style.transform = "";
    var rv = row.querySelector(".rv"); if (rv) rv.style.opacity = "";
    var arch = row.querySelector(".arch"); if (arch) { arch.style.opacity = 0; arch.classList.remove("ready"); }
  }
  function endGesture(e, cancelled) {
    if (!gesture || e.pointerId !== gesture.pid) return;
    var g = gesture;
    clearTimeout(g.holdT);
    try { g.row.releasePointerCapture(g.pid); } catch (err) {}
    // the hold sheet stays up after the release (K0-55: Watch and Close are taps in it); the scrim closes it
    if (g.mode === "hold") { g.row.classList.remove("press"); clearGesture(); return; }
    if (g.mode === "swipe") {
      var hasRv = !!g.row.querySelector(".rv");
      if (!cancelled && g.dx <= (hasRv ? -LONG_X : -120)) { gesture = null; archive(g.id, g.row); return; }
      if (!cancelled && hasRv && g.dx <= -48) { gesture = null; revealOpen(g.row); return; }
      snapBack(g.row); clearGesture(); return;
    }
    if (g.mode === "tap" && !cancelled && Math.abs(g.dx) <= 10 && Math.abs(g.dy) <= 10 && Date.now() - g.t0 < 450) {
      clearGesture();
      var ta = agentById(g.id);
      if ((ta && ta.closed) || g.row.classList.contains("codex-action")) { press(g.row); openSheet(g.id, false); return; }
      openAgent(g.id, g.row); return;
    }
    clearGesture();
  }
  listEl.addEventListener("pointerup", function (e) { endGesture(e, false); });
  listEl.addEventListener("pointercancel", function (e) { endGesture(e, true); });
  $("pj-list").addEventListener("pointerdown", rowDown);
  $("pj-list").addEventListener("pointermove", rowMove);
  $("pj-list").addEventListener("pointerup", function (e) { endGesture(e, false); });
  $("pj-list").addEventListener("pointercancel", function (e) { endGesture(e, true); });

  /* ---------- taps that are not row gestures ---------- */
  stage.addEventListener("click", function (e) {
    lastTouch = Date.now();
    if (e.target.closest("#alarm")) { alarmTap(); return; }
    if (e.target.closest("#cfm")) { var ca = e.target.closest("[data-cact]"); if (ca) cfmAct(ca); else if (!e.target.closest("#cfm .ck")) cfmClose(); return; }
    if (e.target.closest("#spw")) { var wa = e.target.closest("[data-wact]"); if (wa) spawnAct(wa); return; }
    var emk = e.target.closest("#endmk [data-emk]");
    if (emk) { endMarkAct(emk); return; }
    var fring = e.target.closest("#fx .fd .fr");
    if (fring) { dialJump(fring); return; }
    var fo = e.target.closest("#focus [data-fact], #fneed, #fdots [data-fi]");
    if (fo) {
      if (fo.id === "fneed") { press(fo); if (fo.dataset.id) answerAgent(fo.dataset.id); }
      else if (fo.dataset.fi != null) focusGo(+fo.dataset.fi);
      else focusAct(fo);
      return;
    }
    if (e.target.closest("#ovfocus")) { press($("ovfocus")); focusEnter(null); return; }
    var rvb = e.target.closest("[data-rv]");
    if (rvb) { rowRv(rvb); return; }
    var pir = e.target.closest("[data-pidle]");   // a project's folded idle sessions (NOC-B)
    if (pir) { press(pir); idleOpenP[pir.dataset.pidle] = !idleOpenP[pir.dataset.pidle]; render(); return; }
    var irw = e.target.closest("[data-idle]");
    if (irw) { press(irw); idleOpen = !idleOpen; render(); return; }
    var rcw = e.target.closest("[data-recent]");
    if (rcw) { press(rcw); recentOpen = !recentOpen; render(); return; }
    var tdw = e.target.closest("[data-tidy]");
    if (tdw) { tidyNow(tdw); return; }
    var phd = e.target.closest("[data-proj]");
    if (phd) { press(phd); projOpen(phd.dataset.proj); return; }
    var pja = e.target.closest("#proj [data-jact]");
    if (pja) { projAct(pja); return; }
    var tb = e.target.closest(".tab[data-tab]");
    // the Agents tab is the home button: from another tab, and from the list under the home screen, it brings the overview back
    // (the medallion — the Master tab — answers its own pointer events: a tap opens the tab, a hold talks)
    if (tb) { if (tb === medEl) return; press(tb); spawnClose(); if (tb.dataset.tab === "agents") goHome(); else setTab(tb.dataset.tab); return; }
    if (e.target.closest("#ovlist")) { press($("ovlist")); setHome(false); return; }
    if (e.target.closest("#demochip")) { press($("demochip")); demoStop(); return; }
    var aa = e.target.closest("[data-aact]");
    if (aa) { askAct(aa); return; }
    var sa = e.target.closest("[data-sact]");
    if (sa) { sheetAct(sa); return; }
    var va = e.target.closest("[data-vact]");
    if (va) { convAct(va); return; }
    var pa = e.target.closest("[data-pact]");
    if (pa) { petAct(pa); return; }
    var ma = e.target.closest("[data-mact]");
    if (ma) { masterAct(ma); return; }
    var se = e.target.closest("[data-set]");
    if (se) { settingsAct(se); return; }
    // pet mode: a tap in the master view outside the bubble, the pill and the owl (a tap on the owl only waves) closes the exchange
    if (pex && petActive() && tab === "master" && e.target.closest("#master") && !e.target.closest("#pet-bub,#pill,#pet-c")) { petDismiss(); return; }
    if (e.target.closest("#svline")) { press($("svline")); setTab("master"); return; }
    if (e.target.closest(".r[data-id]") || e.target.closest("#sheet") || e.target.closest("#toast") || e.target.closest("#mrow") || e.target.closest("#chat") || e.target.closest("#med")) return;
    // the list clamps a decision's text (two lines of a question, the plan and the diff in short boxes): a tap on it opens the whole card,
    // with Dictate, in the decision overlay (a card already sent stays put: askReopen refuses it)
    var dqx = e.target.closest("#list .dc[data-req] .dq, #list .dc[data-req] .ds, #list .dc[data-req] .pl, #list .dc[data-req] .diff");
    if (dqx) { var qa = askAgentOf(dqx.closest(".dc").dataset.req); if (qa && askReopen(qa.id)) return; }
    var da = e.target.closest("[data-dact]");
    if (da) { decisionAct(da); return; }
    var ra = e.target.closest("[data-ract]");
    if (ra) {
      var ncard = ra.closest("[data-net]");
      if (ra.classList.contains("dis")) return;
      press(ra);
      if (ra.dataset.ract === "later") { netDismissed = +ncard.dataset.net; render(); } else retryAll(ncard);
      return;
    }
    var pg = e.target.closest(".pz");
    if (pg) {
      // the corner zone sits above the list: a decision control underneath it keeps priority
      var under = document.elementsFromPoint ? document.elementsFromPoint(e.clientX, e.clientY).filter(function (x) { return !x.closest(".pz") && x.closest("#list") && x.closest("[data-dact],[data-ract],[data-nact],input,textarea"); })[0] : null;
      if (under) { var ctl = under.closest("[data-dact],[data-ract],[data-nact],input,textarea"); if (ctl.tagName === "INPUT" || ctl.tagName === "TEXTAREA") ctl.focus({ preventScroll: true }); else ctl.click(); return; }
      var np = page + +pg.dataset.pg;
      if (np >= 0 && np < pages.length) { press(pg); page = np; render(); }
      return;
    }
    var na = e.target.closest("[data-nact]");
    if (na) {
      var card = na.closest("[data-nid]");
      press(na);
      post("/api/nudge", { id: card.dataset.nid, action: na.dataset.nact }, function (j) {
        toast(na.dataset.nact === "cancel" ? "Stopped — the agent keeps waiting" : j.ok ? "Sent" : "Not sent — the agent moved on");
      });
      return;
    }
  });

  /* ---------- preview sheet ---------- */
  var sheetEl = $("sheet"), scrimEl = $("scrim"), resuming = {}, sheetLane = false;
  // a closed session: topic, last report, folder, closed time and Resume (68 px)
  function fillClosedSheet(a) {
    var rep = a.report && typeof a.report === "object" ? a.report : null, topic = rep && rep.topic ? String(rep.topic) : "", now = rep && rep.now ? String(rep.now) : "", q = rep && rep.question ? String(rep.question) : "";
    $("sh-g").innerHTML = '<span class="gx"></span>';
    $("sh-name").textContent = a.name || a.id;
    $("sh-where").textContent = [a.where, a.model].filter(Boolean).join("  ·  ");
    var rp = [now, q].filter(Boolean).join(" — "), cwd = a.cwd ? String(a.cwd).replace(/^\/Users\/[^/]+(?=\/|$)/, "~") : "";
    function field(k, v, cls, none) { return '<div class="cf"><span class="k">' + k + '</span><div class="v' + (cls ? " " + cls : "") + (v ? "" : " none") + '">' + (cls === "path" ? "<bdi>" : "") + (v ? esc(v) : none) + (cls === "path" ? "</bdi>" : "") + "</div></div>"; }
    $("sh-detail").innerHTML = field("topic", topic, "", "no topic recorded") + (rp ? field("last report", rp, "l3", "") : "") + (cwd ? field("folder", cwd, "path", "") : "");
    $("sh-wf").innerHTML = "";
    $("sh-nudge").textContent = "";
    $("sh-sup").innerHTML = (a.closedAt != null ? "Closed " + fmtAgo(data.now - a.closedAt) : "Closed") + (a.lastActive != null ? ' <span class="k">·</span> last active ' + fmtAgo(data.now - a.lastActive) : "");
    var act = a.resumable ? '<span class="bt pri' + (resuming[a.id] ? " dis" : "") + '" data-sact="resume">Resume</span>' : '<span class="bt dis">Transcript gone</span>';
    var sa = $("sh-act");
    if (sa._h !== act) { sa.innerHTML = act; sa._h = act; }
  }
  function fillSheet(a) {
    if (!a) return;
    sheetEl.classList.toggle("closed", !!a.closed);
    if (a.closed) { fillClosedSheet(a); return; }
    var d = detailParts(a);
    $("sh-g").innerHTML = glyph(a);
    $("sh-name").textContent = a.name || a.id;
    var where = a.where || "", meta = metaOf(a);
    $("sh-where").textContent = meta.indexOf(where) === 0 ? meta : where + (meta ? "  ·  " + meta : "");
    $("sh-detail").innerHTML = (d.pf[0] ? '<span class="p ' + d.pf[1] + '">' + esc(d.pf[0]) + "</span>" : "") + esc(d.text || (a.group === "working" ? "working…" : ""));
    var wf = (a.workflows || []).map(function (w) {
      var ph = (w.phases || []).map(function (p) { return esc(p.title) + " " + (p.running ? "<em>" + p.done + "/" + p.total + "</em>" : p.done + "/" + p.total); }).join(" › ");
      var run = (w.running || []).slice(0, 2).map(function (r) { return esc(r.label || r.phase || "agent") + (r.tool ? " · " + esc(r.tool) : ""); }).join(", ");
      return '<div><span class="wfg">' + (w.state === "running" ? "◇" : "◆") + "</span> <b>" + esc(w.name) + '</b> <span class="k">' + w.done + "/" + w.total + " agents · " + esc(w.state) + "</span>" +
        (ph ? ' <span class="ph">' + ph + "</span>" : "") + (run ? ' <span class="k">— ' + run + "</span>" : "") + "</div>";
    }).join("");
    $("sh-wf").innerHTML = wf;
    $("sh-nudge").textContent = a.lastNudge ? "supervisor typed „" + a.lastNudge.text + "” · " + fmtAge(Date.now() - a.lastNudge.at) : "";
    var ck = checkState(a), sup;
    if (a.judging) sup = 'Supervisor: <span class="k">checking now…</span>';
    else if (!ck || (!ck.has && !ck.kind)) sup = 'Supervisor: <span class="k">not checked yet</span>';
    else sup = "Supervisor: " + (ck.stale ? '<span class="k">stale check — agent moved on since</span>' : esc(ck.kind || "no verdict")) +
      (ck.has ? ' <span class="k">·</span> checked ' + fmtAgo(data.now - ck.at) : "") +
      ' <span class="k">·</span> confidence ' + esc(a.certainty || "unknown");
    $("sh-sup").innerHTML = sup;
    // tap-opened sheet: actions the row gestures cannot carry (retry after an outage)
    // the hold sheet: Watch (a switch) and Close (K0-55); a terminal has no agent to watch or close
    var won = isWatched(a.id);
    var act = sheetHold ? (a.group === "terminal" ? "" : '<span class="bt wt' + (won ? " on" : "") + '" data-sact="watch" role="switch" aria-checked="' + won + '"><i></i>' + (won ? "Following" : "Follow") + "</span>" +
        (a.canInterrupt === true ? '<span class="bt stp" data-sact="interrupt" role="button"><i></i>Stop turn</span>' : "") +
        '<span class="bt" data-sact="close">Close</span>')
      : (a.canRetry ? '<span class="bt" data-sact="retry">Retry</span>' : "") + '<span class="bt" data-sact="open">Open in Obsidian</span>';
    var sa = $("sh-act");
    if (sa._h !== act) { sa.innerHTML = act; sa._h = act; }
  }
  function sheetAct(el) {
    var a = agentById(sheetId);
    if (!a) return;
    press(el);
    if (el.dataset.sact === "resume") {
      if (resuming[a.id] || el.classList.contains("dis")) return;
      resuming[a.id] = 1; fillSheet(a);
      postJ("/api/resume", { id: a.id }, function (st, j) {
        delete resuming[a.id];
        if (st === 200 && j && j.ok) { toast(j.terminal != null ? "Resuming in terminal " + j.terminal : "Resuming"); closeSheet(); }
        else if (st === 404) toast("Cannot resume — the transcript is gone");
        else if (st === 409) toast(j && /progress/i.test(String(j.error || "")) ? "Resume already in progress" : "Session is still open");
        else if (st === 501) toast("Resume is not available here");
        else if (st < 0) toast("Obsidian is not reachable");
        else toast(j && j.error ? String(j.error) : "Resume failed");
        if (sheetId) fillSheet(agentById(sheetId));
        setTimeout(poll, 300);
      }, 25000);
      return;
    }
    if (el.dataset.sact === "open") { openAgent(a.id, null); closeSheet(); return; }
    if (el.dataset.sact === "watch") { var won = !isWatched(a.id); watchSet(a.id, won, won); if (!won) fillSheet(a); return; }
    if (el.dataset.sact === "close") { closeSheet(); closeAgents([a.id], false); return; }
    if (el.dataset.sact === "interrupt") { interruptAgent(a.id); return; }
    if (el.dataset.sact === "retry") {
      postJ("/api/retry", { ids: [a.id] }, function (st, j) {
        var r0 = j && Array.isArray(j.results) ? j.results[0] : null;
        toast(st === 200 && r0 && r0.ok ? "Retried" : st < 0 ? "Obsidian is not reachable" : (r0 && r0.error) ? String(r0.error) : "Retry failed");
        setTimeout(poll, 150);
      });
      closeSheet();
    }
  }
  function openSheet(id, hold) {
    var a = agentById(id);
    if (!a) return;
    sheetId = id; sheetHold = !!hold;
    fillSheet(a);
    post("/api/preview", { id: id });
    sheetEl.classList.add("on"); scrimEl.classList.add("on");
    sheetLane = !a.closed;
    if (sheetLane) Anim.inline(a);
  }
  function closeSheet() {
    if (!sheetId) return;
    sheetId = null; sheetHold = false;
    sheetEl.classList.remove("on");
    scrimEl.classList.remove("on");
    if (sheetLane) Anim.inline(null);
    sheetLane = false;
  }
  scrimEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); e.stopPropagation(); closeSheet(); });
  sheetEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); e.stopPropagation(); });

  /* ---------- focus round (K0-54…K0-58, WP-FOCUS F2): Close with a 5 s Undo, Watch (the dial and the alarm), idle rows folded, task
     meta. Every new field of GET /api/agents is optional (an older daemon sends none of them and the board looks as before): at the top
     watched: [id], alarms: [{id, kind: "done"|"needs", at}], closing: [{closeId, ids, at}]; per agent watched and tasks {done, total, current}.
     Routes: POST /api/close {ids, confirm?} → {closeId, ids, at} | 409 needs-confirm | 404 no-process; /api/close/undo {closeId} → 200 | 410;
     /api/watch {id, on} → {watched} | 409 limit; /api/alarm/ack {id}. The texts stay English like the rest of the board (K0-56) ---------- */
  var FOCUS_MAX = 5, CLOSE_UNDO_MS = 5000, RV_W = 138, LONG_X = 200, IR_H = 62;
  var watchOver = {}, alarmAcked = {}, closingLocal = {}, idleOpen = false, recentOpen = false, focusOn = false, focusIdx = 0, focusWant = null;
  var revealRow = null, revealEat = null, cfmIds = null, alarmCur = null, rowWatch = {}, rowClosing = {};
  // FOCUS-WF (14.11): the session of each watched row and its last copy, so a watched row that is off the board for a moment keeps its dial
  var focusSid = {}, focusLast = {}, FOCUS_GAP_MS = 20000;
  function idStr(x) { return typeof x === "string" && x.length > 0 && x.length < 300; }
  // who the daemon says is watched (top-level watched, else the per-agent flags), a Watch tap in flight laid over it for 8 s — before the
  // board's rows are looked at
  function watchedRaw() {
    if (!data) return [];
    var ids = Array.isArray(data.watched) ? data.watched.filter(idStr) : data.agents.filter(function (a) { return a.watched === true; }).map(function (a) { return a.id; });
    var now = Date.now();
    Object.keys(watchOver).forEach(function (id) {
      var o = watchOver[id], i = ids.indexOf(id);
      if (now - o.at > 8000) { delete watchOver[id]; return; }
      if (o.on && i < 0) ids = ids.concat([id]); else if (!o.on && i >= 0) ids = ids.slice(0, i).concat(ids.slice(i + 1));
    });
    return ids;
  }
  // the watched agents in the daemon's order: only live sessions on the board count (focusRow), five at most
  function watchedIds() {
    var out = [];
    watchedRaw().forEach(function (id) { if (focusRow(id) && out.indexOf(id) < 0) out.push(id); });
    return out.slice(0, FOCUS_MAX);
  }
  // the row behind a watched id. Its own row when it is on the board (a closed or empty session ends the watch). While it is not — the
  // Obsidian host reconnects: its terminals are gone for ~2 s and the same session shows as c:<sid> ("Obsidian · closed terminal") —
  // the live row of the same session, else the last copy seen, for up to 20 s. Before 14.11 one read in that gap took the board off the
  // dial for good (the screen went back to the clock with the agents)
  function focusRow(id) {
    var a = agentById(id), now = Date.now(), i, b, sid;
    if (a) {
      if (a.closed || a.empty) return null;
      if (a.sessionId) focusSid[id] = a.sessionId;
      focusLast[id] = { a: a, at: now };
      return a;
    }
    sid = focusSid[id];
    if (sid && data) for (i = 0; i < data.agents.length; i++) { b = data.agents[i]; if (b.sessionId === sid && !b.closed && !b.empty) return b; }
    b = focusLast[id];
    return b && now - b.at < FOCUS_GAP_MS ? b.a : null;
  }
  // a watched agent whose workflow runs, or whose run ended and waits for OK: the board goes back to its dial even from the home screen,
  // and no saver covers it (FOCUS-WF)
  function focusWf() {
    var ids = watchedIds(), x;
    // TEMPO: a finished run whose green end has folded into the corner chip no longer pulls the board back (nor holds the saver)
    for (var i = 0; i < ids.length; i++) if ((x = wfFocus(focusRow(ids[i]))) && !(x.end === "ok" && endFolded("d|" + ids[i]))) return true;
    return false;
  }
  function isWatched(id) { return watchedIds().indexOf(id) >= 0; }
  // the agent's own task list (Claude Code's todo tool, read by the daemon): shown only from two items up — no list, no element
  function tasksOf(a) {
    var t = a && a.tasks;
    if (!t || typeof t !== "object") return null;
    var d = +t.done, n = +t.total;
    if (!isFinite(d) || !isFinite(n) || n < 2 || d < 0) return null;
    return { done: Math.min(Math.floor(d), Math.floor(n)), total: Math.floor(n), current: typeof t.current === "string" ? t.current : "" };
  }
  function closingMap() {
    var m = {}, now = Date.now();
    (data && Array.isArray(data.closing) ? data.closing : []).forEach(function (c) { if (c && Array.isArray(c.ids)) c.ids.forEach(function (id) { if (idStr(id)) m[id] = 1; }); });
    Object.keys(closingLocal).forEach(function (k) { var c = closingLocal[k]; if (now - c.at > CLOSE_UNDO_MS + 3000) delete closingLocal[k]; else c.ids.forEach(function (id) { m[id] = 1; }); });
    return m;
  }
  function hhmm(ms) { var d = new Date(ms); return ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2); }

  /* close (K0-54): a working agent asks first (the card below; the daemon's 409 needs-confirm asks too), then 5 s of Undo in the toast */
  function closeAgents(ids, confirmed) {
    ids = (ids || []).filter(idStr);
    if (!ids.length) return;
    if (!confirmed) {
      var work = ids.filter(function (id) { var a = agentById(id); return !!a && a.group === "working"; });
      if (work.length) { cfmOpen(ids, work); return; }
    }
    postJ("/api/close", confirmed ? { ids: ids, confirm: true } : { ids: ids }, function (st, j) {
      if (st === 200 && j && idStr(j.closeId)) {
        var got = Array.isArray(j.ids) ? j.ids.filter(idStr) : ids;
        closingLocal[j.closeId] = { ids: got, at: Date.now() };
        closeToast(j.closeId, got.length);
        render();
      }
      else if (st === 409 && j && j.error === "needs-confirm") cfmOpen(ids, Array.isArray(j.ids) && j.ids.length ? j.ids.filter(idStr) : ids);
      else if (st === 404 && j && j.error === "no-process") toast("No agent process to close");
      else if (st === 403) toast("Closing is not allowed here");
      else if (st < 0) toast("Obsidian is not reachable");
      else if (st === 404 || st === 501) toast("Closing needs a newer moduleONE");
      else toast(j && j.error ? String(j.error).slice(0, 64) : "Close failed");
      setTimeout(poll, 250);
    });
  }
  function closeToast(closeId, n, of) {
    toast("Closed" + (of > n ? " " + n + " of " + of : n > 1 ? " " + n : "") + " · ", function () {
      delete closingLocal[closeId];
      postJ("/api/close/undo", { closeId: closeId }, function (st) {
        toast(st === 200 ? "Close cancelled" : st === 410 ? "Too late — Resume brings it back" : st < 0 ? "Obsidian is not reachable" : "Undo failed");
        setTimeout(poll, 150);
      });
      render();
    }, CLOSE_UNDO_MS);
  }
  var cfmEl = $("cfm");
  function cfmOpen(ids, work) {
    var n = work.length, a = agentById(work[0]);
    cfmIds = ids.slice();
    revealClose(); closeSheet();
    if (ambient) wake();
    $("cfm-t").textContent = n > 1 ? "Stop " + n + " working agents?" : "Stop a working agent?";
    $("cfm-s").textContent = (n > 1 ? n + " agents are" : (a ? a.name || a.id : "The agent") + " is") + " still working. Closing ends the session; the terminal stays open.";
    cfmEl.classList.add("on");
  }
  function cfmClose() { cfmIds = null; cfmEl.classList.remove("on"); }
  function cfmAct(el) {
    var ids = cfmIds;
    press(el);
    cfmClose();
    if (el.dataset.cact === "close" && ids) closeAgents(ids, true);
  }
  cfmEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); e.stopPropagation(); });

  /* the row's reveal: Hide (the archive of today) and Close behind a short swipe; any other touch folds it back */
  function revealOpen(row) {
    if (revealRow && revealRow !== row) revealClose();
    revealRow = row;
    row.classList.add("drag", "rvo"); row.classList.remove("long");
    var rw = row.querySelector(".rw"), rv = row.querySelector(".rv"), arch = row.querySelector(".arch");
    if (rw) rw.style.transform = "translateX(-" + RV_W + "px)";
    if (rv) rv.style.opacity = "";
    if (arch) { arch.style.opacity = 0; arch.classList.remove("ready"); }
  }
  function revealClose() {
    var row = revealRow;
    if (!row) return;
    revealRow = null;
    row.classList.remove("rvo", "long");
    snapBack(row);
    flushRow(row);
  }
  function rowRv(el) {
    var row = el.closest(".r[data-id]");
    if (!row) return;
    var id = row.dataset.id;
    press(el);
    if (el.dataset.rv === "hide") { revealRow = null; row.classList.remove("rvo"); archive(id, row); return; }
    revealClose();
    closeAgents([id], false);
  }
  document.addEventListener("pointerdown", function (e) {
    if (!revealRow) return;
    var t = e.target, keep = t && t.closest && t.closest("[data-rv]") && revealRow.contains(t);
    if (keep) return;
    if (listEl.contains(t)) revealEat = e.pointerId;
    revealClose();
  }, true);

  /* watch (K0-55): the hold sheet's switch, the dial's OK, the superagent's action; on = the dial at once */
  function watchSet(id, on, enter) {
    if (on && !isWatched(id) && watchedIds().length >= FOCUS_MAX) { toast("Following " + FOCUS_MAX + " already. Unfollow one first."); return; }
    watchOver[id] = { on: !!on, at: Date.now() };
    if (on && enter) focusEnter(id); else render();
    postJ("/api/watch", { id: id, on: !!on }, function (st, j) {
      delete watchOver[id];
      if (st === 200 && data) {
        if (j && Array.isArray(j.watched)) data.watched = j.watched.filter(idStr);
        else {
          var a0 = agentById(id); if (a0) a0.watched = !!on;
          if (Array.isArray(data.watched)) data.watched = on ? data.watched.filter(function (x) { return x !== id; }).concat([id]) : data.watched.filter(function (x) { return x !== id; });
        }
        if (!on) toast("Unfollowed");
      }
      else if (st !== 200) toast(st === 409 && j && j.error === "limit" ? "Following " + FOCUS_MAX + " already. Unfollow one first." : st === 403 ? "Following is not allowed here" : st < 0 ? "Obsidian is not reachable" : st === 404 || st === 501 ? "Following needs a newer moduleONE" : "Couldn't change Following.");
      render();
      setTimeout(poll, 200);
    });
  }

  /* the dial (K0-56): one per watched agent. The ring measures what the agent's data gives — the running workflow's steps, else its
     task list, else the time it works (the ring goes round once an hour over twelve marks); phases or the current task under it, the step,
     the tool and the time. Done = a green ring with Next/Open and OK; waiting = the amber ring with Answer. Built once per agent and
     updated in place, so the ring travels between values instead of jumping */
  var fxEl = $("fx"), fdotsEl = $("fdots"), fneedEl = $("fneed"), RING_C = 2 * Math.PI * 140;
  var FD_HTML = (function () {
    var k, ticks = "";
    for (k = 0; k < 12; k++) ticks += '<circle class="fk" cx="' + (154 + 112 * Math.sin(k * Math.PI / 6)).toFixed(1) + '" cy="' + (154 - 112 * Math.cos(k * Math.PI / 6)).toFixed(1) + '" r="' + (k % 3 ? 2.5 : 3.5) + '"/>';
    return '<div class="fr" role="button" aria-label="Open the session"><i class="fg"></i><svg viewBox="0 0 308 308" aria-hidden="true">' + ticks + '<circle class="ft" cx="154" cy="154" r="140"/>' +
      '<circle class="fp" cx="154" cy="154" r="140" transform="rotate(-90 154 154)" stroke-dasharray="' + RING_C.toFixed(1) + " " + RING_C.toFixed(1) + '" stroke-dashoffset="' + RING_C.toFixed(1) + '"/>' +
      '<g class="fhg"><circle class="fhh" cx="154" cy="14" r="17"/><circle class="fhd" cx="154" cy="14" r="7"/></g></svg>' +
      '<div class="fc"><div class="fvr"><b class="fv"></b><i class="fxn"></i></div><span class="fl"></span></div></div>' +
      '<div class="fn"><span class="br"></span><span class="t"></span></div><div class="fs"></div><div class="fph"></div><div class="fm"></div><div class="fb"></div>';
  })();
  function setH(el, html) { if (el && el._h !== html) { el.innerHTML = html; el._h = html; } }
  function setT(el, t) { if (el && el.textContent !== t) el.textContent = t; }
  function dialMin(ms) {
    var s = Math.max(0, Math.floor(ms / 1000)), m = Math.floor(s / 60), h = Math.floor(m / 60);
    return h ? h + "h " + ("0" + (m % 60)).slice(-2) : m ? m + "m" : s + "s";
  }
  function fdStart(a) { return a && a.elapsedMs != null && isFinite(a.elapsedMs) ? data.now - a.elapsedMs : null; }
  /* the workflow the dial follows (FOCUS-WF 14.11): the running run; else the newest ended one — its end (done, or failed / stopped) stays
     on the dial until OK, unless a later turn of the agent (a prompt more than a minute after the end; the summary turn the run's result
     starts comes within seconds) leaves it behind. Fields of GET /api/agents workflows[]: state, total, done, phases [{title, total, done,
     running}], running [{tool}], name, startedAt, updatedAt; optional outcome (completed | failed | killed) and endedAt from the run's record */
  function wfFocus(a) {
    var ws = a && Array.isArray(a.workflows) ? a.workflows.filter(function (w) { return w && typeof w === "object" && +w.total > 0; }) : [], i, w = null;
    // several runs: the running run with the freshest activity (updatedAt; a tie keeps the daemon's order)
    for (i = 0; i < ws.length; i++) if (ws[i].state === "running" && (!w || (+ws[i].updatedAt || +ws[i].startedAt || 0) > (+w.updatedAt || +w.startedAt || 0))) w = ws[i];
    if (w) return { w: w, end: null, at: 0 };
    var endOf = function (x) { return +x.endedAt || +x.updatedAt || 0; };
    for (i = 0; i < ws.length; i++) if ((ws[i].state === "done" || ws[i].state === "stopped") && (!w || endOf(ws[i]) > endOf(w))) w = ws[i];
    if (!w) return null;
    var at = endOf(w), t0 = fdStart(a);
    if (a.group === "working" && t0 != null && t0 > at + 60000) return null;
    return { w: w, end: w.state === "stopped" || w.outcome === "failed" || w.outcome === "killed" ? "fail" : "ok", at: at };
  }
  /* how many runs the dial stands for: the running ones and the ends not seen yet. The ledger (workflowEnds
     of the host read, seenAt) says what is seen; without it (an older daemon, a plain board) a finished end counts for 10 minutes, as
     the widget's end mark clears itself, and a failed or stopped one counts until it leaves workflows[] (the widget never clears it alone). Shown as a small "×N" by the phase number only when N > 1 */
  function wfCount(a) {
    var ws = a && Array.isArray(a.workflows) ? a.workflows.filter(function (w) { return w && typeof w === "object" && +w.total > 0; }) : [];
    var led = data && Array.isArray(data.workflowEnds) ? data.workflowEnds : null, now = data && +data.now || Date.now(), n = 0;
    ws.forEach(function (w) {
      if (w.state === "running") { n++; return; }
      if (w.state !== "done" && w.state !== "stopped") return;
      var e = led && w.id ? led.filter(function (x) { return x && x.id === w.id; })[0] : null;
      var bad = w.state === "stopped" || w.outcome === "failed" || w.outcome === "killed";
      if (e) { if (!e.seenAt) n++; } else if (!led && (bad || now - (+w.endedAt || +w.updatedAt || 0) < 600000)) n++;
    });
    return n;
  }
  // phases with a title; the current one as the widget counts it (WidgetWorkflow.currentPhase): the first with a running agent, else the
  // number of closed phases; stop = the phase a run that ended badly stopped in (the first started and not closed one)
  function wfPhase(w) {
    var phs = (Array.isArray(w.phases) ? w.phases : []).filter(function (p) { return p && typeof p.title === "string" && p.title; }), cur = -1, closed = 0, stop = -1;
    phs.forEach(function (p, i) { if (cur < 0 && p.running > 0) cur = i; if (p.total > 0 && p.done >= p.total) closed++; else if (stop < 0 && p.total > 0) stop = i; });
    return { phs: phs, cur: cur, n: phs.length, idx: cur >= 0 ? cur + 1 : closed, stop: stop };
  }
  function wfFrac(P) {
    var closed = 0, part = 0;
    P.phs.forEach(function (p, i) { if (p.total > 0 && p.done >= p.total) closed++; else if (i === P.cur && p.total > 0) part = Math.max(0, Math.min(1, p.done / p.total)); });
    return Math.min(1, (closed + part) / P.n);
  }
  function clipT(t, n) { t = String(t || ""); return t.length > n ? t.slice(0, n - 1) + "…" : t; }
  function fdFill(el, a, n) {
    var st = a.group === "done" ? "done" : a.group === "needs" ? "needs" : a.group === "working" ? "work" : "rest";
    var wx = wfFocus(a), wend = wx && wx.end ? wx : null, W = wx ? wx.w : null, tk = tasksOf(a);
    // a running workflow keeps the dial on its progress whatever the session's own turn says (it may have ended: the run goes on in the
    // background); its end stays as done or failed until OK. A question of the agent comes first
    if (W && st !== "needs") st = wend ? (wend.end === "fail" ? "fail" : "done") : "work";
    var cls = "fd s-" + st;
    if (el.className !== cls) el.className = cls;
    var t0 = fdStart(a), frac = 0, val = "", lab = "", ph = "", time = false, wstep = "", wmeta = "", P = null, dn = 0, tot = 0;
    if (W) {
      // the number = the phase, as the widget at the notch shows it ("2/4"); the ring = the phases closed plus the current one's share,
      // so it never runs back when the next phase starts its agents (the subagents counted together would: 4/5 → 6/9); no phases = subagents
      P = wfPhase(W); tot = Math.max(1, Math.floor(+W.total) || 0); dn = Math.max(0, Math.min(tot, Math.floor(+W.done) || 0));
      frac = P.n ? wfFrac(P) : dn / tot;
      if (P.n) { val = P.idx + "/" + P.n; lab = P.n > 1 ? "phases" : "phase"; } else { val = dn + "/" + tot; lab = "agents"; }
      var from = Math.max(0, Math.min(P.cur < 0 ? 0 : P.cur - 1, P.n - 3));
      ph = P.phs.slice(from, from + 3).map(function (p, i) {
        var done = p.total > 0 && p.done >= p.total, on = from + i === P.cur, tt = clipT(p.title, 16);
        return '<span class="' + (on ? "on" : done ? "ok" : "") + '">' + (done ? "<b>✓</b>" : "") + esc(tt) + (on ? " <em>" + p.done + "/" + p.total + "</em>" : "") + "</span>";
      }).join("");
      var cp = P.cur >= 0 ? P.phs[P.cur] : null, r0 = Array.isArray(W.running) && W.running[0] && typeof W.running[0].tool === "string" ? W.running[0].tool : "";
      wstep = (cp ? '<span class="p">' + esc(clipT(cp.title, 24)) + "</span>" + esc(cp.done + "/" + cp.total + " agents") : esc(dn + "/" + tot + " agents")) + (r0 ? esc(" · " + r0) : "");
      wmeta = esc(clipT(W.name || "workflow", 32)) + " · " + dn + "/" + tot + " agents";
    } else if (tk) {
      frac = tk.done / tk.total; val = tk.done + "/" + tk.total; lab = "tasks";
      if (tk.current) ph = '<span class="on">▸ ' + esc(tk.current.length > 48 ? tk.current.slice(0, 47) + "…" : tk.current) + "</span>";
    } else {
      time = true;
      var el0 = t0 != null ? Date.now() - t0 : 0;
      frac = (el0 % 3600000) / 3600000; val = dialMin(el0); lab = st === "work" ? "working" : "quiet";
    }
    var at = data.now - (a.ageMs == null ? 0 : a.ageMs), d = detailParts(a), step;
    if (st === "done" && !wend) { frac = 1; val = "Done"; lab = a.elapsedMs != null && isFinite(a.elapsedMs) ? "took " + fmtEl(a.elapsedMs) : "finished"; }
    if (wend && st !== "needs") {
      var how = wend.end === "ok" ? "Finished" : W.outcome === "failed" ? "Failed" : "Stopped";
      if (wend.end === "ok") { frac = 1; val = "Done"; } else val = how;
      lab = "workflow";
      step = how + " at " + esc(hhmm(wend.at || at)) + " · " + (!P.n ? "" : wend.end === "ok" || P.stop < 0 ? P.idx + "/" + P.n + " phases · " : "phase " + (P.stop + 1) + "/" + P.n + " · ") + dn + "/" + tot + " agents";
    } else if (st === "needs") { val = "✱"; lab = "needs you"; }
    if (!(wend && st !== "needs")) step = st === "done" ? "Finished at " + esc(hhmm(at)) + (d.text ? " · " + esc(d.text) : "")
      : W && st === "work" ? wstep
      : (d.pf[0] ? '<span class="p ' + d.pf[1] + '">' + esc(d.pf[0]) + "</span>" : "") + esc(d.text || (st === "work" ? "working…" : ""));
    el._time = time && st === "work" ? t0 : null;
    var bb = window.BoardBrands, bt = bb ? bb.of(a) : "", meta = W ? wmeta : esc(metaOf(a) || (bt ? bb.name(bt) : "") || a.where || "");
    // a running workflow counts from its own start (the row's elapsedMs while the run keeps it working)
    var mt0 = W && !wend && +W.startedAt > 0 ? +W.startedAt : t0;
    if (st === "work" && mt0 != null) meta += (meta ? " · " : "") + '<span data-el="' + (Math.round(mt0 / 1000) * 1000) + '"></span>';
    var btns = st === "done" || st === "fail"
      ? (n > 1 ? '<span class="bt" data-fact="next">Next</span>' : '<span class="bt" data-fact="open">Open</span>') + '<span class="bt pri" data-fact="ok">OK</span>'
      : st === "needs" ? '<span class="bt pri" data-fact="answer">Answer</span>' : "";
    var q = function (s) { return el.querySelector(s); };
    fdRing(el, frac);
    var wn = W && st !== "needs" ? wfCount(a) : 0;
    setT(q(".fv"), val); setT(q(".fl"), lab); setT(q(".fxn"), wn > 1 ? "×" + wn : "");
    setH(q(".fn .br"), bt ? bb.svg(bt) : "");
    setT(q(".fn .t"), a.name || a.id);
    setH(q(".fs"), step); setH(q(".fph"), ph); setH(q(".fm"), meta); setH(q(".fb"), btns);
  }
  function fdRing(el, frac) {
    frac = Math.max(0, Math.min(1, frac || 0));
    var off = (RING_C * (1 - frac)).toFixed(1), rot = "rotate(" + (frac * 360).toFixed(1) + "deg)", fp = el.querySelector(".fp"), hg = el.querySelector(".fhg");
    if (fp && fp.getAttribute("stroke-dashoffset") !== off) fp.setAttribute("stroke-dashoffset", off);
    if (hg && hg.style.transform !== rot) hg.style.transform = rot;
  }
  // the time ring and its number move with the clock (the 1 s tick): only dials that measure time
  function focusTick() {
    if (!isFocus()) return;
    Array.prototype.forEach.call(fxEl.children, function (el) {
      if (el._time == null) return;
      var ms = Date.now() - el._time;
      fdRing(el, (ms % 3600000) / 3600000);
      setT(el.querySelector(".fv"), dialMin(ms));
    });
  }
  function isFocus() { return focusOn && tab === "agents" && !ambient && watchedIds().length > 0; }
  function focusEnter(id) {
    focusOn = true; focusWant = id || null;
    revealClose(); closeSheet(); cfmClose();
    if (tab !== "agents") setTab("agents");
    if (ambient) setAmbient(false); else applyView();
    renderFocus();
  }
  function renderFocus() {
    var ids = watchedIds();
    // the dial ends when nobody is watched any more — not when a watched row is off the board for a while (it comes back to the dial)
    if (!ids.length && focusOn && !watchedRaw().length) { focusOn = false; applyView(); }
    if (!isFocus()) return;
    var have = {};
    Array.prototype.forEach.call(fxEl.children, function (el) { have[el.dataset.fid] = el; });
    ids.forEach(function (id, i) {
      var el = have[id];
      delete have[id];
      if (!el) { el = document.createElement("div"); el.className = "fd"; el.dataset.fid = id; el.innerHTML = FD_HTML; }
      if (fxEl.children[i] !== el) fxEl.insertBefore(el, fxEl.children[i] || null);
      fdFill(el, focusRow(id), ids.length);
    });
    Object.keys(have).forEach(function (k) { have[k].remove(); });
    if (focusWant) { var wi = ids.indexOf(focusWant); if (wi >= 0) focusIdx = wi; focusWant = null; fxEl.scrollLeft = focusIdx * 720; }
    if (focusIdx > ids.length - 1) { focusIdx = ids.length - 1; fxEl.scrollLeft = focusIdx * 720; }
    focusChrome(ids);
    tick();
  }
  // the dots (two and up; one watched: a quiet WATCHING label) and the corner chip: another agent that waits for the owner
  function focusChrome(ids) {
    ids = ids || watchedIds();
    var dots = ids.length > 1 ? ids.map(function (id, i) { return '<i data-fi="' + i + '" class="' + (i === focusIdx ? "on" : "") + '" role="button" aria-label="' + esc((focusRow(id) || {}).name || id) + '"></i>'; }).join("") : '<span class="lb">Following</span>';
    setH(fdotsEl, dots);
    var cur = ids[focusIdx], cr = cur ? focusRow(cur) : null, csid = cr && cr.sessionId;
    var need = data ? data.agents.filter(function (a) { return a.group === "needs" && !a.closed && !a.empty && a.id !== cur && !(csid && a.sessionId === csid) && !archHidden(a); }) : [];
    need.sort(function (x, y) { return (hookReq(x) ? 0 : 1) - (hookReq(y) ? 0 : 1); });
    fneedEl.dataset.id = need.length ? need[0].id : "";
    fneedEl.classList.toggle("on", need.length > 0);
    setT($("fneed-t"), need.length ? need.length + (need.length === 1 ? " needs you" : " need you") : "");
  }
  fxEl.addEventListener("scroll", function () {
    var i = Math.round(fxEl.scrollLeft / 720);
    if (i !== focusIdx) { focusIdx = i; focusChrome(null); }
  }, { passive: true });
  function focusGo(i) {
    focusIdx = i;
    var reduce = window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches;
    try { fxEl.scrollTo({ left: i * 720, behavior: reduce ? "auto" : "smooth" }); } catch (err) { fxEl.scrollLeft = i * 720; }
    focusChrome(null);
  }
  // the owner's way to a waiting agent from the dial or the alarm: its open question, else its row in the list
  function answerAgent(id) {
    var a = agentById(id);
    if (!a) return;
    if (hookReq(a) && askReopen(id)) return;
    if (askCur && askCur.aid === id) return;
    focusOn = false; setHome(false); applyView();
    goTo(id);
  }
  function focusAct(el) {
    var fd = el.closest(".fd"), id = fd ? fd.dataset.fid : null, ids = watchedIds();
    press(el);
    if (!id) return;
    if (el.dataset.fact === "ok") watchSet(id, false, false);
    else if (el.dataset.fact === "next") focusGo((ids.indexOf(id) + 1) % Math.max(1, ids.length));
    else if (el.dataset.fact === "open") openAgent(id, null);
    else if (el.dataset.fact === "answer") answerAgent(id);
  }

  /* the alarm (K0-55): the daemon's unacknowledged alarms, oldest first, one at a time over everything; a tap acknowledges it (POST
     /api/alarm/ack) — a finished agent opens its Done dial, a waiting one its question */
  var alarmEl = $("alarm");
  function alarmKey(x) { return x.id + "|" + x.kind + "|" + x.at; }
  function alarmList() {
    if (!data || !Array.isArray(data.alarms)) return [];
    var live = {}, out = data.alarms.filter(function (x) {
      if (!x || !idStr(x.id) || (x.kind !== "done" && x.kind !== "needs")) return false;
      live[alarmKey(x)] = 1;
      return !alarmAcked[alarmKey(x)];
    });
    Object.keys(alarmAcked).forEach(function (k) { if (!live[k] && Date.now() - alarmAcked[k] > 10000) delete alarmAcked[k]; });
    return out.sort(function (x, y) { return (+x.at || 0) - (+y.at || 0); });
  }
  function alarmShown() { return !!alarmCur; }
  function renderAlarm() {
    // TEMPO: a green "Done" stays on the whole screen for END_FULL_MS, then it is the corner chip's (renderEndMark)
    var list = alarmList().filter(function (y) { return !(alarmGreen(y) && endFolded("a|" + alarmKey(y))); }), x = list[0] || null;
    if (!x) { if (alarmCur) { alarmCur = null; alarmEl.classList.remove("on"); } return; }
    var fresh = !alarmCur || alarmKey(alarmCur) !== alarmKey(x);
    alarmCur = x;
    if (fresh) { revealClose(); if (ambient) wake(); }
    var a = focusRow(x.id) || agentById(x.id), bb = window.BoardBrands, bt = a && bb ? bb.of(a) : "", done = x.kind === "done";
    // the watched agent's workflow ended badly: the alarm says so (red), not "Done" (FOCUS-WF)
    var wx = done && a ? wfFocus(a) : null, fail = !!(wx && wx.end === "fail"), how = fail ? (wx.w.outcome === "failed" ? "Workflow failed" : "Workflow stopped") : "";
    var dur = done && a && a.elapsedMs != null && isFinite(a.elapsedMs) ? "worked " + fmtEl(a.elapsedMs) : "", at = isFinite(+x.at) && +x.at > 0 ? (done ? "finished " : "asked ") + hhmm(+x.at) : "";
    setH(alarmEl, '<div class="aq">' + (list.length > 1 ? "1 of " + list.length : "") + '</div><div class="ar"><b>' + (fail ? "!" : done ? "✓" : "✱") + "</b></div>" +
      '<div class="ak">' + (fail ? how : done ? "Done" : "Needs you") + '</div><div class="an">' + (bt ? '<span class="br">' + bb.svg(bt) + "</span>" : "") + '<span class="t">' + esc(a ? a.name || a.id : x.id) + "</span></div>" +
      '<div class="at">' + esc([dur, at].filter(Boolean).join(" · ")) + '</div><div class="ah">' + (fail ? "Tap to dismiss" : done ? "Tap to open" : "Tap to answer") + "</div>");
    var cls = "on k-" + (fail ? "fail" : x.kind);
    if (alarmEl.className !== cls) alarmEl.className = cls;
  }
  function alarmTap() {
    var x = alarmCur;
    if (!x) return;
    alarmAcked[alarmKey(x)] = Date.now();
    alarmCur = null; alarmEl.classList.remove("on");
    post("/api/alarm/ack", { id: x.id });
    if (x.kind === "needs") answerAgent(x.id);
    // TEMPO: the green "Done" takes the owner to the agent's session (the row's jump); its end on the dial folds into the corner chip
    else if (alarmGreen(x)) { endFold("d|" + x.id); var ar = focusRow(x.id) || agentById(x.id); openAgent(ar ? ar.id : x.id, null); }
    else if (isWatched(x.id)) focusEnter(x.id);
    renderAlarm(); renderEndMark();
    petEvent("alarm-ack");
  }
  alarmEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); e.stopPropagation(); });

  /* TEMPO (16.11: a tap on the timer, green or orange, takes you to the agent's session; the green end must not keep covering the board).
     The green end = the
     "Done" alarm (#alarm.k-done over everything) and a watched agent's dial in its green end (.fd.s-done: a finished turn, or a run's
     end waiting for OK). Both stay on the whole screen for END_FULL_MS from the first look, then fold into the corner chip (#endmk) until
     OK — the dial steps aside to the board (or to another live dial), a run's end no longer pulls the board back. A tap on the full
     alarm, on the chip's name and on a dial's ring (orange while it works, green at its end) opens the agent's session through the row's
     jump (openAgent: POST /api/focus {id, resume}). A question (amber) and a failed or stopped run (red) keep their full screens */
  var END_FULL_MS = 10000, endSeen = {}, endGone = {}, endBoot = true, endMkCur = null, endMkEl = $("endmk");
  // the green end of a watched agent's dial (fdFill's "done"): no question, and either the run ended well or (no run) the turn is done
  function dialGreen(a) {
    if (!a || a.group === "needs") return null;
    var wx = wfFocus(a);
    if (wx) return wx.end === "ok" ? { at: +wx.at || 0 } : null;
    return a.group === "done" ? { at: data.now - (a.ageMs == null ? 0 : a.ageMs) } : null;
  }
  // a "Done" alarm that is not a failed run's (that one is red and keeps its screen)
  function alarmGreen(x) {
    if (!x || x.kind !== "done") return false;
    var a = focusRow(x.id) || agentById(x.id), wx = a ? wfFocus(a) : null;
    return !(wx && wx.end === "fail");
  }
  // first look at an end; after a (re)load an end older than END_FULL_MS is folded at once (the module app reloads the page)
  function endSince(k, at) {
    if (endSeen[k] == null) endSeen[k] = endBoot && at > 0 ? Date.now() - Math.max(0, data.now - at) : Date.now();
    return endSeen[k];
  }
  function endFolded(k) { return endSeen[k] != null && Date.now() - endSeen[k] >= END_FULL_MS; }
  function endFold(k) { if (endSeen[k] == null || !endFolded(k)) endSeen[k] = Date.now() - END_FULL_MS; }
  // the watched agents whose dial is worth the screen: all but the folded green ends
  function dialLive() {
    return watchedIds().filter(function (id) { return !(dialGreen(focusRow(id)) && endFolded("d|" + id)); });
  }
  function endUpdate() {
    if (!data) return;
    var live = {}, ids = watchedIds(), fold = false;
    ids.forEach(function (id) { var g = dialGreen(focusRow(id)); if (g) { live["d|" + id] = 1; endSince("d|" + id, g.at); } });
    alarmList().forEach(function (x) { if (alarmGreen(x)) { var k = "a|" + alarmKey(x); live[k] = 1; endSince(k, +x.at || 0); } });
    Object.keys(endSeen).forEach(function (k) { if (!live[k]) { delete endSeen[k]; delete endGone[k]; } });
    endBoot = false;
    // a green dial that has just folded: the board steps off the dial — to another live dial, else back to where it was
    ids.forEach(function (id) { var k = "d|" + id; if (live[k] && endFolded(k) && !endGone[k]) { endGone[k] = 1; fold = true; } });
    if (!fold || !isFocus()) return;
    var on = dialLive();
    if (!on.length) { focusOn = false; applyView(); }
    else if (on.indexOf(ids[focusIdx]) < 0) focusGo(ids.indexOf(on[0]));
  }
  // the chip's agents: the green dial ends and the folded green alarms, newest first (one per agent)
  function endItems() {
    var by = {}, out = [];
    watchedIds().forEach(function (id) { var a = focusRow(id), g = dialGreen(a); if (g) by[id] = { id: id, row: a, at: g.at, alarm: null, watched: true }; });
    alarmList().forEach(function (x) {
      if (!alarmGreen(x) || !endFolded("a|" + alarmKey(x))) return;
      var it = by[x.id] || (by[x.id] = { id: x.id, row: focusRow(x.id) || agentById(x.id), at: +x.at || 0, alarm: null, watched: isWatched(x.id) });
      it.alarm = x;
    });
    Object.keys(by).forEach(function (k) { out.push(by[k]); });
    return out.sort(function (x, y) { return y.at - x.at; });
  }
  function renderEndMark() {
    var items = data && !ambient && !isFocus() && !alarmShown() ? endItems() : [], it = items[0] || null;
    endMkCur = it;
    stage.classList.toggle("endmk", !!it);
    if (window.BoardHome) window.BoardHome.endMark = !!it;
    if (!it) return;
    setT($("endmk-t"), (it.row ? it.row.name || it.row.id : it.id) + (items.length > 1 ? " +" + (items.length - 1) : ""));
  }
  function endTick() { if (!data) return; endUpdate(); renderAlarm(); renderEndMark(); }
  function endAck(it) { if (it.alarm) { alarmAcked[alarmKey(it.alarm)] = Date.now(); post("/api/alarm/ack", { id: it.alarm.id }); } }
  // the chip: the name opens the session (the alarm counts as seen; a watched end stays until OK), OK confirms like the dial's OK
  function endMarkAct(el) {
    var it = endMkCur;
    press(el);
    if (!it) return;
    endAck(it);
    if (el.dataset.emk === "open") openAgent(it.row ? it.row.id : it.id, null);
    else if (it.watched) watchSet(it.id, false, false);
    renderEndMark();
  }
  // the dial's ring: the session of its agent (orange while it works, green at its end); a question goes to its Answer
  function dialJump(fr) {
    var fd = fr.closest(".fd"), id = fd ? fd.dataset.fid : null, a = id ? focusRow(id) : null;
    if (!a) return;
    press(fr);
    if (a.group === "needs") { answerAgent(a.id); return; }
    if (dialGreen(a)) endFold("d|" + id);
    openAgent(a.id, null);
  }
  endMkEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); e.stopPropagation(); });

  /* the superagent's actions (K0-58): a plan may carry {kind:"close", ids} and {kind:"watch", id, on}, already done by the daemon. The
     daemon may do only part of it: a working agent needs the card on the board, a row without a confirmed process cannot be closed,
     a watch can hit the limit. Its reply says what really happened — undo:{closeId, ids, at} (the closes under way, or null) and
     actionResults:[{kind, id, ok, error?}] — and only that counts here; the plan's own ids are just what was asked */
  function undoIdOf(x) {
    if (!x || typeof x !== "object") return null;
    if (idStr(x.closeId)) return x.closeId;
    if (idStr(x.undo)) return x.undo;
    if (x.undo && typeof x.undo === "object" && idStr(x.undo.closeId)) return x.undo.closeId;
    return null;
  }
  function actionOutcome(p, j) {
    var acts = p && Array.isArray(p.actions) ? p.actions : j && Array.isArray(j.actions) ? j.actions : [];
    var res = j && Array.isArray(j.actionResults) ? j.actionResults : [];
    var o = { n: 0, asked: [], closed: [], closeId: null, working: [], noproc: [], failed: [], watch: [], watched: null };
    var cres = {}, wres = {}, want = {}, wids = [];
    res.forEach(function (r) {
      if (!r || typeof r !== "object" || !idStr(r.id)) return;
      if (r.kind === "close") r.id.split(",").forEach(function (k) { if (idStr(k)) cres[k] = r; });   // the daemon without the focus round answers per action, ids joined
      else if (r.kind === "watch") wres[r.id] = r;
    });
    acts.forEach(function (x) {
      if (!x || typeof x !== "object") return;
      if (x.kind === "close" && Array.isArray(x.ids)) { o.n++; x.ids.forEach(function (id) { if (idStr(id) && o.asked.indexOf(id) < 0) o.asked.push(id); }); }
      else if (x.kind === "watch" && idStr(x.id)) { o.n++; if (wids.indexOf(x.id) < 0) wids.push(x.id); want[x.id] = x.on !== false; }
    });
    // closed = the undo handle's ids (the daemon's own list); without a handle, the results that say ok — never the plan's ids
    var u = j && j.undo && typeof j.undo === "object" ? j.undo : null;
    if (u && idStr(u.closeId) && Array.isArray(u.ids)) { o.closeId = u.closeId; u.ids.forEach(function (id) { if (idStr(id) && o.closed.indexOf(id) < 0) o.closed.push(id); }); }
    else o.asked.forEach(function (id) { if (cres[id] && cres[id].ok === true) o.closed.push(id); });
    if (!o.closeId && o.closed.length) o.closeId = undoIdOf(j);
    o.asked.forEach(function (id) {
      if (o.closed.indexOf(id) >= 0) return;
      var e = cres[id] ? cres[id].error : null;
      (e === "needs-confirm" ? o.working : e === "no-process" ? o.noproc : o.failed).push(id);
    });
    wids.forEach(function (id) { var r = wres[id]; o.watch.push({ id: id, on: want[id], ok: !!r && r.ok === true, error: r && typeof r.error === "string" ? r.error : r ? "" : "unavailable" }); });
    if (j && Array.isArray(j.watched)) o.watched = j.watched.filter(idStr);
    return o;
  }
  function actNames(ids) { var a = ids.slice(0, 2).map(function (id) { var x = agentById(id); return x ? x.name || x.id : id; }); return a.join(", ") + (ids.length > 2 ? " +" + (ids.length - 2) : ""); }
  // the honest line for the chat: what was done, and what was left and why; ok = nothing was left
  function actionSay(o) {
    var t = [];
    if (o.closed.length) t.push("Closed " + actNames(o.closed) + ".");
    if (o.working.length) t.push("Still working: " + actNames(o.working) + " — close from the list.");
    if (o.noproc.length) t.push("No process to close: " + actNames(o.noproc) + ".");
    if (o.failed.length) t.push("Could not close: " + actNames(o.failed) + ".");
    o.watch.forEach(function (w) {
      var nm = actNames([w.id]);
      if (w.ok) t.push((w.on ? "Following " : "Unfollowed ") + nm + ".");
      else t.push(w.error === "limit" ? "Following " + FOCUS_MAX + " already — " + nm + " not added." : w.error === "unknown" ? nm + " is not on the board." : "Could not " + (w.on ? "follow " : "unfollow ") + nm + ".");
    });
    var bad = o.working.length + o.noproc.length + o.failed.length + o.watch.filter(function (w) { return !w.ok; }).length;
    return { text: t.join(" "), ok: bad === 0 };
  }
  function planActions(p, j) {
    var o = actionOutcome(p, j);
    if (!o.n) return null;
    if (o.watched && data) data.watched = o.watched;
    else o.watch.forEach(function (w) { if (w.ok) watchOver[w.id] = { on: w.on, at: Date.now() }; });
    var left = o.asked.length - o.closed.length, w0 = o.watch[0];
    if (o.closed.length && o.closeId) { closingLocal[o.closeId] = { ids: o.closed.slice(), at: Date.now() }; closeToast(o.closeId, o.closed.length, o.asked.length); }
    else if (o.closed.length) toast("Closed " + o.closed.length + (left > 0 ? " of " + o.asked.length : ""), null, 3500);
    else if (o.asked.length) toast(o.working.length ? (o.working.length > 1 ? o.working.length + " still working — close from the list" : "Still working — close it from the list") : o.noproc.length ? "No process to close" : "Nothing closed", null, 3500);
    else if (w0) toast(w0.ok ? (w0.on ? "Following " : "Unfollowed ") + actNames([w0.id]) : w0.error === "limit" ? "Following " + FOCUS_MAX + " already" : "Couldn't change Following.", null, 3000);
    render(); setTimeout(poll, 250);
    return o;
  }

  /* ---------- NOC-B · projects (K0-60…K0-65, WP-NOC K.3–K.9): the daemon groups the agents into projects (a repo's root, a big folder of the
     Desktop, a folder, or a manual group) and is the only source of them — the board never works one out. Every field is optional: without
     data.projects the list has no Projects order and looks as before; without data.spawn New agent says why it cannot start. Per row
     project {id, label} | null, branch, canInterrupt; at the top projects[] (already in the daemon's order) and spawn {available, providers,
     targets, hosts, maxPromptChars, rate}. Routes: POST /api/spawn {project, prompt?, provider, target:"auto", confirm:true} (only from the start
     card's Start), POST /api/interrupt {id} (Stop turn, an Esc to the host's terminal), POST /api/close for Close done. Texts stay English ---------- */
  var PH_H = 62, PJ_DAY = 86400000, idleOpenP = {}, projId = null, spawnCur = null, interrupting = {};
  var projEl = $("proj"), pjList = $("pj-list"), spwEl = $("spw");
  // Glauka on the start card (#perch in #spw-f): a hold records the first message, as the medallion does ("task"); a short tap latches
  spwEl.addEventListener("pointerdown", function (e) { var el = e.target.closest ? e.target.closest("#spw .amic") : null; if (el && spawnCur && !spawnCur.busy) micDownOn(el, e, "task"); });
  spwEl.addEventListener("pointerup", micUp);
  spwEl.addEventListener("pointercancel", micUp);
  var PJ_STATES = { needs: 1, stuck: 1, working: 1, done: 1, idle: 1, empty: 1 };
  function pidOk(x) { return typeof x === "string" && /^[pg]_[0-9a-f]{8}$/.test(x); }
  function projOf(a) { var p = a && a.project; return p && typeof p === "object" && pidOk(p.id) ? p : null; }
  function projsOn() { return !!(data && Array.isArray(data.projects)); }
  function projList() {
    if (!projsOn()) return null;
    return data.projects.filter(function (p) { return p && typeof p === "object" && pidOk(p.id) && typeof p.label === "string"; });
  }
  function projById(id) { var l = projList() || []; for (var i = 0; i < l.length; i++) if (l[i].id === id) return l[i]; return null; }
  // the order the list really uses: Projects only while the daemon sends projects (an older one: Recent)
  function listSort() { var s = cfg.list.sort; return s === "project" && !projsOn() ? "recent" : s; }
  // Settings › List › Projects: posted with its status; an older daemon refuses the value (400) and the board goes back to the last order
  function setListSort(v) {
    var prev = cfg.list.sort, body = { list: { sort: v } };
    mergeCfg(body); cfgSetAt = Date.now(); lsSet("mc-dock-cfg", JSON.stringify(cfg));
    postJ("/api/settings", body, function (st) {
      if (st === 400 && cfg.list.sort === v) {
        cfg.list.sort = prev === v ? "recent" : prev; lsSet("mc-dock-cfg", JSON.stringify(cfg));
        if (tab === "settings") renderSettings();
        if (data) render();
      }
      setTimeout(poll, 250);
    });
  }
  function pjCount(p, k) { var c = p && p.counts; return c && isFinite(c[k]) ? Math.max(0, Math.floor(+c[k])) : 0; }
  function pjBranch(p) { return p && typeof p.branch === "string" && p.branch ? p.branch : ""; }
  function pjMeta(p) { var n = pjCount(p, "open"); return n ? (pjBranch(p) ? pjBranch(p) + " · " : "") + n : "No agents"; }
  function pjState(p) { return p && PJ_STATES[p.state] ? p.state : "idle"; }
  // the project's header (56 px, a tap opens the project screen): the state dot, the label, BRANCH · N on the right
  function pjHead(p, cont) {
    return { key: "h:p:" + p.id + (cont ? ":cont" : ""), h: PH_H, html: '<div class="ph s-' + pjState(p) + '" data-proj="' + esc(p.id) + '" role="button"><i class="pd"></i><span class="pn">' +
      esc(p.label) + '</span><span class="pm">' + esc(cont ? "cont." : pjMeta(p)) + "</span><em>›</em></div>" };
  }
  function irItem(key, n, open, tag) {
    return { key: key, h: IR_H, html: '<div class="ir' + (open ? " open" : "") + '" data-pidle="' + esc(tag) + '" role="button"><span class="gi">○</span><span>' + n + " idle</span><em>›</em></div>" };
  }
  // the Projects order of the list: each project in the daemon's order, its open rows by state, its idle ones folded ("N idle ›" per project,
  // K0-57), the rows without a project under Other, then the closed sessions as in the other orders
  function projUnits(units, closed) {
    var ps = projList() || [], by = {}, other = [], known = {};
    ps.forEach(function (p) { known[p.id] = 1; });
    ordered.forEach(function (a) { if (codexActionKey(a)) return; var q = projOf(a); if (q && known[q.id]) (by[q.id] = by[q.id] || []).push(a); else other.push(a); });
    function rows(arr, tag, cont) {
      var busy = arr.filter(function (a) { return a.group !== "idle"; }), idle = arr.filter(function (a) { return a.group === "idle"; });
      busy.forEach(function (a) { units.push({ g: "p", items: rowUnit(a, null, false), a: hookReq(a) ? a : null, cont: cont }); });
      if (!idle.length) return;
      var open = !!idleOpenP[tag];
      units.push({ g: "p", items: [irItem("i:idle:" + tag, idle.length, open, tag)], cont: cont });
      if (open) idle.forEach(function (a) { units.push({ g: "p", items: rowUnit(a, null, false), a: hookReq(a) ? a : null, cont: cont }); });
    }
    ps.forEach(function (p) {
      units.push({ hdr: true, g: "p", items: [pjHead(p, false)] });
      rows(by[p.id] || [], p.id, pjHead(p, true));
    });
    if (other.length) {
      var oh = function (cont) { return { key: "h:p:other" + (cont ? ":cont" : ""), h: PH_H, html: '<div class="ph oth"><span class="pn">Other</span><span class="pm">' + (cont ? "cont." : other.length) + "</span></div>" }; };
      units.push({ hdr: true, g: "p", items: [oh(false)] });
      rows(other, "other", oh(true));
    }
    if (closed.length) {
      units.push({ hdr: true, g: "closed", items: [{ key: "h:closed", h: SH_H, html: '<div class="sh closed">' + LABEL.closed + '<span class="c">' + closed.length + "</span></div>" }] });
      closed.forEach(function (a) { units.push({ g: "closed", items: rowUnit(a, null, false), a: null }); });
    }
  }
  // K.9 pt 7 (Recent / State): where the daemon's meta ends with the folder's name, the project's label takes its place; a project that is not
  // the folder itself (a group in the vault) is added at the end
  function metaOf(a) {
    var m = String(a.meta || ""), p = projOf(a);
    if (!p || !p.label || listSort() === "project") return m;
    var base = a.cwd ? String(a.cwd).replace(/\/+$/, "").split("/").pop() : "", parts = m ? m.split(" · ") : [];
    if (base && parts.length > 1 && parts[parts.length - 1] === base) { parts[parts.length - 1] = p.label; return parts.join(" · "); }
    if (base && p.label !== base) return m ? m + " · " + p.label : p.label;
    return m;
  }
  // a folder for the screen: the home folder as ~, a long path keeps its first and last two parts around "…"
  function tildePath(path) {
    var s = String(path || "").replace(/^\/Users\/[^\/]+(?=\/|$)/, "~");
    if (s.length <= 48) return s;
    var parts = s.split("/"), out = parts.slice(0, 2).join("/") + "/…/" + parts.slice(-2).join("/");
    return out.length <= 48 ? out : "…" + s.slice(-47);
  }

  /* the project screen (a tap on a header; the view band 120–632): the label, the folder and the branch, the counts, the open agents (a tap
     focuses, a hold opens the sheet — the list's own gestures) and the ones closed in the last 24 h (Resume as in the list); Back, New agent
     (the main action) and Close done (N). Back or the Agents tab leave it */
  function projOpen(id) {
    if (!projById(id)) return;
    projId = id;
    revealClose(); closeSheet();
    setHome(false);
    stage.classList.add("proj");
    pjList.scrollTop = 0; $("pj-a")._h = null;
    if (data) render();
  }
  function projClose() {
    if (!projId && !stage.classList.contains("proj")) return;
    projId = null;
    stage.classList.remove("proj");
  }
  function projMine(p) { return function (a) { var q = projOf(a); return !!q && q.id === p.id; }; }
  function projDone(p) { return ordered.filter(projMine(p)).filter(function (a) { return a.group === "done" && !rowClosing[a.id]; }).map(function (a) { return a.id; }); }
  function newAgentWhy(p) {
    var sp = spawnCaps();
    if (!sp) return "Starting agents needs a newer moduleONE";
    if (!sp.available) return "Open Obsidian on the Mac to start agents";
    if (!p || p.canSpawn === false) return "This project can't start agents";
    return "";
  }
  function renderProj() {
    if (!projId) return;
    var p = data ? projById(projId) : null;
    if (!p) { projClose(); return; }
    setT($("pj-t"), p.label);
    setT($("pj-w"), tildePath(p.cwd) + (pjBranch(p) ? " · " + pjBranch(p) : ""));
    var cs = [["needs", "waiting"], ["stuck", "stuck"], ["working", "working"], ["done", "done"], ["idle", "idle"]].map(function (k) { var n = pjCount(p, k[0]); return n ? n + " " + k[1] : ""; }).filter(Boolean);
    setT($("pj-c"), cs.length ? cs.join(" · ") : "no agents");
    var mine = projMine(p), open = ordered.filter(mine), now = data.now;
    var shut = data.agents.filter(function (a) {
      if (!a.closed || a.empty || archHidden(a) || !mine(a)) return false;
      var t = a.closedAt != null && isFinite(a.closedAt) ? +a.closedAt : lastActiveOf(a);
      return now - t <= PJ_DAY;
    }).sort(function (x, y) { return (y.closedAt || lastActiveOf(y)) - (x.closedAt || lastActiveOf(x)); });
    var items = [];
    open.forEach(function (a) { items = items.concat(rowUnit(a, null, false)); });
    if (shut.length) {
      items.push({ key: "h:pj:closed", h: SH_H, html: '<div class="sh closed">' + LABEL.closed + '<span class="c">' + shut.length + "</span></div>" });
      shut.forEach(function (a) { items = items.concat(rowUnit(a, null, false)); });
    }
    if (!items.length) items.push({ key: "pj:none", h: 0, html: '<div class="pje">No agents in this project yet</div>' });
    sync(pjList, items);
    var why = newAgentWhy(p), dn = projDone(p);
    var act = '<span class="bt" data-jact="back" role="button">Back</span><span class="bt pri' + (why ? " dis" : "") + '" data-jact="new" role="button">New agent</span>' +
      (dn.length ? '<span class="bt" data-jact="closedone" role="button">Close done (' + dn.length + ")</span>" : "");
    var pa = $("pj-a");
    if (pa._h !== act) { pa.innerHTML = act; pa._h = act; }
    projEl.classList.toggle("why", !!why);
    setT($("pj-s"), why);
  }
  function projAct(el) {
    var k = el.dataset.jact, p = projById(projId);
    press(el);
    if (k === "back") { projClose(); return; }
    if (!p) return;
    if (k === "new") {
      if (el.classList.contains("dis")) { toast(newAgentWhy(p) || "Can't start agents here", null, 3000); return; }
      spawnOpen({ project: p.id, label: p.label, prompt: "", from: "proj" });
      return;
    }
    if (k === "closedone") { var ids = projDone(p); if (ids.length) closeAgents(ids, false); }
  }

  /* the start card (from New agent, or from a plan the supervisor proposed): the project, Claude | Codex when both are there, the first message
     read-only (the medallion records it while the card is open: hold the owl), Cancel / Start. Nothing starts without Start; the agent never
     starts in an auto mode (the daemon builds the command, K0-62) */
  function spawnCaps() { var s = data && data.spawn; return s && typeof s === "object" ? s : null; }
  function spawnProviders(sp) {
    var l = sp && Array.isArray(sp.providers) ? sp.providers.filter(function (x) { return x === "claude" || x === "codex"; }) : [];
    return l.length ? l : ["claude"];
  }
  function spawnMax(sp) { var m = sp && isFinite(sp.maxPromptChars) && sp.maxPromptChars > 0 ? Math.floor(sp.maxPromptChars) : 2000; return Math.min(m, 2000); }
  // the first message as the daemon takes it (K.5): one line, no control characters, never an option ("-…"), at most maxPromptChars
  function spawnPrompt(s, max) { return String(s || "").replace(/\r?\n/g, " ").replace(/[\u0000-\u001f\u007f]/g, "").trim().replace(/^-+\s*/, "").slice(0, max).trim(); }
  function spawnOpen(o) {
    if (!o || !pidOk(o.project)) return;
    var pv = spawnProviders(spawnCaps());
    spawnClose();
    spawnCur = { project: o.project, label: typeof o.label === "string" ? o.label : "", prompt: String(o.prompt || ""), provider: pv.indexOf(o.provider) >= 0 ? o.provider : pv[0],
      from: o.from || "proj", err: "", busy: false, mic: "", cap: "" };
    revealClose(); closeSheet(); cfmClose();
    if (ambient) setAmbient(false);
    spwEl.classList.add("on"); stage.classList.add("spw");
    renderSpawn();
  }
  function spawnClose() {
    if (!spawnCur) return;
    if (rec && micFor === "task") recDiscard();
    if (vpend && vpend.which === "task") voiceCancel(vpend);
    if (dtake && dtake.which === "task") demoTakeEnd();
    spawnCur = null;
    spwEl.classList.remove("on"); stage.classList.remove("spw");
    perchPlace();
  }
  function spawnWhy(c) {
    var sp = spawnCaps(), p = projById(c.project), r = sp && sp.rate;
    if (!sp) return "Starting agents needs a newer moduleONE";
    if (!sp.available) return "Open Obsidian on the Mac to start agents";
    if (!p || p.canSpawn === false) return "This project can't start agents";
    if (r && r.remaining != null && isFinite(r.remaining) && r.remaining <= 0) return "No starts left for now. Try again later";
    return "";
  }
  function renderSpawn() {
    var c = spawnCur;
    if (!c) return;
    var sp = spawnCaps(), p = projById(c.project), pv = spawnProviders(sp), why = spawnWhy(c);
    if (p && p.label) c.label = p.label;
    if (pv.indexOf(c.provider) < 0) c.provider = pv[0];
    setT($("spw-pl"), c.label || "Project");
    var pc = "cp s-" + pjState(p);
    if ($("spw-p").className !== pc) $("spw-p").className = pc;
    var pvh = pv.length > 1 ? pv.map(function (x) {
      return '<span class="pv' + (x === c.provider ? " on" : "") + '" data-wact="pv" data-v="' + x + '" role="radio" aria-checked="' + (x === c.provider) + '">' + (x === "codex" ? "Codex" : "Claude") + "</span>";
    }).join("") : "";
    var pe = $("spw-pv");
    if (pe._h !== pvh) { pe.innerHTML = pvh; pe._h = pvh; }
    var f = $("spw-f"), txt = spawnPrompt(c.prompt, spawnMax(sp)), fh, fc, inner, live = voiceOk() || demoScript(), owl = perchCan(), tap = medMode === "tap";
    // no field anywhere (decision 19) and no bar: Glauka (#perch) with one line beside her — a caption, the take's caption, or
    // the take as a quote (the quote marks are the stylesheet's); she and the line are the hold target (spwEl's pointer handlers, "task")
    if (c.mic) { inner = esc(c.cap || (c.mic === "busy" ? "Transcribing…" : "Listening…")); fc = "cm rec"; }
    else if (txt) { inner = '<span class="tx">' + esc(txt) + "</span>"; fc = "cm said"; }
    else { inner = esc(!live ? "Starts without a first message" : (tap ? "Tap" : "Hold") + (owl ? " me" : "") + " and say the first message"); fc = "cm hint"; }
    // the row is built once per state; while a take runs only its line changes (the caption ticks every 250 ms, she and the wave stay put)
    fh = '<span class="amic avb' + (c.mic ? " " + c.mic : "") + '"' + micTitle() + ' data-owl="' + (owl ? 1 : 0) + '" role="button" aria-label="' + esc((owl ? perchName() + " · " : "") + "First message") + '"><i>' + MIC_SVG + "</i>" + WAVE_HTML + '<span class="lb"></span></span>';
    if (f._h !== fh) { f.innerHTML = fh; f._h = fh; f._lb = null; }
    if (f._lb !== inner) { f.querySelector(".lb").innerHTML = inner; f._lb = inner; }
    if (f.className !== fc) f.className = fc;
    var fl = $("spw-l");
    if (fl.classList.contains("off") !== (fc === "cm hint")) fl.classList.toggle("off", fc === "cm hint");
    setT($("spw-e"), c.err || why);
    var go = $("spw-go");
    go.classList.toggle("dis", !!why || c.busy || !!c.mic);
    setT(go, c.busy ? "Starting…" : "Start");
    perchPlace();
  }
  // a take's caption while the card records, and its text (it replaces the card's first message)
  function spawnMic(state, caption) { var c = spawnCur; if (!c || (c.mic === state && c.cap === caption)) return; c.mic = state; c.cap = caption; renderSpawn(); }
  function spawnText(text) { var c = spawnCur; if (!c) return; c.prompt = String(text || ""); c.err = ""; renderSpawn(); }
  function spawnAct(el) {
    var k = el.dataset.wact, c = spawnCur;
    if (!c) return;
    press(el);
    if (k === "cancel") { spawnClose(); return; }
    if (k === "pv") { if (!c.busy) { c.provider = el.dataset.v === "codex" ? "codex" : "claude"; c.err = ""; renderSpawn(); } return; }
    if (k === "start" && !el.classList.contains("dis")) spawnStart();
  }
  function spawnErr(st, j, c) {
    var e = j && typeof j.error === "string" ? j.error : "";
    if (e === "no-host") return "Open Obsidian on the Mac to start agents";
    if (e === "rate-limit" || st === 429) return "Too many starts. Try again in " + (j && isFinite(j.retryAfterMs) ? Math.max(1, Math.ceil(j.retryAfterMs / 1000)) : 60) + " s";
    if (e === "limit") return "Obsidian has too many terminals open";
    if (e === "bad-path" || e === "unknown-project") return "This project can't start agents";
    if (e === "provider-unavailable") return (c && c.provider === "claude" ? "Claude Code" : "Codex") + " is not available";
    if (st === 403) return "Only you can start agents";
    return "Couldn't start the agent";
  }
  // the one place on the board that starts an agent (K0-62): POST /api/spawn after the owner's Start on the card, always with confirm
  function spawnStart() {
    var c = spawnCur, sp = spawnCaps();
    if (!c || c.busy || spawnWhy(c)) return;
    var body = { project: c.project, provider: c.provider, target: "auto", confirm: true }, pr = spawnPrompt(c.prompt, spawnMax(sp));
    if (pr) body.prompt = pr;
    c.busy = true; c.err = ""; renderSpawn();
    postJ("/api/spawn", body, function (st, j) {
      c.busy = false;
      if (st === 200 && j && j.ok) {
        var lb = (j.project && typeof j.project.label === "string" && j.project.label) || c.label || "the project";
        if (spawnCur === c) spawnClose();
        toast("Started in " + lb, null, 3000);
        if (typeof petEvent === "function") petEvent("spawned");
        if (tab !== "agents") setTab("agents");
        projOpen(c.project);
      } else {
        c.err = spawnErr(st, j, c);
        if (spawnCur === c) renderSpawn(); else toast(c.err, null, 3000);
      }
      setTimeout(poll, 300);
    }, 15000);
  }
  spwEl.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); e.stopPropagation(); });

  /* Stop turn (K0-65): an Esc to the agent's terminal in the host, only where the daemon says it can (canInterrupt); the session and the
     terminal stay, so there is nothing to undo */
  function interruptAgent(id) {
    if (interrupting[id]) return;
    interrupting[id] = 1;
    postJ("/api/interrupt", { id: id }, function (st, j) {
      delete interrupting[id];
      var e = j && typeof j.error === "string" ? j.error : "";
      if (st === 200 && j && j.ok) { closeSheet(); toast("Stopped the turn"); if (typeof petEvent === "function") petEvent("interrupted"); }
      else if (e === "not-working") toast("Agent isn't working");
      else if (e === "busy") toast("You're typing in that terminal");
      else if (e === "no-terminal" || st === 502) toast("Can't reach its terminal");
      else if (st === 403) toast("Only you can stop a turn");
      else if (st < 0) toast("Obsidian is not reachable");
      else toast("Couldn't stop the turn");
      setTimeout(poll, 250);
    }, 6000);
  }

  /* ---------- views: the home screen (the overview over the Agents tab), the list under it, the saver over everything ---------- */
  function isHome() { return home && tab === "agents" && !ambient; }
  function applyView() {
    // the dial (focus, K0-56) covers the home screen and the list of the Agents tab; the chip leads back to it while someone is watched
    var fo = isFocus(), ov = isHome() && !fo, m = ambient ? "ambient" : ov ? "overview" : "band", wn = !fo && !ambient && tab === "agents" ? watchedIds().length : 0;
    stage.classList.toggle("focus", fo);
    stage.classList.toggle("watching", wn > 0);
    if (wn) setT($("ovfocus-t"), ovText(wn));
    stage.classList.toggle("ambient", ambient);
    stage.classList.toggle("overview", ov);
    ClockFace.ambient(ambient); clockThumbs();
    if (m !== viewMode) { viewMode = m; Anim.mode(m); }
  }
  // a read changes who is watched: the view follows only when the dial or the chip changes
  function viewFollow() {
    var fo = isFocus(), wn = !fo && !ambient && tab === "agents" ? watchedIds().length : 0;
    if (fo !== stage.classList.contains("focus") || (wn > 0) !== stage.classList.contains("watching") || (wn && $("ovfocus-t").textContent !== ovText(wn))) applyView();
  }
  // the chip back to the dial: "Following" ("Following 3"); while a followed workflow runs, its phase as on the dial ("Following · 2/4")
  function ovText(wn) {
    var ids = watchedIds(), i, x, P;
    for (i = 0; i < ids.length; i++) {
      x = wfFocus(focusRow(ids[i]));
      if (x && !x.end) { P = wfPhase(x.w); return "Following · " + (P.n ? P.idx + "/" + P.n : x.w.done + "/" + x.w.total); }
    }
    return wn > 1 ? "Following " + wn : "Following";
  }
  // the watermark never jumps between the saver (over the engine) and the board (behind the glass): out, move unseen, back in
  var wmEl = $("wm"), wmSwapT = 0;
  function wmSwap() { wmEl.classList.add("swap"); clearTimeout(wmSwapT); wmSwapT = setTimeout(function () { wmEl.classList.remove("swap"); }, 330); }
  function setHome(on) { on = !!on; if (home === on) return; home = on; applyView(); }
  // the home screen: the Agents tab, the list rewound under it, the overview up and back at its first lane
  function goHome() { focusOn = false; projClose(); page = 0; listEl.scrollTop = 0; home = true; if (tab !== "agents") setTab("agents"); else applyView(); Anim.scroll(-1e9); }
  // the minute without a touch folds the board back home — to the dial while someone is watched (the dial is the saver then, K0-56)
  function foldHome() { if (dialLive().length) focusEnter(null); else goHome(); }
  // no saver over the dial or an alarm — nor while a watched workflow runs or waits for its OK (the dial comes back instead, FOCUS-WF)
  function focusHold() { return isFocus() || alarmShown() || focusWf(); }
  function setAmbient(on) {
    on = !!on;
    if (ambient === on || (on && askCur)) return;   // never a saver over an open decision
    ambient = on;
    wmSwap();
    // the saver only starts over an empty field, so closing the write field and dropping the composer's focus loses nothing — and the
    // module's app hands the Mac keyboard back on blur (a hidden, focused field would keep it and type into the saver)
    if (on) { writeClose(); try { $("m-in").blur(); } catch (err) {} }
    applyView();
  }
  // the saver wakes to the home screen (k = "master": the hardware button wakes straight into the Master tab). The tab and the home flag are
  // set while the saver is still up, so the canvas makes one transition (saver → overview or band), not two
  function wake(k) {
    if (!ambient) return;
    k = k || "agents";
    projClose();
    home = true; page = 0; listEl.scrollTop = 0;
    // TEMPO: the saver wakes to a dial only when one is worth the screen (a folded green end waits in the corner chip instead)
    focusOn = k === "agents" && dialLive().length > 0;
    if (tab !== k) setTab(k);
    setAmbient(false);
    Anim.scroll(-1e9);
    petEvent("wake");
  }

  /* ---------- the module's hardware button (the module app calls __dokButton("down"|"up")): wake, open Master, dictate ----------
     the same latch as the on-screen mic: a short press keeps listening until the next press, a hold listens until release */
  window.__dokButton = function (phase) {
    lastTouch = Date.now();
    if (phase === "up") { micUp(); return rec ? "rec" : "idle"; }
    // a decision is open: the button dictates its typed answer (a question or a plan note); a permission has no field
    if (askCur) {
      if (!voiceOk()) { micDown = null; note(voiceWhy()); return "no-whisper"; }
      if (!akBody.querySelector(".amic") || (rec && micFor !== "ask")) return "busy";
      micFor = "ask";
      micDown = { at: Date.now(), was: !!rec };
      if (!rec) recStart();
      return "rec";
    }
    // otherwise the button wakes the board into the Master tab first, with or without whisper (the note then explains why nothing records)
    if (ambient) wake("master"); else if (tab !== "master") setTab("master");
    if (!voiceOk()) { micDown = null; note(voiceWhy()); return "no-whisper"; }
    if (petActive() && !rec && (mbusy || !plannerOk())) { micDown = null; if (!mbusy) petErr(plannerDown()); return "busy"; }
    if (rec && micFor === "ask") return "busy";
    micFor = petActive() ? "pet" : "chat";
    if (!rec) writeClose();
    micDown = { at: Date.now(), was: !!rec };
    if (!rec) recStart();
    return "rec";
  };

  /* ---------- band gestures: tap lane = go to row (band) / preview (ambient); tap elsewhere = toggle ambient; hold = toggle ambient ---------- */
  var animEl = $("anim");
  var band = null;
  animEl.addEventListener("pointerdown", function (e) {
    lastTouch = Date.now();
    var p = toStage(e);
    band = { x0: p.x, y0: p.y, ly: p.y, moved: false, held: false, pid: e.pointerId };
    try { animEl.setPointerCapture(e.pointerId); } catch (err) {}
    // hold: the band and the home screen go to the saver, the saver comes back home. On the home screen the lanes are tap targets and the
    // module's app sends the touch at once, so a slow tap must not start the saver: the hold there takes 900 ms
    band.holdT = setTimeout(function () { if (band && !band.moved) { band.held = true; if (ambient) wake(); else setAmbient(true); } }, isHome() ? 900 : 450);
  });
  animEl.addEventListener("pointermove", function (e) {
    if (!band || e.pointerId !== band.pid) return;
    var p = toStage(e);
    if (!band.moved && (Math.abs(p.x - band.x0) > 10 || Math.abs(p.y - band.y0) > 10)) { band.moved = true; clearTimeout(band.holdT); band.ly = p.y; }
    // home screen: a drag scrolls the agent list
    if (band.moved && isHome()) { Anim.scroll(band.ly - p.y); band.ly = p.y; lastTouch = Date.now(); }
  });
  function bandTap(x, y) {
    // saver: any tap wakes the board home — the engines carry no names, so a ribbon under the finger is nobody the owner could have chosen;
    // home screen: a lane opens the list at that agent's row, the rest of the stage is quiet; the band (the list, another tab): a tap brings the home screen back
    if (ambient) { wake(); return; }
    // (a lane of an agent that still waits for a decision reopens its card — the one closed with the cross)
    if (isHome()) { var id = Anim.hit(x, y); if (id && !askReopen(id)) { setHome(false); goTo(id); } return; }   // the canvas starts at y 0, so stage and canvas coordinates coincide
    goHome();
  }
  animEl.addEventListener("pointerup", function (e) {
    if (!band || e.pointerId !== band.pid) return;
    var b = band; band = null;
    clearTimeout(b.holdT);
    try { animEl.releasePointerCapture(b.pid); } catch (err) {}
    if (b.held || b.moved) return;
    var p = toStage(e);
    bandTap(p.x, p.y);
  });
  animEl.addEventListener("pointercancel", function () { if (band) clearTimeout(band.holdT); band = null; });
  // the module's app turns a drag into wheel events on the element under the finger (after a pointercancel), never pointermoves:
  // on the home screen they scroll the agent lanes, and the cancelled wheel tells the app that the page took the gesture
  animEl.addEventListener("wheel", function (e) {
    if (!isHome()) return;
    e.preventDefault(); lastTouch = Date.now();
    Anim.scroll(e.deltaMode === 1 ? e.deltaY * 24 : e.deltaY);
  }, { passive: false });

  /* ---------- animation band: band + inline = lanes; ambient = the chosen ambient engine (ribbons by default, wing as fallback); ?anim=KEY forces one everywhere ---------- */
  var Anim = (function () {
    var cv = $("anim"), cv2 = $("anim2"), reg = window.BoardAnims || (window.BoardAnims = {}), cur = null, curKey = null, ratio = 1, mode = "band", inlineAgent = null, foldT = 0;
    var FORCED = (function () { var k = (/[?&]anim=([\w-]+)/.exec(location.search) || [])[1]; return k && reg[k] ? k : null; })();
    function keys() { return Object.keys(reg); }
    function safe(fn) { try { fn(); } catch (err) { console.warn("anim", curKey, err); } }
    function geom() { return mode === "ambient" || mode === "overview" ? [720, 720] : [720, 120]; }
    function ambientKeys() { return AMB_KEYS.filter(function (k) { return !!reg[k] && (fluxOn || !FLUX_KEYS[k]); }); }
    function ambientKey() {
      if (ambKey && reg[ambKey] && AMB_KEYS.indexOf(ambKey) >= 0 && (fluxOn || !FLUX_KEYS[ambKey])) return ambKey;   // a stored key no longer offered (tide) falls back
      if (reg.ribbons) return "ribbons";
      if (reg.wing) return "wing";
      return ambientKeys()[0] || (reg.lanes ? "lanes" : keys()[0]);
    }
    function keyFor(m) {
      if (FORCED) return FORCED;
      if (m === "ambient") return ambientKey();
      return reg.lanes ? "lanes" : keys()[0];
    }
    // self-heal: the canvas class and the engine's box always follow the mode. A fold timer that lost a race once left the 720x120
    // band drawn into a full-stage canvas, stretched six times over the list; every feed (about 2 s) puts it right
    function heal() {
      if (!cur || inlineAgent || foldT || FLUX_KEYS[curKey] || cv.classList.contains("fade")) return;
      var full = mode === "ambient" || mode === "overview", g = geom(), wantH = Math.round(g[1] * ratio);
      if (cv.classList.contains("full") !== full || Math.abs(cv.height - wantH) > 2 || (cv.style.height && cv.style.height !== g[1] + "px")) {
        cv.classList.toggle("full", full); cv.style.width = ""; cv.style.height = "";
        safe(function () { cur.resize(g[0], g[1], ratio); });
      }
    }
    function feed() {
      if (!cur || !data) return;
      heal();
      if (inlineAgent) { var a = agentById(inlineAgent.id) || inlineAgent; safe(function () { cur.update([a], data.now); }); }
      else safe(function () { cur.update(mode === "ambient" ? ordered : laneSet, data.now); });
    }
    /* Flux engines (currents, wells, sectors) draw into a DIV host: one shared wasm Flux bound to canvas#canvas plus their own overlays.
       The host, its canvas#canvas and the hidden #controls (Flux's Elm init needs both) exist in the DOM only while a Flux engine is mounted. */
    var fluxHost = null;
    function fluxEnsureHost() {
      if (!fluxHost) {
        fluxHost = document.createElement("div"); fluxHost.id = "fluxhost";
        var c = document.createElement("canvas"); c.id = "canvas"; fluxHost.appendChild(c);
        var hid = document.createElement("div"); hid.hidden = true; hid.style.display = "none"; hid.setAttribute("aria-hidden", "true");
        var ctl = document.createElement("div"); ctl.id = "controls"; ctl.hidden = true; hid.appendChild(ctl); fluxHost.appendChild(hid);
        fluxHost.__keep = [c, hid];
      }
      if (!fluxHost.parentNode && cv.parentNode) cv.parentNode.insertBefore(fluxHost, cv.nextSibling);
      return fluxHost;
    }
    function fluxDropHost() {
      if (!fluxHost) return;
      var keep = fluxHost.__keep, kids = Array.prototype.slice.call(fluxHost.childNodes), i;
      for (i = 0; i < kids.length; i++) if (keep.indexOf(kids[i]) < 0) fluxHost.removeChild(kids[i]);   /* engines rebuild their overlays on mount */
      if (fluxHost.parentNode) fluxHost.parentNode.removeChild(fluxHost);
    }
    function fluxResumeAll() {
      /* the three engines share one Flux instance but each gates animate() with its own pause flag; an engine only clears its own */
      var s = window.__fluxShared; if (s) s.paused = false;
      var fh = window.__fluxHost; if (fh && fh.paused) { fh.offset += Math.max(0, fh.lastT - fh.pausedAt); fh.paused = false; }
      var hk = window.__fluxHook; if (hk && hk.paused) { hk.pausedTotal += performance.now() - hk.pauseAt; hk.paused = false; }
    }
    function mountOn(k, canvas, m, w, h) {
      if (!reg[k]) return;
      if (cur && cur.stop) safe(function () { cur.stop(); });
      cur = reg[k]; curKey = k;
      var flux = !!FLUX_KEYS[k], target = canvas;
      if (flux) { target = fluxEnsureHost(); fluxResumeAll(); } else fluxDropHost();
      // an engine may pin its own css size (staff sets 720 x 720 inline); the next one starts from the stylesheet, or the 720 x 120 band
      // would draw into a 720 px tall canvas, stretched six times over the list
      if (!flux) { canvas.style.width = ""; canvas.style.height = ""; }
      safe(function () { cur.mount(target); });
      if (cur.setMode) safe(function () { cur.setMode(m); });
      safe(function () { cur.resize(w, h, ratio); });
      feed();
      safe(function () { cur.start(); });
      if (flux) fluxResumeAll();
    }
    function show() {
      if (inlineAgent) mountOn(keyFor("inline"), cv2, "inline", 656, 36);
      else { var g = geom(); mountOn(keyFor(mode), cv, mode, g[0], g[1]); }
    }
    return {
      init: function () { if (keys().length) show(); },
      resize: function (s) {
        ratio = s * (window.devicePixelRatio || 1);
        if (!cur) return;
        if (inlineAgent) safe(function () { cur.resize(656, 36, ratio); });
        else { var g = geom(); safe(function () { cur.resize(g[0], g[1], ratio); }); }
      },
      update: feed,
      mode: function (m) {
        var prev = mode, full = m === "ambient" || m === "overview";
        mode = m;
        clearTimeout(foldT); foldT = 0;
        if (!cur || inlineAgent) { cv.classList.toggle("full", full); return; }
        // band <-> overview: the same lanes engine grows in place (no fade, no remount); the fold back keeps the full canvas until the lanes are home
        if ((m === "overview" || (m === "band" && prev === "overview")) && cur === reg.lanes && typeof cur.scroll === "function") {
          if (full) { cv.classList.add("full"); var g = geom(); safe(function () { cur.resize(g[0], g[1], ratio); }); }
          safe(function () { cur.setMode(m); });
          feed();
          if (!full) foldT = setTimeout(function () { foldT = 0; if (mode === "band" && cur === reg.lanes) { cv.classList.remove("full"); safe(function () { cur.resize(720, 120, ratio); }); } }, 360);
          return;
        }
        cv.classList.add("fade");
        setTimeout(function () {
          cv.classList.toggle("full", mode === "ambient" || mode === "overview");
          show();
          // the saver wakes to the home screen at its first lane (the lanes engine kept the scroll it had before the saver)
          if (mode === "overview" && cur && cur.scroll && !inlineAgent) safe(function () { cur.scroll(-1e9); });
          cv.classList.remove("fade");
        }, 200);
      },
      // overview: touch scroll of the agent list (canvas css px)
      scroll: function (dy) { var r = false; if (cur && cur.scroll && !inlineAgent) safe(function () { r = !!cur.scroll(dy); }); return r; },
      inline: function (a) {
        if (!cur) return;
        inlineAgent = a;
        show();
      },
      hit: function (x, y) {
        if (!cur || inlineAgent) return null;
        var fn = cur.hit || cur.pick;
        if (!fn) return null;
        var r = null; safe(function () { r = fn.call(cur, x, y); }); return r;
      },
      highlight: function (id) { if (cur && cur.highlight) safe(function () { cur.highlight(id); }); },
      // the colour preset: one palette object for the band and every ambient engine that draws its own accent (Flux keeps its copper colour map)
      // pd = the dark-derived palette (the ambient engines paint their own dark stage), ui = the palette of the chosen theme (the band, the overview and the sheet lane sit on the stage colour);
      // window.BoardPalette carries the UI palette: cream is the ink on the light theme
      theme: function (pd, ui, light) {
        PALETTE.cu = ui.cu.slice(); PALETTE.cu2 = ui.cu2.slice(); PALETTE.cream = ui.cream.slice(); PALETTE.light = !!light;
        Object.keys(reg).forEach(function (k) {
          var e = reg[k], p = k === "lanes" ? ui : pd;
          if (e && typeof e.setTheme === "function") safe(function () { e.setTheme(p.cu, p.cu2, p.cream, k === "lanes" && !!light); });
        });
        if (window.AmbLabels && typeof window.AmbLabels.setTheme === "function") safe(function () { window.AmbLabels.setTheme(pd.cu, pd.cu2, pd.cream); });
      },
      key: function () { return curKey; },
      ambientKeys: ambientKeys,
      ambientKey: ambientKey,
      // the picker chose another ambient engine: remount only when the ambient canvas is up right now
      setAmbientKey: function (k) { if (!reg[k]) return; if (mode === "ambient" && !inlineAgent && !FORCED) { cv.classList.add("fade"); setTimeout(function () { show(); cv.classList.remove("fade"); }, 200); } }
    };
  })();
  /* ---------- the ambient clock (Settings › Appearance › Clock): one module draws six faces into the saver's #aclockc and into the
     live thumbnails of the Clock sub-view (the same code, a thumbnail fits the face's box). "minimal" is the DOM numerals (#aclock-t);
     the other five draw in stage coordinates (720 x 300, centred on x 360): flip cards y 36..212, blocks y 66..196, the particle and
     the Braun dial at (360,130) r 106, the word grid y 30..237 (x 62..658) — clear of the engines (the ribbons crest near y 264) and of the
     watermark (y 276). Flat fills only: no gradient, glow or shadow (the module's compressed picture turns them into rings); the
     marks in the ambient cream, one copper accent (blocks' colon, the Braun second hand, the word clock's minute dots, the particle
     hour hand). Frames: particles 30 fps; braun 0.22 s after each second (the second hand ticks); flip 0.68 s at a new minute; word
     0.7 s at a new five minutes; otherwise one wake per second, and nothing at all while the saver is off (the thumbnails: while
     their sub-view is open) or the page is hidden. The whole clock drifts ±5 px / ±4 px over 7 and 11 minutes against burn-in.
     Test hook: window.__clockAt = "10:09:37" (or ?clockAt=10:09:37) freezes the clock at that time today, a trailing "+" lets it run on */
  var ClockFace = (function () {
    var TAU = Math.PI * 2, SANSF = '"Inter Tight","Inter",system-ui,-apple-system,sans-serif', MONOF = '"JetBrains Mono",ui-monospace,Menlo,monospace';
    var NAMES = { minimal: "Minimal", flip: "Flip", blocks: "Blocks", particles: "Particles", braun: "Braun", word: "Words" };
    // each face's box in stage px: a thumbnail scales this box into its 196 x 104 frame
    var BOX = { minimal: [180, 76, 540, 190], flip: [148, 32, 572, 216], blocks: [133, 60, 587, 202], particles: [248, 18, 472, 242], braun: [248, 18, 472, 242], word: [52, 20, 668, 244] };
    var MINF = "300 136px " + SANSF, FLIPF = "600 124px " + SANSF, WORDF = "500 27px " + SANSF, NUMF = "400 16px " + SANSF, DATEF = "600 " + (SURFACE === "module" ? 15 : 12) + "px " + MONOF;   /* the module reads 15 px or more (K0-29 had 13) */
    var RM = false;
    try { RM = !!(window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)").matches); } catch (errRm) {}
    var style = "minimal", palSig = 1, C = {};
    var aclock = $("aclock"), big = null, thumbs = [], bigOn = false, thumbsOn = false, raf = 0, tmr = 0, lastFrame = -1e9, ratio = 1, driftX = 0, driftY = 0;
    var TW = 196, TH = 104, i0;
    // tables: two-digit strings, day numbers, dial numerals, the 60 directions of a dial (0 = twelve o'clock)
    var P2 = [], DAYS = [], NUM = ["12", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11"], RC = new Float32Array(60), RS = new Float32Array(60);
    for (i0 = 0; i0 < 60; i0++) { P2.push((i0 < 10 ? "0" : "") + i0); RC[i0] = Math.cos(i0 * TAU / 60 - Math.PI / 2); RS[i0] = Math.sin(i0 * TAU / 60 - Math.PI / 2); }
    for (i0 = 0; i0 < 32; i0++) DAYS.push(String(i0));

    function rgbS(c) { return "rgb(" + c[0] + "," + c[1] + "," + c[2] + ")"; }
    function mixC(a, b, f) { return [Math.round(a[0] + (b[0] - a[0]) * f), Math.round(a[1] + (b[1] - a[1]) * f), Math.round(a[2] + (b[2] - a[2]) * f)]; }
    // the palette: cream marks, the copper accent, the stage colour, and opaque card / dial / hand tones mixed from them (no alpha over the engines)
    function theme(cream, cu, bg) {
      var disc = mixC(bg, cream, .05);
      C.cream = rgbS(cream); C.cu = rgbS(cu); C.bg = rgbS(bg); C.card = rgbS(mixC(bg, cream, .08)); C.disc = rgbS(disc);
      C.hourHand = rgbS(mixC(disc, cream, .74)); C.win = rgbS(mixC(disc, cream, .9));
      palSig++;
      invalidate();
    }
    theme([252, 231, 217], [235, 103, 15], [20, 19, 18]);

    /* time: the system clock, or the test hook (frozen at a time today, or running on from it with a trailing "+") */
    var URL_AT = (function () { var m = /[?&]clockAt=([0-9:%A-Fa-f+]+)/.exec(location.search); return m ? decodeURIComponent(m[1]) : null; })();
    var hookSrc = null, hookBase = 0, hookSet = 0, hookRun = false;
    function now() {
      var s = typeof window.__clockAt === "string" && window.__clockAt ? window.__clockAt : URL_AT;
      if (!s) { hookSrc = null; return Date.now(); }
      if (s !== hookSrc) {
        var p = /^(\d{1,2}):(\d{2})(?::(\d{2}))?/.exec(s), d = new Date();
        hookSrc = s; hookSet = Date.now(); hookRun = s.charAt(s.length - 1) === "+";
        if (p) d.setHours(+p[1] % 24, +p[2] % 60, +(p[3] || 0) % 60, 0);
        hookBase = d.getTime();
      }
      return hookRun ? hookBase + (Date.now() - hookSet) : hookBase;
    }
    // one shared time record, refilled per frame without allocation (a Date only when the minute changes: the day and the zone offset)
    var T = { h: 0, m: 0, s: 0, day: 1, mk: -1, tz: 0 };
    function fillT(ms) {
      var mk = Math.floor(ms / 60000);
      if (mk !== T.mk) { var d = new Date(ms); T.mk = mk; T.tz = d.getTimezoneOffset() * 60000; T.day = d.getDate(); }
      var ds = ((ms - T.tz) % 86400000 + 86400000) % 86400000;
      T.h = Math.floor(ds / 3600000); T.m = Math.floor(ds / 60000) % 60; T.s = Math.floor(ds / 1000) % 60;
      return T;
    }
    function minKey(t) { return t.h * 60 + t.m; }
    function secKey(t) { return t.h * 3600 + t.m * 60 + t.s; }
    function ease(p) { return p * p * (3 - 2 * p); }
    function rrect(ctx, x, y, w, h, r) {
      ctx.beginPath(); ctx.moveTo(x + r, y);
      ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r); ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r);
      ctx.closePath();
    }
    function dot(ctx, x, y, r) { ctx.beginPath(); ctx.arc(x, y, r, 0, TAU); ctx.fill(); }
    function line(ctx, cx, cy, a, r0, r1, w) {
      var c = Math.cos(a), s = Math.sin(a);
      ctx.lineWidth = w; ctx.beginPath(); ctx.moveTo(cx + c * r0, cy + s * r0); ctx.lineTo(cx + c * r1, cy + s * r1); ctx.stroke();
    }

    /* flip: two flap cards (hours, minutes); a new value drops the old top flap over the new top, then the new bottom flap over the old bottom */
    function flipHalf(ctx, x, y, w, h, txt, top, s, shade, base) {
      var mid = y + h / 2;
      ctx.save();
      if (s !== 1) { ctx.translate(0, mid); ctx.scale(1, s < .002 ? .002 : s); ctx.translate(0, -mid); }
      ctx.beginPath(); ctx.rect(x - 1, top ? y - 1 : mid, w + 2, h / 2 + 1); ctx.clip();
      rrect(ctx, x, y, w, h, 16); ctx.globalAlpha = 1; ctx.fillStyle = C.card; ctx.fill();
      ctx.globalAlpha = .92; ctx.fillStyle = C.cream; ctx.fillText(txt, x + w / 2, base);
      if (shade > .005) { rrect(ctx, x, y, w, h, 16); ctx.globalAlpha = shade; ctx.fillStyle = C.bg; ctx.fill(); }
      ctx.restore();
    }
    function flipCard(ctx, x, y, w, h, from, to, p, base) {
      var e = ease(p), s;
      flipHalf(ctx, x, y, w, h, to, true, 1, 0, base);
      flipHalf(ctx, x, y, w, h, p < 1 ? from : to, false, 1, 0, base);
      if (p < 1) {
        if (e < .5) { s = Math.cos(e * Math.PI); flipHalf(ctx, x, y, w, h, from, true, s, (1 - s) * .5, base); }
        else { s = -Math.cos(e * Math.PI); flipHalf(ctx, x, y, w, h, to, false, s, (1 - s) * .35, base); }
      }
      ctx.globalAlpha = 1; ctx.fillStyle = C.bg; ctx.fillRect(x - .5, y + h / 2 - 1.5, w + 1, 3);   // the split
    }

    /* blocks: 3 x 5 square-pixel digits (tty-clock), the colon in copper, on every even second */
    var DIG = new Uint8Array(150);
    ["111101101101111", "001001001001001", "111001111100111", "111001111001111", "101101111001001",
     "111100111001111", "111100111101111", "111001001001001", "111101111101111", "111101111001111"].forEach(function (b, d) { for (var i = 0; i < 15; i++) DIG[d * 15 + i] = b.charCodeAt(i) === 49 ? 1 : 0; });
    function blockDigit(ctx, d, x, y, c, b) {
      for (var i = 0; i < 15; i++) if (DIG[d * 15 + i]) ctx.fillRect(x + (i % 3) * c, y + ((i / 3) | 0) * c, b, b);
    }

    /* particles: fixed per-particle parameters from a seeded generator (the same picture in every thumbnail and on every run);
       positions are a function of time, so the surfaces share them */
    var PD = 240, PH = 240, PM = 300, PN = PH + PM;
    var dR = new Float32Array(PD), dA = new Float32Array(PD), dW = new Float32Array(PD), dP = new Float32Array(PD), dZ = new Float32Array(PD), dO = new Float32Array(PD), dC = new Uint8Array(PD);
    var hT = new Float32Array(PN), hL = new Float32Array(PN), hP = new Float32Array(PN), hV = new Float32Array(PN), hZ = new Float32Array(PN), hO = new Float32Array(PN), hC = new Uint8Array(PN);
    (function () {
      var seed = 20261019;
      function rnd() { seed = (seed + 0x6D2B79F5) | 0; var t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }
      var i;
      for (i = 0; i < PD; i++) {
        dR[i] = 12 + 76 * Math.sqrt(rnd()); dA[i] = rnd() * TAU; dW[i] = (rnd() < .5 ? -1 : 1) * (.012 + .04 * rnd()); dP[i] = rnd() * TAU;
        dZ[i] = 1.1 + 1 * rnd(); dO[i] = .1 + .28 * rnd(); rnd(); dC[i] = 0;   // the dust stays cream: copper is the hour hand alone
      }
      for (i = 0; i < PN; i++) {
        hT[i] = rnd(); hL[i] = (rnd() + rnd() + rnd() - 1.5) / 1.5; hP[i] = rnd() * TAU; hV[i] = .02 + .035 * rnd();
        hZ[i] = 1.6 + 1.5 * rnd(); hO[i] = .55 + .45 * rnd(); rnd(); hC[i] = i < PH ? 1 : 0;   // a copper hour hand, a cream minute hand: the two read apart
      }
    })();
    function particleHand(ctx, cx, cy, a, len, wid, i0, i1, col, u, zs) {
      var ca = Math.cos(a), sa = Math.sin(a), i, tt, lat, al, x, y, z;
      for (i = i0; i < i1; i++) {
        if (hC[i] !== col) continue;
        tt = (hT[i] + hV[i] * u) % 1;
        lat = hL[i] * wid * (1 - .45 * tt) + .9 * Math.sin(hP[i] + u * 1.3);
        al = hO[i] * Math.min(1, (1 - tt) / .14) * Math.min(1, tt / .04);
        x = cx + ca * tt * len - sa * lat; y = cy + sa * tt * len + ca * lat; z = hZ[i] * zs;
        ctx.globalAlpha = al; ctx.fillRect(x - z / 2, y - z / 2, z, z);
      }
    }

    /* word: a 16 x 6 letter grid; the time in five-minute words lights up, 1–4 copper corner dots add the minutes in between */
    var WG = ["ITLISRTWENTYHALF", "AKQUARTERFIVETEN", "PASTTOXONETWOSIX", "FOURELEVENTWELVE", "FIVESEVENEIGHTEN", "NINETHREEMOCLOCK"];
    var WCH = [];
    WG.forEach(function (r) { for (var i = 0; i < 16; i++) WCH.push(r.charAt(i)); });
    var W_IT = [0, 0, 2], W_IS = [0, 3, 2], W_TWENTY = [0, 6, 6], W_HALF = [0, 12, 4], W_A = [1, 0, 1], W_QUARTER = [1, 2, 7], W_FIVE = [1, 9, 4], W_TEN = [1, 13, 3],
      W_PAST = [2, 0, 4], W_TO = [2, 4, 2], W_OCLOCK = [5, 10, 6];
    var W_HOURS = [null, [2, 7, 3], [2, 10, 3], [5, 4, 5], [3, 0, 4], [4, 0, 4], [2, 13, 3], [4, 4, 5], [4, 9, 5], [5, 0, 4], [4, 13, 3], [3, 4, 6], [3, 10, 6]];
    var WX0 = 90, WY0 = 42, WPX = 36, WPY = 37, DOTX = [62, 658, 658, 62], DOTY = [30, 30, 232, 232];   // 27 px letters on a 36 x 37 pitch: 560 x 190 px, read from a metre
    function lightW(mask, w) { for (var i = 0; i < w[2]; i++) mask[w[0] * 16 + w[1] + i] = 1; }
    function wordMask(mask, h, m) {
      var m5 = m - m % 5, hr = h % 12;
      mask.fill(0);
      lightW(mask, W_IT); lightW(mask, W_IS);
      if (m5 >= 35) hr = (hr + 1) % 12;
      if (hr === 0) hr = 12;
      if (m5 === 0) lightW(mask, W_OCLOCK);
      else if (m5 === 5 || m5 === 55) lightW(mask, W_FIVE);
      else if (m5 === 10 || m5 === 50) lightW(mask, W_TEN);
      else if (m5 === 15 || m5 === 45) { lightW(mask, W_A); lightW(mask, W_QUARTER); }
      else if (m5 === 20 || m5 === 40) lightW(mask, W_TWENTY);
      else if (m5 === 25 || m5 === 35) { lightW(mask, W_TWENTY); lightW(mask, W_FIVE); }
      else lightW(mask, W_HALF);
      if (m5) lightW(mask, m5 <= 30 ? W_PAST : W_TO);
      lightW(mask, W_HOURS[hr]);
    }

    /* the faces: key(t) = what the face shows (a redraw when it changes); draw(ctx, surface, t, frameTime) returns true while it animates */
    var FACES = {
      minimal: {
        key: minKey,
        draw: function (ctx, S, t) {
          ctx.font = MINF;
          if (S.st.asc == null) S.st.asc = ctx.measureText("0").actualBoundingBoxAscent || 98;
          ctx.textAlign = "center"; ctx.textBaseline = "alphabetic"; ctx.fillStyle = C.cream; ctx.globalAlpha = .82;
          if ("letterSpacing" in ctx) ctx.letterSpacing = "-4px";
          ctx.fillText(P2[t.h] + ":" + P2[t.m], 360, 133 + S.st.asc / 2);
          if ("letterSpacing" in ctx) ctx.letterSpacing = "0px";
          return false;
        }
      },
      flip: {
        key: minKey,
        draw: function (ctx, S, t, tp) {
          var st = S.st;
          if (st.h == null || RM) { st.h = st.ph = t.h; st.m = st.pm = t.m; st.t0 = -1e9; }
          else if (t.h !== st.h || t.m !== st.m) { st.ph = st.h; st.pm = st.m; st.h = t.h; st.m = t.m; st.t0 = tp; }
          var p = Math.min(1, (tp - st.t0) / 680);
          ctx.font = FLIPF; ctx.textAlign = "center"; ctx.textBaseline = "alphabetic";
          if (st.asc == null) st.asc = ctx.measureText("0").actualBoundingBoxAscent || 96;
          var base = 124 + st.asc / 2;
          flipCard(ctx, 152, 36, 198, 176, P2[st.ph], P2[st.h], st.ph === st.h ? 1 : p, base);
          flipCard(ctx, 370, 36, 198, 176, P2[st.pm], P2[st.m], st.pm === st.m ? 1 : p, base);
          if (p >= 1) { st.ph = st.h; st.pm = st.m; }
          return p < 1;
        }
      },
      blocks: {
        key: secKey,
        draw: function (ctx, S, t) {
          var c = 26, b = 23, x0 = 139, y0 = 66;
          ctx.globalAlpha = .9; ctx.fillStyle = C.cream;
          blockDigit(ctx, (t.h / 10) | 0, x0, y0, c, b); blockDigit(ctx, t.h % 10, x0 + 4 * c, y0, c, b);
          blockDigit(ctx, (t.m / 10) | 0, x0 + 10 * c, y0, c, b); blockDigit(ctx, t.m % 10, x0 + 14 * c, y0, c, b);
          if (RM || t.s % 2 === 0) { ctx.globalAlpha = 1; ctx.fillStyle = C.cu; ctx.fillRect(x0 + 8 * c, y0 + c, b, b); ctx.fillRect(x0 + 8 * c, y0 + 3 * c, b, b); }
          ctx.globalAlpha = 1;
          return false;
        }
      },
      particles: {
        key: secKey,
        draw: function (ctx, S, t, tp) {
          var cx = 360, cy = 130, R = 104, u = RM ? 0 : tp / 1000, zs = S.thumb ? 1.5 : 1, i, a, r, z, col;
          // the ring: 60 minute dots, twelve round hour dots, the current second a little brighter
          ctx.fillStyle = C.cream;
          for (i = 0; i < 60; i++) {
            if (i % 5 === 0) { ctx.globalAlpha = .72; dot(ctx, cx + RC[i] * R, cy + RS[i] * R, 2.6 * (S.thumb ? 1.3 : 1)); continue; }
            z = (i === t.s ? 2.4 : 1.3) * zs; ctx.globalAlpha = i === t.s ? .95 : .24;
            ctx.fillRect(cx + RC[i] * R - z / 2, cy + RS[i] * R - z / 2, z, z);
          }
          var ah = ((t.h % 12) + t.m / 60 + t.s / 3600) / 12 * TAU - Math.PI / 2, am = (t.m + t.s / 60) / 60 * TAU - Math.PI / 2;
          for (col = 0; col < 2; col++) {
            ctx.fillStyle = col ? C.cu : C.cream;
            // the dust: slow orbits inside the ring
            for (i = 0; i < PD; i++) {
              if (dC[i] !== col) continue;
              a = dA[i] + dW[i] * u; r = dR[i] + 1.5 * Math.sin(dP[i] + u * .4); z = dZ[i] * zs;
              ctx.globalAlpha = dO[i]; ctx.fillRect(cx + Math.cos(a) * r - z / 2, cy + Math.sin(a) * r - z / 2, z, z);
            }
            // the hands: particles streaming from the centre to the tip, copper the short hour hand, cream the minute hand
            particleHand(ctx, cx, cy, ah, R * .58, 8, 0, PH, col, u, zs);
            particleHand(ctx, cx, cy, am, R * .9, 5.5, PH, PN, col, u, zs);
          }
          ctx.globalAlpha = .9; ctx.fillStyle = C.cream; dot(ctx, cx, cy, 3);
          ctx.globalAlpha = 1;
          return !RM;
        }
      },
      braun: {
        key: secKey,
        draw: function (ctx, S, t, tp) {
          var st = S.st, cx = 360, cy = 130, R = 106, i;
          if (st.sec !== t.s) { st.sAt = st.sec == null || RM ? -1e9 : tp; st.sec = t.s; }
          ctx.globalAlpha = 1; ctx.fillStyle = C.disc; dot(ctx, cx, cy, R);
          // the minute track and the hour bars
          ctx.strokeStyle = C.cream; ctx.lineCap = "butt";
          ctx.globalAlpha = .5; ctx.lineWidth = 1.5; ctx.beginPath();
          for (i = 0; i < 60; i++) if (i % 5) { ctx.moveTo(cx + RC[i] * (R - 6), cy + RS[i] * (R - 6)); ctx.lineTo(cx + RC[i] * (R - 13), cy + RS[i] * (R - 13)); }
          ctx.stroke();
          ctx.globalAlpha = .95; ctx.lineWidth = 3.4; ctx.beginPath();
          for (i = 0; i < 60; i += 5) { ctx.moveTo(cx + RC[i] * (R - 6), cy + RS[i] * (R - 6)); ctx.lineTo(cx + RC[i] * (R - 20), cy + RS[i] * (R - 20)); }
          ctx.stroke();
          ctx.globalAlpha = .86; ctx.fillStyle = C.cream; ctx.font = NUMF; ctx.textAlign = "center"; ctx.textBaseline = "middle";
          for (i = 0; i < 12; i++) ctx.fillText(NUM[i], cx + RC[i * 5] * (R - 33), cy + RS[i * 5] * (R - 33) + 1);
          // the date window above the six
          ctx.globalAlpha = 1; ctx.fillStyle = C.win; ctx.fillRect(cx - 13, cy + 37, 26, 18);
          ctx.fillStyle = C.disc; ctx.font = DATEF; ctx.fillText(DAYS[t.day] || "", cx, cy + 46.5);
          // the hands: hour and minute in cream, the second hand in copper, ticking with a small overshoot
          var ah = ((t.h % 12) + t.m / 60 + t.s / 3600) / 12 * TAU - Math.PI / 2, am = (t.m + t.s / 60) / 60 * TAU - Math.PI / 2;
          var p = Math.min(1, (tp - st.sAt) / 220), q = p - 1, e = 1 + 2.4 * q * q * q + 1.4 * q * q, as = (t.s - 1 + e) / 60 * TAU - Math.PI / 2;
          ctx.strokeStyle = C.hourHand; line(ctx, cx, cy, ah, -7, R * .52, 7);
          ctx.strokeStyle = C.cream; line(ctx, cx, cy, am, -9, R * .85, 4.6);
          ctx.strokeStyle = C.cu; line(ctx, cx, cy, as, -26, R * .92, 1.8); line(ctx, cx, cy, as, -26, -9, 4.2);
          ctx.fillStyle = C.cu; dot(ctx, cx, cy, 5.5);
          ctx.fillStyle = C.disc; dot(ctx, cx, cy, 1.7);
          return p < 1;
        }
      },
      word: {
        key: minKey,
        draw: function (ctx, S, t, tp) {
          var st = S.st, k5 = t.h * 12 + ((t.m / 5) | 0), i, a, ex = t.m % 5;
          if (!st.cur) { st.cur = new Uint8Array(96); st.prev = new Uint8Array(96); st.k5 = -1; st.t0 = -1e9; }
          if (st.k5 !== k5) { st.prev.set(st.cur); wordMask(st.cur, t.h, t.m); st.t0 = st.k5 < 0 || RM ? -1e9 : tp; st.k5 = k5; }
          var p = Math.min(1, (tp - st.t0) / 700), e = ease(p);
          ctx.font = WORDF; ctx.textAlign = "center"; ctx.textBaseline = "middle"; ctx.fillStyle = C.cream;
          for (i = 0; i < 96; i++) {
            a = st.cur[i] ? (st.prev[i] ? 1 : e) : (st.prev[i] ? 1 - e : 0);
            ctx.globalAlpha = .15 + .8 * a;
            ctx.fillText(WCH[i], WX0 + (i % 16) * WPX, WY0 + ((i / 16) | 0) * WPY);
          }
          for (i = 0; i < 4; i++) { ctx.fillStyle = i < ex ? C.cu : C.cream; ctx.globalAlpha = i < ex ? 1 : .16; dot(ctx, DOTX[i], DOTY[i], 3.2); }
          ctx.globalAlpha = 1;
          return p < 1;
        }
      }
    };

    /* surfaces: the saver's canvas (stage coordinates) and the thumbnails (the face's box fitted into 196 x 104 on the stage colour) */
    function surface(cv, key, w, h, thumb) { return { cv: cv, ctx: cv.getContext("2d"), key: key, w: w, h: h, thumb: thumb, st: {}, last: -1, busy: false, pal: 0, k: 1 }; }
    function sizeSurface(S) {
      S.cv.width = Math.max(1, Math.round(S.w * ratio)); S.cv.height = Math.max(1, Math.round(S.h * ratio));
      S.cv.style.width = S.w + "px"; S.cv.style.height = S.h + "px";
      S.ctx = S.cv.getContext("2d"); S.st = {}; S.last = -1; S.busy = false;
    }
    function render(S, ms, tp) {
      var F = FACES[S.key];
      if (!F || !S.ctx) return false;
      fillT(ms);
      var k = F.key(T);
      if (S.pal !== palSig) { S.pal = palSig; S.st = {}; S.last = -1; }
      if (!S.busy && k === S.last) return false;
      S.last = k;
      var ctx = S.ctx;
      ctx.setTransform(1, 0, 0, 1, 0, 0); ctx.globalAlpha = 1;
      if (S.thumb) {
        var b = BOX[S.key], kk = Math.min((S.w - 16) / (b[2] - b[0]), (S.h - 16) / (b[3] - b[1]));
        ctx.fillStyle = C.bg; ctx.fillRect(0, 0, S.cv.width, S.cv.height);
        ctx.setTransform(ratio * kk, 0, 0, ratio * kk, ratio * (S.w / 2 - kk * (b[0] + b[2]) / 2), ratio * (S.h / 2 - kk * (b[1] + b[3]) / 2));
        S.k = kk;
      } else {
        ctx.clearRect(0, 0, S.cv.width, S.cv.height);
        ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
        S.k = 1;
      }
      S.busy = !!F.draw(ctx, S, T, tp);
      return S.busy;
    }

    /* the loop: rAF at most 30 fps while a face animates, otherwise one wake just after each second; nothing while hidden or unused */
    function running() { return !document.hidden && (bigOn || (thumbsOn && thumbs.length > 0)); }
    function drift(ms) {
      var x = Math.round(5 * Math.sin(ms / 420000 * TAU)), y = Math.round(4 * Math.sin(ms / 660000 * TAU + 1.3));
      if (x !== driftX || y !== driftY) { driftX = x; driftY = y; aclock.style.transform = x || y ? "translate(" + x + "px," + y + "px)" : ""; }
    }
    function frame(tp) {
      raf = 0;
      if (!running()) return;
      var ms = now(), busy = false, i;
      if (tp - lastFrame >= 31) {
        lastFrame = tp;
        if (bigOn) { drift(ms); if (style !== "minimal" && big) busy = render(big, ms, tp); }
        if (thumbsOn) for (i = 0; i < thumbs.length; i++) busy = render(thumbs[i], ms, tp) || busy;
      } else busy = true;
      if (busy) raf = requestAnimationFrame(frame);
      else tmr = setTimeout(wake, 1004 - ((ms % 1000) + 1000) % 1000);
    }
    function wake() { tmr = 0; if (!raf && running()) raf = requestAnimationFrame(frame); }
    function kick() {
      if (tmr) { clearTimeout(tmr); tmr = 0; }
      if (!running()) { if (raf) { cancelAnimationFrame(raf); raf = 0; } return; }
      if (!raf) raf = requestAnimationFrame(frame);
    }
    function invalidate() { if (big) big.last = -1; for (var i = 0; i < thumbs.length; i++) thumbs[i].last = -1; kick(); }
    document.addEventListener("visibilitychange", kick);

    return {
      keys: function () { return CLOCK_KEYS.slice(); },
      name: function (k) { return NAMES[k] || NAMES.minimal; },
      now: now,
      theme: function (cream, cu, bg) { theme(cream, cu, bg); },
      setStyle: function (k) {
        if (CLOCK_KEYS.indexOf(k) < 0) k = "minimal";
        if (k === style) return;
        style = k;
        aclock.className = "s-" + k;
        if (big) { big.key = k; big.st = {}; big.last = -1; big.busy = false; if (k === "minimal" && big.ctx) { big.ctx.setTransform(1, 0, 0, 1, 0, 0); big.ctx.clearRect(0, 0, big.cv.width, big.cv.height); } }
        kick();
      },
      // the saver opened or closed: a face starts fresh (no flip from a stale minute)
      ambient: function (on) {
        on = !!on;
        if (on === bigOn) return;
        bigOn = on;
        if (on && big) { big.st = {}; big.last = -1; big.busy = false; }
        kick();
      },
      resize: function (s) {
        ratio = (s || 1) * (window.devicePixelRatio || 1);
        if (!big) big = surface($("aclockc"), style, 720, 300, false);
        sizeSurface(big);
        for (var i = 0; i < thumbs.length; i++) sizeSurface(thumbs[i]);
        invalidate();
      },
      // the Clock sub-view was (re)built: one surface per thumbnail canvas, drawn at once
      bindThumbs: function (root) {
        thumbs = Array.prototype.map.call(root.querySelectorAll("canvas[data-clock]"), function (cv) { var S = surface(cv, cv.getAttribute("data-clock"), TW, TH, true); sizeSurface(S); return S; });
        var ms = now(), tp = performance.now();
        for (var i = 0; i < thumbs.length; i++) render(thumbs[i], ms, tp);
        kick();
      },
      // the sub-view (re)opened: every thumbnail starts fresh (no flip from the minute it showed when it was last open)
      thumbs: function (on) { on = !!on; if (on === thumbsOn) return; thumbsOn = on; if (on) { for (var i = 0; i < thumbs.length; i++) { thumbs[i].st = {}; thumbs[i].busy = false; } invalidate(); } else kick(); },
      // test hook: the mean draw time of a face on the saver's canvas over n frames (ms); flush = read one pixel back after each
      // frame, so the time includes the rasterising the canvas would otherwise defer (an upper bound)
      bench: function (k, n, flush) {
        if (!big || !FACES[k]) return null;
        var S = surface(big.cv, k, 720, 300, false), ms = now(), t0 = performance.now(), i;
        S.ctx = big.ctx;
        n = n || 60;
        for (i = 0; i < n; i++) { S.busy = true; render(S, ms + i * 33, t0 + i * 33); if (flush) S.ctx.getImageData(0, 0, 1, 1); }
        var dt = (performance.now() - t0) / n;
        big.last = -1; kick();
        return dt;
      }
    };
  })();
  window.BoardClock = ClockFace;

  /* ---------- demo: one agent finishes, the next one asks — the real board (poll → askPump → the card → respond, the reports, the lanes, the
     pet) on a local stand-in for the daemon. Started by ?demo=1 or Settings → Demo (the module has no keyboard), ended from Settings, by
     holding the clock for 2 s or after 10 min without a touch; no mark of the demo on the board itself (it is recorded as the
     real one). Both ways without a reload: the board's request state is reset and the other side is read again.
     Isolation: every request of this script goes through fetch() (top of the script) and here through demoFetch — no /api/agents (no viewer
     lease), no POST reaches the daemon, only GET /api/pets and the pet sheets pass (reads without side effects); window.fetch is wrapped as
     well, so a request that slipped past would be refused and a red "Demo · error" chip comes up (a tap ends the demo). localStorage writes stay in memory (lsSet); the look,
     the saver and the reports come back as they were. The host hears only what a mic gesture sends ({voice:"start"|"stop"|"cancel"}, the
     unchanged contract) and its text lands in the demo's card or chat; without the host's voice (or &voice=script) the mics play a sample
     take instead — no bridge, no getUserMedia. Nothing is sent by itself: the dictated answer waits in the card for Send ---------- */
  // seven sessions as on the product page (one waiting, five at work, one done), each with its tool and its own lane colour; A and B carry
  // the scenario (A finishes, B asks), the rest keep the board alive. Text lists (eDo, fDo, …) rotate every ~14 s, one line at a time
  var DEMO_TXT = {
    pl: { a: "Testy dostępności", aDo: "Sprawdza kontrast i etykiety formularza", aTest: "Uruchamia testy · 14/14", aDone: "Formularz dostępny · 14/14 testów",
      b: "Module One · strona", bDo: "Porównuje dwa układy strony głównej", bAsk: "Pyta o układ strony głównej", bBuild: "Buduje stronę główną · ", bDone: "Strona główna gotowa · ",
      c: "Przegląd projektu", cDone: "Uwagi do makiet są gotowe", d: "Dokumentacja", dDo: ["Aktualizuje dokumentację API", "Opisuje nowe endpointy", "Sprawdza przykłady kodu"],
      e: "Research dostawców", eDo: ["Zbiera źródła · 12 stron", "Porównuje 4 dostawców", "Pisze podsumowanie"],
      f: "Kontrola wydania", fDo: ["Buduje wersję 1.4", "Sprawdza podpis aplikacji", "Uruchamia testy wydania"], fDone: "Wersja 1.4 sprawdzona",
      g: "Skrzynka odbiorcza", gDo: ["Czyta 23 nowe wiadomości", "Grupuje wątki", "Szkicuje odpowiedzi"], where: "Terminal",
      qh: "Układ strony", q: "Który układ strony głównej wybrać?", o1: "Jedna kolumna", o1d: "Krótkie sekcje, jedna pod drugą",
      o2: "Dwie kolumny", o2d: "Tekst obok zrzutów produktu", say: "Jedna kolumna, a zrzuty w galerii na dole", cmd: "Sprawdź formularz rejestracji na telefonie",
      reply: "Proponuję poprosić {name} o sprawdzenie formularza na telefonie.", prompt: "Sprawdź formularz rejestracji na telefonie i odpowiedz jednym zdaniem.", sent: "Dostarczono do terminala.",
      aTk: ["Sprawdzić kontrast", "Opisać pola formularza", "Uruchomić testy", "Poprawić dwie etykiety", "Powtórzyć testy"], wf: "porownanie-dostawcow", wfP: ["Zbieranie", "Porównanie", "Podsumowanie"],
      idle: "Czeka na polecenie", spawnSay: "Sprawdź, czy formularz zapisu działa na telefonie", spawnDo: "Uruchamia się", stopped: "Tura przerwana",
      spawnReply: "Uruchomię nowego agenta w {name}. Sprawdź pierwszą wiadomość i stuknij Start.", spawnPrompt: "Przejrzyj otwarte zgłoszenia i przygotuj listę poprawek" },
    en: { a: "Accessibility QA", aDo: "Checking the form's contrast and labels", aTest: "Running tests · 14/14", aDone: "Form accessible · 14/14 tests",
      b: "Module One · website", bDo: "Comparing two homepage layouts", bAsk: "Asks which layout to use", bBuild: "Building the homepage · ", bDone: "Homepage ready · ",
      c: "Design review", cDone: "Notes on the mock-ups are ready", d: "Documentation", dDo: ["Updating the API docs", "Describing the new endpoints", "Checking the code samples"],
      e: "Provider research", eDo: ["Collecting sources · 12 pages", "Comparing 4 providers", "Writing the summary"],
      f: "Release checks", fDo: ["Building version 1.4", "Checking the app signature", "Running the release tests"], fDone: "Version 1.4 checked",
      g: "Inbox", gDo: ["Reading 23 new messages", "Grouping the threads", "Drafting replies"], where: "Terminal",
      qh: "Layout", q: "Which homepage layout should we use?", o1: "Single column", o1d: "Short sections, one under another",
      o2: "Two columns", o2d: "Text next to product screenshots", say: "Single column, with the screenshots in a gallery at the bottom", cmd: "Check the sign-up form on a phone",
      reply: "I suggest asking {name} to check the form on a phone.", prompt: "Check the sign-up form on a phone and answer in one sentence.", sent: "Delivered to the terminal.",
      aTk: ["Check the contrast", "Label the form fields", "Run the tests", "Fix two labels", "Re-run the tests"], wf: "provider-comparison", wfP: ["Collect", "Compare", "Summarise"],
      idle: "Waiting for a prompt", spawnSay: "Check that the sign-up form works on a phone", spawnDo: "Starting up", stopped: "Turn stopped",
      spawnReply: "I'll start a new agent in {name}. Check the first message and tap Start.", spawnPrompt: "Go through the open issues and draft a list of fixes" }
  };
  function DT() { return DEMO_TXT[LANG] || DEMO_TXT.pl; }
  /* the focus round's scenes (WP-FOCUS F2), for tries and screenshots: &scene=<name> next to ?demo=1. The
     plain demo stays as recorded (no watch, no task list). watch = watched from the start (in order), focus = the dial is up, skew = the
     timeline starts that far in (A finishes at 6 s, B waits from 9 s), ack = alarms taken already, hold = B waits without its question card,
     extra = the scene's sample data (A's task list, E's workflow, idle sessions), act = what the director does once after the first read */
  var DEMO_SCENES = {
    focus: { watch: ["demo:1"], focus: 1, extra: 1 },
    time: { watch: ["demo:2"], focus: 1, extra: 1 },
    multi: { watch: ["demo:5", "demo:1"], focus: 1, skew: 9300, ack: ["demo:1|done"], hold: 1, extra: 1 },
    alarm: { watch: ["demo:1"], focus: 1, skew: 4600, hold: 1, extra: 1 },
    needs: { watch: ["demo:2"], focus: 1, skew: 7800, hold: 1, extra: 1 },
    done: { watch: ["demo:1"], focus: 1, skew: 7000, ack: ["demo:1|done"], hold: 1, extra: 1 },
    swipe: { skew: 3000, extra: 1, idle: 1, act: "swipe" },
    sheet: { skew: 3000, extra: 1, act: "sheet" },
    confirm: { skew: 3000, extra: 1, act: "confirm" },
    closed: { skew: 7000, extra: 1, act: "closed" },
    idle: { skew: 3000, extra: 1, idle: 1, act: "list" },
    idleopen: { skew: 3000, extra: 1, idle: 1, act: "idleopen" },
    watching: { watch: ["demo:5"], skew: 3000, extra: 1, idle: 1, act: "list" },
    watchhome: { watch: ["demo:5"], extra: 1 },
    // NOC-B: the list in the Projects order, a project's screen, and its start card
    projects: { skew: 3000, extra: 1, idle: 1, hold: 1, act: "projects" },
    project: { skew: 3000, extra: 1, idle: 1, hold: 1, act: "project" },
    spawn: { skew: 3000, extra: 1, idle: 1, hold: 1, act: "spawn" }
  };
  var DEMO_SCENE = (function () { var m = /[?&]scene=([a-z]+)(&|$)/.exec(location.search); return m && Object.prototype.hasOwnProperty.call(DEMO_SCENES, m[1]) ? m[1] : ""; })();
  function demoReqId() { return "demo-q-" + demo.run; }
  /* each session's tool, lane colour (dark / light board, the product page's palette) and rhythm: bursts of up to k beads s ms apart
     (±50 %), one burst per period p, a skipped burst with chance q — a test runner rattles, research comes in dense bursts, the docs
     drip. Hashed from the agent and the cycle, so the beads are a function of the clock like the rest of the state */
  var DEMO_AG = {
    1: { tool: "codex", meta: "Codex · gpt-5-codex", dark: "80,192,181", light: "23,125,119", p: 7000, k: 5, s: 450, q: .15 },
    2: { tool: "claude", meta: "Claude Code · opus", dark: "229,145,91", light: "181,91,44", p: 11000, k: 4, s: 900, q: .25 },
    3: { tool: "codex", meta: "Codex · gpt-5-codex", dark: "126,194,137", light: "64,125,75", p: 19000, k: 2, s: 800, q: .5 },
    4: { tool: "claude", meta: "Claude Code · sonnet", dark: "216,182,91", light: "157,121,30", p: 23000, k: 2, s: 1500, q: .4 },
    5: { tool: "claude", meta: "Claude Code · opus", dark: "174,145,223", light: "126,86,166", p: 9000, k: 6, s: 350, q: .3 },
    6: { tool: "codex", meta: "Codex · gpt-5-codex", dark: "117,175,231", light: "46,114,174", p: 15000, k: 3, s: 700, q: .2 },
    7: { tool: "openclaw", meta: "OpenClaw", dark: "220,135,172", light: "165,76,118", p: 13000, k: 3, s: 1100, q: .35 }
  };
  function demoRnd(n, c, k) {
    var h = Math.imul((n * 374761393) ^ (c * 668265263) ^ (k * 1274126177), 2246822519);
    h ^= h >>> 15; h = Math.imul(h, 3266489917); h ^= h >>> 13;
    return (h >>> 0) / 4294967296;
  }
  // the timeline (t = ms since the demo's first read, T0 — the baseline of new requests and the pet's counters): A works and finishes at 6 s,
  // B works, needs the owner at 9 s and asks at 10.5 s; the answer (R) puts B back to work at R+1.5 s and done at R+9 s. C finished 22 min
  // before, D, E and G work all along, F finishes a release every 80 s (52 s of work, then done until the next one). The whole state is a
  // function of the clock and the answer, so a skipped clock skips ahead
  function demoBody() {
    var now = Date.now();
    if (!demo.t0) demo.t0 = now - (demo.skew || 0);
    var T = DT(), t0 = demo.t0, t = now - t0, ans = demo.ans, list = [], lightT = cfg.theme === "light", sc = DEMO_SCENES[demo.scene] || null;
    function clip(s) { s = String(s || ""); return s.length > 40 ? s.slice(0, 39) + "…" : s; }
    // activity beads: the agent's own rhythm over the last 4 min, one bead per 90 s before that
    function beads(n, from, to) {
      var out = [], R = DEMO_AG[n], x, c, lo = Math.max(from, to - 240000);
      for (x = Math.ceil(Math.max(from, to - 10800000) / 90000) * 90000; x < lo; x += 90000) out.push(x);
      for (c = Math.floor(lo / R.p) - 1; c * R.p <= to; c++) {
        var cc = ((c % 1000003) + 1000003) % 1000003;
        if (demoRnd(n, cc, 0) < R.q) continue;
        var tj = c * R.p + demoRnd(n, cc, 1) * R.p * .5, k = 1 + Math.floor(demoRnd(n, cc, 2) * R.k), j;
        for (j = 0; j < k; j++) { if (tj >= lo && tj <= to) out.push(Math.round(tj)); tj += R.s * (.5 + demoRnd(n, cc, 3 + j)); }
      }
      return out;
    }
    function ag(n, name, kind, since) {
      var G = DEMO_AG[n];
      return { id: "demo:" + n, sessionId: "demo-" + demo.run + "-" + n, name: name, glyphSvg: "", tool: G.tool, tint: lightT ? G.light : G.dark, kind: kind, meta: G.meta,
        where: T.where + " · ttys00" + n, since: since,
        group: "working", detail: null, certainty: "certain", ageMs: 0, elapsedMs: 0, activity: [], errors: [], feed: [], verdict: null, verdictAt: null,
        report: null, judging: false, empty: false, nudge: null, lastNudge: null, active: false, inPlugin: false, workflows: [], request: null,
        canRetry: false, networkError: false, closed: false, resumable: false };
    }
    // a text list rotates (one line per ~14 s, each agent at its own offset)
    function line(a, text) { return typeof text === "string" ? text : text[Math.floor((now / 1000 + a.since % 97) / 14) % text.length]; }
    function work(a, text, from) {
      var n = +a.id.slice(5), s = from || a.since;
      a.group = "working"; a.detail = { kind: "doing", text: line(a, text) }; a.elapsedMs = now - s; a.activity = beads(n, a.actFrom || a.since, now);
      // the list sorts a group by age: a fixed small age per agent keeps the order still (the rhythm lives in the beads, not in reshuffles)
      a.ageMs = n * 700 + now % 500;
      a.feed = [{ at: now - a.ageMs, text: a.detail.text }];
      return a;
    }
    function done(a, at, text, quiet) {
      a.group = "done"; a.detail = { kind: "done", text: text }; a.verdict = quiet ? null : "done_verified"; a.verdictAt = quiet ? null : at; a.ageMs = now - at; a.elapsedMs = at - a.since;
      a.activity = beads(+a.id.slice(5), a.since, at); a.feed = [{ at: at, text: text }];
      return a;
    }
    var A = ag(1, T.a, "interactive", t0 - 840000), B = ag(2, T.b, "interactive", t0 - 360000);
    list.push(t < 6000 ? work(A, t < 3000 ? T.aDo : T.aTest) : done(A, t0 + 6000, T.aDone));
    if (ans && now - ans.at >= 9000) done(B, ans.at + 9000, T.bDone + clip(ans.text));
    else if (ans && now - ans.at >= 1500) work(B, T.bBuild + clip(ans.text), ans.at + 1500);
    else if (t >= 9000) {
      B.group = "needs"; B.detail = { kind: "asked", text: T.bAsk }; B.ageMs = now - (t0 + 9000); B.elapsedMs = 0; B.activity = beads(2, B.since, t0 + 9000);
      if (t >= 10500 && !(sc && sc.hold)) B.request = { id: demoReqId(), type: "question", via: "hook", tool: "AskUserQuestion", summary: T.q,
        questions: [{ question: T.q, header: T.qh, multiSelect: false, options: [{ label: T.o1, description: T.o1d }, { label: T.o2, description: T.o2d }] }] };
    } else work(B, T.bDo);
    list.push(B);
    // three sessions only (fewer and larger): A finishes, B asks, E keeps researching
    var E = work(ag(5, T.e, "interactive", t0 - 1500000), T.eDo);
    list.push(E);
    if (sc && sc.extra) {
      // the scenes' sample data: A's task list while it works, E's workflow, quiet sessions to fold
      if (A.group === "working") { var td = t < 2000 ? 2 : t < 4000 ? 3 : 4; A.tasks = { done: td, total: 5, current: T.aTk[td] }; }
      var wd = 4 + Math.min(2, Math.floor(t / 15000));
      E.workflows = [{ id: "demo-wf-" + demo.run, name: T.wf, state: "running", startedAt: t0 - 1440000, updatedAt: now, total: 9, done: wd,
        phases: [{ title: T.wfP[0], total: 4, done: 4, running: 0 }, { title: T.wfP[1], total: 3, done: wd - 4, running: 3 - (wd - 4) }, { title: T.wfP[2], total: 2, done: 0, running: 0 }],
        running: [{ label: T.wfP[1], phase: T.wfP[1], tool: "WebFetch" }, { label: T.wfP[1], phase: T.wfP[1], tool: "WebSearch" }].slice(0, 3 - (wd - 4)) }];
      if (sc.idle) [[3, T.c, 2400000], [4, T.d, 3300000], [6, T.f, 4800000], [7, T.g, 6900000]].forEach(function (x) {
        var q = ag(x[0], x[1], "interactive", t0 - x[2] - 600000);
        q.group = "idle"; q.detail = { kind: "idle", text: T.idle }; q.ageMs = x[2]; q.lastActive = now - x[2]; q.activity = beads(x[0], q.since, now - x[2]);
        list.push(q);
      });
    }
    demoSpawned(list, now, T);
    demoFocusState(list, now);
    var projects = demoProjects(list, now);
    return { now: now, build: BUILD, master: demo.master, agents: list, projects: projects, spawn: demoSpawnCaps(now), owner: { idleMs: 0 }, judge: null, hidden: 0, net: { online: true, checkedAt: now, outages: [], stalled: [] },
      settings: demo.settings, settled: [], monitorOnly: false, serverInstanceId: "demo", commander: demo.commander,
      watched: demo.watched.slice(), alarms: demo.alarms.slice(), closing: demo.closing.map(function (c) { return { closeId: c.closeId, ids: c.ids.slice(), at: c.at }; }) };
  }
  // the stand-in's side of the focus round, as the daemon does it: a close is carried out 5 s after the request (the session shows as
  // closed, Resume ready), and a watched agent that turns done or needs raises one alarm per state (a return to work re-arms it)
  function demoFocusState(list, now) {
    demo.closing = demo.closing.filter(function (c) {
      if (now - c.at < 5000) return true;
      c.ids.forEach(function (id) { demo.closedAt[id] = c.at + 5000; });
      demo.watched = demo.watched.filter(function (id) { return c.ids.indexOf(id) < 0; });
      return false;
    });
    list.forEach(function (a) {
      if (demo.closedAt[a.id]) { a.closed = true; a.closedAt = demo.closedAt[a.id]; a.resumable = true; a.request = null; a.tasks = null; a.workflows = []; }
      a.watched = !a.closed && demo.watched.indexOf(a.id) >= 0;
      if (!a.watched) return;
      var g = a.group === "done" || a.group === "needs" ? a.group : null;
      ["done", "needs"].forEach(function (k) { if (k !== g) delete demo.alSeen[a.id + "|" + k]; });
      if (g && !demo.alSeen[a.id + "|" + g]) { demo.alSeen[a.id + "|" + g] = 1; demo.alarms.push({ id: a.id, kind: g, at: now }); }
    });
  }
  /* NOC-B: the stand-in's projects (WP-NOC K.1, K.3): a big folder of the Desktop, a manual group, a repo with its branch (pinned) and a
     pinned repo with no agents; the inbox has no project (Other). Paths are placeholders. Started agents (POST /api/spawn) join their project
     1.5 s later and keep working; a stopped turn (POST /api/interrupt) leaves its agent idle. The stand-in's rate.remaining counts the hour
     only, so the minute's limit shows as the daemon's 429 on the fourth start (the daemon itself reports the smaller of the two windows) */
  var DEMO_PROJ = [
    { id: "p_6d6f6475", label: "moduleONE", kind: "folder", cwd: "/Users/you/Projects/moduleONE", branch: null, pinned: false, of: [1, 2, 3] },
    { id: "g_7265730a", label: "Research", kind: "group", cwd: "/Users/you/Desktop/Notes/vault", branch: "master", pinned: true, of: [5] },
    { id: "p_77656273", label: "website", kind: "repo", cwd: "/Users/you/Desktop/Projects/website", branch: "main", pinned: true, of: [4, 6] },
    { id: "p_7661756c", label: "vault", kind: "repo", cwd: "/Users/you/Desktop/Notes/vault", branch: "master", pinned: true, of: [] }
  ];
  function demoProjDefs() {
    return DEMO_PROJ.concat(demo.groups || []).filter(function (q) { return !demo.unpinned[q.id] || q.kind !== "group"; }).map(function (q) {
      return Object.assign({}, q, { label: demo.names[q.id] || q.label, pinned: q.pinned && !demo.unpinned[q.id] });
    });
  }
  function demoSpawned(list, now, T) {
    function clip(s) { s = String(s || ""); return s.length > 40 ? s.slice(0, 39) + "…" : s; }
    (demo.spawned || []).forEach(function (s) {
      if (now - s.at < 1500) return;
      var n = s.provider === "codex" ? 1 : 2, G = DEMO_AG[n];
      list.push({ id: "demo:s" + s.k, sessionId: s.sid, name: s.prompt ? clip(s.prompt) : T.spawnDo, glyphSvg: "", tool: G.tool, tint: cfg.theme === "light" ? G.light : G.dark,
        kind: "interactive", meta: G.meta, where: T.where + " · ttys01" + s.k, since: s.at, demoProj: s.project,
        group: "working", detail: { kind: "doing", text: s.prompt ? clip(s.prompt) : T.spawnDo }, certainty: "certain", ageMs: 200 + s.k * 10, elapsedMs: now - s.at,
        activity: [s.at + 1500, s.at + 2600, now - 800].filter(function (x) { return x <= now; }), errors: [], feed: [{ at: s.at + 1500, text: T.spawnDo }], verdict: null, verdictAt: null,
        report: null, judging: false, empty: false, nudge: null, lastNudge: null, active: false, inPlugin: true, workflows: [], request: null,
        canRetry: false, networkError: false, closed: false, resumable: false });
    });
    list.forEach(function (a) {
      var at = demo.stopped[a.id];
      if (at && a.group === "working") { a.group = "idle"; a.detail = { kind: "idle", text: T.stopped }; a.ageMs = now - at; a.lastActive = at; a.elapsedMs = null; a.tasks = null; }
    });
  }
  function demoProjects(list, now) {
    var defs = demoProjDefs(), RANK = { needs: 0, stuck: 1, working: 2, done: 3, idle: 4, empty: 5 };
    list.forEach(function (a) {
      var n = +String(a.id).slice(5), P = null, want = demo.assign[a.sessionId] || a.demoProj || null;
      defs.forEach(function (q) { if (want ? q.id === want : q.of && q.of.indexOf(n) >= 0) P = q; });
      a.project = P ? { id: P.id, label: P.label } : null;
      a.branch = P ? P.branch : null;
      if (P) a.cwd = P.cwd;
      a.canInterrupt = !a.closed && a.group === "working" && a.kind === "interactive";
    });
    var out = defs.map(function (q) {
      var c = { needs: 0, stuck: 0, working: 0, done: 0, idle: 0, open: 0 }, last = null;
      list.forEach(function (a) {
        if (!a.project || a.project.id !== q.id) return;
        var t = a.lastActive != null ? +a.lastActive : now - (a.ageMs || 0);
        if (last == null || t > last) last = t;
        if (a.closed || a.empty) return;
        c.open++;
        if (a.verdict === "stuck" || (a.detail && (a.detail.kind === "stuck" || a.detail.kind === "error"))) c.stuck++;
        else c[a.group === "terminal" ? "idle" : a.group]++;
      });
      var st = !c.open ? "empty" : c.needs ? "needs" : c.stuck ? "stuck" : c.working ? "working" : c.done ? "done" : "idle";
      return { id: q.id, label: q.label, name: demo.names[q.id] || (q.kind === "group" ? q.label : null), kind: q.kind, cwd: q.cwd, branch: q.branch, pinned: !!q.pinned, state: st, counts: c,
        lastActive: last, canSpawn: true, lastUsedAt: last || 0, mode: "default", trusted: q.kind === "group" ? null : true };
    }).filter(function (p) { return p.counts.open || p.pinned || p.kind === "group" || (p.lastActive != null && now - p.lastActive < 86400000); });
    out.sort(function (x, y) { return RANK[x.state] - RANK[y.state] || (y.lastActive || 0) - (x.lastActive || 0) || (x.label < y.label ? -1 : x.label > y.label ? 1 : 0); });
    return out;
  }
  function demoSpawnCaps(now) {
    var hour = (demo.starts || []).filter(function (t) { return now - t < 3600000; }).length;
    return { available: true, providers: ["claude", "codex"], targets: ["obsidian", "terminal"], hosts: [{ hostId: "demo-obsidian", label: "Obsidian" }], maxPromptChars: 2000,
      rate: { perMinute: 3, perHour: 20, remaining: Math.max(0, 20 - hour) } };
  }
  function demoHex() { return ("0000000" + Math.floor(Math.random() * 4294967296).toString(16)).slice(-8); }
  function demoRow(q) {
    var p = null;
    (demoBody().projects || []).forEach(function (x) { if (x.id === q) p = x; });
    return p;
  }
  // the project routes of the stand-in: a start (rate-limited like the daemon), a stopped turn, and the pins, names, groups and moves
  function demoProjRoute(path, b) {
    var now = Date.now();
    if (path === "/api/spawn") {
      if (b.confirm !== true) return [400, { ok: false, error: "needs-confirm" }];
      var P = null;
      demoProjDefs().forEach(function (q) { if (q.id === b.project) P = q; });
      if (!P) return [404, { ok: false, error: "unknown-project" }];
      demo.starts = demo.starts.filter(function (t) { return now - t < 3600000; });
      var last = demo.starts.filter(function (t) { return now - t < 60000; });
      if (last.length >= 3) return [429, { ok: false, error: "rate-limit", retryAfterMs: Math.max(1000, 60000 - (now - last[0])) }];
      demo.starts.push(now);
      var prov = b.provider === "codex" ? "codex" : "claude", k = demo.spawned.length + 1, sid = prov === "claude" ? "demo-" + demo.run + "-s" + k : null;
      demo.spawned.push({ k: k, sid: sid || "demo-" + demo.run + "-x" + k, project: P.id, provider: prov, prompt: typeof b.prompt === "string" ? b.prompt : "", at: now });
      return [200, { ok: true, spawnId: "s_" + demoHex(), provider: prov, sessionId: sid, target: "obsidian", id: null, project: { id: P.id, label: P.label } }, 700];
    }
    if (path === "/api/interrupt") {
      var ia = agentById(b.id);
      if (typeof b.id !== "string" || !ia) return [404, { ok: false, error: "unknown-agent" }];
      if (ia.group !== "working") return [409, { ok: false, error: "not-working" }];
      if (!ia.canInterrupt) return [409, { ok: false, error: "no-terminal" }];
      demo.stopped[b.id] = now;
      return [200, { ok: true, key: "esc" }];
    }
    var id = typeof b.id === "string" ? b.id : "";
    if (path === "/api/projects/add") {
      if (typeof b.cwd !== "string" || b.cwd.charAt(0) !== "/") return [400, { ok: false, error: "bad-path", reason: "not-absolute" }];
      var had = null;
      demoProjDefs().forEach(function (q) { if (q.cwd === b.cwd && q.kind !== "group") had = q; });
      if (had) { delete demo.unpinned[had.id]; return [200, { ok: true, existed: true, project: demoRow(had.id) }]; }
      var nq = { id: "p_" + demoHex(), label: typeof b.name === "string" && b.name ? b.name : b.cwd.split("/").pop() || "folder", kind: "folder", cwd: b.cwd, branch: null, pinned: true, of: [] };
      demo.groups.push(nq);
      return [200, { ok: true, existed: false, project: demoRow(nq.id) }];
    }
    if (path === "/api/projects/group") {
      if (typeof b.name !== "string" || !b.name.trim() || b.name.length > 48) return [400, { ok: false, error: "bad-name" }];
      if (typeof b.cwd !== "string" || b.cwd.charAt(0) !== "/") return [400, { ok: false, error: "bad-path", reason: "not-absolute" }];
      var gq = { id: "g_" + demoHex(), label: b.name.trim(), kind: "group", cwd: b.cwd, branch: null, pinned: true, of: [] };
      demo.groups.push(gq);
      return [200, { ok: true, project: demoRow(gq.id) }];
    }
    if (!pidOk(id) && path !== "/api/projects/assign") return [400, { ok: false, error: "bad-id" }];
    if (path === "/api/projects/remove") { if (!demoRow(id)) return [404, { ok: false, error: "unknown-project" }]; demo.unpinned[id] = 1; return [200, { ok: true }]; }
    if (path === "/api/projects/rename") {
      if (!demoRow(id)) return [404, { ok: false, error: "unknown-project" }];
      if (b.name != null && (typeof b.name !== "string" || b.name.length > 48)) return [400, { ok: false, error: "bad-name" }];
      if (b.name) demo.names[id] = b.name.trim(); else delete demo.names[id];
      return [200, { ok: true, project: demoRow(id) }];
    }
    if (path === "/api/projects/assign") {
      var ag0 = agentById(id);
      if (!ag0) return [404, { ok: false, error: "unknown-agent" }];
      if (!ag0.sessionId) return [409, { ok: false, error: "no-session" }];
      if (b.project !== null && !demoRow(b.project)) return [404, { ok: false, error: "unknown-project" }];
      if (b.project === null) delete demo.assign[ag0.sessionId]; else demo.assign[ag0.sessionId] = b.project;
      var pr0 = b.project === null ? null : demoRow(b.project);
      return [200, { ok: true, project: pr0 ? { id: pr0.id, label: pr0.label } : null }];
    }
    return null;
  }
  // the stand-in's answers: [status, body, delay]. /api/respond takes the demo's open question once (then 409, as the bridge would); the
  // settings change only the demo's copy; the planner drafts one prompt to a working agent; anything else is a 404 — never passed on
  function demoRoute(method, path, b) {
    var T = DT();
    if (method === "GET" && path === "/api/agents") return [200, demoBody()];
    if (method === "GET" && path === "/api/config") return [200, {}];
    if (method === "GET" && path === "/api/projects") return [200, { ok: true, rev: demo.spawned.length + 1, projects: demoBody().projects }];
    if (method !== "POST") return [404, { ok: false }];
    if (path === "/api/spawn" || path === "/api/interrupt" || path.indexOf("/api/projects/") === 0) { var pr = demoProjRoute(path, b); if (pr) return pr; }
    if (path === "/api/respond") {
      var B = agentById("demo:2"), r = hookReq(B), ans = b.answers && typeof b.answers === "object" ? b.answers : {}, k = Object.keys(ans)[0];
      if (demo.ans || !r || b.requestId !== r.id || b.requestId !== demoReqId()) return [409, { ok: false, error: "request is no longer open" }];
      demo.ans = { at: Date.now(), text: String((k && ans[k]) || b.feedback || "") };
      return [200, { ok: true }];
    }
    if (path === "/api/settings") { Object.keys(b).forEach(function (k) { demo.settings[k] = k === "list" ? Object.assign({}, demo.settings.list, b.list) : b[k]; }); return [200, { ok: true }]; }
    if (path === "/api/master") { demo.master = Object.assign({}, demo.master, b); return [200, { ok: true, master: demo.master }]; }
    // GLAUKA-ROZMOWA §5.1: Glauka's answer (the persona) — what was done today from the demo's rows, otherwise a prompt for a working agent
    // with Send to confirm; the actions she proposes answer here too (POST /api/answer takes the demo's question like /api/respond)
    if (path === "/api/commander/plan" && b.persona === "glauka" && !/start|uruchom|new agent/i.test(String(b.message || ""))) return demoGlauka(b, T);
    if (path === "/api/answer") {
      var B2 = agentById("demo:2"), r2 = hookReq(B2), q2 = r2 && r2.questions && r2.questions[0] && Array.isArray(r2.questions[0].options) ? r2.questions[0].options : [];
      if (demo.ans || !r2 || b.requestId !== r2.id || b.requestId !== demoReqId() || typeof b.option !== "number" || !q2[b.option]) return [409, { ok: false, error: "changed" }];
      demo.ans = { at: Date.now(), text: String(q2[b.option].label || "") };
      return [200, { ok: true, via: "decision" }];
    }
    if (path === "/api/follow" || path === "/api/glauka/did") return [200, { ok: true }];
    if (path === "/api/commander/plan") {
      // NOC-B: "start", "uruchom" or "new agent" — the planner proposes a start in the first project (the card opens, nothing starts)
      if (/start|uruchom|new agent/i.test(String(b.message || ""))) {
        var fp = (demoBody().projects || [])[0], said = String(b.message || ""), ci = said.indexOf(":");
        return [200, { ok: true, plan: { id: "demo-plan-" + Date.now().toString(36), source: "model", reply: T.spawnReply.replace("{name}", fp ? fp.label : ""), deliveries: [], expiresAt: Date.now() + 300000,
          spawn: fp ? { project: fp.id, projectLabel: fp.label, prompt: ci >= 0 && said.slice(ci + 1).trim() ? said.slice(ci + 1).trim() : T.spawnPrompt, provider: "claude" } : null } }, 1200];
      }
      var tg = null;
      (data ? data.agents : []).forEach(function (a) { if (!tg && a.group === "working" && a.kind === "interactive") tg = a; });
      tg = tg || agentById("demo:5");
      demo.plan = tg ? [{ agentId: tg.id, agentName: tg.name, prompt: T.prompt }] : [];
      return [200, { ok: true, plan: { id: "demo-plan-" + Date.now().toString(36), source: "model", reply: T.reply.replace("{name}", tg ? tg.name : ""), deliveries: demo.plan, expiresAt: Date.now() + 300000 } }, 1200];
    }
    if (path === "/api/commander/send") return [200, { ok: true, results: (demo.plan || []).map(function (d) { return { agentId: d.agentId, ok: true, message: T.sent }; }) }];
    if (path === "/api/commander/transcribe") return [200, { text: askCur ? T.say : T.cmd }, 900];
    if (path === "/api/focus") return [200, { result: "elsewhere" }];
    if (path === "/api/retry") return [200, { results: [] }];
    if (/^\/api\/(preview|archive|unarchive|nudge|resume)$/.test(path)) return [200, { ok: true }];
    // the focus round (WP-FOCUS): watch (five at most), the alarm's acknowledgement, close with its 5 s undo — the daemon's answers
    if (path === "/api/watch") {
      if (typeof b.id !== "string" || !agentById(b.id)) return [404, { ok: false, error: "unknown agent" }];
      if (b.on === true && demo.watched.indexOf(b.id) < 0) { if (demo.watched.length >= 5) return [409, { ok: false, error: "limit" }]; demo.watched.push(b.id); }
      if (b.on !== true) demo.watched = demo.watched.filter(function (x) { return x !== b.id; });
      return [200, { watched: demo.watched.slice() }];
    }
    if (path === "/api/alarm/ack") { demo.alarms = demo.alarms.filter(function (x) { return x.id !== b.id; }); return [200, { ok: true }]; }
    if (path === "/api/close") {
      var ids = Array.isArray(b.ids) ? b.ids.filter(function (x) { return typeof x === "string"; }) : [], live = ids.filter(function (x) { var a = agentById(x); return !!a && !a.closed; });
      if (!ids.length || live.length !== ids.length) return [404, { ok: false, error: "no-process", ids: ids.filter(function (x) { return live.indexOf(x) < 0; }) }];
      var busy = live.filter(function (x) { return agentById(x).group === "working"; });
      if (busy.length && b.confirm !== true) return [409, { ok: false, error: "needs-confirm", ids: busy }];
      var c = { closeId: "demo-close-" + Date.now().toString(36), ids: live, at: Date.now() };
      demo.closing.push(c);
      return [200, { closeId: c.closeId, ids: c.ids.slice(), at: c.at }];
    }
    if (path === "/api/close/undo") {
      var hit = demo.closing.filter(function (x) { return x.closeId === b.closeId; })[0];
      if (!hit || Date.now() - hit.at >= 5000) return [410, { ok: false, error: "too-late" }];
      demo.closing = demo.closing.filter(function (x) { return x !== hit; });
      return [200, { undone: true }];
    }
    return [404, { ok: false }];
  }
  function demoGlauka(b, T) {
    var pl = LANG !== "en", msg = String(b.message || ""), rows = (data ? data.agents : []).filter(function (a) { return !a.empty && !a.closed; }), id = "demo-plan-" + Date.now().toString(36);
    var g = { v: 1, conversationId: typeof b.conversationId === "string" ? b.conversationId : "c_default", lang: pl ? "pl" : "en", refs: [], journal: "ok", points: [], suggestions: [] };
    var hm = function (t) { var d = new Date(t || Date.now()); return ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2); };
    if (/zrobil|zrobił|dzisiaj|dziś|today|did we|done/i.test(msg)) {
      var fin = rows.filter(function (a) { return a.group === "done"; }), wait = rows.filter(function (a) { return a.group === "needs"; });
      g.intent = "done";
      g.say = pl ? "Dziś " + (fin.length ? fin.map(function (a) { return a.name; }).join(" i ") + " skończył pracę" : "nic się jeszcze nie skończyło") + (wait.length ? ", a " + wait[0].name + " czeka na Ciebie." : ".")
        : "Today " + (fin.length ? fin.map(function (a) { return a.name; }).join(" and ") + " finished" : "nothing has finished yet") + (wait.length ? ", and " + wait[0].name + " is waiting for you." : ".");
      g.points = rows.slice(0, 5).map(function (a) { return hm(a.since) + " " + a.name + ": " + String(a.detail && a.detail.text || a.group); });
      if (wait.length) g.suggestions.push({ id: "s1", kind: "open", agentId: wait[0].id, agentName: wait[0].name, label: "Open " + wait[0].name, run: "tap" });
      g.suggestions.push({ id: "s" + (g.suggestions.length + 1), kind: "ask", label: "Tell me more", text: pl ? "Opowiedz więcej" : "Tell me more", run: "tap" });
      return [200, { ok: true, plan: { id: id, source: "model", reply: g.say, deliveries: [], actions: [], spawn: null, expiresAt: Date.now() + 300000, glauka: g } }, 1400];
    }
    var tg = null;
    rows.forEach(function (a) { if (!tg && a.group === "working" && a.kind === "interactive") tg = a; });
    tg = tg || agentById("demo:5");
    demo.plan = tg ? [{ agentId: tg.id, agentName: tg.name, prompt: T.prompt }] : [];
    g.intent = "command"; g.say = T.reply.replace("{name}", tg ? tg.name : "");
    if (tg) g.suggestions.push({ id: "s1", kind: "send", agentId: tg.id, agentName: tg.name, label: "Send to " + tg.name, confirmText: "Sending to " + tg.name, planId: id, run: "confirm" });
    return [200, { ok: true, plan: { id: id, source: "model", reply: g.say, deliveries: demo.plan, actions: [], spawn: null, expiresAt: Date.now() + 300000, glauka: g } }, 1400];
  }
  function demoPath(u) { return String(u).replace(/^[a-z]+:\/\/[^\/]*/i, "").split("?")[0]; }
  function demoPass(method, path) { return method === "GET" && (path === "/api/pets" || path.indexOf("/assets/pet/") === 0); }
  function demoFetch(u, init) {
    var path = demoPath(u), method = String(init.method || "GET").toUpperCase(), b = null;
    if (demoPass(method, path)) return window.fetch(u, init);
    try { b = typeof init.body === "string" ? JSON.parse(init.body) : null; } catch (err) {}
    var out = demoRoute(method, path, b && typeof b === "object" ? b : {});
    return new Promise(function (ok) {
      setTimeout(function () { ok(new Response(JSON.stringify(out[1]), { status: out[0], headers: { "Content-Type": "application/json" } })); }, out[2] || 120 + Math.round(Math.random() * 180));
    });
  }
  // the second line: any other caller of window.fetch while the demo runs is refused (and counted on the chip), the pets excepted
  function demoWrap() {
    if (demo.real) return;
    var real = demo.real = window.fetch;
    demo.wrapped = window.fetch = function (u, init) {
      var path = demoPath(u && u.url ? u.url : u), method = String((init && init.method) || (u && u.method) || "GET").toUpperCase();
      if (demo.on && !demoPass(method, path)) { demo.leak++; demoChip(); return Promise.reject(new Error("demo: " + method + " " + path + " refused")); }
      return real.call(window, u, init);
    };
  }
  function demoUnwrap() { if (demo.real && window.fetch === demo.wrapped) window.fetch = demo.real; demo.real = null; demo.wrapped = null; }
  // the chip shows only a leak (a request the stand-in refused); a clean demo carries no mark on the board
  function demoChip() {
    var c = $("demochip"), t = tr(demo.leak ? "demo.leak" : "demo.chip"), l = tr("demo.stop");
    c.classList.toggle("on", demo.on && demo.leak > 0); c.classList.toggle("leak", demo.leak > 0);
    if ($("demochip-t").textContent !== t) $("demochip-t").textContent = t;
    if (c.getAttribute("aria-label") !== l) c.setAttribute("aria-label", l);
  }
  // Settings: the demo's group on top while it runs (replay, end), a start row at the foot otherwise
  function demoRows(top) {
    if (top !== demo.on) return "";
    var row = function (set, k) { return '<div class="srow act" data-set="' + set + '"><div class="lb">' + esc(tr(k)) + "</div></div>"; };
    return '<div class="sgh">' + esc(tr("demo.group")) + '</div><div class="sg">' + (top ? row("demo-replay", "demo.replay") + row("demo-stop", "demo.stop") : row("demo-start", "demo.start")) + "</div>" +
      '<div class="sfoot">' + esc(tr("demo.foot")) + "</div>";
  }
  // the card's hand-off line: the agent that finished last, within 2 min (demo only, K0 to decide beyond it)
  function askPrev() {
    var best = null, now = Date.now();
    (data ? data.agents : []).forEach(function (a) { if (a.verdict === "done_verified" && isFinite(a.verdictAt) && now - a.verdictAt <= 120000 && (!best || a.verdictAt > best.verdictAt)) best = a; });
    if (!best) return "";
    var s = Math.max(0, Math.round((now - best.verdictAt) / 1000));
    return "<b>✓</b> " + esc(tr("demo.prev", { name: best.name || best.id, age: s < 60 ? s + " s" : Math.floor(s / 60) + " m" }));
  }
  // what the demo changes and gives back: the look and the saver (the server's copy is not touched), the reports, the archive, the alerts
  function demoSave() {
    return { cfg: JSON.stringify(cfg), cfgSetAt: cfgSetAt, ambientAfter: ambientAfter, ambientSetAt: ambientSetAt, fluxOn: fluxOn, fluxSetAt: fluxSetAt, ambKey: ambKey, ambWin: ambWin,
      ring: ring, ephem: ephem, archived: archived, archivedReq: archivedReq, netDismissed: netDismissed, netRetried: netRetried };
  }
  function demoRestore(s) {
    mergeCfg(JSON.parse(s.cfg)); cfgSetAt = s.cfgSetAt;
    ambientAfter = s.ambientAfter; ambientSetAt = s.ambientSetAt; fluxOn = s.fluxOn; fluxSetAt = s.fluxSetAt;
    if (ambKey !== s.ambKey) { ambKey = s.ambKey; Anim.setAmbientKey(Anim.ambientKey()); }
    // the window's own saver switch is written by its row directly (one pinned line): put the stored value back if the demo flipped it
    if (ambWin !== s.ambWin) { ambWin = s.ambWin; lsSet(AMB_WIN_KEY, ambWin ? "1" : "0"); }
    ring = s.ring; ephem = s.ephem; chatSeen = {}; archived = s.archived; archivedReq = s.archivedReq; netDismissed = s.netDismissed; netRetried = s.netRetried;
    applyCfg(); companionChanged();
  }
  // both ways: the requests, drafts, cards, takes and baselines of one side never leak into the other; the next read is a first read
  function demoReset() {
    pollGen++; clearTimeout(pollT); pollBase = true; fails = 0;
    if (askCur) askClose();
    askQueue = []; askSeen = {}; askHold = 0; askBanSet(null); askEl.classList.remove("hint");
    seenReq = {}; toldReq = {}; drafts = {}; pending = {}; sending = {}; alertSeen = {};
    watchOver = {}; alarmAcked = {}; closingLocal = {}; idleOpen = false; recentOpen = false; focusOn = false; focusIdx = 0; focusWant = null; alarmCur = null; alarmEl.classList.remove("on");
    revealClose(); cfmClose(); spawnClose(); projClose(); idleOpenP = {};
    PET.prev = null; PET.once = null; lastNeeds = 0; page = 0; listEl.scrollTop = 0;
    closeSheet(); demoTakeEnd();
    if (rec) recDiscard();
    if (vpend) voiceCancel(vpend);
    if (pex && !mbusy) petClear();
    writeClose();
    $("m-in").value = "";
  }
  function demoStart(how) {
    if (!demo.on) {
      demo.saved = demoSave();
      var st = JSON.parse(JSON.stringify(cfg)), rc = (data && data.commander) || {};
      st.ambientAfterMs = null; st.fluxAmbient = fluxOn;   // no saver of its own: the director puts it up (the owner's value comes back with demoRestore)
      ambientAfter = null;
      demo.settings = st;
      demo.master = Object.assign({ judge: true, nudges: false }, (data && data.master) || {});
      demo.commander = { name: typeof rc.name === "string" && rc.name ? rc.name : "Supervisor", plannerAvailable: true, directAvailable: false, transcription: true, transcriptionWav: false,
        maxMessageChars: 4000, maxTargets: 8, voice: rc.voice || { backend: "off" }, glauka: { v: 1, journal: "on", thread: true, suggestions: true, did: true } };
      demo.ls = {}; demo.leak = 0;
      demoWrap();
      demo.on = true;
      archived = {}; archivedReq = {}; netDismissed = 0; netRetried = 0;
    }
    clearInterval(demo.timer);
    demo.t0 = 0; demo.run = Date.now().toString(36); demo.ans = null; demo.done = {}; demo.plan = null;
    demoReset();
    // the focus round: nobody watched, no alarm, nothing closing — unless the address names a scene (DEMO_SCENES)
    var sc = DEMO_SCENES[DEMO_SCENE] || null;
    demo.scene = sc ? DEMO_SCENE : ""; demo.skew = sc && sc.skew || 0;
    demo.watched = sc && sc.watch ? sc.watch.slice() : []; demo.alarms = []; demo.alSeen = {}; demo.closing = []; demo.closedAt = {};
    demo.starts = []; demo.spawned = []; demo.stopped = {}; demo.names = {}; demo.groups = []; demo.unpinned = {}; demo.assign = {};   // NOC-B: projects
    (sc && sc.ack || []).forEach(function (k) { demo.alSeen[k] = 1; });
    if (sc && sc.focus) focusOn = true;
    ring = []; ephem = []; chatSeen = {};
    stage.classList.add("demo"); stage.classList.toggle("dreal", DEMO_REAL); ROW_H = DEMO_REAL ? 74 : 112; medTip(false); demoChip(); demoSpan(); medLook();
    // from Settings (or a replay) the demo opens on the saver, as ?demo=1&ambient=1 does: the dimmed medallion in the bar, then the board wakes
    if (how !== "url") { goHome(); setAmbient(true); }
    if (tab === "master") renderChat(true);
    if (tab === "settings") renderSettings();
    demo.timer = setInterval(demoTick, 250);
    poll();
  }
  function demoStop() {
    if (!demo.on) return;
    clearInterval(demo.timer); demo.timer = 0;
    demoReset();
    demo.on = false; demo.ls = {};
    var s = demo.saved; demo.saved = null;
    if (s) demoRestore(s);
    demoUnwrap();
    stage.classList.remove("demo", "dreal"); ROW_H = 74; demoChip(); demoSpan(); medLook();
    // a reload after the demo opens the live board: the demo's own parameters leave the address
    try {
      var q = location.search.replace(/^\?/, "").split("&").filter(function (p) { return p && !/^(demo|ambient|loop|voice|real)=/.test(p); }).join("&");
      history.replaceState(history.state, "", location.pathname + (q ? "?" + q : "") + location.hash);
    } catch (err) {}
    // no demo row stays up while the daemon answers (or if it does not): the board is empty until its first read
    if (data) { data = Object.assign({}, data, { agents: [], projects: undefined, spawn: undefined }); render(); }
    if (tab === "master") renderChat(true);
    if (tab === "settings") renderSettings();
    poll();
  }
  // the lanes' axis: 2 min while the demo runs (beads visibly travel and arrive), the 30 min of the real board after it
  function demoSpan() { var la = window.BoardAnims && window.BoardAnims.lanes; if (la && la.setSpan) la.setSpan(demo.on ? 120000 : null); if (la && la.setBig) la.setBig(demo.on && !DEMO_REAL); }
  // the discreet way out, with no mark on the board: a 2 s hold on the clock (top right, a zone 20 px around it) ends the demo
  var demoHold = null;
  function demoHoldEnd() { if (demoHold) { clearTimeout(demoHold.t); demoHold = null; } }
  document.addEventListener("pointerdown", function (e) {
    demoHoldEnd();
    if (!demo.on) return;
    var r = $("clock").getBoundingClientRect(), p = 20;
    if (!r.width || e.clientX < r.left - p || e.clientX > r.right + p || e.clientY < r.top - p || e.clientY > r.bottom + p) return;
    demoHold = { id: e.pointerId, x: e.clientX, y: e.clientY, t: setTimeout(function () { demoHold = null; if (!demo.on) return; demoStop(); if (ambient) wake(); toast(tr("demo.end"), null, 3000); }, 2000) };
  }, true);
  document.addEventListener("pointermove", function (e) { var h = demoHold; if (h && e.pointerId === h.id && Math.abs(e.clientX - h.x) + Math.abs(e.clientY - h.y) > 24) demoHoldEnd(); }, true);
  document.addEventListener("pointerup", demoHoldEnd, true);
  document.addEventListener("pointercancel", demoHoldEnd, true);
  // the director (every 250 ms): what the timeline does to the view — wake to the list at 3 s, a toast when A finishes, the mic's hint after
  // 20 s on the card, a toast when B finishes, the saver 20 s after that, a replay (&loop=1) or the end after 10 min without a touch
  function demoTick() {
    if (!demo.on || !demo.t0 || !data) return;
    var now = Date.now(), t = now - demo.t0, d = demo.done, A = agentById("demo:1"), B = agentById("demo:2");
    if (!d.list && t >= 3000) { d.list = 1; if (ambient || isHome()) { if (ambient) wake("agents"); setHome(false); } }
    var sc = DEMO_SCENES[demo.scene];
    if (sc && sc.act && !d.sc) { d.sc = 1; demoSceneAct(sc.act); }
    if (!d.a && A && A.group === "done") { d.a = 1; toast(tr("demo.done", { name: A.name }), null, 3000); }
    askEl.classList.toggle("hint", !!(askCur && askCur.rid === demoReqId() && now - lastTouch > 20000));
    if (demo.ans && !d.b && B && B.group === "done") { d.b = now; toast(tr("demo.done", { name: B.name }), null, 4000); }
    if (d.b && !d.amb && now - d.b >= 20000 && now - lastTouch >= 20000 && !askCur && !sheetId && !rec && !dtake && !mbusy && !typing()) { d.amb = 1; setAmbient(true); }
    if (demo.loop && d.b && now - d.b >= 36000) { demoStart("replay"); return; }
    if (!demo.loop && now - lastTouch > 600000) demoStop();
  }
  // the scenes' one step after the first read: the list up, then a row opened, the hold sheet, the close card or the close itself
  function demoSceneAct(act) {
    if (ambient) wake("agents");
    focusOn = false; setHome(false);
    if (act === "idleopen") idleOpen = true;
    // NOC-B: the Projects order (the demo's own copy of the look: demoRestore gives the owner's back), a project's screen, its start card
    if (act === "projects" || act === "project" || act === "spawn") { mergeCfg({ list: { sort: "project" } }); demo.settings.list = Object.assign({}, demo.settings.list, { sort: "project" }); }
    render();
    if (act === "project" || act === "spawn") projOpen("p_6d6f6475");
    if (act === "spawn") spawnOpen({ project: "p_6d6f6475", label: "moduleONE", prompt: "", from: "proj" });
    // the folded idle row sits at the foot of the list: the idle scenes scroll it into view
    var ir = (act === "list" || act === "idleopen") && listScroll() ? listEl.querySelector(".ir") : null;
    if (ir && demo.scene !== "watching") listEl.scrollTop = Math.max(0, ir.offsetTop - (act === "idleopen" ? 8 : 200));
    if (act === "swipe") { var row = listEl.querySelector('.r[data-id="demo:5"]'); if (row) revealOpen(row); }
    else if (act === "sheet") openSheet("demo:1", true);
    else if (act === "confirm") closeAgents(["demo:5"], false);
    else if (act === "closed") closeAgents(["demo:1"], false);
  }
  // the sample take (no voice from the host, or &voice=script): the card's mic answers here before its own handler (capture) and the medallion
  // calls demoTakeStart itself (medTakeStart), so no take starts, nothing goes to the host and no microphone opens; the same hold / latch,
  // caption and spinner, then the sample text through voiceText — into the card's field, the chat field or the pet, like a real transcript
  var dtake = null;
  function demoScript() { return demo.on && (demo.voice === "script" || (moHost() && !voiceOk())); }
  function demoTakeStart(which) {
    micFor = which;
    var me = dtake = { which: which, rid: which === "ask" && askCur ? askCur.rid : null, at: Date.now(), down: Date.now(), phase: "rec", tick: 0, timer: 0 };
    transcribing++;   // like a real take: the card queue and the saver wait
    micUI("rec", "Listening… 0:00");
    me.tick = setInterval(function () { if (dtake === me && me.phase === "rec") micUI("rec", "Listening… " + fmtSec(Date.now() - me.at)); }, 250);
    me.timer = setTimeout(demoTakeStop, 8000);
  }
  function demoTakeStop() {
    var me = dtake;
    if (!me || me.phase !== "rec") return;
    me.phase = "busy"; clearInterval(me.tick); clearTimeout(me.timer);
    micUI("busy", "Transcribing…");
    me.timer = setTimeout(function () {
      if (dtake !== me) return;
      dtake = null; transcribing = Math.max(0, transcribing - 1); micIdle();
      voiceText(me.which, me.rid, me.which === "ask" ? DT().say : me.which === "task" ? DT().spawnSay : DT().cmd);
    }, 900);
  }
  function demoTakeEnd() { var me = dtake; if (!me) return; dtake = null; clearInterval(me.tick); clearTimeout(me.timer); transcribing = Math.max(0, transcribing - 1); micIdle(); }
  stage.addEventListener("pointerdown", function (e) {
    if (!demoScript()) return;
    var el = e.target && e.target.closest ? e.target.closest("#ask .amic, #spw .amic") : null;
    if (!el) return;
    var which = el.closest("#spw") ? "task" : "ask";   // Glauka on the start card takes its first message
    if (which === "task" && (!spawnCur || spawnCur.busy)) return;
    e.stopPropagation(); e.preventDefault();
    lastTouch = Date.now();
    try { el.setPointerCapture(e.pointerId); } catch (err) {}
    press(el);
    if (dtake) { if (dtake.which === which) demoTakeStop(); return; }
    if (rec || vpend) return;
    demoTakeStart(which);
  }, true);
  stage.addEventListener("pointerup", function () { var me = dtake; if (me && me.down && Date.now() - me.down >= 300) demoTakeStop(); if (me) me.down = 0; }, true);

  document.addEventListener("visibilitychange", function () { if (!document.hidden) tick(); });
  document.addEventListener("pointerdown", function (e) { lastTouch = Date.now(); if (ambient && !sheetId && e.target !== animEl && !(e.target && e.target.closest && e.target.closest("#sheet,#scrim,#toast,#med"))) wake(); }, true);   // the medallion wakes on its own terms (into Master, a hold records)

  addEventListener("resize", fit);
  applyCfg(); companionChanged(); fit(); Anim.init(); applyView(); clock();
  if (DEMO_URL) demoStart("url"); else poll();
  if (!LANG_HOST) langFetch();
  if (/[?&]ambient=1/.test(location.search)) { var tries = 0; var tm = setInterval(function () { if (data || ++tries > 40) { clearInterval(tm); setAmbient(true); } }, 100); }
})();
</script>
</body>
</html>
`;
