// Karta szkicu Glauki: odpowiedź na prośbę zamkniętą Esc w „Looking…” albo zastąpioną nowszą nie otwiera karty
// i nie nadpisuje tego, co karta pokazuje; szkic, który usługa dla niej założyła, zostaje zamknięty.
import Foundation
import Testing
@testable import MOCore

private func szkic(_ id: String, rev: Int = 1, prompt: String = "Run npm test.") -> GlaukaDraft {
  GlaukaDraft(id: id, rev: rev, prompt: prompt)
}

@Suite struct KartaSzkicuSpoznionaTests {
  @Test func escWLookingSpoznionaOdpowiedzNieOtwieraKarty() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 1_000)
    #expect(c.phase == .thinking)
    _ = c.escape(now: 1_100)
    #expect(!c.isOpen)
    let fx = c.received(szkic("d_late"), now: 5_000, request: a)
    #expect(!c.isOpen, "spóźniona odpowiedź otworzyła kartę (phase=\(c.phase))")
    #expect(c.draft == nil)
    #expect(fx == [.close(draftId: "d_late", why: "discard")], "szkic usługi dla porzuconej prośby nie został zamknięty: \(fx)")
  }

  @Test func spoznionyBladNieZmieniaKarty() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    _ = c.escape(now: 10)
    #expect(c.failed(.busy, now: 20, request: a).isEmpty)
    #expect(c.note == nil, "zdanie błędu porzuconej prośby: \(c.note ?? "-")")
  }

  @Test func nowaProsbaPoEscZachowujeSwojaTresc() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    _ = c.escape(now: 10)
    let b = c.begin(now: 20)
    _ = c.received(szkic("d_b", prompt: "Fix the VAT rounding."), now: 30, request: b)
    #expect(c.phase == .ready && c.draft?.id == "d_b")
    // Odpowiedź na A przychodzi po odpowiedzi na B: karta dalej pokazuje B.
    let fx = c.received(szkic("d_a", prompt: "Delete the branch."), now: 40, request: a)
    #expect(c.draft?.id == "d_b" && c.draft?.prompt == "Fix the VAT rounding.", "treść B nadpisana przez A")
    #expect(c.phase == .ready)
    #expect(fx == [.close(draftId: "d_a", why: "discard")])
  }

  @Test func odpowiedzAPrzedOdpowiedziaBNieZajmujeKarty() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    _ = c.escape(now: 10)
    let b = c.begin(now: 20)
    _ = c.received(szkic("d_a"), now: 25, request: a)
    #expect(c.phase == .thinking, "karta B przestała czekać na swoją odpowiedź (phase=\(c.phase))")
    _ = c.received(szkic("d_b"), now: 30, request: b)
    #expect(c.phase == .ready && c.draft?.id == "d_b")
  }

  @Test func nowszaOdbitaJakoZajetaSzkicPoprzedniejStajeOdlozony() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    let b = c.begin(now: 10)
    // Usługa jeszcze pracuje nad A, więc B odbija się 409: zdanie „still on the last one”.
    _ = c.failed(.busy, now: 20, request: b)
    #expect(!c.isOpen && c.note == GlaukaDraftFailure.busy.sentence)
    let fx = c.received(szkic("d_a"), now: 30, request: a)
    #expect(fx.isEmpty, "szkic, na który użytkownik czeka, zamknięty: \(fx)")
    #expect(c.phase == .parked && c.draft?.id == "d_a", "użytkownik bez szkicu (phase=\(c.phase))")
    #expect(c.quiet && !c.enterArmed, "odłożony szkic przyszedł sam: cichy, Enter rozbrojony")
  }

  @Test func zajetoscZeZdaniemUslugiTezOdkladaSzkic() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    let b = c.begin(now: 10)
    _ = c.failed(.busySaying("Glauka is on another draft."), now: 20, request: b)
    _ = c.received(szkic("d_a"), now: 30, request: a)
    #expect(c.phase == .parked && c.draft?.id == "d_a")
  }

  @Test func nowszaZInnymBledemSzkicPoprzedniejZamkniety() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    let b = c.begin(now: 10)
    _ = c.failed(.unreachable, now: 20, request: b)
    let fx = c.received(szkic("d_a"), now: 30, request: a)
    #expect(fx == [.close(draftId: "d_a", why: "discard")])
    #expect(!c.isOpen)
  }

  @Test func zajetoscPoEscNieOdkladaPorzuconegoSzkicu() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    _ = c.escape(now: 5)
    let b = c.begin(now: 10)
    _ = c.failed(.busy, now: 20, request: b)
    let fx = c.received(szkic("d_a"), now: 30, request: a)
    #expect(fx == [.close(draftId: "d_a", why: "discard")], "szkic prośby zamkniętej Esc wrócił: \(fx)")
    #expect(!c.isOpen)
  }

  @Test func biezacaOdpowiedzDzialaJakDotad() {
    var c = GlaukaDraftCard()
    let a = c.begin(now: 0)
    _ = c.received(szkic("d_1"), now: 10, request: a)
    #expect(c.phase == .ready && c.isOpen)
    // Odpowiedź bez numeru (rozmowa, przepięcie, poprawka) przychodzi jak dotąd.
    _ = c.received(szkic("d_1", rev: 2), now: 20)
    #expect(c.draft?.rev == 2)
  }
}
