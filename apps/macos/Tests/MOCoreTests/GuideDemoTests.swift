// GuideDemoTests (WP-ONBOARDING2 §5.3–5.4, §9): scenariusz przewodnika — stan w klatkach kluczowych każdej sceny
// (rozwinięcie, bursztyn, zniknięcie karty, alarm, tab w skupieniu, sowa wysunięta, podświetlenie menu), pętla wraca
// do stanu początkowego, „Try it” wstrzymuje scenariusz na 6 s, limit 3 tabów skupienia i 5 pinezek, nazwy w migawkach
// demo wyłącznie z listy §5.3. Klatki przepuszczone przez prawdziwe `WidgetModel` → `WidgetViewState.make` (jak scena).
import Foundation
import Testing
@testable import MOCore

private func view(_ f: GuideFrame) -> WidgetViewState {
  let m = WidgetModel(snapshot: f.snapshot).applying(pins: f.interaction.pinOverrides, snapshot: f.snapshot)
  var flow = AlarmFlow()
  flow.update(alarms: m.alarms, fresh: [])
  return WidgetViewState.make(model: m, reason: f.reason, flow: flow, link: .up, interaction: f.interaction,
                              r3: WidgetR3Context(focus: f.focus ?? m.focusMode, petActive: f.petActive))
}

/// przewodnik rysuje układ domyślny — kropki po lewej, strona śledzonych po prawej.
private func dotSide(_ st: WidgetViewState) -> [WidgetBandItem] { st.sides.followOnLeft ? st.right : st.left }
private func followSide(_ st: WidgetViewState) -> [WidgetBandItem] { st.sides.followOnLeft ? st.left : st.right }

private func tabHues(_ st: WidgetViewState) -> [String: WidgetHue] {
  var out: [String: WidgetHue] = [:]
  for i in dotSide(st) { if case let .tab(id, _, hue, _) = i { out[id] = hue } }
  return out
}

