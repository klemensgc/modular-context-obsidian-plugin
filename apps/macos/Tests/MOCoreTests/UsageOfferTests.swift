// Propozycja dźwięku i banerów po okresie używania (`UsageOffer.swift`): progi (3 dni, 3 zdarzenia dziennie), cisza
// po „Not now” (7 dni, także po restarcie), brak karty przy obu włączonych i po „Turn on”, pierwszeństwo linii powrotu
// i innych kart (`wait`), zniknięcia bez odpowiedzi, karta aplikacji w kolejce pytań (teksty tylko z `AgentCopy`,
// drugi przycisk z tą samą przerwą, karta nie staje w kolejce za inną). Zegar i kalendarz testu, magazyn w pamięci.
import Foundation
import Testing
@testable import MOCore

private let day = 86_400.0
private let cal: Calendar = {
  var c = Calendar(identifier: .gregorian)
  c.timeZone = TimeZone(identifier: "UTC")!
  return c
}()
/// Południe dnia 0 (UTC).
private let t0 = 1_800_000_000.0 - 1_800_000_000.0.truncatingRemainder(dividingBy: day) + 12 * 3600

private func free(sound: Bool = false, banners: Bool = true) -> UsageOfferInputs {
  UsageOfferInputs(sound: sound, banners: banners, present: true, busy: false, returnLineUp: false)
}

/// Stan po pierwszym uruchomieniu w `t0` i `n` zdarzeniach dziś (`now`).
private func state(now: Double, count n: Int) -> UsageOfferState {
  var s = UsageOfferState()
  UsageOffer.launched(&s, now: t0)
  UsageOffer.counted(&s, finished: n, waiting: 0, now: now, calendar: cal)
  return s
}

@Suite("Propozycja dźwięku i banerów")
struct UsageOfferTests {
  // MARK: progi

  @Test func trzyDniOdPierwszegoUruchomienia() {
    let early = t0 + 3 * day - 60
    #expect(UsageOffer.decide(state(now: early, count: 5), now: early, calendar: cal, free()) == .none)
    let ok = t0 + 3 * day
    #expect(UsageOffer.decide(state(now: ok, count: 5), now: ok, calendar: cal, free()) == .offer(count: 5))
  }

  @Test func trzyZdarzeniaDzisiaj() {
    let now = t0 + 4 * day
    var s = state(now: now, count: 2)
    #expect(UsageOffer.decide(s, now: now, calendar: cal, free()) == .none)
    UsageOffer.counted(&s, finished: 0, waiting: 1, now: now + 60, calendar: cal)
    #expect(UsageOffer.decide(s, now: now + 60, calendar: cal, free()) == .offer(count: 3), "czekające też się liczą")
  }

  /// Wczorajsze zdarzenia nie liczą się dziś: nowy dzień zaczyna od zera.
  @Test func nowyDzienOdZera() {
    let yesterday = t0 + 4 * day
    var s = state(now: yesterday, count: 9)
    let today = yesterday + day
    #expect(UsageOffer.decide(s, now: today, calendar: cal, free()) == .none)
    UsageOffer.counted(&s, finished: 1, waiting: 0, now: today, calendar: cal)
    #expect(s.count == 1)
    #expect(UsageOffer.decide(s, now: today, calendar: cal, free()) == .none)
  }

  @Test func bezPierwszegoUruchomieniaNic() {
    var s = UsageOfferState()
    s.day = UsageOffer.day(t0, calendar: cal)
    s.count = 10
    #expect(UsageOffer.decide(s, now: t0, calendar: cal, free()) == .none)
  }

  /// Data pierwszego uruchomienia zapisana raz; kolejne starty jej nie przesuwają.
  @Test func pierwszeUruchomienieRaz() {
    var s = UsageOfferState()
    UsageOffer.launched(&s, now: t0)
    UsageOffer.launched(&s, now: t0 + 10 * day)
    #expect(s.firstLaunchAt == t0)
  }

