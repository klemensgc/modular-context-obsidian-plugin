// Klucz głosu czytany dopiero przy pierwszym użyciu: start aplikacji i otwarcie Ustawień nie czytają wartości z pęku
// kluczy (tylko atrybuty wpisu), dwa użycia głosu = jeden odczyt wartości, odmowa pęku kluczy = stan „unreadable”
// i głos Maca do końca sesji bez kolejnych odczytów (bez monitu w pętli). Jawny atrybut wpisu (`KeyMeta`) służy tylko
// do pokazania stanu: nigdy nie daje zgody superagentowi, a jego brak albo uszkodzenie = odmowa superagentowi bez
// odczytu. Droga jak w aplikacji: ten sam `AppKeyState`, przez który idzie `AppKeys` (stan, `appKey`, `keys.use`),
// i `RoutedSpeech` z `cloudKey` → `AppKeyState.appKey`; atrapa pęku kluczy liczy odczyty wartości.
import Foundation
import Testing
@testable import MOCore

private final class Apple: SpeechSynthesizing {
  var voices: [SpeechVoice] = []
  var spoken = 0
  func defaultVoiceID(locale: String) -> String? { nil }
  func speak(_ text: String, voiceID: String?, locale: String) { spoken += 1 }
  func stop() {}
}

private final class Cloud: CloudSpeaking {
  var keys: [String] = []
  func speak(_ text: String, language: String, key: String, done: @escaping (CloudSpeechEnd) -> Void) {
    keys.append(key)
    done(.finished)
  }
  func stop() {}
}

private let sample = "sk_" + String(repeating: "f00d", count: 12)

/// Sesja z kluczem zapisanym wcześniej: ten sam pęk kluczy, nowy sejf i stan aplikacji (= ponowne uruchomienie).
private func restarted(_ s: FakeSecretStore) -> AppKeyState {
  s.reads = 0
  s.presences = 0
  return AppKeyState(vault: KeyVault(store: s))
}

/// `RoutedSpeech` wpięty jak w `WidgetVoice`: klucz z `AppKeyState.appKey`, nil = głos Maca.
private func speech(_ k: AppKeyState) -> (RoutedSpeech, Apple, Cloud) {
  let a = Apple(), c = Cloud()
  let r = RoutedSpeech(apple: a, cloud: c, cloudKey: { k.appKey(cloudVoice: true) })
  return (r, a, c)
}

struct KeySessionTests {
  @Test func startIUstawieniaBezOdczytuWartosciDwaUzyciaJedenOdczyt() {
    let s = FakeSecretStore()
    KeyVault(store: s).save(.elevenlabs, key: sample)
    let v = restarted(s)
    var seen: [KeyStatus] = []
    v.onChange = { seen.append($0) }
    // start aplikacji (`AppKeys.init`) i otwarcie Ustawień › Voice (`SettingsController.start` → `refresh`)
    let atStart = v.shown
    let pane = VoiceKeyPane(cloudVoice: true, key: v.refresh())
    #expect(s.reads == 0)
    #expect(atStart == .stored(masked: "sk_…••••", superagent: false))
    #expect(pane.usesCloud)
    // dwa użycia czytania na głos
    let (r, apple, cloud) = speech(v)
    r.speak("Pierwsza odpowiedź.", voiceID: nil, locale: "pl-PL")
    r.speak("Druga odpowiedź.", voiceID: nil, locale: "pl-PL")
    #expect(cloud.keys == [sample, sample])
    #expect(apple.spoken == 0)
    #expect(s.reads == 1)
    #expect(v.refresh() == atStart && s.reads == 1)
    #expect(seen.isEmpty)
  }