@Suite struct GuideDemoTests {
  @Test func sceneISekwencja() {
    #expect(GuideScene.allCases.map(\.rawValue) == OnboardingFlow.sequence(.guide).map(\.rawValue))
    for s in OnboardingStep.allCases { #expect((GuideScene(step: s) != nil) == s.isGuide) }
    for s in GuideScene.allCases {
      #expect(GuideDemo.keyframeMs(s) > 0 && GuideDemo.keyframeMs(s) < GuideDemo.loopMs(s))
    }
    #expect(GuideDemo.loopMs(.welcome) == 8_000 && GuideDemo.loopMs(.sources) == 7_000 && GuideDemo.loopMs(.notify) == 9_000)
    #expect(GuideDemo.loopMs(.focus) == 9_000)
  }

  @Test func welcomeKropkiBursztynRozwiniecieZielen() {
    #expect(view(GuideDemo.frame(scene: .welcome, elapsedMs: 0)).right.isEmpty)                    // pusty pas
    #expect(tabHues(view(GuideDemo.frame(scene: .welcome, elapsedMs: 700))).count == 1)
    #expect(tabHues(view(GuideDemo.frame(scene: .welcome, elapsedMs: 2_300))) == ["t1": .cu, "t2": .cu, "t3": .cu])
    #expect(tabHues(view(GuideDemo.frame(scene: .welcome, elapsedMs: 3_500)))["t2"] == .amber)
    let key = GuideDemo.frame(scene: .welcome, elapsedMs: GuideDemo.keyframeMs(.welcome))
    #expect(key.reason == .hover && view(key).presentation == .expanded)
    #expect(view(key).body?.lines?.lines.count == 3)                                                // trzy linie
    #expect(key.snapshot.agents.first { $0.id == "landing" }?.question == nil)                     // mała karta czekania
    #expect(GuideDemo.frame(scene: .welcome, elapsedMs: 6_700).reason == nil)                       // zwinięty
    #expect(tabHues(view(GuideDemo.frame(scene: .welcome, elapsedMs: 7_500)))["t3"] == .green)
  }

  @Test func sourcesImpulsyIKarty() {
    let a = GuideDemo.frame(scene: .sources, elapsedMs: 900)
    #expect(a.cards && a.pulse?.from == .claude && a.lit.isEmpty && a.snapshot.agents.isEmpty && a.dimmed.isEmpty)
    // Impuls hooków kończy się kropką na stronie kropek (domyślnie PO LEWEJ: otwarty agent, jeszcze bez tabu);
    // strona śledzonych pusta.
    let agent = view(GuideDemo.frame(scene: .sources, elapsedMs: 2_000))
    #expect(agent.sides == .dotsFollowing)
    #expect(agent.right.isEmpty && agent.left == [.dot(.cu)])
    let k = GuideDemo.frame(scene: .sources, elapsedMs: GuideDemo.keyframeMs(.sources))
    #expect(k.lit == [.claude, .tab] && k.pulse == nil)
    #expect(followSide(view(k)).isEmpty && tabHues(view(k)) == ["t1": .cu])                         // kropka taba po lewej
    #expect(GuideDemo.frame(scene: .sources, elapsedMs: 3_400).pulse?.from == .tab)
    #expect(GuideDemo.frame(scene: .sources, elapsedMs: 6_000) == GuideDemo.frame(scene: .sources, elapsedMs: 0))   // wygaszenie
  }

  @Test func sourcesNiepodlaczonaGalazWygaszona() {
    let bez = GuideSetup(hooks: true, plugin: false)
    let k = GuideDemo.frame(scene: .sources, elapsedMs: GuideDemo.keyframeMs(.sources), setup: bez)
    #expect(k.dimmed == [.tab] && k.lit == [.claude] && k.snapshot.tabs == nil)
    #expect(dotSide(view(k)) == [.dot(.cu)] && followSide(view(k)).isEmpty)                         // agent z Terminala
    #expect(GuideDemo.frame(scene: .sources, elapsedMs: 3_400, setup: bez).pulse == nil)            // bez impulsu taba
    let bezHookow = GuideSetup(hooks: false, plugin: true)
    let h = GuideDemo.frame(scene: .sources, elapsedMs: GuideDemo.keyframeMs(.sources), setup: bezHookow)
    #expect(h.dimmed == [.claude] && h.lit == [.tab] && h.snapshot.agents.isEmpty)
    #expect(GuideDemo.frame(scene: .sources, elapsedMs: 900, setup: bezHookow).pulse == nil)
    #expect(tabHues(view(h)) == ["t1": .dim])                                                       // tab bez agenta
  }

  @Test func bezPluginuAgenciPodOthers() {
    let bez = GuideSetup(hooks: true, plugin: false)
    // welcome: te same trzy wiersze pod otwartym Others, kropki (domyślnie po lewej) to otwarci agenci.
    let w = GuideDemo.frame(scene: .welcome, elapsedMs: GuideDemo.keyframeMs(.welcome), setup: bez)
    #expect(w.snapshot.tabs == nil && w.snapshot.agents.allSatisfy { $0.inPlugin == false })
    #expect(w.snapshot.mine?.visible.isEmpty == true && w.snapshot.mine?.others.count == 3)
    #expect(view(w).body?.lines != nil && !dotSide(view(w)).isEmpty)
    // card: przed pinezką agent pod Others, po niej na liście z kartą pytania.
    let przed = GuideDemo.frame(scene: .card, elapsedMs: 1_500, setup: bez)
    #expect(przed.snapshot.mine?.others == ["landing"] && view(przed).body?.lines?.mode == .lines)
    let k = GuideDemo.frame(scene: .card, elapsedMs: GuideDemo.keyframeMs(.card), setup: bez)
    #expect(k.snapshot.mine?.visible == ["landing"] && view(k).body?.lines?.mode == .open("landing"))
    // Try it: pinezka w scenie card przenosi agenta z Others na listę.
    var u = GuideUser()
    u.hover = true
    GuideDemo.toggle(&u, id: "landing", bell: false, base: [:])
    let t = GuideDemo.frame(scene: .card, elapsedMs: 100, user: u, setup: bez)
    #expect(view(t).body?.lines?.lines.map(\.id) == ["landing"])
    // Ekran focus bez pluginu wypada z trasy w automacie (`OnboardingFlowTests.bezPluginuEkranFocusWypada`).
  }

  @Test func cardRozwiniecieOdpowiedzZnikniecie() {
    let k = GuideDemo.frame(scene: .card, elapsedMs: GuideDemo.keyframeMs(.card))
    #expect(k.reason == .hover && view(k).body?.lines?.mode == .open("landing"))                   // rozłożona linia
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 3_600).interaction.sends["landing"] == .sending(option: 0))
    let po = GuideDemo.frame(scene: .card, elapsedMs: 4_100)
    #expect(po.snapshot.agents.first { $0.id == "landing" }?.question == nil)                       // karta zniknęła
    #expect(po.snapshot.agents.first { $0.id == "landing" }?.group == "working")
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 6_100).reason == nil)
    // Try it: najechanie rozwija i trzyma; wybór opcji zamyka kartę po `answerMs`.
    var u = GuideUser()
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 100, user: u).reason == nil)
    u.hover = true
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 100, user: u).reason == .hover)
    u.answered = 1
    u.answeredAtMs = 1_000
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 1_200, user: u).interaction.sends["landing"] == .sending(option: 1))
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 1_000 + GuideDemo.answerMs, user: u)
              .snapshot.agents.first { $0.id == "landing" }?.group == "working")
    u.voice = true
    #expect(GuideDemo.frame(scene: .card, elapsedMs: 1_600, user: u).caption == GuideCopy.cardVoice)
  }

  @Test func notifyDzwonekCichaTuraAlarm() {
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 500).snapshot.mine?.pins["main"]?.bell == false)
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 1_100).snapshot.mine?.pins["main"]?.bell == true)
    // Sam dzwonek, bez pinezki: strona śledzonych pusta (scena uczy jednej rzeczy).
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 1_100).snapshot.mine?.pins["main"]?.pinned == false)
    #expect(followSide(view(GuideDemo.frame(scene: .notify, elapsedMs: 3_000))).isEmpty)
    let cicho = GuideDemo.frame(scene: .notify, elapsedMs: 3_000)
    #expect(cicho.reason == nil && cicho.bars.first?.outcome == GuideCopy.barQuiet && cicho.snapshot.alarms.isEmpty)
    let k = GuideDemo.frame(scene: .notify, elapsedMs: GuideDemo.keyframeMs(.notify))
    #expect(k.reason == .line && k.interaction.mode == .auto && k.snapshot.alarms.map(\.id) == ["main"]
            && k.snapshot.alarms[0].quiet == false)                                                // linia samoczynna
    #expect(k.bars.isEmpty && k.speaker == false)                                                   // przekreślony głośnik
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 4_450).bars.last?.outcome == GuideCopy.barWakes)
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 5_500, soundsOn: true).speaker == true)
    #expect(view(k).presentation == .expanded)
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 8_100).reason == nil)                       // powrót
  }

  @Test func limitPiecuPinezek() {
    var u = GuideUser()
    let base: [String: WidgetPin] = ["a": WidgetPin(pinned: true), "b": WidgetPin(pinned: true)]
    for id in ["c", "d", "e"] { GuideDemo.toggle(&u, id: id, bell: false, base: base) }
    #expect(!u.pinLimitHit && u.pins.count == 3)
    GuideDemo.toggle(&u, id: "f", bell: false, base: base)                                          // szósta
    #expect(u.pinLimitHit && u.pins["f"] == nil)
    GuideDemo.toggle(&u, id: "f", bell: true, base: base)                                           // dzwonek bez limitu
    #expect(!u.pinLimitHit && u.pins["f"]?.bell == true && u.pins["f"]?.pinned == false)
    GuideDemo.toggle(&u, id: "c", bell: false, base: base)                                          // odpięcie zwalnia
    GuideDemo.toggle(&u, id: "f", bell: false, base: base)
    #expect(u.pins["f"]?.pinned == true)
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 0, user: GuideUser()).reason == .pinned)
    var hit = GuideUser()
    hit.pinLimitHit = true
    #expect(GuideDemo.frame(scene: .notify, elapsedMs: 0, user: hit).caption == WidgetCommands.pinLimitText)
  }

  @Test func focusDuchSkupienieSkutekLimitDwoch() {
    let d = GuideDemo.frame(scene: .focus, elapsedMs: 1_250)
    #expect(d.ghost?.tabId == "t1" && (d.ghost?.t ?? 0) > 0.3 && (d.ghost?.t ?? 1) < 0.7 && d.interaction.draggingTab == "t1")
    let po = GuideDemo.frame(scene: .focus, elapsedMs: 2_200)
    #expect(po.focus?.tabs.map(\.tabId) == ["t1"] && po.ghost == nil && po.snapshot.mine?.autoBell == ["main"])
    // Linie skupienia na stronie śledzonych: domyślnie PO PRAWEJ wcięcia.
    #expect(view(po).right.contains { if case .focusLines = $0 { return true }; return false } && po.reason == nil)
    #expect(!view(po).left.contains { if case .focusLines = $0 { return true }; return false })
    // Skutek: Main w tabie w skupieniu kończy długą turę → widget otwiera się sam.
    let k = GuideDemo.frame(scene: .focus, elapsedMs: GuideDemo.keyframeMs(.focus))
    #expect(k.reason == .alarm && k.snapshot.alarms.map(\.id) == ["main"] && view(k).presentation == .expanded)
    #expect(k.focus?.tabs.map(\.tabId) == ["t1"])
    #expect(GuideDemo.frame(scene: .focus, elapsedMs: 5_600).reason == nil)                         // zwinięty
    #expect(GuideDemo.frame(scene: .focus, elapsedMs: 6_500).ghost != nil)
    #expect(GuideDemo.frame(scene: .focus, elapsedMs: 7_200).focus?.tabs.isEmpty == true)            // lewe puste
    // Try it: w przewodniku najwyżej 2 taby — trzeci zastępuje najstarszy.
    var u = GuideUser()
    for (i, t) in ["t1", "t2", "t3"].enumerated() { GuideDemo.setFocus(&u, tabId: t, on: true, atMs: i) }
    let f = GuideDemo.frame(scene: .focus, elapsedMs: 10, user: u)
    #expect(f.focus?.tabs.map(\.tabId) == ["t2", "t3"] && GuideDemo.maxFocus == 2)
    GuideDemo.setFocus(&u, tabId: "t3", on: false, atMs: 5)
    #expect(GuideDemo.frame(scene: .focus, elapsedMs: 10, user: u).focus?.tabs.map(\.tabId) == ["t2"])
  }

  @Test func glaukaSowaKapsulaDymek() {
    #expect(GuideDemo.frame(scene: .glauka, elapsedMs: 500).pet?.out == false)
    #expect(GuideDemo.frame(scene: .glauka, elapsedMs: 3_000).pet == GuidePet(out: true, capsule: true, bubble: nil))
    let k = GuideDemo.frame(scene: .glauka, elapsedMs: GuideDemo.keyframeMs(.glauka))
    #expect(k.pet == GuidePet(out: true, capsule: false, bubble: "Tests are green so far, 3 of 5.") && k.petActive)
    #expect(GuideDemo.frame(scene: .glauka, elapsedMs: 7_000).pet?.out == false)
    var u = GuideUser()
    u.petOut = true
    #expect(GuideDemo.frame(scene: .glauka, elapsedMs: 0, user: u).pet?.out == true)
    u.petHint = true
    #expect(GuideDemo.frame(scene: .glauka, elapsedMs: 0, user: u).caption == GuideCopy.glaukaListens)
  }

  @Test func finishPodswietlenieWedruje() {
    #expect(GuideDemo.frame(scene: .finish, elapsedMs: 500).menuHighlight == nil)
    let items = GuideCopy.menuItems(soundsOn: false).compactMap { $0 }
    let seen = [1_500, 3_500, 5_500, 7_500].map { ms in
      GuideDemo.frame(scene: .finish, elapsedMs: ms).menuHighlight.flatMap { id in items.first { $0.id == id }?.title }
    }
    #expect(seen == ["Sounds: Off", "Health Check…", "Settings…", "Show Guide"])
    #expect(GuideDemo.frame(scene: .finish, elapsedMs: 3_000).menuNote == "Is it working, and how to fix it.")
    #expect(GuideCopy.menuItems(soundsOn: true)[2]?.title == "Sounds: On")
    // Symbol przy każdej pozycji akcji (jak prawdziwe menu), nagłówek bez; bez pluginu bez pozycji Focus.
    #expect(items.filter { !$0.disabled }.allSatisfy { $0.symbol != nil } && items.first?.symbol == nil)
    #expect(GuideCopy.menuItems(soundsOn: false)[2]?.symbol == "speaker.slash")
    #expect(GuideCopy.menuItems(soundsOn: true)[2]?.symbol == "speaker.wave.2")
    #expect(GuideCopy.menuItems(soundsOn: false, plugin: false).compactMap { $0?.id }
              == ["header", "sounds", "guide", "health", "settings", "quit"])
  }

  @Test func petlaWracaIPauzaSzesciuSekund() {
    var l = GuideLoop(loopMs: 8_000, nowMs: 10_000)
    #expect(l.tick(nowMs: 10_000).elapsedMs == 0)
    #expect(l.tick(nowMs: 17_999).elapsedMs == 7_999)
    let back = l.tick(nowMs: 18_000)
    #expect(back.elapsedMs == 0 && !back.interactive)                                               // od początku
    for s in GuideScene.allCases {
      #expect(GuideDemo.frame(scene: s, elapsedMs: back.elapsedMs) == GuideDemo.frame(scene: s, elapsedMs: 0))
    }
    l.act(atMs: 20_000)
    let a = l.tick(nowMs: 25_999)
    #expect(a.interactive && !a.restarted)                                                          // 6 s pauzy
    let r = l.tick(nowMs: 26_000)
    #expect(!r.interactive && r.restarted && r.elapsedMs == 0)                                      // potem od nowa
    #expect(l.tick(nowMs: 27_000).elapsedMs == 1_000)
    l.act(atMs: 27_500)
    l.act(atMs: 30_000)                                                                             // ruch przedłuża
    #expect(l.tick(nowMs: 35_000).interactive)
  }

  @Test func nazwyTylkoZListy() {
    var users: [GuideUser] = [GuideUser()]
    var u = GuideUser()
    u.hover = true
    u.answered = 0
    u.answeredAtMs = 0
    for t in ["t1", "t2", "t3", "t4"] { GuideDemo.setFocus(&u, tabId: t, on: true, atMs: 0) }
    u.pins = ["docs": WidgetPin(pinned: true, bell: true)]
    users.append(u)
    let setups = [GuideSetup(), GuideSetup(hooks: true, plugin: false), GuideSetup(hooks: false, plugin: true)]
    for s in GuideScene.allCases {
      var frames: [GuideFrame] = []
      for st in setups {
        frames += stride(from: 0, to: GuideDemo.loopMs(s), by: 100).map { GuideDemo.frame(scene: s, elapsedMs: $0, setup: st) }
        frames += users.map { GuideDemo.frame(scene: s, elapsedMs: 1_000, user: $0, setup: st) }
      }
      for f in frames {
        let names = f.snapshot.agents.map(\.name) + (f.snapshot.tabs ?? []).map(\.name)
          + (f.focus?.tabs ?? []).map(\.name) + (f.snapshot.focusMode?.tabs ?? []).map(\.name)
          + (f.snapshot.focusMode?.tabs.compactMap { $0.workflow?.name } ?? [])
        for n in names { #expect(GuideDemo.names.contains(n), "\(s.rawValue): \(n)") }
      }
    }
  }
}