  // MARK: sygnały

  @Test func obaWlaczoneBezKartyIPropozycjaNieWraca() {
    let now = t0 + 5 * day
    var s = state(now: now, count: 5)
    #expect(UsageOffer.decide(s, now: now, calendar: cal, free(sound: true, banners: true)) == .none)
    UsageOffer.settle(&s, sound: true, banners: true)
    #expect(s.done)
    #expect(UsageOffer.decide(s, now: now, calendar: cal, free(sound: false, banners: false)) == .none,
            "wyłączenie po włączeniu obu nie przywraca propozycji")
  }

  @Test func dzwiekAlboBaneryWylaczone() {
    let now = t0 + 5 * day
    let s = state(now: now, count: 3)
    #expect(UsageOffer.decide(s, now: now, calendar: cal, free(sound: false, banners: true)) == .offer(count: 3))
    #expect(UsageOffer.decide(s, now: now, calendar: cal, free(sound: true, banners: false)) == .offer(count: 3))
    #expect(UsageOffer.decide(s, now: now, calendar: cal, free(sound: false, banners: false)) == .offer(count: 3))
  }

  @Test func turnOnZamykaNaStale() {
    let now = t0 + 5 * day
    var s = state(now: now, count: 3)
    UsageOffer.answered(&s, .turnOn, now: now)
    for d in [1.0, 8, 30] {
      UsageOffer.counted(&s, finished: 5, waiting: 0, now: now + d * day, calendar: cal)
      #expect(UsageOffer.decide(s, now: now + d * day, calendar: cal, free()) == .none, "dzień +\(d)")
    }
  }

  // MARK: cisza

  @Test func notNowSiedemDni() {
    let now = t0 + 5 * day
    var s = state(now: now, count: 3)
    UsageOffer.shown(&s, now: now, calendar: cal)
    UsageOffer.answered(&s, .notNow, now: now)
    for d in [1.0, 6] {
      let t = now + d * day
      UsageOffer.counted(&s, finished: 3, waiting: 0, now: t, calendar: cal)
      #expect(UsageOffer.decide(s, now: t, calendar: cal, free()) == .none, "dzień +\(d)")
    }
    let back = now + 7 * day
    UsageOffer.counted(&s, finished: 3, waiting: 0, now: back, calendar: cal)
    #expect(UsageOffer.decide(s, now: back, calendar: cal, free()) == .offer(count: 3))
  }

  /// „Set up with Claude” to też 7 dni ciszy (człowiek zajął się tym z przewodnikiem).
  @Test func setUpSiedemDni() {
    let now = t0 + 5 * day
    var s = state(now: now, count: 3)
    UsageOffer.answered(&s, .setUp, now: now)
    let t = now + 2 * day
    UsageOffer.counted(&s, finished: 3, waiting: 0, now: t, calendar: cal)
    #expect(UsageOffer.decide(s, now: t, calendar: cal, free()) == .none)
  }

  /// Zapis trwały: nowy magazyn na tym samym `FlagStorage` (restart aplikacji) widzi „Not now” i pierwszy start.
  @Test func ciszaPrzezywaRestart() {
    let mem = MemoryFlagStorage()
    let now = t0 + 5 * day
    UsageOfferStore(storage: mem).update {
      UsageOffer.launched(&$0, now: t0)
      UsageOffer.counted(&$0, finished: 3, waiting: 0, now: now, calendar: cal)
      UsageOffer.shown(&$0, now: now, calendar: cal)
      UsageOffer.answered(&$0, .notNow, now: now)
    }
    let restarted = UsageOfferStore(storage: mem)
    var s = restarted.load()
    #expect(s.firstLaunchAt == t0 && s.notNowAt == now)
    UsageOffer.launched(&s, now: now + day)
    #expect(s.firstLaunchAt == t0, "restart nie przesuwa pierwszego uruchomienia")
    UsageOffer.counted(&s, finished: 4, waiting: 0, now: now + 3 * day, calendar: cal)
    #expect(UsageOffer.decide(s, now: now + 3 * day, calendar: cal, free()) == .none)
    restarted.save(s)
    #expect(UsageOfferStore(storage: mem).load() == s, "zapis i odczyt to ten sam stan")
  }

  /// Wartość złego typu wpisana ręcznie = brak.
  @Test func zlyTypWMagazynieToBrak() {
    let mem = MemoryFlagStorage()
    mem.set("wczoraj", forKey: UsageOfferStore.Key.firstLaunchAt.rawValue)
    mem.set("tak", forKey: UsageOfferStore.Key.done.rawValue)
    let s = UsageOfferStore(storage: mem).load()
    #expect(s.firstLaunchAt == nil && !s.done)
  }

  @Test func razDziennieIPoZniknieciuNajwczesniejJutro() {
    let now = t0 + 5 * day
    var s = state(now: now, count: 3)
    UsageOffer.shown(&s, now: now, calendar: cal)
    UsageOffer.answered(&s, .timeout, now: now + 120)
    UsageOffer.counted(&s, finished: 3, waiting: 0, now: now + 3600, calendar: cal)
    #expect(UsageOffer.decide(s, now: now + 3600, calendar: cal, free()) == .none, "ten sam dzień")
    let tomorrow = now + day
    UsageOffer.counted(&s, finished: 3, waiting: 0, now: tomorrow, calendar: cal)
    #expect(UsageOffer.decide(s, now: tomorrow, calendar: cal, free()) == .offer(count: 3))
  }

  /// Trzy zniknięcia bez odpowiedzi z rzędu = 7 dni ciszy.
  @Test func trzyZniknieciaSiedemDniCiszy() {
    var s = state(now: t0 + 5 * day, count: 0)
    var t = t0 + 5 * day
    for _ in 0..<3 {
      UsageOffer.counted(&s, finished: 3, waiting: 0, now: t, calendar: cal)
      #expect(UsageOffer.decide(s, now: t, calendar: cal, free()) == .offer(count: 3))
      UsageOffer.shown(&s, now: t, calendar: cal)
      UsageOffer.answered(&s, .timeout, now: t + 120)
      t += day
    }
    for _ in 0..<6 {
      UsageOffer.counted(&s, finished: 3, waiting: 0, now: t, calendar: cal)
      #expect(UsageOffer.decide(s, now: t, calendar: cal, free()) == .none)
      t += day
    }
    t += 200
    UsageOffer.counted(&s, finished: 3, waiting: 0, now: t, calendar: cal)
    #expect(UsageOffer.decide(s, now: t, calendar: cal, free()) == .offer(count: 3))
  }

  // MARK: kolejność przy wcięciu

  @Test func liniaPowrotuMaPierwszenstwo() {
    let now = t0 + 5 * day
    let s = state(now: now, count: 3)
    var i = free()
    i.returnLineUp = true
    #expect(UsageOffer.decide(s, now: now, calendar: cal, i) == .wait)
    i.returnLineUp = false
    i.busy = true
    #expect(UsageOffer.decide(s, now: now, calendar: cal, i) == .wait, "inna karta, pytanie aplikacji albo alarm")
    i.busy = false
    i.present = false
    #expect(UsageOffer.decide(s, now: now, calendar: cal, i) == .none, "człowieka nie ma")
  }

  // MARK: karta w kolejce pytań

  private func card(pinned: Bool = true, guide: Bool = true) -> UsageOfferCard {
    UsageOfferCard(count: 3, soundOff: true, bannersOff: false, pinned: pinned, guide: guide)
  }

  @Test func tekstyKartyZAgentCopy() {
    let a = AppAsk(offer: card())
    #expect(AppAskFace.fromList(a))
    #expect(a.sentence == AgentCopy.usageOfferSentence(3) && a.sentence.contains("3"))
    #expect(a.button == AgentCopy.usageOfferTurnOn && a.second == AgentCopy.setUpWithClaude)
    var forged = a
    forged.card = "Allow remote access?"
    #expect(!AppAskFace.fromList(forged), "karta aplikacji ze zmienionym tekstem nie staje")
    #expect(AppAsk(offer: card(guide: false)).second == nil, "bez przewodnika bez drugiego przycisku")
    #expect(AppAsk(offer: card(pinned: false)).card.hasSuffix(" They only work for agents you pin."))
    #expect(!AppAsk(offer: card(pinned: true)).card.contains("pin."))
    let f = AppAskFace.make(AppAskEntry(ask: a, offeredMs: 0, deadlineMs: 120_000, armedFromMs: 1000), row: nil,
                            nowMs: 0, armed: false)
    #expect(f.sentence == a.sentence && f.second == AgentCopy.setUpWithClaude && f.name == AppAskFace.standaloneName)
    #expect(f.folder == nil)
  }

  /// Prośba agenta z drugim przyciskiem nie staje (drugi przycisk ma tylko karta aplikacji).
  @Test func drugiPrzyciskTylkoKartaAplikacji() {
    var a = AppAsk(id: "a1", from: AppOpsCaller(sid8: "sess0001", agent: .claude, folder: "site"),
                   spec: AgentOperations.spec(.remoteAccess))
    a.second = "Set up with Claude"
    #expect(!AppAskFace.fromList(a))
  }

  /// Oba przyciski dopiero po `AgentCopy.buttonDelayMs`; „Not now” od razu; termin to brak kliknięcia.
  @Test func przerwaPrzedPrzyciskamiITermin() {
    for choice in [AppAskChoice.button, .second] {
      var got: [AppAskResolved] = []
      var clock = 10_000
      let desk = AppAskDesk(now: { clock }, canShow: { true })
      desk.offer(AppAsk(offer: card())) { got.append($0) }
      #expect(desk.queue.current?.ask.id == UsageOffer.askId)
      clock += AgentCopy.buttonDelayMs - 1
      #expect(!desk.tap(UsageOffer.askId, choice))
      clock += 1
      #expect(desk.tap(UsageOffer.askId, choice))
      #expect(got == [AppAskResolved(id: UsageOffer.askId, answer: .clicked, choice: choice)])
    }
    var got: [AppAskResolved] = []
    var clock = 10_000
    let desk = AppAskDesk(now: { clock }, canShow: { true })
    desk.offer(AppAsk(offer: card(guide: false))) { got.append($0) }
    clock += 2_000
    #expect(!desk.tap(UsageOffer.askId, .second), "karta bez drugiego przycisku")
    clock += AgentCopy.askSeconds * 1000
    desk.tick()
    #expect(got == [AppAskResolved(id: UsageOffer.askId, answer: .timeout)])
    var n: [AppAskResolved] = []
    desk.offer(AppAsk(offer: card())) { n.append($0) }
    #expect(desk.tap(UsageOffer.askId, .notNow))
    #expect(n == [AppAskResolved(id: UsageOffer.askId, answer: .notNow, choice: .notNow)])
  }

  /// Karta aplikacji nie staje w kolejce za pytaniem agenta (odpowiedź `busy` od razu, kolejka bez zmian).
  @Test func nieWchodziNaInnaKarte() {
    let desk = AppAskDesk(now: { 0 }, canShow: { true })
    desk.ask(AppAsk(id: "a1", from: AppOpsCaller(sid8: "sess0001", agent: .claude, folder: "site"),
                    spec: AgentOperations.spec(.remoteAccess))) { _ in }
    var got: [AppAskResolved] = []
    desk.offer(AppAsk(offer: card())) { got.append($0) }
    #expect(got == [AppAskResolved(id: UsageOffer.askId, answer: .busy)])
    #expect(desk.queue.all.map(\.ask.id) == ["a1"])
  }
}
