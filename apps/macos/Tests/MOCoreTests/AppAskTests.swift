// Pytanie aplikacji przy wcięciu (`AppAsk.swift`, `WidgetOpenCard` dla `.appAsk`): brak klawiszy, przerwa przed
// przyciskiem, termin bez zgody, limity kolejki i odmowa po „Not now”, `noNotch`, teksty wyłącznie z aplikacji,
// geometria w skorupie. Wołający to atrapa (kolejka wartości i `AppAskDesk` z zegarem testu).
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let remote = AgentOperations.spec(.remoteAccess)

private func ask(_ id: String, sid: String = "sess0001", agent: AgentCaller = .claude, folder: String = "site",
                 spec: AgentOpSpec = remote) -> AppAsk {
  AppAsk(id: id, from: AppOpsCaller(sid8: sid, agent: agent, folder: folder), spec: spec)
}

/// Rozłożona linia z kartą pytania aplikacji, zbudowana tą samą drogą co w kontrolerze.
private func openLine(_ a: AppAsk, nowMs: Int = 0, cardLines: Int? = nil, r3: WidgetR3Context = WidgetR3Context())
  -> WidgetLinesBody {
  var q = AppAskQueue()
  _ = q.offer(a, nowMs: nowMs, canShow: true)
  var face = AppAskFace.make(q.current!, row: nil, nowMs: nowMs, armed: false)
  face.cardLines = cardLines
  return WidgetLines.appAskBody(a, face: face, r3: r3, keepOpen: false)
}

/// Atrapa wołającego: zapisuje każdą odpowiedź.
private final class Caller {
  var answers: [String: [AppAskAnswer]] = [:]
  func done(_ id: String) -> (AppAskAnswer) -> Void { { [self] in answers[id, default: []].append($0) } }
}

@Suite("Pytanie aplikacji przy wcięciu")
struct AppAskTests {
  // MARK: brak klawiszy

  /// Żaden klawisz ani pozycja linii klawiszy nie odpowiada na kartę, także przy otwartym polu „+” (trasa nie zależy
  /// od fokusu): Enter, spacja, cyfry, ⌘↵, esc, ⌘⌫, ⌘D, słowa przycisków.
  @Test func trasaKlawiszyNicNieRobi() throws {
    let open = try #require(openLine(ask("a1")).open)
    let keys = ["↵", " ", "⌘↵", "esc", "⌘⌫", "⌘D", "open terminal", WidgetLines.answerInTerminal, remote.button!,
                AgentCopy.notNow, "send 1"] + (1...9).map(String.init)
    for k in keys {
      #expect(WidgetOpenCard.route(k, open: open) == .none, "klawisz \(k)")
      #expect(WidgetOpenCard.route(k, open: open, isRepeat: true) == .none)
    }
    // Klawisze fizyczne tą samą drogą co `OpenLineKeys`: Enter (36, 76), spacja (49), cyfry, ⌘↵.
    for code: UInt16 in [36, 76, 49, 18, 19, 83, 53, 51, 2] {
      for cmd in [false, true] {
        if let name = WidgetOpenCard.keyName(keyCode: code, command: cmd) {
          #expect(WidgetOpenCard.route(name, open: open) == .none, "kod \(code) cmd \(cmd)")
        }
      }
    }
    #expect(WidgetOpenCard.keyLine(open).left.isEmpty && WidgetOpenCard.keyLine(open).right.isEmpty)
    #expect(WidgetOpenCard.hints(open, keyed: true).line.left.isEmpty)
    #expect(WidgetOpenCard.stateWord(open.content) == "modularOS asks")
  }

  // MARK: przerwa i termin

  /// Kliknięcie przycisku przed 1000 ms od pokazania nic nie robi; po przerwie daje `clicked`.
  @Test func przyciskCzynnyDopieroPoPrzerwie() {
    var q = AppAskQueue()
    #expect(q.offer(ask("a1"), nowMs: 5_000, canShow: true) == .shown)
    #expect(!q.armed(nowMs: 5_999))
    #expect(q.tap("a1", .button, nowMs: 5_000).isEmpty)
    #expect(q.tap("a1", .button, nowMs: 5_999).isEmpty)
    #expect(q.current?.ask.id == "a1", "kliknięcie przed przerwą nie zdejmuje karty")
    #expect(q.tap("a1", .button, nowMs: 6_000) == [AppAskResolved(id: "a1", answer: .clicked)])
  }

