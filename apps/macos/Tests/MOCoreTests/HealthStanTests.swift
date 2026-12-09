// Okno Health: stan pokazany w oknie pochodzi z tego samego źródła co działanie.
//   · głos bez mikrofonu: „Connect a microphone” z tego samego odczytu co dyktowanie (`MicAccess`),
//   · zapis stanu usługi: wiersz „Saving changes” z nazwą pliku, gdy `stores` pokazuje nieczytelny magazyn albo
//     nieudany zapis, który nadal czeka,
//   · odświeżanie: lekki odczyt w trakcie sondy nie odrzuca jej wyniku (`HealthRefreshTickets`).
import Foundation
import Testing
@testable import MOCore

private func wiersz(_ id: String, _ i: HealthInput) -> StatusRow? { HealthSummary.rows(i).first { $0.id == "health." + id } }

@Suite struct HealthStanTests {
  // MARK: głos

  @Test func glosBezMikrofonuMowiConnectAMicrophone() {
    let i = HealthInput(service: .running, claude: .installed(version: "2.1.0"), automation: .allowed, widget: .on,
                        microphone: HealthPermission.from(mic: .absent))
    let v = wiersz("voice", i)
    #expect(v?.level == .warn, "głos bez mikrofonu nie jest ostrzeżeniem: \(v?.detail ?? "-")")
    #expect(v?.detail == "No microphone found. Connect a microphone.")
    #expect(HealthSummary.verdict(HealthSummary.rows(i)).text != "Everything works")
  }

  @Test func mikrofonZTegoSamegoZrodlaCoDyktowanie() {
    #expect(HealthPermission.from(mic: .granted) == .allowed)
    #expect(HealthPermission.from(mic: .undetermined) == .notAsked)
    #expect(HealthPermission.from(mic: .denied) == .denied)
    #expect(HealthPermission.from(mic: .absent) == .noDevice)
    // Po ponownym podłączeniu ten sam odczyt daje zielony wiersz.
    #expect(wiersz("voice", HealthInput(microphone: HealthPermission.from(mic: .granted)))?.level == .ok)
  }

  // MARK: zapis stanu usługi

  @Test func zapisStanuWierszZNazwaPliku() {
    let body = Data(#"""
    {"ok":true,"stores":{"follow":{"saveErrors":0,"pending":false},"tidy":{"saveErrors":0,"pending":false,"unreadable":"EACCES"},
     "workflowEnds":{"saveErrors":3,"pending":true,"unreadable":null},"sessions":{"saveErrors":2,"pending":false}}}
    """#.utf8)
    let files = HealthStores.unsaved(fromHealth: body)
    #expect(files == ["tidy.json", "workflow-ends.json"], "\(files)")
    let r = wiersz("saving", HealthInput(unsaved: files))
    #expect(r?.level == .warn)
    #expect(r?.label == "Saving changes")
    #expect(r?.detail.contains("not being saved") == true && r?.detail.contains("tidy.json") == true
              && r?.detail.contains("workflow-ends.json") == true, "\(r?.detail ?? "-")")
  }

  @Test func zapisStanuBezWierszaGdyWszystkoZapisane() {
    // Licznik nieudanych zapisów rośnie od startu; zapis, który się potem udał (pending false), nie robi wiersza.
    let ok = Data(#"{"ok":true,"stores":{"follow":{"saveErrors":1,"pending":false},"tidy":{"saveErrors":0,"pending":true}}}"#.utf8)
    #expect(HealthStores.unsaved(fromHealth: ok).isEmpty)
    #expect(HealthStores.unsaved(fromHealth: Data(#"{"ok":true}"#.utf8)).isEmpty, "starsza usługa bez stores")
    #expect(HealthStores.unsaved(fromHealth: nil).isEmpty)
    #expect(HealthStores.unsaved(fromHealth: Data(#"{"stores":{"nowy":{"saveErrors":1,"pending":true}}}"#.utf8)) == ["nowy"])
    #expect(wiersz("saving", HealthInput()) == nil)
  }

  // MARK: odświeżanie Health

  @Test func lekkiOdczytWTrakcieSondyNieOdrzucaJejWyniku() {
    var t = HealthRefreshTickets()
    let reczny = t.begin(probe: true)          // Refresh: sonda trwa do 15 s
    let zegar = t.begin(probe: false)          // tick co 5 s w trakcie sondy
    #expect(t.readCurrent(zegar))
    #expect(t.probeCurrent(reczny), "wynik sondy z ręcznego Refresh odrzucony przez lekki odczyt")
    #expect(!t.readCurrent(reczny), "stare odczyty lekkie nie nadpisują nowszych")
    #expect(!t.probeCurrent(zegar))
  }

  @Test func nowszaSondaIZamkniecieOkna() {
    var t = HealthRefreshTickets()
    let pierwsza = t.begin(probe: true)
    let druga = t.begin(probe: true)
    #expect(!t.probeCurrent(pierwsza) && t.probeCurrent(druga))
    t.invalidate()
    #expect(!t.probeCurrent(druga) && !t.readCurrent(druga), "po zamknięciu okna nic w drodze się nie liczy")
  }

}
