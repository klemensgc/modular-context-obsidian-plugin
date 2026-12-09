// Przewijanie: obraz na module kontra strona (WP2-04, przeniesione z main.swift bez zmian zachowania; nazwa
// `Scroll` → `ScrollAudit` jak w D3 v2 §16.2). Diagnostyka rozjazdu warstw WebKitu z DOM po geście i zrzut na
// SIGUSR1. Tablica przez `Touch.board`. W logu tylko opisy elementów (znacznik#id.klasy z `desc()`
// w bridgeJS) i liczby — bez tekstu strony (K0-32).
import Cocoa
import MOCore

/// WebKit składa obraz w procesie aplikacji (warstwy z procesu strony), a przewinięcie pojemnika to bounds.origin jego
/// warstwy „scroll container”. Strona widzi tylko scrollTop z DOM; gdy te dwie wartości się rozjadą, scrollTop mówi
/// „góra”, a na ekranie góry nie widać (19.10, przyczyna: scrollBy przy pageZoom — patrz move() w bridgeJS). Tu czytamy
/// warstwy wprost i porównujemy z DOM: po każdym geście (linia w logu tylko przy rozjeździe, potem wyrównanie)
/// i na żądanie: `kill -USR1 <pid Ekranika>` zapisuje do logu pełny zrzut stanu przewijania.
enum ScrollAudit {
  static var gen = 0                    // pokolenie dotyku: sprawdzenie po geście nie rusza, gdy zaczął się już kolejny
  static let SETTLE = 0.15              // s po końcu gestu: ostatnie przewinięcie zdąży dojść do warstw
  static let TOLERANCE = 2.0            // px CSS: zaokrąglenia przy zoomie 800/720 dają do 1 px
  static var usr1: DispatchSourceSignal?
  // /tmp/ekranik.log nie jest obcinany, a sprawdzenie idzie po każdym stuknięciu i geście. Element trwale przewinięty
  // bez overflow auto/scroll (np. .view po fokusie) dawałby długą linię za każdym razem: ten sam zestaw zgłaszamy raz,
  // znowu dopiero gdy się zmieni albo zniknie i wróci. Na wszelki wypadek limit linii na uruchomienie, jak w ModuleDevice.raw.
  static var lastOdd = ""
  static var lines = 0
  static let MAX_LINES = 400
  static func say(_ s: String) {
    lines += 1
    if lines > MAX_LINES { return }
    log(s)
    if lines == MAX_LINES { log("przewijanie: \(MAX_LINES) linii diagnostyki w tym uruchomieniu — kolejne pomijam (pełny zrzut nadal działa: kill -USR1 \(getpid()))") }
  }
  struct Layer { let key: String; let name: String; let x: Double; let y: Double; let w: Double; let h: Double }
  struct Entry { let d: String; let id: String; let t: Double; let l: Double; let mt: Double; let ml: Double; let on: Bool; let fy: Double? }

  /// Warstwy przewijania na ekranie. Klucz = „#id” elementu (z nazwy warstwy WebKitu: „RenderBlock … DIV … id='sl-main'
  /// class='sp'”), bez id — opis z nazwy (klasa w nazwie bywa nieaktualna, więc takie warstwy tylko do zrzutu).
  static func layers() -> [Layer] {
    var out: [Layer] = []
    let z = Double(Touch.board.web.pageZoom)
    func owner(_ n: String) -> String {
      if let r = n.range(of: " id='") { return "#" + String(n[r.upperBound...].prefix(while: { $0 != "'" })) }
      let parts = n.split(separator: " ")
      if let i = parts.firstIndex(where: { $0.hasPrefix("0x") }), i + 1 < parts.count { return parts[(i + 1)...].prefix(3).joined(separator: " ").lowercased() }
      return String(n.prefix(40))
    }
    func walk(_ l: CALayer, _ own: String) {
      var o = own
      if let n = l.name, n.hasPrefix("Render") { o = owner(n) }
      if l.name == "scroll container" {
        out.append(Layer(key: o.hasPrefix("#") ? o : "", name: o, x: Double(l.bounds.origin.x) / z, y: Double(l.bounds.origin.y) / z,
                         w: Double(l.bounds.width) / z, h: Double(l.bounds.height) / z))
      }
      for s in l.sublayers ?? [] { walk(s, o) }
    }
    if let root = Touch.board.web.layer { walk(root, "?") }
    return out
  }