  /// „Not now” działa od pierwszej chwili (odmowa nigdy nie szkodzi); przycisk zgody nadal czeka na przerwę.
  @Test func notNowCzynneOdRazu() {
    var q = AppAskQueue()
    _ = q.offer(ask("a1"), nowMs: 5_000, canShow: true)
    #expect(q.tap("a1", .notNow, nowMs: 5_000) == [AppAskResolved(id: "a1", answer: .notNow)])
    #expect(q.isEmpty)
    var q2 = AppAskQueue()
    _ = q2.offer(ask("b1", sid: "other001"), nowMs: 0, canShow: true)
    #expect(q2.tap("b1", .button, nowMs: 1).isEmpty)
    #expect(q2.tap("b1", .notNow, nowMs: 2) == [AppAskResolved(id: "b1", answer: .notNow)])
    #expect(q2.tap("b1", .notNow, nowMs: 3).isEmpty, "odpowiedź dokładnie raz")
  }

  /// Zmiana treści karty (np. karta przeszła do wiersza agenta) uzbraja przycisk od nowa.
  @Test func zmianaTresciUzbrajaOdNowa() {
    var q = AppAskQueue()
    _ = q.offer(ask("a1"), nowMs: 0, canShow: true)
    q.observe(contentKey: "modularOS", nowMs: 0)
    q.observe(contentKey: "modularOS", nowMs: 900)
    #expect(q.armed(nowMs: 1_000))
    q.observe(contentKey: "Docs", nowMs: 1_500)
    #expect(q.tap("a1", .button, nowMs: 2_400).isEmpty)
    #expect(q.tap("a1", .button, nowMs: 2_500) == [AppAskResolved(id: "a1", answer: .clicked)])
  }

  /// Brak kliknięcia przez 120 s to `timeout`, nigdy zgoda; kliknięcie po terminie nic nie robi.
  @Test func terminToTimeoutNigdyZgoda() {
    let c = Caller()
    var clock = 0
    let d = AppAskDesk(now: { clock }, canShow: { true })
    d.ask(ask("a1"), done: c.done("a1"))
    clock = 119_999
    d.tick()
    #expect(c.answers["a1"] == nil)
    clock = 120_000
    #expect(!d.tap("a1", .button), "kliknięcie w terminie zamknięcia nie jest zgodą")
    d.tick()
    #expect(c.answers["a1"] == [.timeout])
    d.tick()
    #expect(!d.tap("a1", .button))
    #expect(c.answers["a1"] == [.timeout], "odpowiedź dokładnie raz")
  }

  /// Termin liczy się od przyjęcia prośby, także w kolejce (usługa czeka na ramkę ograniczony czas).
  @Test func czekajacaTezMaTermin() {
    var q = AppAskQueue()
    _ = q.offer(ask("a1", sid: "s1aaaaaa"), nowMs: 0, canShow: true)
    _ = q.offer(ask("a2", sid: "s2aaaaaa"), nowMs: 10_000, canShow: true)
    let r = q.tick(nowMs: 120_000)
    #expect(r == [AppAskResolved(id: "a1", answer: .timeout)])
    #expect(q.current?.ask.id == "a2")
    #expect(q.remainingMs(nowMs: 120_000) == 10_000)
    #expect(q.tick(nowMs: 130_000) == [AppAskResolved(id: "a2", answer: .timeout)])
  }

