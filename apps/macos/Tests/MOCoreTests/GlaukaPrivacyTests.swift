// Autopilot Glauki, etap 1, szlif Z10, Z16, Z17, Z18 i Z7 (część aplikacyjna): czyste części — spis zrzutów Look
// i sprzątanie przy starcie, reakcja na blokadę ekranu, narożniki wokół zrzutu, Enter przy pytaniu o sekret,
// teksty, numeracja wersji i skracanie ścieżki w „Glauka's desk”, pieczęć warstwy, strażnik `sharingType = .none`.
// Dane zmyślone.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaPrivacyTests {
  // MARK: Z10c — sprzątanie zrzutów Look

  @Test func ledgerSweepsOnlyOwnStaleShots() {
    var l = GlaukaShotLedger()
    let now: Double = 10_000_000
    l.add("20301101-120000-aaaaaa", at: now - GlaukaShotLedger.maxAgeMs - 1)   // stary
    l.add("20301101-121000-bbbbbb", at: now - 60_000)                           // świeży
    l.add("20301101-122000-cccccc", at: now - GlaukaShotLedger.maxAgeMs * 3)    // stary, pliku już nie ma
    l.add("20301101-123000-dddddd", at: now + 3_600_000)                        // z przyszłości (zegar)
    let stale = l.sweep(now: now) { $0 != "20301101-122000-cccccc" }
    #expect(stale == ["20301101-120000-aaaaaa", "20301101-123000-dddddd"])
    #expect(l.shots.keys.sorted() == ["20301101-121000-bbbbbb"], "świeży zostaje, zniknięty wypada bez kasowania")
    l.remove("20301101-121000-bbbbbb")
    l.remove(nil)
    #expect(l.shots.isEmpty)
    #expect(GlaukaShotLedger.maxAgeMs == 900_000)
  }

  // MARK: Z10b — blokada ekranu

  @Test func lockSteps() {
    #expect(GlaukaLockReaction.steps(lookActive: true, micOn: true, hasShot: true, conversationOpen: false, cardOpen: false)
      == [.cancelLook, .stopMic, .deleteShot])
    #expect(GlaukaLockReaction.steps(lookActive: false, micOn: false, hasShot: false, conversationOpen: true, cardOpen: true)
      == [.closeConversation, .parkCard])
    #expect(GlaukaLockReaction.steps(lookActive: false, micOn: false, hasShot: false, conversationOpen: false, cardOpen: false).isEmpty)
  }

  @Test func lookLockCancelsWithoutSending() {
    var s = GlaukaLookSession()
    _ = s.trigger(now: 0, serviceLook: "image")
    _ = s.shotReady(name: "20301101-120000-aaaaaa", text: "npm test", frontApp: "com.apple.Terminal", now: 10)
    s.heard("fix the test", now: 20)
    let fx = s.lock()
    #expect(fx == [.stopListening, .deleteShot])
    #expect(!fx.contains { if case .submit = $0 { return true }; return false })
    #expect(s.phase == .idle && s.shot == nil)
    #expect(s.lock().isEmpty, "drugi raz nic")
  }

  // MARK: Z17d — Enter przy pytaniu o sekret

  @Test func enterPicksDefaultSecretChoice() {
    var s = GlaukaLookSession()
    _ = s.trigger(now: 0, serviceLook: "image")
    _ = s.shotReady(name: "20301101-120000-aaaaaa", text: "export TOKEN=ghp_" + String(repeating: "Ab1", count: 12),
                    frontApp: "com.apple.Terminal", now: 10)
    _ = s.enter(isRepeat: false, now: 20)
    guard case .askingSecret = s.phase else { Issue.record("oczekiwane pytanie o sekret"); return }
    #expect(s.enter(isRepeat: true, now: 30).isEmpty, "przytrzymany Enter nie odpowiada")
    let fx = s.enter(isRepeat: false, now: 40)
    #expect(fx.first == .deleteShot, "tekst bez obrazu: zrzut kasowany")
    guard case let .submit(_, look)? = fx.last else { Issue.record("brak submit"); return }
    #expect(look.shot == nil)
    #expect(GlaukaLookPolicy.secretDefault == .textOnly)
  }

  // MARK: Z17 — teksty

  @Test func texts() {
    #expect(GlaukaLookPolicy.secretNote == "Text only hides the key and sends no picture.")
    #expect(GlaukaLookPolicy.noAgents == "No agents to send to. Copy the prompt instead.")
    #expect(GlaukaHotkey.optionV.settingsSentence(typed: "√")
      == "⌥V types √ on this keyboard. While Glauka uses it, that key no longer types √. Click the field to record another shortcut.")
    #expect(GlaukaHotkey.optionV.takesCharacterSentence(typed: "√") == "⌥V types √ on this keyboard. Glauka takes it now. Change in Settings.")
    #expect(GlaukaHotkey.commandShiftL.settingsSentence(typed: "l") == nil)
    #expect(GlaukaHotkey.optionV.settingsSentence(typed: nil) == nil)
  }

  // MARK: Z7 — znak „layer-changed” w szkicu

  @Test func draftNotices() {
    let d = GlaukaDraft.decode(["id": "d_1", "prompt": "Fix it.", "notices": ["layer-changed", "from-the-future", 3]])
    #expect(d?.notices == ["layer-changed"])
    #expect(d?.noticeSentence == "Your style file changed outside the desk. Review it in Agent Gallery.")
    #expect(GlaukaDraft.decode(["id": "d_2", "prompt": "Fix it."])?.noticeSentence == nil)
  }

  @Test func layerChangedOutside() {
    let o: [String: Any] = ["layers": [
      ["id": "rules", "editable": false, "text": "R", "changedOutside": true],
      ["id": "style", "editable": true, "text": "S", "changedOutside": true],
      ["id": "character", "editable": true, "text": "C"],
    ], "versions": [], "dir": "/private/tmp/mo-glauka-x/autopilot"]
    let s = GlaukaPromptSnapshot.decode(o)
    #expect(s?.layer("style")?.changedOutside == true)
    #expect(s?.layer("character")?.changedOutside == false)
    #expect(s?.layer("rules")?.changedOutside == false, "Rules są z kodu, nie mają pieczęci")
    #expect(GlaukaDeskText.changedOutside == "changed outside the desk")
  }

  // MARK: Z18 — wersje i ścieżka

  @Test func versionRowsNumberPerLayer() {
    let vs = [
      GlaukaPromptVersion(id: "s3", layer: "style", at: 3_000, bytes: 10),
      GlaukaPromptVersion(id: "c1", layer: "character", at: 2_500, bytes: 10),
      GlaukaPromptVersion(id: "s2", layer: "style", at: 2_000, bytes: 10),
      GlaukaPromptVersion(id: "s1", layer: "style", at: 1_000, bytes: 10),
    ]
    let rows = GlaukaVersionRow.rows(vs)
    #expect(rows.map(\.label) == ["Your style v4", "Your style v3", "Character v1", "Your style v2", "Your style v1"])
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_900_000_000)   // 2030-03-17
    #expect(rows[0].when(now: now, calendar: cal) == "now" && rows[0].version == nil)
    #expect(rows[1].version?.id == "s3" && rows.filter { $0.version == nil }.count == 1)
    #expect(rows[1].when(now: now, calendar: cal) == "Jan 1", "inny dzień: sam dzień, bez godziny")
    let today = GlaukaVersionRow(id: "x", label: "Your style v2", version: vs[0], at: 1_900_000_000_000 - 3_600_000)
    #expect(today.when(now: now, calendar: cal).count == 5, "dzisiaj: HH:mm")
    #expect(GlaukaVersionRow.rows([]).isEmpty)
  }

  @Test func shortPath() {
    let home = "/Users/demo"
    #expect(GlaukaDeskText.shortPath("/Users/demo/.modular-context/autopilot", home: home) == "~/.modular-context/autopilot")
    #expect(GlaukaDeskText.shortPath("/Users/demo/a", home: "/Users/dem") == "/Users/demo/a", "home bez granicy katalogu: /Users/dem nie jest przodkiem /Users/demo")
    let long = GlaukaDeskText.shortPath("/Users/demo/Library/Application Support/modularOS/very/deep/autopilot", home: home)
    #expect(long.count == 40 && long.hasPrefix("~/Library/") && long.hasSuffix("…/autopilot"))
    #expect(GlaukaDeskText.shortPath("/a", home: "") == "/a")
  }

  // MARK: Z16a — narożniki

  @Test func cornersVisibilityAndGeometry() {
    let r = CGRect(x: 100, y: 100, width: 400, height: 300)
    #expect(GlaukaCorners.visible(phase: .listening, shotDropped: false, shotRect: r))
    #expect(!GlaukaCorners.visible(phase: .listening, shotDropped: true, shotRect: r), "× zdejmuje rogi")
    #expect(!GlaukaCorners.visible(phase: .sent, shotDropped: false, shotRect: r))
    #expect(!GlaukaCorners.visible(phase: .idle, shotDropped: false, shotRect: r), "Esc zdejmuje rogi")
    #expect(!GlaukaCorners.visible(phase: .listening, shotDropped: false, shotRect: nil))
    #expect(GlaukaCorners.frame(shotRect: r, screen: CGRect(x: 0, y: 0, width: 1440, height: 900)) == r.insetBy(dx: -6, dy: -6))
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    #expect(GlaukaCorners.frame(shotRect: screen, screen: screen) == screen, "cały ekran: rogi na krawędziach")
    let segs = GlaukaCorners.segments(size: CGSize(width: 200, height: 100))
    #expect(segs.count == 4 && segs.allSatisfy { $0.count == 3 })
    #expect(segs[0][1] == CGPoint(x: 1, y: 99) && segs[0][2] == CGPoint(x: 14, y: 99))
    #expect(GlaukaCorners.arm == 14 && GlaukaCorners.thickness == 2 && GlaukaCorners.opacity == 0.8)
  }

  // MARK: Z10a — strażnik struktury

  /// Z1 (2026-11-18): okna Glauki widoczne na zrzutach (`.readOnly`) i zarejestrowane w `GlaukaShareGuard`, który
  /// przy włączonym ustawieniu prywatności przywraca `.none`. Sejf zawsze `.none`.
  @Test func panelsFollowCaptureSetting() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    for (file, cls, kind) in [("Widget/GlaukaPetPanel.swift", "class GlaukaPetPanel", ".owl"),
                              ("Widget/GlaukaDraftCardView.swift", "class GlaukaCardPanel", ".card"),
                              ("Widget/GlaukaCornersPanel.swift", "class GlaukaCornersPanel", ".corners")] {
      let src = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
      guard let start = src.range(of: cls) else { Issue.record("brak \(cls)"); continue }
      let body = src[start.upperBound...].prefix(1_600)
      #expect(body.contains("sharingType = .readOnly"), "\(cls): widoczne na zrzutach")
      #expect(body.contains("GlaukaShareGuard.shared.register(self, as: \(kind))"), "\(cls): pod ustawieniem prywatności")
    }
    let desk = try String(contentsOf: sources.appendingPathComponent("Glauka/GlaukaDeskWindow.swift"), encoding: .utf8)
    #expect(desk.contains("GlaukaShareGuard.shared.register(window, as: .desk)"))
    for f in ["Vault/VaultWindow.swift", "Vault/VaultAskPanel.swift"] {
      let src = try String(contentsOf: sources.appendingPathComponent(f), encoding: .utf8)
      #expect(src.contains("sharingType = .none") && !src.contains("GlaukaShareGuard"), "\(f): sejf zawsze poza zrzutami")
    }
  }

  @Test func captureSettingMapsWindows() {
    for w: GlaukaShareVisibility.Window in [.card, .owl, .corners, .desk] {
      #expect(GlaukaShareVisibility.of(w, hideGlauka: false) == .visible)
      #expect(GlaukaShareVisibility.of(w, hideGlauka: true) == .hidden)
    }
    #expect(GlaukaShareVisibility.of(.vault, hideGlauka: false) == .hidden)
    #expect(GlaukaShareVisibility.of(.vault, hideGlauka: true) == .hidden)
    #expect(WidgetSettings.defaults.hideGlaukaFromCapture == false, "domyślnie widać")
    var s = WidgetSettings.defaults
    s.hideGlaukaFromCapture = true
    #expect(WidgetSettings.decode(s.encoded()).hideGlaukaFromCapture)
    #expect(String(data: WidgetSettings.defaults.encoded(), encoding: .utf8)?.contains("hideGlauka") == false)
  }

  /// Look nigdy nie wybiera okna modularOS (nawet widocznego dla zrzutów), a zapasowy zrzut ekranu wyklucza aplikację.
  @Test func lookNeverPicksOwnWindows() throws {
    let own: Int32 = 4242
    let big = CGRect(x: 0, y: 0, width: 800, height: 600)
    let ws = [GlaukaLookFront.Window(id: 1, pid: own, layer: 0, alpha: 1, bounds: big),
              GlaukaLookFront.Window(id: 2, pid: 77, layer: 25, alpha: 1, bounds: big),
              GlaukaLookFront.Window(id: 3, pid: 78, layer: 0, alpha: 0, bounds: big),
              GlaukaLookFront.Window(id: 4, pid: 79, layer: 0, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 100, height: 600)),
              GlaukaLookFront.Window(id: 5, pid: 80, layer: 0, alpha: 1, bounds: big)]
    #expect(GlaukaLookFront.pick(ws, ownPID: own)?.id == 5)
    #expect(GlaukaLookFront.pick([ws[0]], ownPID: own) == nil)
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Capture")
    let look = try String(contentsOf: sources.appendingPathComponent("GlaukaLook.swift"), encoding: .utf8)
    #expect(look.contains("GlaukaLookFront.pick(windows, ownPID: ownPID)"))
    #expect(look.contains("SCContentFilter(desktopIndependentWindow:"), "okno cudzej aplikacji: tylko jego treść")
    #expect(look.contains("ScreenShot.ownFreeFilter("), "cały ekran: bez okien własnej aplikacji")
    let shot = try String(contentsOf: sources.appendingPathComponent("ScreenShot.swift"), encoding: .utf8)
    #expect(shot.contains("excludingApplications: own"))
  }
}
