// Pokaz „How modularOS works” (MOCore): sześć plansz z dwoma zdaniami i animacją, zdania prawdziwe wobec stałych
// aplikacji (kolory kropek, „+” po najechaniu, przypinanie na prawą stronę, „Allow” / „Deny”, napis pola wyboru),
// przejścia Next / Skip / Get started, znacznik obejrzenia i klatki demo bez żadnego uruchamiania agenta.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

struct PokazTests {
  @Test func szescPlanszKazdaZDwomaZdaniamiIAnimacja() {
    #expect(HowItWorksSlide.allCases.count == 6)
    for s in HowItWorksSlide.allCases {
      #expect(s.title.hasSuffix(".") && !s.text.isEmpty, "\(s)")
      let loop = HowItWorksDemo.loopMs(s)
      #expect(loop >= 2_000 && loop <= 6_000, "\(s): pętla \(loop) ms")
      // Animacja pokazuje coś: klatka początkowa i końcowa różnią się widgetem.
      #expect(!HowItWorksDemo.frame(s, ms: 0).sameWidget(HowItWorksDemo.frame(s, ms: HowItWorksDemo.endMs(s))), "\(s)")
    }
  }

  @Test func kolorKropekJakWeWcieciu() {
    let t = HowItWorksSlide.dots.text
    #expect(t.contains("Orange works") && t.contains("yellow waits for you") && t.contains("green is done"))
    #expect(WidgetTabState.working.hue == .cu && WidgetTabState.needs.hue == .amber && WidgetTabState.done.hue == .green)
    // „Orange”: czerwień > zieleń > błękit, zieleń wyraźnie niższa. „Yellow”: czerwień i zieleń wysokie, błękit niski.
    let cu = WidgetHue.cu.rgb, am = WidgetHue.amber.rgb, gr = WidgetHue.green.rgb
    #expect(cu.r > 200 && cu.g < 140 && cu.b < 60)
    #expect(am.r > 200 && am.g > 160 && am.b < 120)
    #expect(gr.g > gr.r && gr.g > gr.b)
    // Podpisy pod kropkami mówią to samo.
    #expect(t.contains(HowItWorksCopy.legendWorks) && t.contains(HowItWorksCopy.legendWaits) && t.contains(HowItWorksCopy.legendDone))
  }

  @Test func zdaniaPrawdziweWobecStalychAplikacji() {
    // Karta zgody: „Allow” i „Deny”.
    let p = WidgetPermission(tool: "Bash", command: "npm run build", requestId: "x")
    let cmd = WidgetOpenCard.command(p, chars: 40)
    #expect(WidgetOpenCard.approveTitle(cmd) == "Allow")
    #expect(HowItWorksSlide.allow.text.contains("Allow") && HowItWorksSlide.allow.text.contains("Deny"))
    // „+” widać dopiero przy rozwiniętym wcięciu (najechanie), nie w spoczynku.
    #expect(!WidgetPlus.visible(expanded: false, open: false) && WidgetPlus.visible(expanded: true, open: false))
    #expect(HowItWorksSlide.plus.text.contains("Move the pointer to the notch") && HowItWorksSlide.plus.text.contains("+"))
    // Przypinanie: w układzie domyślnym przypięte stoją po prawej; słowo aplikacji to „Pin”.
    #expect(WidgetSides.default.followSide == .right && WidgetSides.default.dotsSide == .left)
    #expect(HowItWorksSlide.pin.text.contains("to the right") && HowItWorksSlide.pin.title.hasPrefix(WidgetFollowCopy.follow))
    // Superagent: napis pola wyboru dosłownie.
    #expect(HowItWorksSlide.superagent.text.contains(WidgetPlusCopy.assist))
    // Współpraca: Multiplayer nic nie robi, dopóki człowiek go nie ustawi, a potrzebny jest Tailscale (to samo mówi
    // wiersz „Work with someone” na liście: „First you need Tailscale, under More”).
    let people = HowItWorksSlide.people.text
    #expect(people.contains("Set it up first") && people.contains("Tailscale") && people.contains("under More"))
    #expect(!people.lowercased().hasPrefix("invite"), "plansza nie obiecuje zaproszenia bez ustawienia")
    // Teksty po angielsku, bez żargonu.
    for s in HowItWorksSlide.allCases {
      for w in ["hook", "daemon", "service", "vault", "PATH", "MCP"] {
        #expect(!(s.title + " " + s.text).contains(w), "\(s): \(w)")
      }
    }
  }

