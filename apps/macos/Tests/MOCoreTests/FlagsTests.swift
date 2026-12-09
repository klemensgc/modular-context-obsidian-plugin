// Flagi aplikacji (WP2-03, D3 v2 §9.1): klucze i wartości domyślne z tabeli, zapis i powrót do domyślnej,
// odczyt wartości wpisanych ręcznie. Na atrapie magazynu w pamięci — testy nie piszą do UserDefaults.
import Foundation
import MOCore
import Testing

/// Magazyn flag w pamięci (zachowuje się jak UserDefaults dla object/set/removeObject).
final class PamiecFlag: FlagStorage {
  var wartosci: [String: Any] = [:]
  func object(forKey defaultName: String) -> Any? { wartosci[defaultName] }
  func set(_ value: Any?, forKey defaultName: String) { wartosci[defaultName] = value }
  func removeObject(forKey defaultName: String) { wartosci[defaultName] = nil }
}

@Suite struct FlagsTests {
  @Test func kluczeDoslownieZTabeliD3() {
    #expect(Flags.Key.allCases.map(\.rawValue) == [
      "experimental.pulpit", "experimental.pulpitDictation", "display.backend",
      "settings.evictWindows", "updates.betaChannel", "hooks.skipped",
      "experimental.remote", "experimental.multiplayer",
    ])
  }

  @Test func wartosciDomyslne() {
    let f = Flags(storage: PamiecFlag())
    #expect(!f.pulpit)
    #expect(!f.pulpitDictation)
    #expect(!f.dictationActive)
    #expect(f.displayBackend == .compat)
    #expect(Flags.defaultBackend == .compat)                  // compat do PASS E10-lite (K0-35)
    #expect(f.evictWindows)                                   // przenoszenie okien domyślnie włączone (K0-30)
    #expect(!f.betaChannel)
    #expect(!f.hooksSkipped)
    #expect(!f.remote)                                        // WP-REMOTE: sekcja ukryta, dostęp i tak wyłączony
    #expect(f.multiplayer)                                    // dodatek włączony od razu; nasłuch dopiero po geście
  }

  @Test func flagaRemoteZapisIOdczyt() {
    let m = PamiecFlag()
    let f = Flags(storage: m)
    f.remote = true
    #expect(f.remote && m.wartosci["experimental.remote"] as? Bool == true)
    m.wartosci["experimental.remote"] = "nonsense"
    #expect(!f.remote)
    f.reset(.remote)
    #expect(!f.remote)
  }

  @Test func zapisIPowrotDoDomyslnej() {
    let m = PamiecFlag()
    let f = Flags(storage: m)
    f.pulpit = true
    f.evictWindows = false
    f.betaChannel = true
    f.hooksSkipped = true
    f.displayBackend = .direct
    #expect(f.pulpit && !f.evictWindows && f.betaChannel && f.hooksSkipped)
    #expect(f.displayBackend == .direct)
    #expect(m.wartosci["display.backend"] as? String == "direct")   // zapis po nazwie, nie po numerze
    #expect(m.wartosci["settings.evictWindows"] as? Bool == false)
    // Inna instancja na tym samym magazynie widzi to samo.
    #expect(Flags(storage: m).betaChannel)
    for k in Flags.Key.allCases { f.reset(k) }
    #expect(m.wartosci.isEmpty)
    #expect(!f.pulpit && f.evictWindows && !f.betaChannel && !f.hooksSkipped && f.displayBackend == .compat)
  }

  @Test func dyktowanieTylkoPrzyObuFlagach() {
    let f = Flags(storage: PamiecFlag())
    f.pulpitDictation = true
    #expect(!f.dictationActive)                               // bez Pulpitu dyktowanie nie działa
    f.pulpit = true
    #expect(f.dictationActive)
    f.pulpitDictation = false
    #expect(!f.dictationActive)
  }

  @Test func nieznanyBackendToDomyslny() {
    let m = PamiecFlag()
    let f = Flags(storage: m)
    for v: Any in ["usb", "DIRECT", "", 1, true] {
      m.wartosci["display.backend"] = v
      #expect(f.displayBackend == Flags.defaultBackend)
    }
    m.wartosci["display.backend"] = "direct"
    #expect(f.displayBackend == .direct)
  }

  @Test func wartosciWpisaneRecznie() {
    let m = PamiecFlag()
    let f = Flags(storage: m)
    let przypadki: [(Any, Bool)] = [
      (NSNumber(value: 1), true), (NSNumber(value: 0), false), (2, true),
      ("YES", true), ("true", true), (" 1 ", true), ("no", false), ("False", false), ("0", false),
    ]
    for (v, oczekiwane) in przypadki {
      m.wartosci["experimental.pulpit"] = v
      #expect(f.pulpit == oczekiwane, "wartość \(v)")
    }
    // Nierozpoznany tekst albo inny typ → wartość domyślna (dla evictWindows: true).
    for v: Any in ["może", "", Data([1]), [true]] {
      m.wartosci["settings.evictWindows"] = v
      #expect(f.evictWindows, "wartość \(v)")
      m.wartosci["experimental.pulpit"] = v
      #expect(!f.pulpit, "wartość \(v)")
    }
  }

  @Test func userDefaultsJestMagazynemFlag() {
    // Tylko zgodność typów: bez zapisu do prawdziwych preferencji.
    let s: FlagStorage = UserDefaults.standard
    #expect(Flags(storage: s).storage === UserDefaults.standard)
    #expect(Flags.standard.storage === UserDefaults.standard)
  }
}
