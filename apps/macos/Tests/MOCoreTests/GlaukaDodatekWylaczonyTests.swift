// Glauka jako dodatek wyłączony na nowej instalacji: przy wcięciu nie ma nic „od Glauki”. Usługa ma domyślnie
// włączone komentarze po zdarzeniach (`settings.glauka`), alarm niesie taki komentarz, nikt nie jest śledzony,
// a widok bierze ustawienia aplikacji z wartości domyślnych: bez śpiącej sowy na pasie, bez wiersza i zdania Glauki
// w rozwiniętym wcięciu, bez jej przycisku z mikrofonem i bez czytania komentarzy na głos. Kontrola: ta sama scena
// z włączoną postacią pokazuje śpiącą sowę, więc test wykrywa jej pojawienie się.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite("Glauka · dodatek wyłączony")
struct GlaukaDodatekWylaczonyTests {
  private static let remark = "Main finished, the owl says so."

  /// Usługa z wartościami domyślnymi: komentarze po zdarzeniach włączone, alarm „done” z komentarzem, planer dostępny.
  private func snapshot() -> AgentsSnapshot {
    var main = WidgetAgent(id: "main", name: "Main", group: "done", lastActive: 990_000, inPlugin: true)
    main.sessionId = "S1"
    let notes = WidgetAgent(id: "notes", name: "Notes", group: "working", elapsedMs: 300_000, lastActive: 995_000,
                            inPlugin: true)
    var s = AgentsSnapshot(now: 1_000_000, alarms: [WidgetAlarm(id: "main", kind: "done", at: 990_000,
                                                              remark: WidgetRemark(tone: "ok", text: Self.remark))],
                           agents: [main, notes])
    s.mine = WidgetMine(visible: ["main", "notes"], others: [], pins: [:])
    s.glauka = true
    s.plannerAvailable = true
    return s
  }

  /// Kontekst widoku jak w aplikacji na nowej instalacji (`WidgetController.r3Context`): postać z ustawień aplikacji,
  /// śledzenie z usługi (puste).
  private func context(character: Bool = WidgetSettings.defaults.glaukaCharacter) -> WidgetR3Context {
    var r3 = WidgetR3Context()
    r3.glaukaCharacter = character
    r3.follow = WidgetFollowState()
    return r3
  }

  private func view(_ reason: WidgetExpandReason?, character: Bool = WidgetSettings.defaults.glaukaCharacter) -> WidgetViewState {
    let m = WidgetModel(snapshot: snapshot())
    var f = AlarmFlow()
    f.update(alarms: m.alarms, fresh: [])
    return WidgetViewState.make(model: m, reason: reason, flow: f, link: .up, r3: context(character: character))
  }

  private func hasOwl(_ s: WidgetViewState) -> Bool { (s.left + s.right).contains(.motif(.sleeping)) }

  @Test func nowaInstalacjaZaczynaBezGlauki() {
    let d = WidgetSettings.defaults
    #expect(!d.glaukaCharacter, "the plugin is off on a new install")
    #expect(!d.readRemarks && !d.keepListening, "nothing of hers is read aloud and the microphone does not stay on")
    #expect(!Plugins(storage: MemoryFlags()).isOn(.glauka))
  }

  @Test func pasBezSowyGdyDodatekWylaczony() {
    #expect(!hasOwl(view(nil)), "resting band: no sleeping owl")
    #expect(!hasOwl(view(.hover)), "expanded band: no sleeping owl")
    // Kontrola: ta sama scena z włączoną postacią ma śpiącą sowę.
    #expect(hasOwl(view(nil, character: true)))
  }

  @Test func rozwinieteWciecieBezWierszaZdaniaIMikrofonuGlauki() throws {
    for reason in [WidgetExpandReason.hover, .alarm, .pinned] {
      let s = view(reason)
      let body = try #require(s.body)
      #expect(body.glauka == nil, "\(reason): no Glauka remark row")
      let lines = try #require(body.lines, "\(reason): the list of agents")
      let all = lines.lines + lines.drawer + [lines.auto].compactMap { $0 }
      #expect(!all.contains { $0.name == "Glauka" || $0.sentence.contains(Self.remark) }, "\(reason): \(all.map(\.sentence))")
      #expect(lines.superLine == nil)
      #expect(!WidgetGlaukaButton.shows(expanded: true, glaukaOn: false, body: lines, listening: false),
              "\(reason): no Glauka button with the microphone")
    }
  }
}

/// Flagi w pamięci (bez UserDefaults).
private final class MemoryFlags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}
