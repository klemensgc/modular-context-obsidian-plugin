// Głos w rozmowie z Glauką na atrapie silnika mowy: nagranie i tekst rozpoznania są związane z rozmową, w której
// nagranie wystartowało. „New chat” w trakcie rozpoznawania anuluje nagranie starej rozmowy; w nowej rozmowie trafia
// wyłącznie jej własna wypowiedź, w obu kolejnościach końca rozpoznawania; klik, który niczego nie zaczyna, nie pokazuje
// nagrywania. Klej kapsuły (`Kapsula`) wykonuje efekty tak jak aplikacja (WidgetVoice + GlaukaPetController.perform).
// Do tego opinia doradcy: wynik zamkniętego albo innego pytania nie otwiera karty.
import Foundation
import Testing
@testable import MOCore

/// Atrapa silnika mowy: pamięta starty, końce i anulowania; zdarzenia podaje test (także spóźnione, po anulowaniu).
private struct AtrapaSilnika {
  var started: [String] = []
  var stopped: [String] = []
  var cancelled: [String] = []
  static func rec(_ rid: String) -> VoiceHostEvent { VoiceHostEvent(rid: rid, which: .ask, event: .recording(level: 0.5, elapsedMs: 300)) }
  static func text(_ rid: String, _ t: String) -> VoiceHostEvent { VoiceHostEvent(rid: rid, which: .ask, event: .text(t, cutAtLimit: false)) }
}

/// Klej kapsuły jak w aplikacji: mikrofon widgetu (cel „kapsuła”, `rid` nagrania), wiązanie nagrania z rozmową
/// i wykonanie efektów rozmowy.
private struct Kapsula {
  var c = GlaukaConversation()
  var mic = WidgetVoiceModel()
  var take = GlaukaVoiceTake()
  var capsuleTarget = false
  var capsuleRid: String?
  var silnik = AtrapaSilnika()
  var plans: [(conversationId: String, text: String)] = []
  private var n = 0

  private mutating func nextRid() -> String { n += 1; return String(format: "rid%013d", n) }

  mutating func perform(_ fx: [GlaukaCapsuleEffect]) {
    for e in fx {
      switch e {
      case .startRecording, .stopRecording:
        if e == .stopRecording, capsuleTarget, !mic.state.stopsOnClick { continue }
        if !micClicked() {
          if e == .startRecording { take.clear() }
          c.voiceFailed("The microphone is busy — finish the other recording first.")
        } else if e == .startRecording {
          take.started(rid: capsuleRid, conversationId: c.conversationId)
        }
      case .cancelRecording:
        take.clear()
        guard capsuleTarget else { continue }
        capsuleTarget = false
        capsuleRid = nil
        run(mic.gone())
      case let .plan(m, _):
        plans.append((c.conversationId, m))
      default:
        break
      }
    }
  }

  mutating func micClicked() -> Bool {
    guard mic.capsuleClickActs(ownsRecording: capsuleTarget) else { return false }
    let starting = mic.state == .idle
    if starting { capsuleTarget = true }
    run(mic.click(newRid: nextRid(), lang: .enUS))
    if starting { capsuleRid = mic.rid }
    return true
  }

  /// Nagranie spoza kapsuły (np. odpowiedź do karty agenta).
  mutating func cardRecording() { run(mic.click(newRid: nextRid(), lang: .enUS)) }

  mutating func deliver(_ e: VoiceHostEvent) { run(mic.receive(e)) }

  private mutating func run(_ actions: [WidgetVoiceAction]) {
    for a in actions {
      switch a {
      case let .start(s): silnik.started.append(s.rid)
      case let .stop(r): silnik.stopped.append(r)
      case let .cancel(r): silnik.cancelled.append(r)
      case let .ask(t, _):
        guard capsuleTarget else { continue }
        let rid = capsuleRid
        capsuleTarget = false
        capsuleRid = nil
        mic.answered()
        guard take.accept(rid: rid, conversationId: c.conversationId) else { continue }
        perform(c.voiceText(t))
      case .silenceSpeech: break
      }
    }
    if mic.state == .idle && capsuleTarget {
      capsuleTarget = false
      capsuleRid = nil
      c.voiceFailed(mic.notice?.text ?? "I didn't catch that.")
    }
  }
}

