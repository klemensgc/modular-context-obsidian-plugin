// Wspólny język powierzchni pod wcięciem: wartości tokenów, kropki stanu (agent, który skończył, ma zieloną kropkę,
// potwierdzenie nie ma zieleni), funkcje ustępowania długich nazw i strażnik źródeł „żadnego obrysu w
// `Widget/Surface/`”.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct SurfaceTokensTests {
  private static var root: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  @Test func surfaceValues() {
    #expect(SurfaceTokens.width == 360 && SurfaceTokens.minWidth == 300 && SurfaceTokens.maxHeight == 320)
    #expect(SurfaceTokens.radius == 14 && SurfaceTokens.stroke == 0)
    #expect(SurfaceTokens.padTop == 11 && SurfaceTokens.padSide == 14 && SurfaceTokens.padBottom == 10)
    #expect(SurfaceTokens.titleTop == 8)
    #expect(SurfaceTokens.shadowY == 10 && SurfaceTokens.shadowBlur == 28 && SurfaceTokens.shadowAlpha == 0.22)
    #expect(SurfaceTokens.fill.hex == "#000000")
  }

  @Test func typeValues() {
    #expect(SurfaceTokens.bodySize == 12 && SurfaceTokens.bodyLeading == 17)
    #expect(SurfaceTokens.keySize == 11 && SurfaceTokens.keyLeading == 16)
    #expect(SurfaceTokens.charWidth == 7.2 && SurfaceTokens.keyCharWidth == 6.6)
    // 44 znaki w treści formy 360 pt (318 pt tekstu za kolumną znaku).
    #expect(SurfaceYield.bodyChars(width: 360 - SurfaceTokens.signColumn) == 44)
  }

  @Test func rowAndSpacingValues() {
    #expect(SurfaceTokens.rowHeight == 22 && SurfaceTokens.titleGap == 3 && SurfaceTokens.signColumn == 14)
    #expect(SurfaceTokens.partGap == 6 && SurfaceTokens.draftGap == 12)
    #expect(SurfaceTokens.keyLineHeight == 16 && SurfaceTokens.keyLineTop == 9)
    #expect(SurfaceTokens.keySpacing == 16 && SurfaceTokens.keyWordGap == 6)
    #expect(SurfaceTokens.cursor == CGSize(width: 7, height: 14))
    #expect(SurfaceTokens.highlightRadius == 5 && SurfaceTokens.highlightOutset == 6)
    #expect(SurfaceTokens.stopIcon == 8 && SurfaceTokens.stopRadius == 2 && SurfaceTokens.stopHit == 22)
    #expect(SurfaceTokens.nameGap == 4)
  }

  @Test func colorValues() {
    #expect(SurfaceTokens.text.hex == "#f2ece5")
    #expect(SurfaceTokens.value.hex == "#b9b1a8")
    #expect(SurfaceTokens.muted.hex == "#948e86")
    #expect(SurfaceTokens.working.hex == "#eb670f")
    #expect(SurfaceTokens.waiting.hex == "#f3bb52")
    #expect(SurfaceTokens.failed.hex == "#f26b5e")
    #expect(SurfaceTokens.ring.hex == "#5b89ff")
    #expect(SurfaceTokens.highlight.hex == "#1c1b19")
    // Potwierdzenie bez zieleni: kolor zwykłej wartości.
    #expect(SurfaceTokens.confirmation == SurfaceTokens.value)
    #expect(SurfaceTokens.confirmation != WidgetTokens.green)
  }

  @Test func stateDots() {
    #expect(SurfaceTokens.dot == 6 && SurfaceTokens.dotToName == 8 && SurfaceTokens.rowEdge == 14)
    #expect(SurfaceTokens.bandDot == 7)
    #expect(SurfaceTokens.ringGap == 2 && SurfaceTokens.ringWidth == 1.5 && SurfaceTokens.ringDimAlpha == 0.32)
    #expect(SurfaceTokens.unusableDotAlpha == 0.45)
    // Agent, który skończył: zielona kropka.
    #expect(SurfaceTokens.dot(.done) == WidgetTokens.green)
    #expect(SurfaceTokens.dot(.done).hex == "#78c985")
    #expect(SurfaceTokens.dot(.working) == WidgetTokens.cu)
    #expect(SurfaceTokens.dot(.needs) == WidgetTokens.amber)
    #expect(SurfaceTokens.dot(.stuck) == WidgetTokens.red)
    #expect(SurfaceTokens.dot(.idle) == WidgetTokens.dim)
    // Ta sama barwa co dotychczasowe kropki widgetu.
    for s in WidgetTabState.allCases { #expect(SurfaceTokens.dot(s) == s.hue.rgb) }
  }

  @Test func macSigns() {
    #expect(SurfaceTokens.macCell == CGSize(width: 27, height: 22))
    #expect(SurfaceTokens.MacSign.mini.body == CGSize(width: 23, height: 13) && SurfaceTokens.MacSign.mini.radius == 4)
    #expect(SurfaceTokens.MacSign.mini.origin == CGPoint(x: 2, y: 4.5))
    #expect(SurfaceTokens.MacSign.studio.body == CGSize(width: 19, height: 21) && SurfaceTokens.MacSign.studio.radius == 5)
    #expect(SurfaceTokens.MacSign.studio.origin == CGPoint(x: 4, y: 0.5))
    #expect(SurfaceTokens.laptopScreen == CGSize(width: 21, height: 14))
    #expect(SurfaceTokens.laptopBase == CGSize(width: 27, height: 1.75))
    #expect(SurfaceTokens.macSignListScale == 0.815)
    for s in SurfaceTokens.MacSign.allCases {
      #expect(s.origin.x + s.body.width <= SurfaceTokens.macCell.width)
      #expect(s.origin.y + s.body.height <= SurfaceTokens.macCell.height)
    }
  }

  /// Znaki w pasie: odstęp 8 pt, obrys 1,25 pt w trzech barwach, kropka 7 pt w pierścieniu 2 pt wystająca 3 i 2 pt,
  /// `+N` 15 pt 8 pt od znaku; krążek `?` ten sam co przy głowie osoby.
  @Test func macSignsInBand() {
    #expect(SurfaceTokens.macCellGap == 8 && SurfaceTokens.macSignStroke == 1.25)
    #expect(SurfaceTokens.macSignLine == WidgetRGB(0xA39B91) && SurfaceTokens.macSignOpen == WidgetTokens.tx)
    #expect(SurfaceTokens.macSignAway == WidgetRGB(0x5F5A54) && SurfaceTokens.macSignAwayLabel == WidgetRGB(0x8F8981))
    #expect(SurfaceTokens.bandDot == 7 && SurfaceTokens.bandDotRing == 2 && SurfaceTokens.bandDotOut == CGSize(width: 3, height: 2))
    #expect(SurfaceTokens.macMoreWidth == 15 && SurfaceTokens.macMoreGap == 8)
    #expect(WidgetPersonAskLayout.badge == 11 && WidgetPersonAskLayout.badgeOut == CGSize(width: 6, height: 4))
    #expect(WidgetPersonAskLayout.width == SurfaceTokens.macCell.width && WidgetPersonAskLayout.height == SurfaceTokens.macCell.height)
  }

  /// Lewa powierzchnia Glauki bierze wartości z tego samego źródła.
  @Test func glaukaSurfaceUsesTokens() {
    #expect(GlaukaSurface.maxWidth == SurfaceTokens.width)
    #expect(GlaukaSurface.minWidth == SurfaceTokens.minWidth)
    #expect(GlaukaSurface.maxHeight == SurfaceTokens.maxHeight)
    #expect(GlaukaSurface.radius == SurfaceTokens.radius)
  }

  // MARK: ustępowanie

  private func addresseeFits(_ r: (mac: String?, agent: String), state: String, width: CGFloat = 360) -> Bool {
    let fixed = SurfaceTokens.chevronSize + SurfaceTokens.dotToName * 2 + SurfaceTokens.dot
    let chars = (r.mac.map { $0.count + 3 } ?? 0) + r.agent.count + state.count
    return CGFloat(chars) * SurfaceTokens.charWidth + fixed <= width - 2 * SurfaceTokens.padSide
  }

  /// Cztery adresaty: agent na tym Macu, na własnym Macu, na śpiącym Macu, osoba.
  @Test func addresseeFourKinds() {
    let local = SurfaceYield.addressee(mac: nil, agent: "Landing", state: "idle")
    #expect(local.mac == nil && local.agent == "Landing")
    let own = SurfaceYield.addressee(mac: "mini-2", agent: "Deploy", state: "idle")
    #expect(own.mac == "mini-2" && own.agent == "Deploy")
    let asleep = SurfaceYield.addressee(mac: "studio", agent: "Render", state: "asleep · last seen 13:48")
    #expect(asleep.mac == "studio" && asleep.agent == "Render")
    let person = SurfaceYield.addressee(mac: "Nora", agent: "her agent", state: "Nora approves")
    #expect(person.mac == "Nora" && person.agent == "her agent")
  }

  /// Nazwa Maca 6 i 18 znaków, agent 25 znaków: najpierw ustępuje Mac (nie poniżej 6 znaków), potem agent.
  @Test func addresseeLongNames() {
    let long = "studio-render-farm", agent = "Transcode-nightly-archive"
    #expect(long.count == 18 && agent.count == 25)

    let a = SurfaceYield.addressee(mac: long, agent: "Render", state: "asleep · last seen 13:48")
    #expect(a.mac == "studio-…" && a.agent == "Render")
    #expect(addresseeFits(a, state: "asleep · last seen 13:48"))

    let b = SurfaceYield.addressee(mac: long, agent: agent, state: "idle")
    #expect(b.agent == agent, "agent zostaje, dopóki Mac może ustąpić")
    #expect(b.mac?.hasSuffix("…") == true && (b.mac?.count ?? 0) >= SurfaceYield.macMinChars)
    #expect(addresseeFits(b, state: "idle"))

    let c = SurfaceYield.addressee(mac: "studio", agent: agent, state: "idle")
    #expect(c.mac == "studio" && c.agent == agent)

    let d = SurfaceYield.addressee(mac: "studio", agent: agent, state: "asleep · last seen 13:48")
    #expect(d.mac == "studio", "Mac nie schodzi poniżej 6 znaków")
    #expect(d.agent.hasSuffix("…") && d.agent.hasPrefix("Transco"))
    #expect(addresseeFits(d, state: "asleep · last seen 13:48"))

    let e = SurfaceYield.addressee(mac: long, agent: agent, state: "idle", width: 300)
    #expect(e.mac?.count == SurfaceYield.macMinChars && e.agent.hasSuffix("…"))
    #expect(addresseeFits(e, state: "idle", width: 300))
  }

  @Test func listRowYield() {
    let fit = SurfaceYield.listRow(name: "Landing", project: "web-app", state: "idle")
    #expect(fit.name == "Landing" && fit.project == "web-app")
    let long = SurfaceYield.listRow(name: "Transcode-nightly-archive", project: "media-pipeline-backups",
                                    state: "idle")
    #expect(long.name == "Transcode-nightly-archive", "najpierw ustępuje projekt")
    #expect(long.project?.hasSuffix("…") == true)
    let tight = SurfaceYield.listRow(name: "Transcode-nightly-archive", project: "media", state: "asleep · last seen 13:48",
                                     width: 300)
    #expect(tight.project == nil && tight.name.hasSuffix("…"))
  }

  private func lineWidth(_ l: GlaukaKeyLine) -> CGFloat {
    SurfaceYield.keysWidth(l.left) + (l.right.isEmpty ? 0 : SurfaceTokens.keySpacing + SurfaceYield.keysWidth(l.right))
  }

  /// Linia klawiszy szkicu dla czterech adresatów: `↵` ze słowem, `· no one is asked` i `esc` zostają zawsze.
  @Test func keyLineYield() {
    typealias K = GlaukaSurface.Key
    func draft(_ word: String, right: [K] = [K("⌘D", "speak")]) -> GlaukaKeyLine {
      GlaukaKeyLine([K("↵", word), K("⇥", "Glauka"), K("⌘C", "copy"), K("esc", "")], right)
    }
    let local = SurfaceYield.keyLine(draft("send"))
    #expect(local == draft("send"), "szkic na tym Macu mieści się cały")

    let lines = [draft("send"), draft("run on mini-2 · no one is asked"), draft("queue for studio · no one is asked"),
                 draft("ask Nora", right: [K("", "answer → Landing")]),
                 draft("run on studio-render-farm · no one is asked")]
    for w in [CGFloat(360), 300] {
      for l in lines {
        let y = SurfaceYield.keyLine(l, width: w)
        #expect(lineWidth(y) <= w - 2 * SurfaceTokens.padSide, "\(l.text) przy \(w)")
        #expect(y.left.first?.key == "↵" && y.left.last?.key == "esc")
        if l.left[0].word.contains("no one is asked") { #expect(y.left[0].word.hasSuffix(" · no one is asked")) }
        // Kolejność ustępowania: prawa część, potem ⌘C, potem ⇥.
        if !y.right.isEmpty { #expect(y.left.count == 4) }
        if y.left.contains(where: { $0.key == "⌘C" }) { #expect(y.left.contains(where: { $0.key == "⇥" })) }
      }
    }
    let cut = SurfaceYield.keyLine(draft("run on studio-render-farm · no one is asked"), width: 300)
    #expect(cut.left[0].word.hasPrefix("run on studio"))
    #expect(cut.left[0].word.contains("…"), "nazwa Maca cięta na końcu")
  }

  @Test func cutAtEnd() {
    #expect(SurfaceYield.cut("studio-render-farm", to: 6) == "studi…")
    #expect(SurfaceYield.cut("studio", to: 6) == "studio")
    #expect(SurfaceYield.cut("abc", to: 1) == "…")
  }

  // MARK: strażnik źródeł

  /// Widoki lewej powierzchni Glauki leżące obok `Widget/Surface/` (karta agenta, rozmowa, wiersze): ta sama forma.
  static let leftSurfaceViews = ["AgentCardSurfaceView.swift", "GlaukaConversationSurface.swift", "GlaukaLeftRows.swift"]

  /// Żadnego obrysu w `Widget/Surface/` ani w widokach lewej powierzchni: bez `stroke`, `strokeBorder`, `border(` i `lineWidth`.
  @Test func noStrokeInSurfaceSources() throws {
    let dir = Self.root.appendingPathComponent("Sources/moduleONE/Widget/Surface")
    let widget = Self.root.appendingPathComponent("Sources/moduleONE/Widget")
    let inSurface = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }
      .map { dir.appendingPathComponent($0) }
    #expect(!inSurface.isEmpty)
    let files = inSurface + Self.leftSurfaceViews.map { widget.appendingPathComponent($0) }
    for url in files {
      let f = url.lastPathComponent
      let src = try String(contentsOf: url, encoding: .utf8)
      let code = src.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
      for bad in [".stroke(", "strokeBorder", ".border(", "lineWidth", "StrokeStyle"] {
        #expect(!code.contains(bad), "\(f): \(bad)")
      }
      // Kolory tylko z tokenów (jak strażnik szesnastkowy widgetu).
      #expect(code.range(of: #"#[0-9A-Fa-f]{6}"#, options: .regularExpression) == nil, "\(f): zapis szesnastkowy")
      #expect(code.range(of: #"0x[0-9A-Fa-f]{6}"#, options: .regularExpression) == nil, "\(f): zapis szesnastkowy")
    }
  }

  /// Karta agenta: temat, metryczka, wiersze, tabela faktów i tekst wiersza czasu w jednej kolumnie `rowEdge` od wcięcia;
  /// kolumna znaku wiersza czasu ma stałą szerokość także bez znaku (tekst nie skacze między stanami).
  @Test func agentCardOneColumn() throws {
    let src = try String(contentsOf: Self.root.appendingPathComponent("Sources/moduleONE/Widget/AgentCardSurfaceView.swift"), encoding: .utf8)
    func body(of fn: String) -> String {
      guard let r = src.range(of: "private func \(fn)(") else { return "" }
      let rest = src[r.upperBound...]
      let end = rest.range(of: "\n  }\n")?.lowerBound ?? rest.endIndex
      return String(rest[..<end])
    }
    let card = body(of: "cardBody")
    #expect(card.components(separatedBy: ".padding(.leading, SurfaceTokens.rowEdge)").count - 1 == 3, "temat, metryczka, tabela faktów")
    #expect(body(of: "cardRow").contains(".padding(.leading, SurfaceTokens.rowEdge)"))
    #expect(body(of: "pending").contains(".padding(.leading, SurfaceTokens.rowEdge)"), "metryczka przed kartą")
    let time = body(of: "timeRow")
    #expect(time.contains(".frame(width: SurfaceTokens.signColumn, alignment: .leading)"))
    #expect(!time.contains("? 0 :"), "kolumna znaku bez wyjątku dla pustego znaku")
  }

  /// Powierzchnie z kartą Glauki biorą linię klawiszy i styl z części wspólnych.
  @Test func glaukaSurfacesUseSharedParts() throws {
    let rows = try String(contentsOf: Self.root.appendingPathComponent("Sources/moduleONE/Widget/GlaukaLeftRows.swift"),
                          encoding: .utf8)
    #expect(rows.contains("SurfaceKeyLine("))
    let conv = try String(contentsOf: Self.root.appendingPathComponent(
      "Sources/moduleONE/Widget/GlaukaConversationSurface.swift"), encoding: .utf8)
    #expect(conv.contains("GlaukaKeyLineView("))
    #expect(conv.contains("SurfaceUI.insets"))
    #expect(!conv.contains("HStack(spacing: 10)"), "linia klawiszy ma 16 pt między pozycjami")
    // Ten sam wiersz adresata (kropka i słowo stanu) w rozmowie i na powierzchni ze szkicami.
    #expect(conv.contains("struct GlaukaAddresseeRow"))
    #expect(conv.contains("GlaukaAddresseeRow(name: addressee"))
    #expect(rows.contains("GlaukaAddresseeRow(name: \"Glauka\""))
    #expect(rows.contains("GlaukaSurface.addresseeState("))
    #expect(!rows.contains("scrollCap + SurfaceTokens.rowHeight"), "pułap przewijania liczony z wierszem adresata")
  }
}
