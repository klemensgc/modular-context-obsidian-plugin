// `modularos show add-folder` przez prawdziwy `AppShow`, prawdziwy kontroler widgetu (kolejka kart) i prawdziwy widok
// karty w oknie przezroczystym: systemowe okno wyboru folderu otwiera się dopiero po kliknięciu „Choose folder…”
// prawdziwym zdarzeniem myszy, po przerwie przycisku. Enter, spacja, Enter numeryczny i Tab niczego nie wybierają,
// kliknięcie przed przerwą też nie. Okno systemu w teście to atrapa (licznik), bez portów i dźwięków.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private final class Flags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Opener: AppScreenOpening {
  func open(_ screen: AppScreen, request: AgentShowRequest) { Issue.record("okno aplikacji zamiast karty: \(screen)") }
}

private final class Clock { var ms = 10_000 }

@MainActor private func settle(_ w: NSWindow) {
  for _ in 0..<6 { w.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
}

@MainActor private func click(_ w: NSWindow, at p: NSPoint) {
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                     pressure: type == .leftMouseDown ? 1 : 0) else { return }
    w.sendEvent(e)
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
}

@MainActor private func key(_ w: NSWindow, _ code: UInt16, _ chars: String) {
  for type in [NSEvent.EventType.keyDown, .keyUp] {
    guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: w.windowNumber, context: nil, characters: chars,
                                   charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
    w.sendEvent(e)
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
}

@MainActor
@Suite("Karta „Choose folder…” · widget") struct AddFolderKartaAppTests {
  @Test func oknoSystemuDopieroPoKliknieciuKarty() throws {
    let c = WidgetController()
    c.hiddenAgents = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    let clock = Clock()
    c.appAsks.now = { clock.ms }
    c.appAsks.canShow = { true }
    c.appAskSchedule = { _ in }
    var picks = 0
    let folder = AgentAddFolder(pick: { _ in picks += 1 }, add: { _, done in done(true) })
    let show = AppShow(opener: Opener(), storage: Flags(), hubFlags: Flags(), now: { Date() }, addFolder: folder,
                       presenter: { c })
    let from = AppOpsCaller(sid8: "sess0001", agent: .claude, folder: "Nora's deck")
    #expect(show.show(AppOpsShowRequest(screen: "add-folder", from: from)).result == "shown")
    let e = try #require(c.appAsks.queue.current)
    #expect(e.ask.folderPick && picks == 0 && folder.result == .waiting)

    let face = AppAskFace.make(e, row: nil, nowMs: clock.ms, armed: false)
    #expect(face.sentence == "Claude asks to add a project folder." && face.button == AgentCopy.chooseFolder)
    #expect(face.second == nil && face.folder == nil && face.card.isEmpty)
    var r3 = WidgetR3Context()
    r3.listWidth = 460
    let open = try #require(WidgetLines.appAskBody(e.ask, face: face, r3: r3, keepOpen: false).open)
    var live = false
    var taps: [AppAskChoice] = []
    let host = NSHostingView(rootView: AppAskCardView(face: face, geometry: open.card) { ch in
      taps.append(ch)
      if live { c.appAskTap(e.ask.id, ch) }
    }.frame(width: 460))
    let size = host.fittingSize
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = host
    w.stageKeyAndFront()
    defer { w.close() }
    settle(w)

    // Klawisze: nic nie wybiera (karta stoi, okna systemu nie ma).
    for (code, ch) in [(UInt16(36), "\r"), (49, " "), (76, "\u{3}"), (48, "\t"), (49, " "), (36, "\r")] { key(w, code, ch) }
    #expect(taps.isEmpty && picks == 0, "klawisz nacisnął przycisk karty: \(taps)")

    // Przycisk „Choose folder…” (pierwszy trafiony od prawej), na razie bez skutku.
    var at: NSPoint?
    rows: for y in stride(from: CGFloat(2), to: size.height - 2, by: 4) {
      // Przyciski stoją przy prawym marginesie karty: najpierw wąski pas z prawej.
      for x in stride(from: size.width - R2CardLayout.pad - 4, to: size.width - R2CardLayout.pad - 40, by: -6) {
        taps = []
        click(w, at: NSPoint(x: x, y: y))
        if let t = taps.first {
          #expect(t == .button, "pierwszy od prawej to nie „Choose folder…”: \(t)")
          at = NSPoint(x: x, y: y)
          break rows
        }
      }
    }
    let p = try #require(at)
    // Kliknięcie przed przerwą: nic.
    live = true
    click(w, at: p)
    #expect(picks == 0 && c.appAsks.queue.current?.ask.id == e.ask.id, "okno systemu przed przerwą przycisku")
    // Po przerwie: okno systemu, karta schodzi.
    clock.ms += AgentCopy.buttonDelayMs
    click(w, at: p)
    #expect(picks == 1 && c.appAsks.queue.isEmpty)
  }
}