  @Test func odmowaPekuKluczyWidocznaIBezPonawiania() {
    let s = FakeSecretStore()
    KeyVault(store: s).save(.elevenlabs, key: sample)
    let v = restarted(s)
    var changes = 0
    v.onChange = { _ in changes += 1 }
    s.locked = ["elevenlabs"]                                          // monit odrzucony / inna tożsamość podpisu
    let (r, apple, cloud) = speech(v)
    r.speak("Odpowiedź.", voiceID: nil, locale: "pl-PL")
    #expect(s.reads == 1 && cloud.keys.isEmpty && apple.spoken == 1)    // ta wypowiedź głosem Maca
    let shown = v.shown
    #expect(shown == .unreadable && changes == 1)                      // Ustawienia › Voice dostają nowy stan
    #expect(ReplyVoice.resolved(nil, hasKey: shown.masked != nil, cloudVoice: true) == .mac)
    // notka przy mowie: klucz zapisany, ale nieczytelny — nie „add an ElevenLabs key”
    let route = ReplyVoiceRoute.decide(voice: .cloud, key: shown, chars: 10, used: 0)
    #expect(route == ReplyVoiceRoute(engine: .mac, note: .unreadable))
    #expect(route.note?.text == "Using Mac voice — the saved ElevenLabs key can't be read")
    let noteText = route.note?.text ?? ""
    #expect(noteText.contains("add an") == false)
    // pierwsza wypowiedź szła trasą ElevenLabs (stan sprzed odczytu); po odmowie: głos Maca, ta sama notka
    let first = ReplyVoiceRoute.decide(voice: .cloud, key: .stored(masked: "sk_…••••", superagent: false), chars: 10, used: 0)
    #expect(first == ReplyVoiceRoute(engine: .cloud) && first.after(key: shown) == route)
    #expect(first.after(key: .stored(masked: "sk_…••••", superagent: false)) == first)
    #expect(ReplyVoiceRoute.decide(voice: .cloud, key: .none, chars: 10, used: 0).note == .noKey)
    // kolejne wypowiedzi, przełącznik superagenta i prośba superagenta: żadnego nowego odczytu (monitu)
    r.speak("Druga.", voiceID: nil, locale: "pl-PL")
    r.speak("Trzecia.", voiceID: nil, locale: "pl-PL")
    v.setSuperagent(true)
    #expect(!v.shown.superagent)
    #expect(v.superagentAccess(.elevenlabs) == .denied(.unreadable))
    #expect(s.reads == 1 && apple.spoken == 3 && cloud.keys.isEmpty)
    // wklejenie klucza od nowa zaczyna od znanej wartości, bez odczytu
    s.locked = []
    #expect(v.save(sample) == .saved(masked: "sk_…••••"))
    r.speak("Czwarta.", voiceID: nil, locale: "pl-PL")
    #expect(cloud.keys == [sample] && s.reads == 1)
  }

  @Test func atrybutNigdyNieDajeZgodySuperagentowi() {
    let s = FakeSecretStore()
    KeyVault(store: s).save(.elevenlabs, key: sample)                  // w wartości: superagent wyłączony
    s.metas["elevenlabs"] = KeyMeta(masked: "sk_…••••", superagent: true).encoded()   // atrybut zmieniony z zewnątrz
    let v = restarted(s)
    #expect(v.shown.superagent)                                        // pokazuje, co mówi atrybut…
    #expect(v.superagentAccess(.elevenlabs) == .denied(.notAllowed))   // …decyduje wartość
    #expect(s.reads == 1)
    #expect(!v.shown.superagent)                                       // po odczycie stan z wartości
    // odczyt nie zapisuje atrybutu (zmiana wpisu z innej budowy = drugi monit); atrybut poprawia dopiero gest
    #expect(KeyMeta.decode(s.metas["elevenlabs"]) == KeyMeta(masked: "sk_…••••", superagent: true))
    #expect(s.updated.isEmpty)

    // przełącznik włączony gestem: następna sesja pozwala superagentowi po odczycie wartości
    v.setSuperagent(true)
    #expect(v.shown.superagent)
    let v2 = restarted(s)
    #expect(v2.shown == .stored(masked: "sk_…••••", superagent: true) && s.reads == 0)
    #expect(v2.superagentAccess(.elevenlabs) == .allowed(sample) && s.reads == 1)

    // atrybut z wyłączonym przełącznikiem odmawia bez odczytu (prośba superagenta nie wywoła monitu)
    s.metas["elevenlabs"] = KeyMeta(masked: "sk_…••••", superagent: false).encoded()
    let v3 = restarted(s)
    #expect(v3.superagentAccess(.elevenlabs) == .denied(.notAllowed) && s.reads == 0)
  }

