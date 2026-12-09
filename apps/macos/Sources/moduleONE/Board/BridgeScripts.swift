// Skrypty mostu strona ↔ host wstrzykiwane do WKWebView tablicy na module (WP2-03, przeniesione z main.swift bez
// zmian treści; D3 v2 §2.2: zostają stałymi Swifta): bridgeJS (window.__dok: dotyk, przewijanie, audyt),
// keyboardJS (klawiatura Maca dla pól na module, wiadomość {kb} do handlera „ekranik”) i calibrationHTML
// (strona kalibracji 4 rogów; cele = Calibration.targets w MOCore/Touch/Calibration.swift).

/// Pomocnicze funkcje w stronie: klik i przewijanie w punkcie (x, y w ułamkach 0…1 ekranu modułu).
/// Przewijanie zapamiętuje, co ruszyło (window.__dokLast), a __dok.end() kończy gest i oddaje to do logu.
/// __dok.audit() i __dok.resync() służą sprawdzeniu po geście, czy obraz na module zgadza się ze stroną (Scroll niżej).
let bridgeJS = #"""
window.__dok = (function () {
  function pt(nx, ny) { return { x: Math.round(nx * innerWidth), y: Math.round(ny * innerHeight) }; }
  function opts(p, buttons) { return { bubbles: true, cancelable: true, composed: true, view: window, clientX: p.x, clientY: p.y,
    screenX: p.x, screenY: p.y, button: 0, buttons: buttons, pointerId: 1, pointerType: 'touch', isPrimary: true }; }
  // 'div#sl-main.sp' — do logu
  function desc(n) {
    if (!n || !n.tagName) return String(n);
    var c = typeof n.className === 'string' ? n.className.trim().split(/\s+/).filter(Boolean).slice(0, 3).join('.') : '';
    return n.tagName.toLowerCase() + (n.id ? '#' + n.id : '') + (c ? '.' + c : '');
  }
  var lastEl = null, lastFb = false;
  // Pojemniki, których dotknął bieżący gest (przewinięte albo stojące na końcu drogi): po geście wyrównujemy je z ekranem.
  var touched = [];
  function note(n, fallback) {
    lastEl = n; lastFb = fallback;
    if (touched.indexOf(n) < 0) touched.push(n);
    window.__dokLast = { el: desc(n), top: Math.round(n.scrollTop), max: Math.max(0, n.scrollHeight - n.clientHeight), fallback: fallback };
  }
  // Czy n może się jeszcze przesunąć w stronę d na danej osi.
  function room(n, d, vert) {
    var pos = vert ? n.scrollTop : n.scrollLeft, max = vert ? n.scrollHeight - n.clientHeight : n.scrollWidth - n.clientWidth;
    return d > 0 ? pos < max - 1 : pos > 1;
  }
  // Przesunięcie pojemnika PRZYPISANIEM pozycji, nigdy scrollBy(). Przy pageZoom ≠ 1 (moduł: 800/720) WebKit wysyła
  // scrollBy do warstwy na ekranie jako przyrost bez przeliczenia przez zoom: scrollBy(0,100) to scrollTop +100,
  // a obraz +90. Do tego, gdy przed każdą porcją idzie syntetyczne zdarzenie kółka (jak niżej w scroll()), część
  // przyrostów ginie albo się dubluje, losowo. scrollTop liczył się dobrze, obraz rozjeżdżał się z każdym gestem i tak
  // już stał, bo na „końcu drogi” według scrollTop most nic nie przesuwa (19.10: lista ustawień ze scrollTop 0 pokazana
  // ok. 221 px CSS niżej, góra nieosiągalna; dół tak samo). Przypisanie idzie do warstwy jako pozycja bezwzględna
  // i obraz zgadza się z DOM (sprawdzone w WKWebView z pageZoom 800/720: stary most 0 → ekran 8–79 px, ten 0 → 0).
  function move(n, dx, dy) {
    if (dy) n.scrollTop = n.scrollTop + dy;
    if (dx) n.scrollLeft = n.scrollLeft + dx;
  }
  // Wymuszenie pozycji na ekranie. Przypisanie tej samej wartości WebKit pomija, więc ±1 i z powrotem w jednym zadaniu
  // (jedna klatka, bez mignięcia): warstwa dostaje pozycję z DOM, skądkolwiek wziął się rozjazd.
  function resync(n) {
    if (!n || !n.isConnected) return 0;
    var t = n.scrollTop, l = n.scrollLeft, k = 0;
    if (n.scrollHeight - n.clientHeight >= 1) { n.scrollTop = t + (t >= 1 ? -1 : 1); n.scrollTop = t; k = 1; }
    if (n.scrollWidth - n.clientWidth >= 1) { n.scrollLeft = l + (l >= 1 ? -1 : 1); n.scrollLeft = l; k = 1; }
    return k;
  }
  // Górna krawędź pierwszego widocznego dziecka (y w px CSS okna) — „pierwszy wiersz” w logu.
  function firstY(n) {
    for (var c = n.firstElementChild; c; c = c.nextElementSibling) {
      var r = c.getBoundingClientRect();
      if (r.height > 0 || r.width > 0) return Math.round(r.top);
    }
    return null;
  }
  var SCROLLS = /(auto|scroll|overlay)/;
  // Zapas: gdy pod palcem nie ma przewijalnego przodka, przewijamy widoczny kontener tablicy, w którym leży punkt.
  var BOXES = '.sp, #list.scroll, #chat, .dc.ovf, [data-scroll]';
  function boxAt(p) {
    var all = document.querySelectorAll(BOXES), best = null, area = Infinity;
    for (var i = 0; i < all.length; i++) {
      var n = all[i];
      if (!n.getClientRects().length || !n.offsetParent || n.scrollHeight <= n.clientHeight + 1) continue;
      var s = getComputedStyle(n);
      if (s.pointerEvents === 'none' || s.visibility === 'hidden' || +s.opacity < 0.05) continue;   // np. #sl-main pod otwartym podwidokiem
      var r = n.getBoundingClientRect();
      if (p.x < r.left || p.x >= r.right || p.y < r.top || p.y >= r.bottom) continue;
      if (r.width * r.height < area) { best = n; area = r.width * r.height; }
    }
    return best;
  }
  // Bębny z scroll-snap (wybór czasu w ustawieniach): przyciąganie wyłączone na czas gestu, wraca w end(),
  // inaczej każda drobna porcja przewinięcia wracałaby do tej samej pozycji.
  var unsnapped = [];
  function freeSnap(n) {
    if ('__dokSnap' in n || getComputedStyle(n).scrollSnapType === 'none') return;
    n.__dokSnap = n.style.scrollSnapType; n.style.scrollSnapType = 'none'; unsnapped.push(n);
  }
  // Po geście: najbliższy punkt przyciągania w pionie (WebKit sam nie dociąga po przywróceniu scroll-snap-type).
  function snapNow(n) {
    var cur = n.scrollTop, max = n.scrollHeight - n.clientHeight, top = n.getBoundingClientRect().top + n.clientTop, best = null;
    for (var i = 0; i < n.children.length; i++) {
      var c = n.children[i], a = String(getComputedStyle(c).scrollSnapAlign || 'none').split(' ')[0];
      if (a !== 'start' && a !== 'center' && a !== 'end') continue;
      var r = c.getBoundingClientRect(), y = r.top - top + cur;
      var t = a === 'start' ? y : a === 'end' ? y + r.height - n.clientHeight : y + r.height / 2 - n.clientHeight / 2;
      t = Math.max(0, Math.min(max, t));
      if (best === null || Math.abs(t - cur) < Math.abs(best - cur)) best = t;
    }
    if (best !== null && Math.abs(best - cur) >= 1) n.scrollTop = Math.round(best);
  }
  var pressed = null, kept = false;
  // Pojemnik, który ten gest już przewija (z osią): reszta gestu, łącznie z wyhamowaniem, jedzie tylko nim.
  var latched = null;
  var FIELD = 'input, textarea, [contenteditable=""], [contenteditable="true"]';
  return {
    down: function (nx, ny) {
      var p = pt(nx, ny), el = document.elementFromPoint(p.x, p.y); pressed = el;
      window.__dokTouchAt = Date.now();        // klawiatura Maca idzie na moduł tylko tuż po dotyku (keyboardJS)
      window.__dokLast = null; lastEl = null; latched = null; kept = false; touched = [];
      if (!el) return;
      el.dispatchEvent(new PointerEvent('pointerover', opts(p, 0)));
      // Strona anulowała pointerdown (np. przyciski pola pisania): stuknięcie nie zabiera fokusu z pola.
      kept = !el.dispatchEvent(new PointerEvent('pointerdown', opts(p, 1)));
    },
    cancel: function (nx, ny) {
      var p = pt(nx, ny);
      if (pressed) pressed.dispatchEvent(new PointerEvent('pointercancel', opts(p, 0)));
      pressed = null;
    },
    tap: function (nx, ny) {
      var p = pt(nx, ny), el = document.elementFromPoint(p.x, p.y);
      window.__dokTouchAt = Date.now();
      if (!el) { kept = false; return; }
      var md = el.dispatchEvent(new MouseEvent('mousedown', opts(p, 1)));
      var field = el.closest && el.closest(FIELD);
      // stuknięcie w pole = klawiatura Maca tutaj. preventScroll: pole pod palcem i tak widać, a focus() bez niego
      // potrafi przewinąć przodka z overflow:hidden (np. #sl, .view), którego potem żadnym gestem nie da się cofnąć.
      if (field) { try { field.focus({ preventScroll: true }); } catch (e) { field.focus(); } if (window.__dokKb) window.__dokKb(); }
      else if (md && !kept) {
        // Stuknięcie obok pola zdejmuje z niego fokus, jak prawdziwy mousedown w przeglądarce (syntetyczny nie ma
        // domyślnej akcji). Wtedy klawiatura wraca do Maca, a karta z polem może się przerysować.
        var ae = document.activeElement;
        if (ae && ae !== document.body && ae.matches && ae.matches(FIELD) && !ae.contains(el)) ae.blur();
      }
      el.dispatchEvent(new PointerEvent('pointerup', opts(p, 0)));
      el.dispatchEvent(new MouseEvent('mouseup', opts(p, 0)));
      el.dispatchEvent(new MouseEvent('click', opts(p, 0)));
      pressed = null; kept = false;
    },
    scroll: function (nx, ny, dx, dy) {
      if (!dx && !dy) return;      // pusta porcja: bez kółka i bez zapasu, który nadpisałby __dokLast
      var p = pt(nx, ny), el = document.elementFromPoint(p.x, p.y);
      if (!el) return;
      // Najpierw zdarzenie kółka (strona może mieć własną obsługę i je anulować), potem przewinięcie
      // najbliższego przodka, który ma jeszcze dokąd jechać.
      var w = new WheelEvent('wheel', Object.assign(opts(p, 0), { deltaX: dx, deltaY: dy, deltaMode: 0 }));
      if (!el.dispatchEvent(w)) { window.__dokLast = { el: desc(el), top: -1, max: -1, fallback: false, cancelled: true }; return; }
      // Gest jedzie pojemnikiem, który ruszył jako pierwszy: na końcu drogi staje, a zewnętrzny rusza dopiero
      // nowym gestem (jak w iOS). Bez tego bęben minut na końcu przewijał cały arkusz ustawień.
      if (latched) {
        if (latched.n.isConnected) {
          var ld = latched.vert ? dy : dx;
          if (ld && room(latched.n, ld, latched.vert)) move(latched.n, latched.vert ? 0 : ld, latched.vert ? ld : 0);
          note(latched.n, latched.fb); return;
        }
        latched = null;
      }
      // Oś przeważająca w tej porcji: drżenie palca w poprzek nie przejmuje przewijania (pionowy ruch
      // zaczęty na poziomym pasku chipów przewijał chipy zamiast listy).
      var vert = Math.abs(dy) >= Math.abs(dx), d = vert ? dy : dx, first = null;
      for (var n = el; d && n && n !== document.body && n !== document.documentElement; n = n.parentElement) {
        var s = getComputedStyle(n);
        if (!/(auto|scroll)/.test(vert ? s.overflowY : s.overflowX)) continue;
        if (vert ? n.scrollHeight <= n.clientHeight + 1 : n.scrollWidth <= n.clientWidth + 1) continue;
        if (!first) first = n;
        // Na początku gestu wewnętrzny pojemnik na końcu drogi oddaje ruch zewnętrznemu (jak nowy gest w iOS),
        // chyba że overscroll-behavior go trzyma.
        if (!room(n, d, vert)) { if (/(contain|none)/.test(String(vert ? s.overscrollBehaviorY : s.overscrollBehaviorX))) break; continue; }
        freeSnap(n);
        move(n, vert ? 0 : dx, vert ? dy : 0);
        latched = { n: n, vert: vert, fb: false };
        note(n, false); return;
      }
      if (first) { note(first, false); return; }      // jest pojemnik, tylko stoi na końcu
      var b = boxAt(p);
      if (b) { freeSnap(b); move(b, 0, dy); latched = { n: b, vert: true, fb: true }; note(b, true); return; }
      var doc = document.scrollingElement || document.documentElement;
      move(doc, dx, dy); note(doc, true);
    },
    end: function () {
      latched = null;
      for (var i = 0; i < unsnapped.length; i++) { var n = unsnapped[i]; n.style.scrollSnapType = n.__dokSnap; delete n.__dokSnap; snapNow(n); }
      unsnapped = [];
      if (lastEl && window.__dokLast && !window.__dokLast.cancelled) note(lastEl, lastFb);   // stan po dociągnięciu
      return JSON.stringify(window.__dokLast || null);
    },
    // Stan przewijania strony do porównania z warstwami na ekranie. sc: pojemniki przewijane (dotknięte gestem,
    // z niezerową pozycją, z listy BOXES), odd: przewinięte elementy BEZ overflow auto/scroll (przesunąć je mógł
    // tylko skrypt, focus albo scrollIntoView), last: pojemnik ostatniego gestu.
    audit: function () {
      var seen = [], sc = [], odd = [], i, n;
      function add(x) { if (x && x.nodeType === 1 && seen.indexOf(x) < 0) seen.push(x); }
      touched.forEach(add);
      var all = document.getElementsByTagName('*');
      for (i = 0; i < all.length; i++) if (all[i].scrollTop || all[i].scrollLeft) add(all[i]);
      var bx = document.querySelectorAll(BOXES);
      for (i = 0; i < bx.length; i++) add(bx[i]);
      for (i = 0; i < seen.length; i++) {
        n = seen[i];
        var s = getComputedStyle(n), ys = SCROLLS.test(s.overflowY), xs = SCROLLS.test(s.overflowX);
        var e = { d: desc(n), id: n.id || '', t: Math.round(n.scrollTop * 10) / 10, l: Math.round(n.scrollLeft * 10) / 10,
          mt: Math.max(0, n.scrollHeight - n.clientHeight), ml: Math.max(0, n.scrollWidth - n.clientWidth),
          on: !!n.getClientRects().length, fy: firstY(n) };
        if ((n.scrollTop && !ys) || (n.scrollLeft && !xs)) odd.push(e); else sc.push(e);
      }
      var st = document.getElementById('stage'), sl = document.getElementById('sl'), vv = window.visualViewport;
      return JSON.stringify({ sc: sc, odd: odd, last: lastEl ? desc(lastEl) : null,
        ctx: (st ? 'stage=' + st.className : '') + (sl ? ' sl=' + (sl.className || '-') : '') +
          ' okno=' + Math.round(scrollX) + ',' + Math.round(scrollY) + (vv ? ' vv=' + Math.round(vv.offsetTop) + '@' + vv.scale : '') });
    },
    // Wyrównanie ekranu z DOM: pojemniki ostatniego gestu i te, które Ekranik znalazł z rozjazdem (po id).
    resync: function (ids) {
      var list = touched.slice(), k = 0;
      (ids || []).forEach(function (id) { var x = document.getElementById(id); if (x && list.indexOf(x) < 0) list.push(x); });
      for (var i = 0; i < list.length; i++) k += resync(list[i]);
      return k;
    }
  };
})();
"""#

/// Pole tekstowe na module dostaje klawiaturę Maca: strona mówi Ekranikowi {kb:true} przy wejściu w pole
/// i {kb:false} po wyjściu (z opóźnieniem, żeby przeskok między polami nie migał). Wejście w pole liczy się
/// tylko tuż po dotyku modułu: fokus ustawiony przez stronę sama z siebie (po dyktowaniu, z timera) nie zabiera
/// klawiatury aplikacji, w której właściciel właśnie pisze. Gdy pole zniknie bez focusout (usunięte, ukryte,
/// przykryte wygaszaczem), co 0,5 s sprawdzamy, czy fokus nadal stoi w widocznym polu.
let keyboardJS = #"""
(function () {
  if (!window.webkit || !webkit.messageHandlers || !webkit.messageHandlers.ekranik) return;
  var NOTEXT = /^(button|checkbox|radio|range|submit|reset|color|file|image|hidden)$/i;
  var TOUCH_MS = 1500;       // stuknięcie → fokus: writeOpen ogniskuje po 60 ms, fbopen od razu
  function field(e) {
    if (!e || e.nodeType !== 1 || !e.isConnected || !e.getClientRects().length) return false;
    if (e.isContentEditable) return true;
    if (e.tagName === 'TEXTAREA') return !e.disabled && !e.readOnly;
    if (e.tagName === 'INPUT') return !e.disabled && !e.readOnly && !NOTEXT.test(e.type);
    return false;
  }
  // Czy pole widać na module. Wygaszacz chowa widoki przez opacity:0 i pointer-events:none na przodku
  // (#stage.ambient .view), a pole pisania zwierzaka ma własne pointer-events:auto, więc liczy się też
  // przezroczystość przodków. Tylko w sprawdzaniu co 0,5 s: przy wejściu w pole jego kontener może się
  // jeszcze rozjaśniać (#pill .pw, przejście 0,18 s).
  function shown(e) {
    var s = getComputedStyle(e);
    if (s.visibility !== 'visible' || s.pointerEvents === 'none') return false;
    for (var n = e; n && n.nodeType === 1; n = n.parentElement) if (+getComputedStyle(n).opacity < 0.05) return false;
    return true;
  }
  var on = false, off = 0, poll = 0;
  function post(v) {
    if (!v && !on) return;
    on = v;
    clearInterval(poll); poll = 0;
    if (v) poll = setInterval(function () { var a = document.activeElement; if (!field(a) || !shown(a)) post(false); }, 500);
    try { webkit.messageHandlers.ekranik.postMessage({ kb: v }); } catch (e) {}
  }
  document.addEventListener('focusin', function (e) {
    if (!field(e.target)) return;
    clearTimeout(off); off = 0;
    if (Date.now() - (window.__dokTouchAt || 0) > TOUCH_MS) return;     // fokus bez dotyku: klawiatura zostaje na Macu
    post(true);
  }, true);
  document.addEventListener('focusout', function (e) {
    if (!field(e.target)) return;
    clearTimeout(off);
    off = setTimeout(function () { off = 0; if (!field(document.activeElement)) post(false); }, 150);
  }, true);
  // Stuknięcie w pole, które już ma fokus (klawiatura w międzyczasie wróciła do Maca) — weź ją znowu.
  window.__dokKb = function () { if (field(document.activeElement)) post(true); };
})();
"""#

let calibrationHTML = """
<!doctype html><meta charset=utf-8><style>html,body{margin:0;height:100%;background:#111;color:#eee;font:600 28px -apple-system;overflow:hidden}
#t{position:absolute;width:90px;height:90px;margin:-45px 0 0 -45px}#t:before,#t:after{content:"";position:absolute;background:#eb670f}
#t:before{left:44px;top:0;width:2px;height:90px}#t:after{top:44px;left:0;height:2px;width:90px}
#m{position:absolute;left:0;right:0;top:44%;text-align:center}</style>
<div id=t></div><div id=m>Kalibracja: stuknij środek krzyżyka (1 z 4)</div>
<script>var P=[[.1,.1],[.9,.1],[.9,.9],[.1,.9]];window.__cal={show:function(i){var t=document.getElementById('t');t.style.left=(P[i][0]*100)+'%';t.style.top=(P[i][1]*100)+'%';
document.getElementById('m').textContent='Kalibracja: stuknij środek krzyżyka ('+(i+1)+' z 4)'},done:function(){document.getElementById('t').style.display='none';
document.getElementById('m').textContent='Gotowe — kalibracja zapisana'}};__cal.show(0);</script>
"""