  @Test func scenaWUkladzieDomyslnymNaDanychDemo() {
    for s in HowItWorksSlide.allCases {
      for ms in stride(from: 0, through: HowItWorksDemo.loopMs(s), by: 100) {
        let f = HowItWorksDemo.frame(s, ms: ms)
        for a in f.snapshot.agents { #expect(HowItWorksDemo.names.contains(a.name), "\(s) \(ms): \(a.name)") }
        // Kropka = agent (źródło jak w dzisiejszej usłudze).
        #expect(f.snapshot.groups?.source == .agents)
      }
    }
    // Plansza przypinania kończy się przypiętym agentem z postępem.
    let end = HowItWorksDemo.frame(.pin, ms: HowItWorksDemo.endMs(.pin))
    #expect(end.snapshot.follow?.items.map(\.id) == ["main"])
    #expect(end.snapshot.follow?.items.first?.progress?.label == "4/5")
    // Sowa People i pytanie od osoby.
    let people = HowItWorksDemo.frame(.people, ms: HowItWorksDemo.endMs(.people))
    #expect(people.owl?.count == 1 && people.question?.name == "Nora")
    // Superagent: karta przygotowana (niebieska obwódka) przed „Start”.
    let card = HowItWorksDemo.frame(.superagent, ms: 3_500).plus
    #expect(card?.phase == .card && card?.card?.bySuperagent == true)
  }

  /// Pole „+” w demo nigdy nie przechodzi przez uruchamianie: żadna klatka nie ma fazy „Starting…”.
  @Test func demoNigdyNieUruchamiaAgenta() {
    for s in HowItWorksSlide.allCases {
      for ms in stride(from: 0, through: HowItWorksDemo.loopMs(s), by: 25) {
        if let p = HowItWorksDemo.frame(s, ms: ms).plus { #expect(p.phase != .starting, "\(s) \(ms)") }
      }
    }
  }

  @Test func przejsciaNextSkipGetStarted() {
    var t = HowItWorksTour()
    #expect(t.slide == .dots && t.counter == "1 of 6" && t.primary == HowItWorksCopy.next)
    for _ in 0..<5 { #expect(t.next().isEmpty) }
    #expect(t.slide == .superagent && t.last && t.counter == "6 of 6" && t.primary == "Get started")
    #expect(t.next() == [.markSeen, .showList])
    #expect(HowItWorksTour().skip() == [.markSeen, .showList])
    #expect(HowItWorksTour().closed() == [.markSeen])
  }

  @Test func znacznikObejrzeniaIPierwszeOtwarcie() {
    let m = Mem()
    #expect(HowItWorksSeen.autoShow(m))
    HowItWorksSeen.mark(m)
    #expect(!HowItWorksSeen.autoShow(m) && HowItWorksSeen.seen(m))
    #expect(m.d.keys.sorted() == [HowItWorksSeen.key])
    // Osoba po kroku Connect (albo z wcześniejszą budową) nie dostaje pokazu sama.
    let after = Mem()
    FirstRun.markConnectDone(storage: after)
    #expect(!HowItWorksSeen.autoShow(after))
  }

  @Test func aboutMaWierszShowFirstLaunchAgain() throws {
    let m = AboutPane.classic(AboutPaneInput(version: "1", update: nil, telemetry: TelemetryAboutInput(status: nil, vault: .none)))
    let row = try #require(m.rows.first { $0.id == "firstLaunch" })
    #expect(row.buttons.map(\.word) == ["Show first-launch again"] && row.buttons.map(\.action) == [.showFirstLaunch])
    #expect(row.help.map(\.text) == [HowItWorksCopy.aboutHelp])
    #expect(HowItWorksCopy.aboutHelp.contains("Nothing is reset"))
  }

  @Test func odnosnikPoConnectProwadziDoPokazu() {
    #expect(ConnectCopy.tour == HowItWorksCopy.link)
  }
}
