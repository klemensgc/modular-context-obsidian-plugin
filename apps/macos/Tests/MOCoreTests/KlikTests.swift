// KlikTests (klik w agenta otwiera jego terminal):
//   · klik w nagłówek = `POST /api/focus {"id", "open": false, "resume": true}` z id TEGO agenta;
//   · odpowiedź z `reason` → jedno konkretne zdanie (sesja w tle, zamknięty terminal, zgoda Automatyzacji, sam Codex,
//     karencja hosta, brak transkryptu); bez `reason` (starszy demon) — dawne „No terminal for this agent.”;
//   · rozmowa Codexa (`opened`, `app: codex`) = sukces bez aktywacji z aplikacji (link otworzył demon);
//   · strażnik struktury: skok wisi na całym nagłówku wiersza, a przyciski karty, pinezka i dzwonek go nie wołają.
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

/// Atrapa `Post` z jedną odpowiedzią.
private func klient(_ status: Int?, _ odp: [String: Any], zapis: @escaping ([String: Any]) -> Void = { _ in }) -> AgentFocusClient {
  AgentFocusClient { _, body, done in
    zapis((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
    done(status, (try? JSONSerialization.data(withJSONObject: odp)) ?? Data())
  }
}

private func wynik(_ status: Int?, _ odp: [String: Any]) -> AgentFocusOutcome? {
  var w: AgentFocusOutcome?
  klient(status, odp).focus(agentId: "c:x") { w = $0 }
  return w
}

@Suite struct KlikTests {
  @Test func klikWNaglowekWysylaSkokZIdIWznowieniem() {
    var cialo: [String: Any] = [:]
    var w: AgentFocusOutcome?
    klient(200, ["ok": true, "result": "focused", "app": "obsidian", "reason": "terminal"], zapis: { cialo = $0 })
      .focus(agentId: "p:0:7") { w = $0 }
    #expect(cialo["id"] as? String == "p:0:7")
    #expect(cialo["open"] as? Bool == false, "z widgetu bez nowych okien Terminal.app")
    #expect(cialo["resume"] as? Bool == true, "zamknięta sesja wznawia się w Obsidianie")
    #expect(w == .focused(app: "obsidian"))
    #expect(AgentFocus.notice(w!) == nil)
    #expect(AgentFocus.timeoutMs >= 9_000, "demon czeka do 3 s na hosta w karencji, wznowienie do 5 s")
  }

  @Test func wznowienieICodexToSukcesBezAktywacjiZAplikacji() {
    let resumed = wynik(200, ["ok": true, "result": "opened", "app": "obsidian", "reason": "resumed"])
    #expect(resumed == .focused(app: "obsidian"))
    #expect(AgentFocus.bundleToActivate(resumed!) == "md.obsidian")
    let codex = wynik(200, ["ok": true, "result": "opened", "app": "codex", "reason": "codex-thread"])
    #expect(codex == .focused(app: "codex"))
    #expect(AgentFocus.bundleToActivate(codex!) == nil, "link codex:// otworzył demon")
    #expect(AgentFocus.notice(codex!) == nil)
  }

  @Test func odmowaZPowodemToJednoKonkretneZdanie() {
    let przypadki: [(Int, String, String)] = [
      (200, "background", AgentFocus.backgroundText),
      (200, "terminal-closed", AgentFocus.terminalClosedText),
      (200, "automation", AgentFocus.automationText),
      (200, "codex-app", AgentFocus.codexAppText),
      (200, "claude-app", AgentFocus.claudeAppText),
      (404, "reconnecting", AgentFocus.reconnectingText),
      (404, "transcript-gone", AgentFocus.transcriptGoneText),
    ]
    for (status, powod, zdanie) in przypadki {
      let w = wynik(status, ["ok": status == 200, "result": status == 200 ? "elsewhere" : "gone", "reason": powod])
      #expect(w == .declined(reason: powod), "\(powod)")
      #expect(AgentFocus.notice(w!) == zdanie)
      #expect(AgentFocus.logClass(w!) == "declined reason=\(powod)")
    }
    #expect(AgentFocus.automationText.contains("Automation"), "mówi, co włączyć")
    // Ogólny powód i starszy demon bez `reason` = dawne zdanie.
    #expect(wynik(404, ["ok": false, "result": "gone", "reason": "no-terminal"]) == .noTerminal)
    #expect(wynik(200, ["ok": true, "result": "elsewhere"]) == .noTerminal)
    #expect(wynik(404, ["ok": false, "result": "gone", "reason": "cokolwiek-nowego"]) == .noTerminal)
    #expect(AgentFocus.notice(.declined(reason: "nieznany")) == AgentFocus.noTerminalText)
    #expect(AgentFocus.logClass(.noTerminal) == "no-terminal" && AgentFocus.logClass(.unreachable) == "unreachable")
    #expect(wynik(nil, [:]) == .unreachable)
  }

  @Test func zdaniaSaPoAngielskuIBezIdentyfikatorow() {
    for t in [AgentFocus.backgroundText, AgentFocus.terminalClosedText, AgentFocus.automationText, AgentFocus.codexAppText,
              AgentFocus.reconnectingText, AgentFocus.transcriptGoneText] {
      #expect(!t.isEmpty && t.hasSuffix("."))
      #expect(t.range(of: "[ąćęłńóśźż]", options: [.regularExpression, .caseInsensitive]) == nil, "UI po angielsku: \(t)")
    }
  }

  /// Strażnik struktury (MINIMAL-A §4.3): klik wisi na całej linii (`contentShape` + `onTapGesture` → `lineTap`), pinezka
  /// pod kursorem (`RowPinToggle`) ma własny `Button` z `actions.pin` i nie woła `lineTap`; w rozłożonej linii terminal otwiera klik w nazwę (`actions.focus`), a w karcie
  /// pytania do przeczytania także jej jedyny gest `answer in terminal`; opcje nigdy.
  @Test func klikWisiNaCalejLiniiAPinezkaGoNieWola() throws {
    let s = try zrodlo("Sources/moduleONE/Widget/LineListView.swift")
    let row = try #require(s.range(of: "struct LineRowView: View {"))
    let more = try #require(s.range(of: "struct MoreFade: View {"))
    let rowSrc = String(s[row.lowerBound..<more.lowerBound])
    #expect(rowSrc.components(separatedBy: "actions.lineTap(").count == 2, "jedno wywołanie kliku w linii")
    #expect(rowSrc.contains(".contentShape(Rectangle())\n    .onTapGesture {"))
    #expect(rowSrc.contains("RowPinToggle(pin: line.pin, animate: animate) { actions.pin(id) }"))
    let toggle = try #require(s.range(of: "struct RowPinToggle: View {"))
    let toggleEnd = try #require(s.range(of: "struct LineOriginRow: View {"))
    let toggleSrc = String(s[toggle.lowerBound..<toggleEnd.lowerBound])
    #expect(toggleSrc.contains("Button(action: action)") && !toggleSrc.contains("lineTap"))
    // Karta R2: każda akcja idzie jedną drogą (`OpenLineView.perform`), terminal tylko z `.terminal` (nazwa
    // w nagłówku, „Open terminal”, „Answer in terminal”); kafle pytania do przeczytania nie mają przycisku.
    let o = try zrodlo("Sources/moduleONE/Widget/OpenLineView.swift")
    #expect(o.components(separatedBy: "actions.focus(").count == 2, "terminal tylko w jednej drodze akcji")
    let card = try zrodlo("Sources/moduleONE/Widget/R2CardView.swift")
    #expect(!card.contains("actions.focus(") && !card.contains("actions.answerOption(") && !card.contains("actions.permission("),
            "karta nie omija drogi akcji")
    let readOnly = try #require(card.range(of: "if q.inTerminal {"))
    let readOnlyEnd = try #require(card.range(of: "} else {", range: readOnly.upperBound..<card.endIndex))
    #expect(!String(card[readOnly.lowerBound..<readOnlyEnd.lowerBound]).contains("Button"), "kafle do przeczytania bez akcji")
    let tile = try #require(card.range(of: "struct OptionTile: View {"))
    let mic = try #require(card.range(of: "struct R2MicButton: View {"))
    #expect(!String(card[tile.lowerBound..<mic.lowerBound]).contains("actions."), "kafel bez skoku")
  }

  /// Strażnik HOVER-BEZ-SKOKU: najechanie nie zmienia wysokości wiersza ani miejsca licznika. Wiersz ma stałą wysokość
  /// (`headHeight`), pole rogu mierzy zawsze tekst czasu (pusty róg = spacja), pinezka 24 × 24 mieści się w wierszu
  /// 34 pt i staje przed licznikiem tylko pod kursorem. W wierszu nie ma słów „follow” ani „following”.
  @Test func najechanieNieZmieniaUkladuLinii() throws {
    let s = try zrodlo("Sources/moduleONE/Widget/LineListView.swift")
    let row = try #require(s.range(of: "struct LineRowView: View {"))
    let more = try #require(s.range(of: "struct PinMark: View {"))
    let rowSrc = String(s[row.lowerBound..<more.lowerBound])
    #expect(rowSrc.contains(".frame(height: headHeight, alignment: .top)"), "stała wysokość wiersza")
    #expect(rowSrc.contains("Text(verbatim: line.corner ?? \" \")"), "róg zawsze w układzie")
    #expect(rowSrc.contains("if showsPin, let id = line.agentId {"), "pinezka tylko pod kursorem")
    #expect(!rowSrc.contains("if hovered, line.kind == .agent"), "żadnej innej gałęzi układu zależnej od kursora")
    #expect(!rowSrc.contains("followWord") && !rowSrc.contains("WidgetFollowCopy.follow.lowercased()")
            && !rowSrc.contains("WidgetFollowCopy.following.lowercased()"), "bez słów follow / following w wierszu")
    #expect(WidgetLineLayout.listRow >= 24, "pinezka 24 pt mieści się w wierszu listy")
  }
}
