// Autopilot Glauki, etap 1, pakiet F4-APP (projekt §7, §13): okno „Glauka's desk” — dekodowanie warstw i wersji
// (kształt `glauka-files.ts` → `snapshot()`), stany zapisu, konflikt z dyskiem, licznik wywołań, dziennik wysłanych,
// klient przez atrapę transportu, zgody raz, pole nagrywania skrótu, położenie okna na drugim ekranie. Dane zmyślone.
import Foundation
import Testing
@testable import MOCore

private func snapshotJSON(character: String = "You are calm and brief.", style: String = "Short imperative prompts.",
                          fallbackStyle: Bool = false, hour: Int = 7, week: Int = 214,
                          versions: [[String: Any]] = []) -> [String: Any] {
  [
    "ok": true,
    "layers": [
      ["id": "rules", "editable": false, "text": "Never alone: push, deploy, delete.", "bytes": 34, "max": 0, "fallback": false],
      ["id": "character", "editable": true, "text": character, "path": "/private/tmp/mo-glauka-x/autopilot/characters/glauka/persona.md",
       "bytes": character.utf8.count, "max": 8192, "fallback": false],
      ["id": "style", "editable": true, "text": style, "path": "/private/tmp/mo-glauka-x/autopilot/style/style.md",
       "bytes": style.utf8.count, "max": 16384, "fallback": fallbackStyle],
    ],
    "versions": versions,
    "calls": ["hour": hour, "limit": 20, "week": week],
    "dir": "/private/tmp/mo-glauka-x/autopilot",
  ]
}

private func snap(_ o: [String: Any]) -> GlaukaPromptSnapshot { GlaukaPromptSnapshot.decode(o)! }

private final class Poster: DaemonPoster, @unchecked Sendable {
  var replies: [LocalHTTPResult] = []
  var calls: [(String, [String: Any])] = []
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    calls.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
    completion(replies.isEmpty ? .failed(timeout: false) : replies.removeFirst())
  }
}

private func ok(_ o: [String: Any], _ status: Int = 200) -> LocalHTTPResult {
  .response(status: status, body: try! JSONSerialization.data(withJSONObject: o))
}

@Suite struct GlaukaDeskModelTests {
  @Test func dekodowanieWarstwIWersji() {
    let s = snap(snapshotJSON(fallbackStyle: true, versions: [
      ["id": "20301115T120000000-0-style", "layer": "style", "at": 1_900_000_000_000.0, "bytes": 40],
      ["id": "20301116T120000000-0-character", "layer": "character", "at": 1_900_100_000_000.0, "bytes": 22],
    ]))
    #expect(s.layers.map(\.id) == ["rules", "character", "style"])
    #expect(s.layers.map(\.title) == ["1 · Rules", "2 · Character — Glauka", "3 · Your style"])
    #expect(s.layer("rules")?.editable == false && s.layer("rules")?.note == "from code · read only")
    #expect(s.layer("character")?.note == "persona.md" && s.layer("character")?.max == 8192)
    #expect(s.layer("style")?.fallback == true && s.layer("character")?.fallback == false)
    #expect(s.versions.count == 2 && s.versions[1].layerTitle == "Character")
    var m = GlaukaDeskModel()
    m.apply(snapshot: s)
    #expect(m.versions.first?.layer == "character", "najnowsza na górze")
    #expect(GlaukaPromptSnapshot.decode(["ok": true, "layers": []]) == nil)
    #expect(GlaukaPromptSnapshot.decode(["ok": true]) == nil)
  }