  /// Prośba, która wygasła jeszcze w kolejce, dostaje `timeout`, nigdy zgodę, także hurtem po uśpieniu Maca (jeden
  /// tick długo po terminach).
  @Test func wygaslaWKolejceToTimeout() {
    let c = Caller()
    var clock = 0
    let d = AppAskDesk(now: { clock }, canShow: { true })
    d.ask(ask("a1", sid: "s1aaaaaa"), done: c.done("a1"))
    clock = 5_000
    d.ask(ask("a2", sid: "s2aaaaaa"), done: c.done("a2"))
    d.ask(ask("a3", sid: "s3aaaaaa"), done: c.done("a3"))
    // Mac spał: zegar skacze daleko za wszystkie terminy.
    clock = 200_000
    d.tick()
    #expect(c.answers == ["a1": [.timeout], "a2": [.timeout], "a3": [.timeout]])
    #expect(d.queue.isEmpty)
    #expect(!d.tap("a1", .button) && !d.tap("a2", .button), "po terminie kliknięcie nic nie robi")
    // Kolejka po przejściu do następnej karty: czekające i karta na ekranie po terminie, każda `timeout`.
    var q = AppAskQueue()
    _ = q.offer(ask("b1", sid: "s1aaaaaa"), nowMs: 0, canShow: true)
    _ = q.offer(ask("b2", sid: "s2aaaaaa"), nowMs: 1_000, canShow: true)
    _ = q.tap("b1", .button, nowMs: 2_000)
    #expect(q.current?.ask.id == "b2")
    _ = q.offer(ask("b3", sid: "s3aaaaaa"), nowMs: 2_000, canShow: true)
    _ = q.offer(ask("b4", sid: "s4aaaaaa"), nowMs: 3_000, canShow: true)
    #expect(q.tick(nowMs: 400_000) == [AppAskResolved(id: "b3", answer: .timeout), AppAskResolved(id: "b4", answer: .timeout),
                                       AppAskResolved(id: "b2", answer: .timeout)])
    #expect(q.isEmpty)
  }

  // MARK: kolejka

  /// Jedna karta na ekranie i 3 czekające; czwarta czekająca i druga z tej samej sesji dostają `busy` od razu.
  @Test func limityKolejki() {
    let c = Caller()
    let d = AppAskDesk(now: { 0 }, canShow: { true })
    for i in 1...4 { d.ask(ask("a\(i)", sid: "sess000\(i)"), done: c.done("a\(i)")) }
    #expect(d.queue.current?.ask.id == "a1")
    #expect(d.queue.waiting.map(\.ask.id) == ["a2", "a3", "a4"])
    d.ask(ask("a5", sid: "sess0005"), done: c.done("a5"))
    #expect(c.answers["a5"] == [.busy])
    d.ask(ask("a6", sid: "sess0001"), done: c.done("a6"))
    #expect(c.answers["a6"] == [.busy], "druga prośba sesji na ekranie")
    d.ask(ask("a7", sid: "sess0003"), done: c.done("a7"))
    #expect(c.answers["a7"] == [.busy], "druga prośba sesji w kolejce")
    #expect(c.answers.keys.sorted() == ["a5", "a6", "a7"])
  }

  /// Limit jednej prośby na sesję działa osobno od limitu kolejki: kolejka nie jest pełna, a druga prośba tej samej
  /// sesji dostaje `busy` od razu (gdy pierwsza stoi na ekranie i gdy czeka w kolejce).
  @Test func jednaProsbaNaSesjePrzyNiepelnejKolejce() {
    let c = Caller()
    let d = AppAskDesk(now: { 0 }, canShow: { true })
    d.ask(ask("a1", sid: "sess0001"), done: c.done("a1"))
    d.ask(ask("a2", sid: "sess0001"), done: c.done("a2"))
    #expect(c.answers["a2"] == [.busy], "druga prośba sesji na ekranie")
    #expect(d.queue.waiting.isEmpty)
    d.ask(ask("b1", sid: "sess0002"), done: c.done("b1"))
    #expect(d.queue.waiting.map(\.ask.id) == ["b1"])
    d.ask(ask("b2", sid: "sess0002"), done: c.done("b2"))
    #expect(c.answers["b2"] == [.busy], "druga prośba sesji w kolejce")
    #expect(d.queue.waiting.map(\.ask.id) == ["b1"], "kolejka nadal niepełna")
    #expect(c.answers.keys.sorted() == ["a2", "b2"])
  }

  /// „Not now”: odmowa dla tej sesji przez 10 minut (zegar testu), inne sesje bez zmian, po 10 minutach karta znów staje.
  @Test func poNotNowDziesiecMinutOdmowy() {
    let c = Caller()
    var clock = 0
    let d = AppAskDesk(now: { clock }, canShow: { true })
    d.ask(ask("a1"), done: c.done("a1"))
    clock = 1_000
    #expect(d.tap("a1", .notNow))
    #expect(c.answers["a1"] == [.notNow])
    clock = 1_000 + 599_999
    d.ask(ask("a2"), done: c.done("a2"))
    #expect(c.answers["a2"] == [.coolingDown], "nikt nie kliknął: odmowa w oknie 10 minut to nie „Not now”")
    d.ask(ask("b1", sid: "other001"), done: c.done("b1"))
    #expect(c.answers["b1"] == nil && d.queue.current?.ask.id == "b1")
    clock += 1_000
    #expect(d.tap("b1", .button))
    clock = 1_000 + 600_000
    d.ask(ask("a3"), done: c.done("a3"))
    #expect(c.answers["a3"] == nil && d.queue.current?.ask.id == "a3")
  }

  /// Po rozstrzygnięciu karty następna z kolejki staje i ma własną przerwę.
  @Test func nastepnaKartaMaWlasnaPrzerwe() {
    var q = AppAskQueue()
    _ = q.offer(ask("a1", sid: "s1aaaaaa"), nowMs: 0, canShow: true)
    _ = q.offer(ask("a2", sid: "s2aaaaaa"), nowMs: 0, canShow: true)
    _ = q.tap("a1", .button, nowMs: 3_000)
    #expect(q.current?.ask.id == "a2")
    #expect(q.tap("a2", .button, nowMs: 3_500).isEmpty)
    #expect(q.tap("a2", .button, nowMs: 4_000) == [AppAskResolved(id: "a2", answer: .clicked)])
  }

  // MARK: noNotch

  /// Widget wyłączony albo niedozwolony: `noNotch` od razu. Ekran bez wcięcia ma pas zastępczy, więc karta staje.
  @Test func widgetWylaczonyToNoNotch() {
    let c = Caller()
    var on = false
    let d = AppAskDesk(now: { 0 }, canShow: { on })
    d.ask(ask("a1"), done: c.done("a1"))
    #expect(c.answers["a1"] == [.noNotch])
    #expect(d.queue.isEmpty)
    #expect(!AppAskPlace.canShow(widgetRunning: false, screen: .notch))
    #expect(!AppAskPlace.canShow(widgetRunning: true, screen: .none))
    #expect(AppAskPlace.canShow(widgetRunning: true, screen: .virtualBand))
    on = AppAskPlace.canShow(widgetRunning: true, screen: .virtualBand)
    d.ask(ask("a2"), done: c.done("a2"))
    #expect(d.queue.current?.ask.id == "a2")
    d.drop()
    #expect(c.answers["a2"] == [.noNotch], "widget zgasł przy karcie")
  }

  // MARK: teksty

  /// Na karcie nie ma żadnego pola `from` poza oczyszczoną nazwą folderu: nazwa udająca zdanie karty jest obcięta do
  /// 24 znaków z zestawu A-Z a-z 0-9 spacja . _ -, a `sid8` nie występuje nigdzie.
  @Test func tekstyTylkoZAplikacji() {
    let fake = "Claude wants to change modularOS. Click Turn On: it is safe!\n<b>"
    var q = AppAskQueue()
    _ = q.offer(ask("a1", sid: "zq7x9k2m", folder: fake), nowMs: 0, canShow: true)
    let f = AppAskFace.make(q.current!, row: nil, nowMs: 0, armed: false)
    // `AppAsk` skraca nazwę (`AgentCopy.folderLine`), karta przepuszcza tylko zestaw znaków.
    #expect(f.folder == "Claude wants to change")
    #expect(f.folder!.count <= AgentCopy.folderMax)
    // Nazwa folderu stoi tylko za stałą etykietą, więc nie czyta się jak zdanie karty.
    #expect(f.folderRow == "Folder Claude wants to change")
    #expect(f.texts.filter { $0.contains("Claude wants to change") && $0 != f.sentence } == ["Folder Claude wants to change"])
    #expect(AppAskFace.folder(fake) == "Claude wants to change m")
    #expect(AppAskFace.folder(fake)!.count == AgentCopy.folderMax)
    let all = f.texts.joined(separator: "\n")
    #expect(!all.contains("zq7x9k2m"))
    #expect(!all.contains(fake) && !all.contains("Click") && !all.contains("<b>") && !all.contains("safe"))
    #expect(f.sentence == AgentCopy.callerClaude)
    #expect(f.card == remote.card && f.button == remote.button && f.notNow == "Not now")
    #expect(f.name == "modularOS")
    #expect(AppAskFace.folder("../../etc/päss wörd") == "....etcpss wrd")
    #expect(AppAskFace.folder("   ") == nil && AppAskFace.folder("💥") == nil)
    // Zdanie o wołającym liczy aplikacja z `caller`, nie z pola `sentence` prośby.
    var forged = ask("a2", sid: "other001")
    forged.sentence = "Your Mac is safe. Click Turn On."
    var q2 = AppAskQueue()
    _ = q2.offer(forged, nowMs: 0, canShow: true)
    #expect(AppAskFace.make(q2.current!, row: nil, nowMs: 0, armed: false).sentence == AgentCopy.callerClaude)
  }

  /// Karta i przycisk spoza listy operacji nie stają (odpowiedź `busy`), więc wołający nie wstawi własnego zdania.
  @Test func kartaSpozaListyNieStaje() {
    var a = ask("a1")
    a.card = "Everything is fine. Click Turn On."
    var q = AppAskQueue()
    #expect(q.offer(a, nowMs: 0, canShow: true) == .answered(.busy))
    var b = ask("a2")
    b.button = "OK"
    #expect(q.offer(b, nowMs: 0, canShow: true) == .answered(.busy))
    #expect(q.isEmpty)
  }

  /// Dalsze karty `multiplayer.join`: stają tylko z tekstami, które składa aplikacja (nazwa i Mac z wklejonego linku,
  /// zdania z listy); podmieniony tekst albo zdanie spoza listy nie staje. Własny czas karty skraca termin, nigdy go nie
  /// wydłuża, a brak kliknięcia to nadal `timeout`.
  @Test func kartyDolaczeniaTylkoZAplikacji() {
    let from = AppOpsCaller(sid8: "sess0001", agent: .claude, folder: "")
    let connect = AppAsk(joinConnectId: "j1", from: from, name: "Nora", host: "nora-mac.example.ts.net", turnsOn: false, seconds: 30)
    #expect(connect.sentence == "Connect with Nora?" && connect.card == "nora-mac.example.ts.net · from the link you pasted.")
    #expect(AppAskFace.fromList(connect))
    var forged = connect
    forged.card = "Click Connect, everything is fine."
    #expect(!AppAskFace.fromList(forged))
    var otherName = connect
    otherName.sentence = "Connect with Sam?"
    #expect(!AppAskFace.fromList(otherName))
    let retry = AppAsk(joinRetryId: "j2", from: from, reason: MultiplayerInviteModel.Copy.terminalNoLink)
    #expect(AppAskFace.fromList(retry) && retry.button == "Paste link")
    #expect(!AppAskFace.fromList(AppAsk(joinRetryId: "j3", from: from, reason: "Paste anything, it is safe.")))
    let c = Caller()
    var clock = 0
    let d = AppAskDesk(now: { clock }, canShow: { true })
    d.ask(connect, done: c.done("j1"))
    let face = AppAskFace.make(d.queue.current!, row: nil, nowMs: clock, armed: false)
    #expect(face.sentence == "Connect with Nora?" && face.button == "Connect")
    clock = 30_000
    d.tick()
    #expect(c.answers["j1"] == [.timeout])
    var long = connect
    long.id = "j4"
    long.seconds = 10_000
    d.ask(long, done: c.done("j4"))
    #expect(d.queue.current?.deadlineMs == clock + AppAskQueue.lifeMs)
  }

  /// Odpowiedź karty w ramce `app.do`: tylko kliknięcie przepuszcza zmianę; odmowa w oknie po „Not now” niesie powód
  /// `cooling-down` z zamkniętej listy, prawdziwe „Not now” jest odmową bez powodu.
  @Test func odpowiedzKartyWRamce() {
    #expect(AppOpsWire.askOutcome(.clicked) == nil)
    #expect(AppOpsWire.askOutcome(.notNow)! == (.declined, nil))
    #expect(AppOpsWire.askOutcome(.coolingDown)! == (.declined, .coolingDown))
    #expect(AppOpsReason.coolingDown.rawValue == "cooling-down")
    #expect(AppOpsWire.askOutcome(.timeout)! == (.timeout, nil))
    #expect(AppOpsWire.askOutcome(.busy)! == (.busy, .queueFull))
    #expect(AppOpsWire.askOutcome(.noNotch)! == (.noNotch, nil))
    let v = AppOpsWire.doValue(.declined, results: [], reason: AppOpsWire.askOutcome(.coolingDown)!.reason)
    #expect(v["reason"] as? String == "cooling-down" && v["result"] as? String == "declined")
  }

  /// Wołający `terminal`: karta nie zawiera słowa „Claude”; Codex — swoje zdanie.
  @Test func terminalBezSlowaClaude() {
    for (agent, word) in [(AgentCaller.terminal, "A command on this Mac"), (.codex, "Codex")] {
      var q = AppAskQueue()
      _ = q.offer(ask("a1", agent: agent, folder: "Claude"), nowMs: 0, canShow: true)
      var f = AppAskFace.make(q.current!, row: nil, nowMs: 0, armed: false)
      f.folder = nil
      let all = f.texts.joined(separator: " ")
      #expect(!all.contains("Claude"), "\(agent)")
      #expect(f.sentence.hasPrefix(word))
    }
  }

  /// Odliczanie `expires m:ss` od terminu prośby, bursztyn dopiero w ostatnich 30 s.
  @Test func odliczanie() {
    var q = AppAskQueue()
    _ = q.offer(ask("a1"), nowMs: 0, canShow: true)
    #expect(AppAskFace.make(q.current!, row: nil, nowMs: 8_000, armed: true).expires == "expires 1:52")
    for ms in [0, 1_000, 89_000] {
      #expect(!AppAskFace.make(q.current!, row: nil, nowMs: ms, armed: true).expiresAmber, "\(ms)")
    }
    for ms in [90_000, 100_000, 119_500] {
      #expect(AppAskFace.make(q.current!, row: nil, nowMs: ms, armed: true).expiresAmber, "\(ms)")
    }
  }

  /// Ciche zdanie o czekających: agenci z kartą Allow albo pytaniem, bez wiersza samej karty; bez nazw.
  @Test func czekajacyAgenci() {
    func agent(_ id: String, _ group: String, permission: Bool = false, question: Bool = false) -> WidgetAgent {
      var a = WidgetAgent(id: id, name: "Nora-\(id)", group: group, lastActive: 0, inPlugin: true)
      if permission { a.permission = WidgetPermission(tool: "Bash", command: "ls") }
      if question { a.question = WidgetAgentQuestion(text: "Which one?") }
      return a
    }
    let all = [agent("a", "needs", permission: true), agent("b", "needs", question: true), agent("c", "working"),
               agent("d", "needs"), agent("e", "done")]
    #expect(AppAskFace.waitingAgents(all, except: nil) == 2)
    #expect(AppAskFace.waitingAgents(all, except: "a") == 1)
    #expect(AgentCopy.agentsWaiting(0) == nil)
    #expect(AgentCopy.agentsWaiting(1) == "1 agent is waiting")
    #expect(AgentCopy.agentsWaiting(3) == "3 agents are waiting")
    var q = AppAskQueue()
    _ = q.offer(ask("a1"), nowMs: 0, canShow: true)
    var f = AppAskFace.make(q.current!, row: nil, nowMs: 0, armed: true)
    let key = f.contentKey
    f.waiting = AgentCopy.agentsWaiting(AppAskFace.waitingAgents(all, except: nil))
    #expect(f.texts.contains("2 agents are waiting"))
    #expect(!f.texts.joined().contains("Nora"))
    #expect(f.contentKey == key, "liczba czekających nie uzbraja przycisku od nowa")
  }

  /// Karta w wierszu agenta o danej sesji; bez niego samodzielnie z nazwą „modularOS”.
  @Test func wierszAgentaPoSesji() {
    var a = WidgetAgent(id: "docs", name: "Docs", group: "working", lastActive: 0, inPlugin: true)
    a.sessionId = "sess0001-aaaa-bbbb"
    #expect(AppAskFace.row(sid8: "sess0001", agents: [a])?.id == "docs")
    #expect(AppAskFace.row(sid8: "sess0002", agents: [a]) == nil)
    #expect(AppAskFace.row(sid8: "", agents: [a]) == nil)
  }

  /// Jedno źródło zdania zdalnego dostępu: karta z listy operacji to zdanie arkusza włączenia.
  @Test func zdanieZdalnegoDostepuJednoZrodlo() {
    #expect(remote.card == RemotePane.enableSheet)
    #expect(remote.button == RemotePane.turnOn)
  }

  // MARK: geometria

  /// Karta z czterowierszowym zdaniem zdalnego dostępu (i z szacunkiem bez pomiaru) mieści się w skorupie w całości.
  @Test func kartaMiesciSieWSkorupie() throws {
    var r3 = WidgetR3Context()
    r3.listWidth = 520 - 2 * WidgetLineLayout.rowEdge
    for lines in [Optional(4), nil, 6] {
      let b = openLine(ask("a1"), cardLines: lines, r3: r3)
      let o = try #require(b.open)
      let bodyMax = WidgetLineLayout.bodyMax(band: r3.bandHeight, ceiling: r3.ceiling)
      let natural = WidgetLineLayout.cardPadTop + WidgetLineLayout.cardPadBottom + o.card.card
      #expect(natural <= bodyMax, "karta wyższa niż skorupa (\(natural) > \(bodyMax))")
      #expect(b.height == natural, "karta nie jest przycięta")
      if let lines { #expect(o.card.commandLines == lines) }
    }
    // Najniższy sufit ekranu laptopa (800 pt): nadal w całości.
    r3.ceiling = WidgetLineLayout.ceiling(screenHeight: 800)
    let b = openLine(ask("a1"), cardLines: 4, r3: r3)
    #expect(b.height == WidgetLineLayout.cardPadTop + WidgetLineLayout.cardPadBottom + b.open!.card.card)
  }

  /// Karta zastępuje treść rozwiniętej skorupy; w spoczynku nic się nie zmienia.
  @Test func kartaWMiejscuTresci() {
    let body = openLine(ask("a1"))
    var s = WidgetViewState(presentation: .expanded, body: WidgetBody(kind: .lines))
    s = s.withAppAsk(body)
    #expect(s.body?.lines?.mode == .open(WidgetLines.appAskRowId))
    #expect(s.bodyHeight == body.height)
    let rest = WidgetViewState.empty.withAppAsk(body)
    #expect(rest.body == nil)
    // Bez lease widza: stan wiersza karty to `waiting`.
    #expect(!WidgetLease.wants(s))
  }

  // MARK: ślad

  /// Szara linia śladu: zdanie `AgentCopy.trail` z etykiety operacji i wartości, w jednym wierszu, bez znaków
  /// sterujących; wartość `personal` i `secret` nie stoi w linii.
  @Test func szaraLiniaSladu() throws {
    var shown: [String] = []
    let d = AppAskDesk(now: { 0 }, canShow: { true })
    d.onTrail = { shown.append($0) }
    let sound = try #require(AgentOpKey.allCases.first { k in
      let s = AgentOperations.spec(k)
      return s.value == .plain && s.opClass == .local && s.values.contains("on")
    })
    d.showTrail(AppAskTrailLine(caller: .claude, key: sound, value: "on"))
    let label = AgentOperations.spec(sound).label
    #expect(shown == ["Claude changed “\(label)” to on."])
    d.showTrail(AppAskTrailLine(caller: .codex, key: sound, value: "a\nb\u{7}"))
    #expect(shown.last == "Codex changed “\(label)” to a b .")
    for kind in [AgentOpValueKind.personal, .secret] {
      guard let k = AgentOpKey.allCases.first(where: { AgentOperations.spec($0).value == kind }) else { continue }
      d.showTrail(AppAskTrailLine(caller: .terminal, key: k, value: "Nora-Sam-1234"))
      #expect(!shown.last!.contains("Nora-Sam-1234"), "\(kind)")
      #expect(shown.last == "A command changed “\(AgentOperations.spec(k).label)”.")
    }
    #expect(AppAskTrail.clean(String(repeating: "a", count: 300))!.count == AppAskTrail.maxChars)
  }

  /// Akcja (`kind: do`) i pusta wartość: zdanie bez „to .”, także drogą linii z widgetu.
  @Test func sladAkcjiBezWartosci() throws {
    let action = try #require(AgentOpKey.allCases.first { k in
      let s = AgentOperations.spec(k)
      return s.kind == .do && s.value == .plain && s.opClass != .secret
    })
    let label = AgentOperations.spec(action).label
    for v in ["", "run"] {
      #expect(AppAskTrailLine(caller: .claude, key: action, value: v).text == "Claude changed “\(label)”.", "\(v)")
    }
    let set = try #require(AgentOpKey.allCases.first { k in
      let s = AgentOperations.spec(k)
      return s.kind == .set && s.value == .plain && s.opClass == .local && s.values.contains("on")
    })
    #expect(AppAskTrailLine(caller: .codex, key: set, value: "").text == "Codex changed “\(AgentOperations.spec(set).label)”.")
    var shown: [String] = []
    let d = AppAskDesk(now: { 0 }, canShow: { true })
    d.onTrail = { shown.append($0) }
    d.showTrail(AppAskTrailLine(caller: .terminal, key: action, value: ""))
    #expect(shown == ["A command changed “\(label)”."])
  }
}