  @Test func wpisBezAtrybutuIAtrybutUszkodzony() {
    let s = FakeSecretStore()
    s.items["elevenlabs"] = StoredKey(key: sample, superagent: false).encoded()   // wpis starszej wersji
    let v = restarted(s)
    #expect(v.shown == .stored(masked: "…••••", superagent: false) && s.reads == 0)
    #expect(v.appKey(cloudVoice: true) == sample && s.reads == 1)
    #expect(s.metas["elevenlabs"] == nil)                              // odczyt niczego nie dopisuje
    #expect(restarted(s).shown == .stored(masked: "…••••", superagent: false) && s.reads == 0)

    // wpis starszej wersji z włączonym przełącznikiem: pokazane „off” = decyzja, superagent bez odczytu (bez monitu)
    s.items["elevenlabs"] = StoredKey(key: sample, superagent: true).encoded()
    s.metas["elevenlabs"] = nil
    let old = restarted(s)
    #expect(!old.shown.superagent)
    #expect(old.superagentAccess(.elevenlabs) == .denied(.notAllowed) && s.reads == 0)
    // pierwsze użycie głosu przez aplikację czyta wartość (bez dopisywania atrybutu): w tej sesji decyduje wartość
    #expect(old.appKey(cloudVoice: true) == sample && s.reads == 1)
    #expect(s.metas["elevenlabs"] == nil)
    #expect(old.shown.superagent && old.superagentAccess(.elevenlabs) == .allowed(sample) && s.reads == 1)
    // następna sesja: atrybutu nadal brak, więc superagent dostaje odmowę bez odczytu (kierunek bezpieczny)
    let next = restarted(s)
    #expect(next.shown == .stored(masked: "…••••", superagent: false))
    #expect(next.superagentAccess(.elevenlabs) == .denied(.notAllowed) && s.reads == 0)
    next.setSuperagent(false)
    #expect(restarted(s).superagentAccess(.elevenlabs) == .denied(.notAllowed) && s.reads == 0)
    s.items["elevenlabs"] = StoredKey(key: sample, superagent: false).encoded()

    // atrybut obcy albo za długi: sama maska, przełącznik wyłączony, bez odczytu wartości
    for bad in [#"{"v":1,"masked":"sk_f00df00d…••••","superagent":true}"#,
                #"{"v":1,"masked":"sk_…••••","superagent":"yes"}"#,
                #"{"v":2,"masked":"sk_…••••","superagent":true}"#,
                String(repeating: "x", count: 300)] {
      s.metas["elevenlabs"] = Data(bad.utf8)
      let k = restarted(s)
      #expect(k.shown == .stored(masked: "…••••", superagent: false))
      #expect(k.superagentAccess(.elevenlabs) == .denied(.notAllowed))  // uszkodzony atrybut: odmowa bez odczytu
      #expect(s.reads == 0)
    }
  }

  @Test func bladZapisuAtrybutuIPonowneUruchomienie() {
    let s = FakeSecretStore()
    s.failMeta = true
    let v = KeyVault(store: s)
    var lines: [String] = []
    v.log = { lines.append($0) }
    #expect(v.save(.elevenlabs, key: sample) == .saved(masked: "sk_…••••"))
    #expect(lines.contains("keys.meta elevenlabs failed") && !lines.joined().contains("f00d"))
    #expect(v.shownStatus(.elevenlabs) == .stored(masked: "sk_…••••", superagent: false))
    // po ponownym uruchomieniu: stan bez znaków maski, klucz działa przy pierwszym użyciu
    let v2 = restarted(s)
    #expect(v2.shown == .stored(masked: "…••••", superagent: false) && s.reads == 0)
    #expect(v2.appKey(cloudVoice: true) == sample && s.reads == 1)
    // usunięcie: w tej sesji bez klucza, bez odczytu
    v2.remove()
    #expect(v2.shown == .none)
    #expect(v2.appKey(cloudVoice: true) == nil && s.reads == 1)
  }

