// PytaniePrawdziweTests: pytanie agenta pod wcięciem na odczytach PRAWDZIWEJ usługi (`api-pytanie-prawdziwe.json`:
// GET /api/agents po odtworzeniu nagranych hooków Claude Code 2.1.329). Ta sama droga co kontroler na migawce
// (`WidgetController.received` → `present`): dekoder, alarmy po regule przerywania, nowe okna z `asks`, postać linii
// samoczynnej i treść rozłożonej linii. Agent nieśledzony, tura 2 s: alarmów nie ma, a pytanie i tak staje pod wcięciem.
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()

private func odczyt(_ klucz: String) throws -> WidgetModel {
  let plik = try Data(contentsOf: ekranik.appendingPathComponent("Tests/MOCoreTests/Fixtures/api-pytanie-prawdziwe.json"))
  let wszystko = try #require(try JSONSerialization.jsonObject(with: plik) as? [String: Any])
  let cialo = try JSONSerialization.data(withJSONObject: try #require(wszystko[klucz]))
  return WidgetModel(snapshot: try AgentsSnapshot.decode(cialo))
}

/// Linie samoczynne z migawki, jak w kontrolerze: przerywające alarmy (po regule śledzenia) i nowe okna z `asks`.
private func linie(_ m: WidgetModel, _ tracker: inout WidgetAskTracker) -> [String] {
  let loud = WidgetInterrupt.filter(m.newLoudAlarms(since: nil), model: m, workflows: WidgetWorkflowMemory())
  let asked = WidgetAskOffers.take(&tracker, model: m, loud: loud.map(\.agentId), away: WidgetAway.suppressesExpand(m.away),
                                   canShow: true)
  return loud.map(\.agentId) + asked
}

/// `present`: postać linii i — przy rozłożonej — treść karty pod wcięciem.
private func pokazana(_ m: WidgetModel, _ id: String) -> (WidgetAutoForm, WidgetOpenLine?) {
  let form = WidgetAutoOpen.form(.alarm(agentId: id), agent: m.rows[id], mine: m.isMine, linkUp: true, sending: false,
                                 memory: WidgetAutoOpenMemory())
  guard case let .open(o) = form else { return (form, nil) }
  var i = WidgetInteraction()
  i.mode = .open(o)
  let b = WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: WidgetR3Context(), keepOpen: false)
  return (form, b.open)
}

@Suite("Pytanie agenta z prawdziwego Claude Code")
struct PytaniePrawdziweTests {
  @Test func jednoPytanieStajePodWcieciemOdRazuIZnikaPoOdpowiedzi() throws {
    var tracker = WidgetAskTracker()
    let m = try odczyt("oneWaiting")
    let id = try #require(m.mine?.visible.first)
    #expect(m.alarms.isEmpty, "agent nieśledzony, tura 2 s: usługa nie daje alarmu")
    #expect(linie(m, &tracker) == [id])
    #expect(linie(m, &tracker).isEmpty, "to samo okno nie staje drugi raz")
    let (form, open) = pokazana(m, id)
    #expect(form == .open(agentId: id))
    let karta = try #require(open)
    guard case let .question(q) = karta.content else { Issue.record("brak karty pytania"); return }
    #expect(q.text == "Which test runner should I use for the API package?")
    #expect(q.options.map(\.label) == ["Jest", "Vitest", "Mocha"])
    #expect(q.answerable && !q.inTerminal, "jedno pytanie, jeden wybór, usługa trzyma decyzję: opcje do kliknięcia")
    #expect(karta.row.name == "a" && karta.row.corner != nil, "folder i czas w wierszu")

    // Odpowiedź w terminalu: okna nie ma, rozłożona linia schodzi (`settleInteraction` → `finishAutoOpen`).
    let po = try odczyt("oneAnswered")
    #expect(po.asks == [])
    #expect(!WidgetList.opensLine(po.rows[id]))
    #expect(linie(po, &tracker).isEmpty)

    // Koniec krótkiej tury: zielona kropka agenta, który skończył, z folderem i czasem.
    let koniec = try odczyt("oneDone")
    let lista = WidgetLines.body(model: koniec, interaction: WidgetInteraction(), link: .up, follow: nil, r3: WidgetR3Context(),
                                 keepOpen: false)
    let linia = try #require(lista.line(id))
    #expect(linia.row?.state == .done && linia.hue == .green)
    #expect(linia.name == "a" && linia.corner != nil)
  }

  @Test func dwaPytaniaNarazToKartaDoPrzeczytaniaZGestemDoTerminala() throws {
    var tracker = WidgetAskTracker()
    let m = try odczyt("twoWaiting")
    let id = try #require(m.mine?.visible.first)
    #expect(linie(m, &tracker) == [id])
    let (form, open) = pokazana(m, id)
    #expect(form == .open(agentId: id), "rozkłada się sama, nie jedna linia")
    guard case let .question(q)? = open?.content else { Issue.record("brak karty pytania"); return }
    #expect(q.steps == 2 && q.inTerminal && !q.answerable, "„1 of 2”, opcje bez przycisków, jeden gest do terminala")
    #expect(q.text == "Which test runner should I use?")
    #expect(open?.row.name == "b")
  }

  @Test func zgodaNaBashStajePodWcieciemZPoleceniem() throws {
    var tracker = WidgetAskTracker()
    let m = try odczyt("bashWaiting")
    let id = try #require(m.mine?.visible.first)
    #expect(linie(m, &tracker) == [id])
    let (form, open) = pokazana(m, id)
    #expect(form == .open(agentId: id))
    guard case let .permission(p)? = open?.content else { Issue.record("brak karty zgody"); return }
    #expect(p.tool == "Bash" && p.command == "touch sonda.txt && ls -1")
  }

  @Test func oknaNieZuzyteGdyNieDaSieIchPokazac() throws {
    var tracker = WidgetAskTracker()
    let m = try odczyt("oneWaiting")
    let id = try #require(m.mine?.visible.first)
    #expect(WidgetAskOffers.take(&tracker, model: m, loud: [], away: true, canShow: true).isEmpty)
    #expect(WidgetAskOffers.take(&tracker, model: m, loud: [], away: false, canShow: false).isEmpty)
    #expect(WidgetAskOffers.take(&tracker, model: m, loud: [], away: false, canShow: true) == [id],
            "po powrocie pytanie, które dalej czeka, staje pod wcięciem")
    #expect(WidgetAskOffers.take(&tracker, model: m, loud: [id], away: false, canShow: true).isEmpty)
  }
}
