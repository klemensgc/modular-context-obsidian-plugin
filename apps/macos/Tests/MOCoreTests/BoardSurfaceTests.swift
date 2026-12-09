// Dwie powierzchnie po stronie hosta (K0-29, K0-29a, K0-08; D3 v2 §3.3, §3.5; WP2-08): skrypt `window.__mo`
// (sprawdzany prawdziwym silnikiem JS — JavaScriptCore — razem z testem `build` ze strony `dock-page.ts`),
// `build` = `CFBundleVersion` w postaci `X.Y.Z.N`, oraz test akceptacyjny okna 480 i 960 pt w logice: przy każdej
// dozwolonej szerokości strona widzi dokładnie 720 × 720 px CSS (cała tablica, bez ucięcia).
import CoreGraphics
import Foundation
import JavaScriptCore
import MOCore
import Testing

/// `window.__mo` po wykonaniu skryptu hosta w czystym kontekście JS.
private func evaluate(_ script: String) -> [String: Any]? {
  guard let c = JSContext() else { return nil }
  c.evaluateScript("var window = {};")
  c.evaluateScript(script)
  guard c.exception == nil, let s = c.evaluateScript("JSON.stringify(window.__mo)")?.toString(),
        let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return nil }
  return o
}

/// Test `build` ze strony (`dock-page.ts`: `MO_BUILD`).
private let pageBuildRE = "/^[0-9A-Za-z.+-]{1,32}$/"

@Suite struct BoardSurfaceTests {
  @Test func wartosciPowierzchniJakStrona() {
    #expect(BoardSurface.module.rawValue == "module")
    #expect(BoardSurface.window.rawValue == "window")
    #expect(BoardSurface.allCases.count == 2)
  }

  // MARK: window.__mo

  @Test func skryptMoToPoprawnyJSZKluczamiK0_29() throws {
    for s in BoardSurface.allCases {
      let info = MoHostInfo(surface: s, lang: "pl", build: "1.0.0.42")
      let script = info.script()
      #expect(script.hasPrefix("window.__mo = {") && script.hasSuffix("};"))
      let mo = try #require(evaluate(script))
      #expect(Set(mo.keys) == ["surface", "lang", "build"])               // v1 `host`, `v`, `app` odpadają
      #expect(mo["surface"] as? String == s.rawValue)
      #expect(mo["lang"] as? String == "pl")
      #expect(mo["build"] as? String == "1.0.0.42")
    }
  }

  @Test func jezykTylkoPlAlboEn() throws {
    #expect(MoHostInfo(surface: .window, lang: "en", build: "1.0.0.1").lang == "en")
    #expect(MoHostInfo(surface: .window, lang: "de", build: "1.0.0.1").lang == "pl")
    #expect(MoHostInfo(surface: .window, lang: "", build: "1.0.0.1").lang == "pl")
    #expect(MoHostInfo(surface: .window, lang: "EN", build: "1.0.0.1").lang == "pl")
    let mo = try #require(evaluate(MoHostInfo(surface: .module, lang: "en", build: "1.0.0.1").script()))
    #expect(mo["lang"] as? String == "en")
  }

  @Test func polaD1ZExtraAleKluczeK0Wygrywaja() throws {
    let info = MoHostInfo(surface: .module, lang: "pl", build: "1.2.3.4")
    let script = info.script(extra: ["voice": true, "pick": false, "surface": "window", "build": "x",
                                     "shotInfo": ["permission": "unknown", "mainIsModule": false]])
    let mo = try #require(evaluate(script))
    #expect(mo["surface"] as? String == "module")
    #expect(mo["build"] as? String == "1.2.3.4")
    #expect(mo["voice"] as? Bool == true)
    #expect((mo["shotInfo"] as? [String: Any])?["permission"] as? String == "unknown")
    // Pola spoza JSON (np. data) → same klucze K0-29.
    let plain = try #require(evaluate(info.script(extra: ["d": Date()])))
    #expect(Set(plain.keys) == ["surface", "lang", "build"])
  }

  @Test func literalBezpiecznyWZrodleSkryptu() throws {
    let nasty = "</script><script>alert(1)</script>\u{2028}\u{2029}\"'\\\n`${x}`"
    let script = MoHostInfo(surface: .window, lang: "pl", build: "1.0.0.1").script(extra: ["x": nasty])
    #expect(!script.contains("</script>"))
    #expect(!script.contains("\u{2028}") && !script.contains("\u{2029}"))
    #expect(!script.contains("\n"))
    let mo = try #require(evaluate(script))
    #expect(mo["x"] as? String == nasty)                                   // wartość wraca bez zmian
  }

  // MARK: __mo.build = CFBundleVersion X.Y.Z.N (K0-08)