@Suite struct GlaukaGlosWatekTests {
  /// A nagrana i rozpoznawana, „New chat”, B nagrana; teksty A i B wracają w kolejności `aFirst`.
  @Test(arguments: [true, false]) func nowaRozmowaDostajeTylkoSwojaWypowiedz(aFirst: Bool) throws {
    var k = Kapsula()
    k.perform(k.c.tapOwl(now: 0, listen: true))
    let ridA = try #require(k.silnik.started.last)
    k.deliver(AtrapaSilnika.rec(ridA))
    #expect(k.c.phase == .recording && k.mic.state == .recording)
    k.perform(k.c.wave())
    #expect(k.c.phase == .transcribing && k.silnik.stopped == [ridA], "A: drugi klik kończy nagranie, silnik rozpoznaje")
    let a = k.c.conversationId

    let fx = k.c.newChat()
    #expect(fx.contains(.cancelRecording), "New chat w trakcie rozpoznawania anuluje nagranie A (\(fx))")
    k.perform(fx)
    #expect(k.silnik.cancelled == [ridA] && k.mic.state == .idle)
    let b = k.c.conversationId
    #expect(b != a)

    k.perform(k.c.wave())
    let ridB = try #require(k.silnik.started.last)
    #expect(ridB != ridA && k.c.phase == .recording, "B: klik „Speak” naprawdę zaczyna nagranie B")
    k.deliver(AtrapaSilnika.rec(ridB))
    k.perform(k.c.wave())
    #expect(k.silnik.stopped == [ridA, ridB])

    let lateA = AtrapaSilnika.text(ridA, "Delete the old branch")
    let textB = AtrapaSilnika.text(ridB, "Show me the failing tests")
    for e in aFirst ? [lateA, textB] : [textB, lateA] { k.deliver(e) }
    #expect(k.plans.map(\.text) == ["Show me the failing tests"], "do B trafia wyłącznie wypowiedź B: \(k.plans.map(\.text))")
    #expect(k.plans.map(\.conversationId) == [b])
  }

  /// Cel dla agenta w trakcie rozpoznawania anuluje nagranie; zamknięta rozmowa tekstu nie przyjmuje, a ponowne
  /// otwarcie i klik, zanim silnik skończy, niczego nie zaczyna ani nie wysyła.
  @Test func celIZamkniecieWTrakcieRozpoznawania() {
    var g = Kapsula()
    g.perform(g.c.tapOwl(now: 0, listen: true))
    let ridG = g.silnik.started.last ?? ""
    g.deliver(AtrapaSilnika.rec(ridG))
    g.perform(g.c.wave())
    g.perform(g.c.askGoal(GlaukaGoalTarget(id: "p:0:1", name: "Docs")))
    #expect(g.silnik.cancelled == [ridG])
    g.deliver(AtrapaSilnika.text(ridG, "Delete the old branch"))
    #expect(g.plans.isEmpty)

    var k = Kapsula()
    k.perform(k.c.tapOwl(now: 0, listen: true))
    let rid = k.silnik.started.last ?? ""
    k.deliver(AtrapaSilnika.rec(rid))
    k.perform(k.c.wave())
    k.perform(k.c.close())
    k.perform(k.c.tapOwl(now: 1, listen: true))
    #expect(k.silnik.started == [rid] && k.c.phase != .recording, "klik przed końcem rozpoznawania niczego nie zaczyna")
    k.deliver(AtrapaSilnika.text(rid, "Delete the old branch"))
    #expect(k.plans.isEmpty)
  }

  /// Mikrofon zajęty innym nagraniem: klik w rozmowie niczego nie zaczyna, więc rozmowa nie pokazuje nagrywania;
  /// tekst tamtego nagrania nie trafia do rozmowy.
  @Test func klikPrzyZajetymMikrofonieNiePokazujeNagrywania() {
    var k = Kapsula()
    k.cardRecording()
    let card = k.silnik.started
    k.perform(k.c.tapOwl(now: 0, listen: true))
    #expect(k.silnik.started == card, "nic nie wystartowało")
    #expect(k.c.phase != .recording, "rozmowa nie pokazuje nagrywania (faza \(k.c.phase))")
    #expect(k.c.note == "The microphone is busy — finish the other recording first.")
    k.deliver(AtrapaSilnika.text(card[0], "Yes, keep v1"))
    #expect(k.plans.isEmpty)
  }