  /// Stan strony (__dok.audit) + warstwy ekranu w tej samej chwili → (rozjazdy, przewinięte ukryte, wszystko do zrzutu).
  static func compare(_ k: @escaping (_ bad: [String], _ badIds: [String], _ odd: [String], _ entries: [Entry], _ ui: [Layer], _ ctx: String) -> Void) {
    Touch.board.web.evaluateJavaScript("window.__dok && __dok.audit ? __dok.audit() : null") { r, _ in
      let ui = layers()
      guard let s = r as? String, let d = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
        k([], [], [], [], ui, "strona bez mostu"); return
      }
      func entries(_ key: String) -> [Entry] {
        ((o[key] as? [[String: Any]]) ?? []).map { e in
          Entry(d: e["d"] as? String ?? "?", id: e["id"] as? String ?? "", t: (e["t"] as? NSNumber)?.doubleValue ?? 0, l: (e["l"] as? NSNumber)?.doubleValue ?? 0,
                mt: (e["mt"] as? NSNumber)?.doubleValue ?? 0, ml: (e["ml"] as? NSNumber)?.doubleValue ?? 0, on: e["on"] as? Bool ?? false,
                fy: (e["fy"] as? NSNumber)?.doubleValue)
        }
      }
      let sc = entries("sc"), odd = entries("odd")
      var bad: [String] = [], ids: [String] = []
      for e in sc where !e.id.isEmpty {
        let ls = ui.filter { $0.key == "#" + e.id }
        guard ls.count == 1, let l = ls.first else { continue }       // bez warstwy (nieprzewijalny teraz) albo niejednoznacznie
        let dy = l.y - e.t, dx = l.x - e.l
        if abs(dy) <= TOLERANCE && abs(dx) <= TOLERANCE { continue }
        ids.append(e.id)
        var line = "\(e.d) strona \(fmt(e.t))/\(fmt(e.mt))" + (e.ml > 0 ? " ←\(fmt(e.l))" : "") + ", ekran \(fmt(l.y))" + (e.ml > 0 ? " ←\(fmt(l.x))" : "")
        if let fy = e.fy { line += " (pierwszy wiersz na ekranie y=\(fmt(fy - dy)), powinien być y=\(fmt(fy)))" }
        bad.append(line)
      }
      let oddLines = odd.map { "\($0.d) \(fmt($0.l)),\(fmt($0.t))" }
      k(bad, ids, oddLines, sc + odd, ui, o["ctx"] as? String ?? "")
    }
  }
  static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

  /// Po geście: gdy coś się nie zgadza — jedna linia w logu (rozjazdy ekranu z DOM, przewinięte elementy bez overflow
  /// auto/scroll, niezerowe pozycje; ten sam zestaw przewiniętych bez overflow tylko raz), potem zawsze wyrównanie pojemników
  /// gestu; przy rozjeździe sprawdzenie, czy pomogło.
  static func afterGesture() {
    let g = gen
    DispatchQueue.main.asyncAfter(deadline: .now() + SETTLE) {
      guard g == gen, !Touch.down, Touch.fling == nil else { return }
      compare { bad, ids, odd, entries, _, ctx in
        guard g == gen, !Touch.down, Touch.fling == nil else { return }
        let oddKey = odd.joined(separator: ", ")
        let oddNew = !odd.isEmpty && oddKey != lastOdd
        lastOdd = oddKey
        if !bad.isEmpty || oddNew {
          let nz: [String] = entries.filter { $0.t != 0 || $0.l != 0 }.map { "\($0.d) \(fmt($0.l)),\(fmt($0.t))" }
          var parts: [String] = bad.map { "obraz ≠ strona: " + $0 }
          if !odd.isEmpty { parts.append("przewinięte bez overflow auto/scroll (skrypt, focus albo scrollIntoView; tego nie cofam): " + odd.joined(separator: ", ")) }
          let nzText: String = nz.isEmpty ? "brak" : nz.joined(separator: ", ")
          say("przewijanie: po geście coś się nie zgadza — \(parts.joined(separator: "; ")) | niezerowe: \(nzText) | \(ctx)" + (bad.isEmpty ? "" : " — wyrównuję"))
        }
        let idsJS = (try? JSONSerialization.data(withJSONObject: ids)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        Touch.board.web.evaluateJavaScript("window.__dok && __dok.resync ? __dok.resync(\(idsJS)) : 0") { _, _ in
          guard !bad.isEmpty else { return }
          DispatchQueue.main.asyncAfter(deadline: .now() + SETTLE) {
            guard g == gen, !Touch.down, Touch.fling == nil else { return }
            compare { bad2, _, _, _, _, _ in say(bad2.isEmpty ? "przewijanie: po wyrównaniu obraz zgadza się ze stroną" : "przewijanie: po wyrównaniu nadal — " + bad2.joined(separator: "; ")) }
          }
        }
      }
    }
  }

  /// Pełny zrzut na SIGUSR1 (bez restartu): kontekst, każdy pojemnik strony, każda warstwa przewijania, różnice.
  static func dump() {
    compare { bad, _, odd, entries, ui, ctx in
      log("przewijanie — zrzut (SIGUSR1): zoom \(String(format: "%.4f", Double(Touch.board.web.pageZoom))) \(ctx)")
      for e in entries {
        log("  strona: \(e.d) góra \(fmt(e.t))/\(fmt(e.mt)) lewo \(fmt(e.l))/\(fmt(e.ml))" + (e.on ? "" : " (niewidoczny)") + (e.fy.map { " pierwszy wiersz y=\(fmt($0))" } ?? ""))
      }
      for l in ui { log("  ekran: \(l.name) góra \(fmt(l.y)) lewo \(fmt(l.x)) okno \(fmt(l.w))×\(fmt(l.h))") }
      log("  różnice: " + (bad.isEmpty ? "brak" : bad.joined(separator: "; ")))
      log("  przewinięte bez overflow auto/scroll: " + (odd.isEmpty ? "brak" : odd.joined(separator: ", ")))
    }
  }
  static func installSignal() {
    signal(SIGUSR1, SIG_IGN)            // inaczej domyślna obsługa zakończyłaby proces
    let s = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    s.setEventHandler { if Touch.board != nil { dump() } else { log("przewijanie — zrzut: tablicy nie ma (moduł odłączony)") } }
    s.resume()
    usr1 = s
  }
}