  @Test func licznikWywolan() {
    let s = snap(snapshotJSON(hour: 7, week: 214))
    #expect(s.calls.footer == "Model calls · 7 of 20 this hour · 0 of 400 today")
    #expect(!s.calls.atLimit && GlaukaModelCalls(hour: 20, limit: 20, week: 30).atLimit)
    // Odbiór 2 #14: limit dobowy też zapala stan limitu; brak pól w odpowiedzi = 60/400
    #expect(GlaukaModelCalls(hour: 3, limit: 60, week: 400, day: 400, dayLimit: 400).atLimit)
    #expect(GlaukaPromptSnapshot.decode(["layers": [["id": "rules", "text": "x"]], "calls": [:]])?.calls == GlaukaModelCalls(hour: 0, limit: 60, week: 0))
    var m = GlaukaDeskModel()
    #expect(m.footer == nil)
    m.apply(snapshot: s)
    #expect(m.footer == "Model calls · 7 of 20 this hour · 0 of 400 today")
    #expect(GlaukaModelCalls(hour: 7, limit: 60, week: 99, day: 31, dayLimit: 400).footer == "Model calls · 7 of 60 this hour · 31 of 400 today")
  }

  @Test func stanyZapisu() {
    var m = GlaukaDeskModel()
    m.apply(snapshot: snap(snapshotJSON()))
    m.startEditing("rules")
    #expect(m.editing == nil, "Rules tylko do wglądu")
    m.startEditing("style")
    #expect(m.editing == "style" && m.editors["style"]?.state == .clean)
    let noChange = m.beginSave("style")
    #expect(noChange == false, "bez zmian nic nie wychodzi")
    m.edit("style", text: "Short prompts. Say what to leave untouched.")
    #expect(m.editors["style"]?.state == .dirty && m.editors["style"]?.counter == "43 of 16,384 bytes")
    let begun = m.beginSave("style")
    #expect(begun)
    #expect(m.editors["style"]?.state == .saving && m.editors["style"]?.canSave == false)
    let text = m.confirmSave("style", disk: snap(snapshotJSON()))
    #expect(text == "Short prompts. Say what to leave untouched.")
    m.saveSucceeded("style", snapshot: snap(snapshotJSON(style: text!, versions: [
      ["id": "v1-style", "layer": "style", "at": 1_900_000_000_000.0, "bytes": 25]])))
    #expect(m.editors["style"]?.state == .saved && m.editing == nil && m.versions.count == 1)
    #expect(m.editors["style"]?.base == text)
  }

  @Test func zapisOdrzucony() {
    var m = GlaukaDeskModel()
    m.apply(snapshot: snap(snapshotJSON()))
    m.edit("character", text: String(repeating: "x", count: 8193))
    #expect(m.editors["character"]?.over == true)
    #expect(m.editors["character"]?.state == .rejected("Too long to save. Make it shorter."))
    let over = m.beginSave("character")
    #expect(over == false)
    m.edit("character", text: "Calm.\u{0007}")
    let ctl = m.beginSave("character")
    #expect(m.editors["character"]?.hasControl == true && ctl == false)
    m.edit("character", text: "Calm.\tBrief.\r\nDry.")
    #expect(m.editors["character"]?.hasControl == false, "TAB i CRLF dozwolone (CRLF → LF)")
    let ok1 = m.beginSave("character")
    #expect(ok1)
    m.saveFailed("character", GlaukaDeskFailure.from(status: 413, code: "too-large"))
    #expect(m.editors["character"]?.state == .rejected("Too long to save. Make it shorter."))
    #expect(GlaukaDeskFailure.from(status: 400, code: "control-chars") == .controlChars)
    #expect(GlaukaDeskFailure.from(status: 403, code: nil) == .forbidden)
    #expect(GlaukaDeskFailure.from(status: 404, code: nil) == .oldService)
    #expect(GlaukaDeskFailure.from(status: 404, code: "no-version") == .noVersion)
    m.revert("character")
    #expect(m.editors["character"]?.text == "You are calm and brief." && m.editors["character"]?.state == .clean)
  }