  /// Model mikrofonu: w trakcie rozpoznawania klik kapsuły niczego nie zmienia; w nagraniu kapsuły kończy je.
  @Test func klikKapsulyWTrakcieRozpoznawania() {
    var m = WidgetVoiceModel()
    #expect(m.capsuleClickActs(ownsRecording: false))
    _ = m.click(newRid: "aaaaaaaa11111111", lang: .enUS)
    #expect(m.capsuleClickActs(ownsRecording: true) && !m.capsuleClickActs(ownsRecording: false))
    _ = m.click(newRid: "bbbbbbbb22222222", lang: .enUS)
    #expect(m.state == .transcribing)
    #expect(!m.capsuleClickActs(ownsRecording: true), "rozpoznawanie: klik nie zaczyna nowego nagrania")
  }

  /// Wiązanie: tekst przyjęty tylko z nagrania, które wystartowało w bieżącym wątku, i tylko raz.
  @Test func wiazanieNagraniaZWatkiem() {
    var t = GlaukaVoiceTake()
    let none = t.accept(rid: "r1", conversationId: "c_000000000001")
    #expect(!none, "bez nagrania nic")
    t.started(rid: "r1", conversationId: "c_000000000001")
    let otherChat = t.accept(rid: "r1", conversationId: "c_000000000002")
    #expect(!otherChat, "inny wątek")
    t.started(rid: "r1", conversationId: "c_000000000001")
    let otherRecording = t.accept(rid: "r2", conversationId: "c_000000000001")
    #expect(!otherRecording, "inne nagranie")
    let afterLate = t.accept(rid: "r1", conversationId: "c_000000000001")
    #expect(afterLate, "spóźniony tekst innego nagrania nie zdejmuje wiązania trwającego")
    t.started(rid: "r1", conversationId: "c_000000000001")
    let same = t.accept(rid: "r1", conversationId: "c_000000000001")
    #expect(same)
    let again = t.accept(rid: "r1", conversationId: "c_000000000001")
    #expect(!again, "jeden tekst na nagranie")
  }

  // MARK: opinia doradcy

  @Test func zamknietaKartaOpiniiNieWracaPoSpoznionymWyniku() {
    var a = GlaukaAdvice()
    let asked = a.ask(advisorId: "leverage", name: "The Strategist", now: 0)
    #expect(asked)
    let q = a.question
    a.dismiss()
    let late = a.answered(AdvisorOpinion(id: "o_1", advisorId: "leverage", name: "The Strategist", opinion: "Late."), question: q)
    #expect(!late, "spóźniona opinia nie jest przyjęta (bez mowy)")
    #expect(a.phase == .idle)
    a.answered(AdvisorOpinion(id: "o_1", advisorId: "leverage", name: "The Strategist", opinion: "Late."))
    #expect(a.phase == .idle, "zamknięta karta nie wraca także bez numeru pytania")
  }

  @Test func wynikPytaniaANieTrafiaNaKarteB() {
    var a = GlaukaAdvice()
    _ = a.ask(advisorId: "leverage", name: "The Strategist", now: 0)
    let qA = a.question
    a.dismiss()
    let askedB = a.ask(advisorId: "offer", name: "The Closer", now: 1)
    #expect(askedB)
    let qB = a.question
    a.failed(.modelFailed, question: qA)
    #expect(a.isThinking, "błąd A nie zmienia karty B")
    let fromA = a.answered(AdvisorOpinion(id: "o_a", advisorId: "leverage", name: "The Strategist", opinion: "A."), question: qA)
    #expect(!fromA)
    #expect(a.isThinking)
    let fromB = a.answered(AdvisorOpinion(id: "o_b", advisorId: "offer", name: "The Closer", opinion: "B."), question: qB)
    #expect(fromB)
    #expect(a.opinion?.id == "o_b")
  }
}