  @Test func accessOnceNieWolaWriteMeta() {
    let s = FakeSecretStore()
    s.items["elevenlabs"] = StoredKey(key: sample, superagent: true).encoded()
    s.metas["elevenlabs"] = KeyMeta(masked: "sk_…••••", superagent: true).encoded()
    let v = KeyVault(store: s)
    #expect(v.accessOnce(.elevenlabs, for: .superagent) == .allowed(sample))
    #expect(v.accessOnce(.elevenlabs, for: .app) == .allowed(sample))
    s.items["openai"] = StoredKey(key: sample, superagent: false).encoded()   // wpis bez atrybutu
    #expect(v.accessOnce(.openai, for: .app) == .allowed(sample))
    #expect(s.metaWrites == 0 && s.updated.isEmpty && s.replaced.isEmpty)
  }

  @Test func odczytNigdyNieZapisujeAtrybutu() {
    let s = FakeSecretStore()
    s.items["elevenlabs"] = StoredKey(key: sample, superagent: false).encoded()   // wpis starszej wersji
    s.failMeta = true                                                  // np. zmiana atrybutu wymaga autoryzacji
    let vault = KeyVault(store: s)
    var lines: [String] = []
    vault.log = { lines.append($0) }
    let k = AppKeyState(vault: vault)
    #expect(k.appKey(cloudVoice: true) == sample)
    #expect(!lines.contains { $0.hasPrefix("keys.meta") })
    // usunięcie nieudane = kolejny odczyt w tej sesji; nadal bez zapisu atrybutu
    s.failDeletes = true
    k.remove()
    s.failDeletes = false
    #expect(k.appKey(cloudVoice: true) == sample && s.reads == 2)
    #expect(!lines.contains { $0.hasPrefix("keys.meta") })
    #expect(s.metas["elevenlabs"] == nil && s.updated.isEmpty)
    // gest (zapis) zapisuje atrybut zawsze
    s.failMeta = false
    #expect(k.save(sample) == .saved(masked: "sk_…••••"))
    #expect(KeyMeta.decode(s.metas["elevenlabs"]) == KeyMeta(masked: "sk_…••••", superagent: false))
  }
}

/// Bez dodatku Voice (albo bez głosu z chmury) mowa idzie głosem Maca, a sejf kluczy nie czyta wartości ani razu.
@Suite struct CloudVoiceKeyTests {
  @Test func bezDodatkuVoiceZeroOdczytowKlucza() {
    let s = FakeSecretStore()
    KeyVault(store: s).save(.elevenlabs, key: sample)
    for (plugin, cloud) in [(false, true), (true, false), (false, false)] {
      let k = restarted(s)
      let a = Apple(), c = Cloud()
      let r = RoutedSpeech(apple: a, cloud: c, cloudKey: {
        CloudVoiceKey.key(voicePlugin: plugin, cloudVoice: cloud) { k.appKey(cloudVoice: true) }
      })
      r.speak("Hello.", voiceID: nil, locale: "en-US")
      #expect(s.reads == 0 && c.keys.isEmpty && a.spoken == 1)
    }
    // dodatek i głos z chmury włączone: jeden odczyt, klucz idzie do chmury
    let k = restarted(s)
    let a = Apple(), c = Cloud()
    let r = RoutedSpeech(apple: a, cloud: c, cloudKey: {
      CloudVoiceKey.key(voicePlugin: true, cloudVoice: true) { k.appKey(cloudVoice: true) }
    })
    r.speak("Hello.", voiceID: nil, locale: "en-US")
    #expect(s.reads == 1 && c.keys == [sample])
  }
}