  @Test func konfliktZDyskiem() {
    var m = GlaukaDeskModel()
    m.apply(snapshot: snap(snapshotJSON()))
    m.startEditing("style")
    m.edit("style", text: "Mine.")
    let b1 = m.beginSave("style")
    #expect(b1)
    // W trakcie edycji ktoś zapisał plik w edytorze.
    let c1 = m.confirmSave("style", disk: snap(snapshotJSON(style: "From the editor.")))
    #expect(c1 == nil)
    #expect(m.editors["style"]?.state == .conflict(disk: "From the editor."))
    #expect(m.editors["style"]?.canSave == false)
    m.resolveConflict("style", keepMine: true)
    #expect(m.editors["style"]?.state == .dirty && m.editors["style"]?.text == "Mine." && m.editors["style"]?.base == "From the editor.")
    let b2 = m.beginSave("style")
    let c2 = m.confirmSave("style", disk: snap(snapshotJSON(style: "From the editor.")))
    #expect(b2 && c2 == "Mine.")

    // Odświeżenie przy edycji: zmiana na dysku → konflikt; wybór „z dysku”.
    var n = GlaukaDeskModel()
    n.apply(snapshot: snap(snapshotJSON()))
    n.edit("character", text: "Mine too.")
    n.apply(snapshot: snap(snapshotJSON(character: "Changed outside.")))
    #expect(n.editors["character"]?.state == .conflict(disk: "Changed outside."))
    n.resolveConflict("character", keepMine: false)
    #expect(n.editors["character"]?.text == "Changed outside." && n.editors["character"]?.state == .clean)
    // Bez zmian lokalnych edytor idzie za dyskiem.
    n.apply(snapshot: snap(snapshotJSON(character: "Third.")))
    #expect(n.editors["character"]?.text == "Third." && n.editors["character"]?.state == .clean)
  }

  @Test func uslugaNiedostepnaIStara() {
    var m = GlaukaDeskModel()
    #expect(m.availability == .loading)
    m.apply(promptCapability: nil)
    #expect(m.availability == .unreachable)
    m.apply(promptCapability: false)
    #expect(m.availability == .oldService)
    #expect(GlaukaDeskText.oldService == "Needs a newer modularOS background service.")
    let caps = try! JSONSerialization.data(withJSONObject: ["commander": ["glauka": ["draft": 1, "prompt": 1]]])
    #expect(GlaukaDeskCapability.prompt(fromCapabilities: caps) == true)
    let old = try! JSONSerialization.data(withJSONObject: ["commander": ["glauka": ["draft": 1]]])
    #expect(GlaukaDeskCapability.prompt(fromCapabilities: old) == false)
    #expect(GlaukaDeskCapability.prompt(fromCapabilities: Data("x".utf8)) == nil)
    m.apply(promptCapability: true)
    m.apply(snapshot: snap(snapshotJSON()))
    m.apply(failure: .unreachable)
    #expect(m.availability == .ready && m.notice == GlaukaDeskFailure.unreachable.sentence, "stan z dysku zostaje")
  }

  @Test func dziennikWyslanych() {
    let long = String(repeating: "Fix the expiry check and keep the test unchanged. ", count: 200)
    let items = GlaukaSentItem.decodeList(["ok": true, "entries": [
      ["at": 1_900_000_000_000.0, "to": "Docs", "origin": "look", "outcome": "sent", "edits": 2, "text": "Line one\nLine two"],
      ["at": 1_900_000_100_000.0, "to": "Deck", "origin": "talk", "outcome": "refused", "reason": "busy", "edits": 0, "text": long],
      ["bad": true],
    ]])!
    #expect(items.count == 2)
    #expect(items[0].firstLine() == "Line one" && items[0].originLabel == "Look" && items[0].outcomeLabel == "Sent · 2 edits")
    #expect(items[1].outcomeLabel == "Refused · busy" && items[1].multiline)
    #expect(items[1].firstLine(max: 90).count == 90 && items[1].firstLine(max: 90).hasSuffix("…"))
    var m = GlaukaDeskModel()
    m.apply(sent: [])
    #expect(m.sent == [] && GlaukaDeskText.emptySent.hasPrefix("Nothing sent yet"))
    m.apply(sent: items)
    m.toggle(1)
    #expect(m.expanded == [1])
    m.toggle(1)
    #expect(m.expanded.isEmpty)
  }

