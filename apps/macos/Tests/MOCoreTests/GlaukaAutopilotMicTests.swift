// Autopilot Glauki, etap 1, pakiet F1-APP (projekt autopilota §2, §4):
// mikrofon na dwa kliknięcia (klik zaczyna, drugi klik albo Enter wysyła, cisza nie kończy, limit 29 s zostaje),
// pierwszy znak z klawiatury kasuje nagranie i zostaje w polu, klik w inne okno w trakcie nagrania, rozpoznawania
// i myślenia nie zamyka (Esc i × zamykają), „I can't hear you” po 3 s, PL/EN, głos tylko po pytaniu głosem,
// `persona:"glauka"` w każdym ciele planu z aplikacji, ustawienia „Glauka” / „Click starts listening” / skrót „Look”.
// Dane zmyślone i neutralne.
import Foundation
import Testing
@testable import MOCore

private final class PlanPoster: DaemonPoster, @unchecked Sendable {
  private let lock = NSLock()
  private(set) var bodies: [(path: String, body: [String: Any])] = []
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    lock.lock()
    bodies.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
    lock.unlock()
    completion(.response(status: 200, body: Data(#"{"ok":true,"plan":{"id":"pl_x","source":"model","reply":"Okay.","deliveries":[],"actions":[],"spawn":null,"expiresAt":0}}"#.utf8)))
  }
}

private func reply(say: String = "Docs is waiting for you.", lang: String = "en", glauka: Bool = true) -> GlaukaPlanReply {
  var p: [String: Any] = ["id": "pl_demo0001", "source": "model", "reply": say, "deliveries": [], "actions": [],
                          "expiresAt": 0]
  if glauka {
    p["glauka"] = ["v": 1, "conversationId": "c_00000000abcd", "intent": "done", "lang": lang, "say": say,
                   "points": [], "suggestions": [], "refs": [], "journal": "ok"]
  }
  return try! GlaukaPlanReply.decode(["ok": true, "plan": p])
}

@Suite struct GlaukaAutopilotMicTests {
  // MARK: dwa kliknięcia

  @Test func dwaKliknieciaKlikZaczynaDrugiWysyla() {
    var c = GlaukaConversation()
    let open = c.tapOwl(now: 1_000, listen: true)
    #expect(c.phase == .recording, "jeden klik = mikrofon od razu")
    #expect(open.contains(.startRecording) && open.contains(.focusText), "mikrofon i kursor w polu naraz")
    #expect(c.tapOwl(now: 2_000, listen: true) == [.stopRecording] && c.phase == .transcribing, "drugi klik kończy")
    // Drugi (trzeci) klik w czasie rozpoznawania: nic, rozmowa trwa.
    #expect(c.tapOwl(now: 2_100, listen: true).isEmpty && c.phase == .transcribing && c.isOpen)
    #expect(c.voiceText("What changed in Docs?", now: 2_500) == [.plan(message: "What changed in Docs?", aboutId: nil)])
    #expect(c.tapOwl(now: 2_600, listen: true).isEmpty && c.phase == .thinking, "klik w trakcie myślenia nic nie psuje")
    // Bez ustawienia „Click starts listening”: klik otwiera wybór (ołówek | fala), drugi zamyka — jak dotąd.
    var off = GlaukaConversation()
    #expect(off.tapOwl(listen: false).isEmpty && off.phase == .choose)
    #expect(off.tapOwl(listen: false).isEmpty && !off.isOpen)
  }

  @Test func enterKonczyNagranieIWysyla() {
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    #expect(c.submit() == [.stopRecording] && c.phase == .transcribing, "Enter na pustym polu = drugi klik")
    #expect(c.voiceText("Open Docs please") == [.plan(message: "Open Docs please", aboutId: nil)])
  }

  // MARK: cisza nie kończy, limit, „I can't hear you”

  @Test func ciszaNieKonczyLimitZostaje() {
    let loud = AutoEndpoint.level(dbfs: -25), quiet = AutoEndpoint.level(dbfs: -49)
    var e = AutoEndpoint(mode: .click)
    var heard = false
    for ms in stride(from: 0, through: 1_200, by: 50) where e.sample(level: loud, ms: ms) == .heard { heard = true }
    #expect(heard)
    for ms in stride(from: 1_250, to: AutoEndpoint.maxMs, by: 250) {
      #expect(e.sample(level: quiet, ms: ms) == .keep, "pauza \(ms) ms nie kończy")
    }
    #expect(e.sample(level: quiet, ms: AutoEndpoint.maxMs) == .stop, "nagranie ucięte limitem 29 s")
    // Ucięte limitem: rozmowa idzie dalej jak po drugim kliknięciu.
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    #expect(c.silenceStop() == [.stopRecording] && c.phase == .transcribing)
  }

  @Test func nieSlyszeCieZNazwaMikrofonu() {
    var e = AutoEndpoint(mode: .click)
    let quiet = AutoEndpoint.level(dbfs: -49)
    _ = e.sample(level: quiet, ms: 2_999)
    let early = e.checkHearing(ms: 2_999), at3 = e.checkHearing(ms: 3_000), again = e.checkHearing(ms: 3_500)
    #expect(!early)
    #expect(at3, "3 s bez mowy")
    #expect(!again, "raz na nagranie")
    let keep = e.sample(level: quiet, ms: 3_500)
    #expect(keep == .keep, "nagranie trwa")
    var f = AutoEndpoint(mode: .follow)
    let fh = f.checkHearing(ms: 4_000)
    #expect(!fh, "FOLLOW kończy się sam, bez zdania")
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    c.notHearing(device: "Desk Mic USB")
    #expect(c.hearWarning == "I can't hear you · Desk Mic USB" && c.phase == .recording)
    #expect(GlaukaConversation.cantHear(device: nil) == "I can't hear you · check the mic")
    #expect(c.tapOwl(listen: true) == [.stopRecording] && c.hearWarning == nil)
  }

  // MARK: pisanie kasuje nagranie

  @Test func pierwszyZnakKasujeNagranieIZostajeWPolu() {
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    #expect(c.typedWhileRecording("H") == [.cancelRecording, .focusText])
    #expect(c.phase == .typing && c.draft == "H", "znak nie ginie")
    #expect(c.typedWhileRecording("Hi").isEmpty && c.draft == "Hi", "dalsze znaki = zwykłe pisanie")
    c.draft = "How is Docs?"
    #expect(c.submit() == [.releaseText, .plan(message: "How is Docs?", aboutId: nil)])
    // Odpowiedź na pytanie pisane: bez głosu.
    #expect(c.planned(reply(), name: { _ in nil }).isEmpty && c.reply == "Docs is waiting for you.")
  }

  @Test func glosTylkoGdyPytaniePadloGlosem() {
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    _ = c.tapOwl(listen: true)
    _ = c.voiceText("How is Docs?")
    #expect(c.planned(reply(), name: { _ in nil }) == [.speak(text: "Docs is waiting for you.", lang: "en")])
    // Stara usługa bez pola `glauka`: to samo — głos po pytaniu głosem, cisza po pisanym.
    var o = GlaukaConversation()
    _ = o.tapOwl(listen: true)
    _ = o.typedWhileRecording("x")
    o.draft = "How is Docs?"
    _ = o.submit()
    #expect(o.planned(reply(glauka: false), name: { _ in nil }).isEmpty && o.shown?.legacy == true)
  }

  // MARK: klik poza, Esc

  @Test func klikPozaNieZamykaWTrakcieNagraniaRozpoznawaniaIMyslenia() {
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    #expect(c.outsideClick(inWidget: false).isEmpty && c.phase == .recording)
    _ = c.tapOwl(listen: true)
    #expect(c.outsideClick(inWidget: false).isEmpty && c.phase == .transcribing)
    _ = c.voiceText("Status?")
    #expect(c.outsideClick(inWidget: false).isEmpty && c.phase == .thinking)
    _ = c.planned(reply(), name: { _ in nil })
    #expect(c.outsideClick(inWidget: false) == [.stopSpeaking] && !c.isOpen, "po odpowiedzi klik poza zamyka jak dotąd")
  }

  @Test func escWKazdejFazie() {
    var r = GlaukaConversation()
    _ = r.tapOwl(listen: true)
    #expect(r.close() == [.cancelRecording, .releaseText] && !r.isOpen, "nagranie: Esc oddaje klawiaturę (F2-APP)")
    var t = GlaukaConversation()
    _ = t.tapOwl(listen: true)
    _ = t.tapOwl(listen: true)
    #expect(t.close().isEmpty && !t.isOpen, "rozpoznawanie")
    var k = GlaukaConversation()
    _ = k.tapOwl(listen: true)
    _ = k.tapOwl(listen: true)
    _ = k.voiceText("Status?")
    #expect(k.close() == [.stopSpeaking, .cancelPlan] && !k.isOpen && k.pending == nil, "myślenie: Esc przerywa pytanie")
    var w = GlaukaConversation()
    _ = w.tapOwl(listen: true)
    _ = w.typedWhileRecording("a")
    #expect(w.close() == [.releaseText] && !w.isOpen && w.draft.isEmpty, "pisanie")
  }

  @Test func mikrofonZajetyIBrakZgody() {
    // Aplikacja: mikrofon nagrywa coś innego albo brak zgody → jedno zdanie, kapsuła zostaje otwarta.
    var c = GlaukaConversation()
    _ = c.tapOwl(listen: true)
    c.voiceFailed("The microphone is busy — finish the other recording first.")
    #expect(c.isOpen && c.phase == .choose && c.note == "The microphone is busy — finish the other recording first.")
    var d = GlaukaConversation()
    _ = d.tapOwl(listen: true)
    d.notHearing(device: "Desk Mic USB")
    d.voiceFailed("Allow the microphone in System Settings.")
    #expect(d.isOpen && d.hearWarning == nil && d.note == "Allow the microphone in System Settings.")
  }

  // MARK: PL / EN

  @Test func przelacznikPlEn() {
    var c = GlaukaConversation(inputLang: "pl-PL")
    #expect(c.inputLang == "pl" && c.inputLangLabel == "PL", "domyślnie język z ustawień")
    c.toggleLang()
    #expect(c.inputLang == "en" && c.inputLangLabel == "EN")
    c.toggleLang()
    #expect(c.inputLang == "pl")
    c.setInputLang("de")
    #expect(c.inputLang == "en", "nieznany język = EN")
    #expect(GlaukaConversation().inputLang == "en")
    // Przełącznik w trakcie nagrania nie przerywa nagrania.
    var r = GlaukaConversation(inputLang: "en")
    _ = r.tapOwl(listen: true)
    r.toggleLang()
    #expect(r.phase == .recording && r.inputLang == "pl")
  }

  // MARK: persona Glauki w każdym ciele planu

  @Test func personaWKazdymCielePlanu() throws {
    // 1) mikrofon wiersza dyktowania (`CommanderClient.plan`, dawniej bez persony → prompt planera).
    let p = PlanPoster()
    let c = CommanderClient(poster: p)
    c.plan("Which agents are done?") { _ in }
    c.plan("Status of Docs?", conversationId: "c_00000000abcd", surface: "widget") { _ in }
    c.plan("Bad thread", conversationId: "c_XYZ", surface: "desk") { _ in }
    #expect(p.bodies.count == 3)
    for b in p.bodies {
      #expect(b.path == "/api/commander/plan")
      #expect(b.body["persona"] as? String == "glauka", "bez persony usługa odpowiada promptem planera")
      #expect(b.body["mode"] as? String == "model")
    }
    #expect(p.bodies[1].body["conversationId"] as? String == "c_00000000abcd")
    #expect(p.bodies[1].body["surface"] as? String == "widget")
    #expect(p.bodies[2].body["conversationId"] == nil && p.bodies[2].body["surface"] == nil, "zły kształt nie wychodzi")
    #expect(CommanderClient.planBody("x")["persona"] as? String == "glauka")
    // 2) rozmowa przy sowie (`SuperagentCommands.glaukaPlan`).
    let g = try #require(JSONSerialization.jsonObject(with: SuperagentCommands.glaukaPlan(
      message: "Hi", aboutId: nil, conversationId: "c_00000000abcd", surface: "widget")) as? [String: Any])
    #expect(g["persona"] as? String == "glauka" && g["conversationId"] as? String == "c_00000000abcd")
  }

  // MARK: ustawienia

  @Test func ustawieniaPostaciKlikuISkrotu() {
    let d = WidgetSettings()
    #expect(!d.glaukaCharacter && !d.keepListening && d.lookHotkey == .optionV)   // Glauka = dodatek, domyślnie wyłączony
    let plain = String(decoding: d.encoded(), as: UTF8.self)
    #expect(!plain.contains("glaukaCharacter") && !plain.contains("lookHotkey"), "domyślne nie są zapisywane")
    // Plik starszej wersji bez pola = wyłączona; włączenie zapisuje `true` i przeżywa odczyt.
    var on = d
    on.glaukaCharacter = true
    #expect(String(decoding: on.encoded(), as: UTF8.self).contains("\"glaukaCharacter\" : true"))
    #expect(WidgetSettings.decode(on.encoded()).glaukaCharacter)
    var s = d
    s.glaukaCharacter = false
    s.keepListening = true
    s.lookHotkey = .controlOptionG
    let back = WidgetSettings.decode(s.encoded())
    #expect(!back.glaukaCharacter && back.keepListening && back.lookHotkey == .controlOptionG)
    s.lookHotkey = nil
    #expect(WidgetSettings.decode(s.encoded()).lookHotkey == nil, "Off")
    #expect(WidgetSettings.decode(Data(#"{"lookHotkey":"cmd+q"}"#.utf8)).lookHotkey == .optionV, "nieznany = domyślny")
    // Stary plik z PR #24 (nasłuch zapisany tylko jako false): brak pola = wyłączony.
    #expect(!WidgetSettings.decode(Data(#"{"version":4}"#.utf8)).keepListening)
  }

  @Test func skrotLookIZnakUkladu() {
    let v = GlaukaHotkey.optionV
    #expect(v.display == "⌥V" && v.storage == "opt+v" && v.carbonModifiers == 0x800 && v.keyCode == 0x09)
    #expect(GlaukaHotkey.parse("ctrl+opt+v") == .controlOptionV)
    #expect(GlaukaHotkey.choices.map(\.display) == ["⌥V", "⌃⌥V", "⌃⌥G", "⇧⌘L"])
    // „Polski Pro”: ⌥V wpisuje „ — Glauka mówi raz, że go zabiera.
    #expect(v.takesCharacterSentence(typed: "„") == "⌥V types „ on this keyboard. Glauka takes it now. Change in Settings.")
    #expect(v.takesCharacterSentence(typed: nil) == nil && v.takesCharacterSentence(typed: "\u{1}") == nil)
    #expect(GlaukaHotkey.commandShiftL.takesCharacterSentence(typed: "l") == nil, "⌘ nie wpisuje tekstu")
    #expect(GlaukaHotkeyStatus.failed(code: -9878).sentence == "This shortcut is taken by another app. Pick another one.")
  }
}
