// Wysokość ekranu kroku Learn w oknie „Get started”: ekran zgody na odczyt dawnych promptów liczy wysokość z treści,
// więc w każdym wariancie (z ramką prośby agenta i bez, z Glauką i bez) mieści się cały, bez przewijania. Pozostałe
// kroki mają dawną stałą wysokość. Wygląd potwierdzają kadry; test pilnuje tylko, że treść nie wystaje poza okno.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite struct HubLearnHeightTests {
  private static let preview = LearnPreview(
    empty: false, sources: [.init(id: "claude", path: "~/.claude", files: 412, bytes: 38_000_000)],
    oldest: "2026-03-02T00:00:00Z", historyLines: 9_000,
    projects: [.init(name: "landing", path: "/x/landing", count: 900, privateHint: false),
               .init(name: "site", path: "/x/site", count: 400, privateHint: false),
               .init(name: "finance", path: "/x/finance", count: 40, privateHint: true)])

  private func learnModel(asked: Bool, glauka: Bool) -> HubModel {
    var lf = LearnFlow()
    _ = lf.handle(.opened)
    _ = lf.handle(.preview(Self.preview))
    _ = lf.handle(.claude(true))
    let shown = asked ? AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude) : nil
    return HubModel(rows: [], selected: .learn, screen: LearnScreen.make(lf, glauka: glauka, shown: shown), connect: nil)
  }

  @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
  func ekranZgodyMiesciSieCaly(asked: Bool, glauka: Bool) {
    let m = learnModel(asked: asked, glauka: glauka)
    guard case .note? = m.screen?.blocks.last else { Issue.record("brak zdania pod tabelą"); return }
    let content = HubClassicView.contentHeight(m)
    let step = HubClassicView.stepHeight(m)
    #expect(content > HubClassicView.size.height)
    #expect(step >= content)
    #expect(step >= HubClassicView.size.height + (asked ? HubClassicView.askedExtra : 0))
  }

  @Test func pozostaleKrokiBezZmianyWysokosci() {
    let s = HubScreen(title: "Review", lead: "x", blocks: [.note("y")], primary: nil, secondary: [], links: [])
    for id in HubStepID.allCases where id != .learn {
      let m = HubModel(rows: [], selected: id, screen: s, connect: nil)
      #expect(HubClassicView.stepHeight(m) == HubClassicView.size.height)
    }
  }
}