  @Test func klientPrzezAtrape() {
    let p = Poster()
    let c = GlaukaDeskClient(poster: p)
    p.replies = [ok(snapshotJSON()), ok(["ok": false, "error": "too-large"], 413), ok(["ok": false, "error": "forbidden"], 403),
                 ok(["ok": true, "entries": []]), .failed(timeout: true)]
    nonisolated(unsafe) var got: [String] = []
    c.get { r in got.append((try? r.get())?.calls.footer ?? "fail") }
    c.save(layer: "style", text: "x") { r in if case let .failure(f) = r { got.append("\(f)") } }
    c.restore(version: "v1-style") { r in if case let .failure(f) = r { got.append("\(f)") } }
    c.sent(limit: 500) { r in got.append("sent \((try? r.get())?.count ?? -1)") }
    c.get { r in if case let .failure(f) = r { got.append("\(f)") } }
    #expect(got == ["Model calls · 7 of 20 this hour · 0 of 400 today", "tooLarge", "forbidden", "sent 0", "unreachable"])
    #expect(p.calls.map(\.0) == ["/api/glauka/prompt", "/api/glauka/prompt", "/api/glauka/prompt", "/api/glauka/sent", "/api/glauka/prompt"])
    #expect(p.calls[0].1["op"] as? String == "get")
    #expect(p.calls[1].1["op"] as? String == "save" && p.calls[1].1["layer"] as? String == "style")
    #expect(p.calls[2].1["version"] as? String == "v1-style")
    #expect(p.calls[3].1["limit"] as? Int == 100, "limit ≤ 100")
  }

  @Test func zgodyRaz() {
    let none: [GlaukaConsentItem: GlaukaConsentStatus] = [:]
    #expect(GlaukaConsent.rows(none).map(\.item.title) == ["Microphone", "Speech Recognition", "Screen Recording"])
    let allAllow = GlaukaConsent.rows(none).allSatisfy { $0.button == .allow }
    #expect(allAllow)
    #expect(GlaukaConsent.needsSheet(none, shownBefore: false))
    #expect(!GlaukaConsent.needsSheet(none, shownBefore: true), "arkusz raz")
    let all: [GlaukaConsentItem: GlaukaConsentStatus] = [.microphone: .allowed, .speech: .allowed, .screen: .allowed]
    #expect(!GlaukaConsent.needsSheet(all, shownBefore: false))
    var s = all
    s[.screen] = .needsRelaunch
    #expect(GlaukaConsent.needsRelaunch(s) && GlaukaConsent.relaunchSentence.contains("restarts"))
    #expect(GlaukaConsent.ready(.talk, s) && !GlaukaConsent.ready(.look, s))
    s[.microphone] = .denied
    #expect(GlaukaConsent.rows(s)[0].button == .openSettings && GlaukaConsent.rows(s)[2].button == .none)
    #expect(GlaukaDeskPrefs.noImage(serviceLook: "image", neverSendImages: true))
    #expect(!GlaukaDeskPrefs.noImage(serviceLook: "image", neverSendImages: false))
    let d = UserDefaults(suiteName: "glauka-desk-test-\(UUID().uuidString)")!
    let prefs = GlaukaDeskPrefs(defaults: d)
    #expect(!prefs.neverSendImages && !prefs.consentShown && prefs.deskFrame == nil)
    prefs.neverSendImages = true
    prefs.deskFrame = CGRect(x: 1600, y: 100, width: 760, height: 640)
    #expect(prefs.neverSendImages && prefs.deskFrame == CGRect(x: 1600, y: 100, width: 760, height: 640))
  }