  @Test func buildZCFBundleVersion() {
    #expect(BundleVersion.moBuild(cfBundleVersion: "1.0.0.42") == "1.0.0.42")
    #expect(BundleVersion.moBuild(cfBundleVersion: "0.3.0.1") == "0.3.0.1")
    #expect(BundleVersion.moBuild(cfBundleVersion: "12.34.56.789") == "12.34.56.789")
    // Zapas K0-08: XXYYZZNNN → X.Y.Z.N.
    #expect(BundleVersion.moBuild(cfBundleVersion: "010203042") == "1.2.3.42")
    #expect(BundleVersion.moBuild(cfBundleVersion: "100000001") == "10.0.0.1")
    #expect(BundleVersion.moBuild(cfBundleVersion: "000000000") == "0.0.0.0")
    // Inna postać → nieznana wersja.
    for bad: Any? in [nil, "1", "1.0.0", "1.0.0.4.2", "01.0.0.1", "1.0.0.x", "1..0.1", "1.0.0.42\n", " 1.0.0.42",
                      "１.0.0.1", "1.0.0.-1", "1.0.0+1000017", "1234567890", NSNumber(value: 1), ""] {
      #expect(BundleVersion.moBuild(cfBundleVersion: bad) == BundleVersion.unknown, "\(String(describing: bad))")
    }
    #expect(BundleVersion.unknown == "0.0.0.0")
  }

  @Test func buildPrzechodziTestStrony() throws {
    let c = try #require(JSContext())
    for v: Any? in ["1.0.0.42", "010203042", "1", nil] {
      let b = BundleVersion.moBuild(cfBundleVersion: v)
      #expect(c.evaluateScript("\(pageBuildRE).test(\(MoHostInfo.jsonLiteral(["b": b])!).b)")?.toBool() == true)
    }
  }

  // MARK: okno 480 / 960 pt (K0-29, D3 §3.3)

  @Test func okno480i960PokazujeCalaTablice() {
    #expect(BoardWindowGeometry.minSide == 480 && BoardWindowGeometry.defaultSide == 720 && BoardWindowGeometry.designSide == 720)
    #expect(abs(BoardWindowGeometry.pageZoom(contentWidth: 480) - 2.0 / 3.0) < 1e-12)
    #expect(abs(BoardWindowGeometry.pageZoom(contentWidth: 960) - 4.0 / 3.0) < 1e-12)
    #expect(BoardWindowGeometry.pageZoom(contentWidth: 720) == 1)
    for side: CGFloat in [480, 960] {
      let css = BoardWindowGeometry.cssViewport(content: CGSize(width: side, height: side))
      #expect(abs(css.width - 720) < 1e-9 && abs(css.height - 720) < 1e-9, "okno \(side) pt → \(css)")
      #expect(BoardWindowGeometry.squared(CGSize(width: side, height: side)) == nil)
    }
  }

  @Test func kazdaDozwolonaSzerokoscDaje720pxCSS() {
    var w: CGFloat = 480
    while w <= 2560 {
      let content = BoardWindowGeometry.squared(CGSize(width: w, height: w)) ?? CGSize(width: w, height: w)
      let css = BoardWindowGeometry.cssViewport(content: content)
      #expect(abs(css.width - 720) < 1e-9 && abs(css.height - 720) < 1e-9, "\(w)")
      w += 13.5
    }
  }

  @Test func trescWracaDoKwadratuNieMniejszegoNiz480() {
    #expect(BoardWindowGeometry.squared(CGSize(width: 479, height: 479)) == CGSize(width: 480, height: 480))
    #expect(BoardWindowGeometry.squared(CGSize(width: 960, height: 875)) == CGSize(width: 875, height: 875))
    #expect(BoardWindowGeometry.squared(CGSize(width: 300, height: 1000)) == CGSize(width: 480, height: 480))
    #expect(BoardWindowGeometry.squared(CGSize(width: 720.3, height: 720)) == nil)
    #expect(BoardWindowGeometry.squared(CGSize(width: 720.6, height: 720)) == CGSize(width: 720, height: 720))
    // Po poprawce strona nie jest ucięta: 875 × 875 → 720 × 720 px CSS.
    let css = BoardWindowGeometry.cssViewport(content: CGSize(width: 875, height: 875))
    #expect(abs(css.height - 720) < 1e-9)
    // Bez poprawki prostokąt 960 × 875 uciąłby dół strony (656 px CSS z 720).
    #expect(BoardWindowGeometry.cssViewport(content: CGSize(width: 960, height: 875)).height < 720)
  }

  @Test func zoomPrzedUklademNieZero() {
    #expect(BoardWindowGeometry.pageZoom(contentWidth: 0) == 1)
    #expect(BoardWindowGeometry.pageZoom(contentWidth: -5) == 1)
    #expect(BoardWindowGeometry.pageZoom(contentWidth: .nan) == 1)
  }

  @Test func ramkaPowiekszKwadratowaNaEkranie() {
    let avail = CGRect(x: 0, y: 70, width: 1440, height: 805)
    let f = BoardWindowGeometry.zoomFrame(available: avail, titleBar: 28)
    #expect(f.width == f.height - 28)                                       // treść kwadratowa
    #expect(f.height <= avail.height && f.width <= avail.width)
    #expect(f.maxY == avail.maxY && f.minX >= avail.minX && f.maxX <= avail.maxX)
    #expect(f.width == 777)
    let tiny = BoardWindowGeometry.zoomFrame(available: CGRect(x: 0, y: 0, width: 400, height: 300), titleBar: 28)
    #expect(tiny.width == 480)                                              // nie mniej niż minimum
  }
}
