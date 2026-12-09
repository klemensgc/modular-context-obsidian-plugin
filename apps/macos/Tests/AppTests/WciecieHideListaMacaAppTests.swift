// „Hide from the notch” w wierszu tytułu listy agentów Twojego Maca (prawa powierzchnia pod wcięciem): prawdziwy widok
// `RightSurfaceView` z akcjami kontrolera (`RightSurfaceActions.wired`) w oknie przezroczystym, prawdziwe zdarzenia myszy.
//   · klik w przycisk ukrywa TEN Mac (zapis po `peerId` w izolowanym magazynie ustawień) i zamyka listę;
//   · Enter, spacja i Tab w oknie nie naciskają przycisku (bez fokusu klawiatury);
//   · przy 360 i 300 pt przycisk mieści się cały na końcu wiersza tytułu (nazwa Maca ustępuje).
// Atrapa usługi w pamięci; bez portów, bez dźwięków, okno schowane (`stageKeyAndFront`).
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private let mini = "peer_0000000000000031"
private let studio = "peer_0000000000000032"

private final class FakeService: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    done(replies["\(method) \(path)"] ?? .refused(status: 404, code: "not found"))
  }
}

private func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }

private func service(name: String) -> FakeService {
  let t = FakeService()
  t.replies["GET own"] = json(["ok": true, "macs": [
    ["peerId": mini, "displayName": name, "address": "https://mini.example.ts.net:8443", "state": "active",
     "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any],
    ["peerId": studio, "displayName": "studio", "address": "https://studio.example.ts.net:8443", "state": "active",
     "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any]]])
  t.replies["GET own/\(mini)/agents"] = json(["ok": true, "agents": [
    ["sid": "00000000-0000-4000-8000-000000000001", "name": "Deploy", "project": "infra", "agent": "claude",
     "state": "idle", "pending": false, "canTake": true]]])
  return t
}

/// Izolowany magazyn ustawień (osobna domena, sprzątana po teście).
private final class Defaults {
  let name = "test.notch.list.\(UUID().uuidString)"
  let d: UserDefaults
  init() { d = UserDefaults(suiteName: name)! }
  deinit { d.removePersistentDomain(forName: name) }
}

@MainActor private func settle(_ w: NSWindow) {
  for _ in 0..<6 { w.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
}

/// Prawdziwe kliknięcie myszą (wciśnięcie i puszczenie) w punkcie okna.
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
@Suite("Wcięcie · Hide w nagłówku listy agentów Maca")
struct WciecieHideListaMacaAppTests {
  @Test(arguments: [CGFloat(360), 300])
  func klikUkrywaTenMacIZamykaListe(width: CGFloat) throws {
    let box = Defaults()
    let store = NotchVisibilityStore(storage: box.d)
    let d = RightSurfaceDriver(client: MultiplayerClient(transport: service(name: "studio-render-farm")), isOn: { true },
                               clock: { 0 })
    d.show(peerId: mini, focus: false)
    #expect(d.surface.opened && d.surface.current?.peerId == mini)
    let host = NSHostingView(rootView: RightSurfaceView(surface: d.surface, width: width,
                                                        actions: .wired(d, visibility: store)))
    let size = NSSize(width: width, height: d.surface.height(width: width))
    host.frame = NSRect(origin: .zero, size: size)
    let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = host
    w.stageKeyAndFront()
    defer { w.close() }
    settle(w)

    // Klawisze okna nie naciskają przycisku.
    for (code, ch) in [(UInt16(36), "\r"), (49, " "), (48, "\t"), (49, " ")] { key(w, code, ch) }
    #expect(store.value.hiddenMacs.isEmpty && d.surface.opened, "klawisz nacisnął Hide from the notch")
    #expect(w.firstResponder == nil || !(w.firstResponder is NSButton), "przycisk wziął fokus")

    // Wiersz tytułu: 8 pt od góry, 22 pt wysokości (okno liczy y od dołu). Klik od prawej krawędzi do środka.
    let y = size.height - SurfaceTokens.titleTop - SurfaceTokens.rowHeight / 2
    var hitX: CGFloat?
    for x in stride(from: width - SurfaceTokens.padSide - 2, to: width / 2, by: -3) {
      click(w, at: NSPoint(x: x, y: y))
      if !store.value.hiddenMacs.isEmpty { hitX = x; break }
    }
    let x = try #require(hitX, "klik w prawą część wiersza tytułu nie trafił w przycisk")
    #expect(x > width - SurfaceTokens.padSide - RightSurface.titleHideRoom, "przycisk na końcu wiersza")
    #expect(store.value.hiddenMacs == [mini], "ukryty jest ten Mac, nie inny")
    #expect(!d.surface.opened, "lista zamknięta")
    #expect(NotchVisibilityStore(storage: box.d).value.macHidden(mini), "zapis przeżywa restart")
  }
}