  @Test func poleNagrywaniaSkrotu() {
    #expect(GlaukaShortcutKeys.record(keyCode: 0x09, option: true, command: false, control: false, shift: false) == .ok(.optionV))
    #expect(GlaukaShortcutKeys.record(keyCode: 0x09, option: false, command: false, control: false, shift: true) == .needsModifier)
    #expect(GlaukaShortcutKeys.record(keyCode: 0x06, option: false, command: true, control: false, shift: false) == .reserved)
    #expect(GlaukaShortcutKeys.record(keyCode: 0x7A, option: true, command: false, control: false, shift: false) == .unsupportedKey)
    guard case let .ok(k) = GlaukaShortcutKeys.record(keyCode: 0x28, option: true, command: false, control: true, shift: false) else {
      Issue.record("⌃⌥K"); return
    }
    #expect(k.display == "⌃⌥K" && k.storage == "ctrl+opt+k")
    #expect(GlaukaHotkey.parse("ctrl+opt+k") == k, "skrót z pola przeżywa zapis ustawień")
    #expect(GlaukaHotkey.parse("cmd+z") == nil && GlaukaHotkey.parse("opt+v") == .optionV)
    let w = WidgetSettings.decode(Data(#"{"lookHotkey":"ctrl+opt+k"}"#.utf8))
    #expect(w.lookHotkey == k)
    #expect(k.takesCharacterSentence(typed: "k") == nil, "⌃ nie wpisuje tekstu")
    #expect(GlaukaHotkey.optionV.takesCharacterSentence(typed: "√") == "⌥V types √ on this keyboard. Glauka takes it now. Change in Settings.")
  }

  @Test func oknoNaDrugimEkranie() {
    let main = CGRect(x: 0, y: 0, width: 1512, height: 944), second = CGRect(x: 1512, y: 0, width: 2560, height: 1415)
    let size = CGSize(width: 760, height: 640)
    let f = GlaukaDeskPlacement.frame(size: size, saved: nil, screens: [main, second], mouse: CGPoint(x: 2000, y: 500))
    #expect(second.contains(f) && f.size == size)
    let saved = CGRect(x: 1700, y: 200, width: 760, height: 640)
    #expect(GlaukaDeskPlacement.frame(size: size, saved: saved, screens: [main, second], mouse: .zero) == saved)
    // Drugi ekran odłączony: okno wraca na ekran z kursorem.
    let back = GlaukaDeskPlacement.frame(size: size, saved: saved, screens: [main], mouse: CGPoint(x: 10, y: 10))
    #expect(main.contains(back))
    let tiny = GlaukaDeskPlacement.frame(size: size, saved: nil, screens: [CGRect(x: 0, y: 0, width: 600, height: 500)], mouse: .zero)
    #expect(tiny.width == 600 && tiny.height == 500)
  }

  // MARK: Galeria 1A — okno „Agent Gallery” (projekt §2)

  @Test func galeriaCzteryZakladki() {
    #expect(GlaukaDeskTab.allCases.map(\.title) == ["Agents", "Your prompts", "Vault", "Work", "Sent"])
    #expect(GlaukaDeskModel().tab == .agents)
    #expect(GlaukaDeskTab.agents.emptyNote == nil && GlaukaDeskTab.sent.emptyNote == nil)
    #expect(GlaukaDeskTab.prompts.emptyNote?.hasSuffix(GlaukaDeskText.oldService) == true)
    #expect(GlaukaDeskTab.vault.emptyNote?.hasSuffix(GlaukaDeskText.oldService) == true)
    #expect(GlaukaDeskText.title == "Agent Gallery")
  }

  @Test func galeriaCopyPath() {
    #expect(GlaukaCopyPath.full("~/.modular-context/glauka", home: "/Users/x") == "/Users/x/.modular-context/glauka")
    #expect(GlaukaCopyPath.full("/tmp/a", home: "/Users/x") == "/tmp/a")
    #expect(GlaukaCopyPath.full("~", home: "/Users/x") == "/Users/x")
    #expect(GlaukaCopyPath.label(copiedAt: nil, now: 5) == "Copy path")
    #expect(GlaukaCopyPath.label(copiedAt: 1_000, now: 2_199) == "Copied")
    #expect(GlaukaCopyPath.label(copiedAt: 1_000, now: 2_200) == "Copy path")
  }
}
