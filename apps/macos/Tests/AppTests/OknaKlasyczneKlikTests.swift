// Trzy okna w prostym stylu, klikane prawdziwą drogą: okno powstaje funkcją, którą tworzy je aplikacja
// (`LearnDeleteSheet.makeWindow`, `GitUpdater.makeWindow`, `ReportWindow(controller:)`), kapsułki naciska prawdziwe
// zdarzenie myszy (wciśnięcie i puszczenie w środku kapsułki, położenie z obrazu, który okno rysuje), klawisze idą
// prawdziwymi zdarzeniami `keyDown` do okna. Sprawdza twarde linie:
//   · usunięcie (Learn › „Delete everything…”), restart i aktualizacja („Update modularOS”) oraz wysyłka zgłoszenia
//     („Report a problem”) ruszają wyłącznie po kliknięciu: Enter, Enter z klawiatury numerycznej, spacja, ⌘Enter,
//     Tab i `⌘⌫` niczego nie uruchamiają;
//   · `esc` robi tylko wyjście bez skutku (Cancel, Later);
//   · zgłoszenie: przed kliknięciem „Send” do usługi idzie tylko podgląd, a po kliknięciu jedna wysyłka.
// Okna przezroczyste (`TestRun`), nic na porty usługi, nic w katalogu domowym, żadnego dźwięku.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor private func settle(_ w: NSWindow) {
  for _ in 0..<8 { w.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
}

/// Kapsułki stopki (od lewej) odczytane z obrazu okna: stopka stoi przy dolnej krawędzi, kapsułki to długie poziome
/// odcinki koloru innego niż tło (wypełnienie albo krawędź obrysu). Drzewo dostępności SwiftUI w procesie testów jest
/// puste, więc położenie bierzemy z tego, co okno naprawdę rysuje.
@MainActor private func footer(_ w: NSWindow) -> [NSRect] {
  settle(w)
  guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return [] }
  v.cacheDisplay(in: v.bounds, to: rep)
  let scale = CGFloat(rep.pixelsWide) / v.bounds.width
  func lum(_ x: Int, _ y: Int) -> CGFloat {
    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
    return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
  }
  var rows: [(runs: [ClosedRange<Int>], y: CGFloat)] = []
  for yPt in stride(from: CGFloat(8), through: 70, by: 0.5) {
    let py = rep.pixelsHigh - 1 - Int(yPt * scale)
    guard py >= 0, py < rep.pixelsHigh else { continue }
    let bg = lum(Int(4 * scale), py)
    var runs: [ClosedRange<Int>] = [], from: Int?
    for px in 0..<rep.pixelsWide {
      let on = abs(lum(px, py) - bg) > 0.08
      if on, from == nil { from = px }
      if !on, let f = from { if CGFloat(px - f) / scale >= 30 { runs.append(f...(px - 1)) }; from = nil }
    }
    if let f = from, CGFloat(rep.pixelsWide - f) / scale >= 30 { runs.append(f...(rep.pixelsWide - 1)) }
    rows.append((runs, yPt))
  }
  let most = rows.map(\.runs.count).max() ?? 0
  let band = rows.filter { $0.runs.count == most && most > 0 }
  guard let lo = band.map(\.y).min(), let hi = band.map(\.y).max(), let first = band.first else { return [] }
  return first.runs.map { r in NSRect(x: CGFloat(r.lowerBound) / scale, y: lo, width: CGFloat(r.count) / scale, height: max(1, hi - lo)) }
}

/// Prawdziwe kliknięcie myszą (wciśnięcie i puszczenie) w środek prostokąta w układzie okna.
@MainActor private func click(_ w: NSWindow, at r: NSRect) {
  let p = NSPoint(x: r.midX, y: r.midY)
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                     pressure: type == .leftMouseDown ? 1 : 0) else { return }
    w.sendEvent(e)
    RunLoop.current.run(until: Date().addingTimeInterval(0.03))
  }
  settle(w)
}

/// Klawisz drogą aplikacji: najpierw skróty okna, potem zdarzenie do okna.
@MainActor private func send(_ w: NSWindow, _ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
  guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: w.windowNumber, context: nil, characters: chars,
                                 charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
  if !w.performKeyEquivalent(with: e) { w.sendEvent(e) }
  RunLoop.current.run(until: Date().addingTimeInterval(0.03))
}

/// Enter, Enter z klawiatury numerycznej, spacja, ⌘Enter (obie klawiatury), Tab i `⌘⌫`.
@MainActor private func plainKeys(_ w: NSWindow) {
  for (chars, code, mods) in [("\r", UInt16(36), NSEvent.ModifierFlags()), ("\u{3}", 76, []), (" ", 49, []),
                              ("\r", 36, [.command]), ("\u{3}", 76, [.command]), ("\t", 48, []),
                              ("\u{8}", 51, [.command])] {
    send(w, chars, code, mods)
  }
}

@Suite(.serialized) @MainActor struct OknaKlasyczneKlikTests {
  // MARK: decyzje klawiszy (czyste funkcje)

  /// Okna w prostym stylu: z klawiatury tylko `esc` (bez powtórzenia) i ⌘W; nic, co usuwa albo restartuje.
  @Test func klawiszeNieUsuwajaINieRestartuja() {
    for k in [LearnDelete.Key.enter, .space, .commandDelete, .up, .down, .other] {
      #expect(LearnDelete.windowKey(k, isRepeat: false) == .none, "\(k)")
    }
    #expect(LearnDelete.windowKey(.escape, isRepeat: false) == .cancel)
    #expect(LearnDelete.windowKey(.escape, isRepeat: true) == .none)
    for k in [UpdateKey.enter, .space, .tab, .commandEnter, .up, .down, .other] {
      #expect(UpdateKeys.classic(k, isRepeat: false, escape: .later) == nil, "\(k)")
    }
    #expect(UpdateKeys.classic(.escape, isRepeat: false, escape: .later) == .perform(.later))
    #expect(UpdateKeys.classic(.escape, isRepeat: true, escape: .later) == nil)
    #expect(UpdateKeys.classic(.commandW, isRepeat: false, escape: .later) == .close)
    #expect(UpdateKeys.press(UpdateRow(.restartNow, "Restart now", deliberate: true)) == .perform(.restartNow))
    #expect(UpdateKeys.press(UpdateRow(.updatePlugin, "Updating the plugin…", enabled: false)) == nil)
  }

  /// Przycisk usuwania nazywa to, co zniknie; zdania pomocy są te same co w dawnym widoku.
  @Test func learnDeleteSlowaPrzycisku() {
    var m = LearnDelete(notesCount: 29, workCount: 8)
    #expect(m.deleteTitle == "Delete notes")
    m.set(1, true)
    #expect(m.deleteTitle == "Delete notes and work history" && m.confirm() == .delete(notes: true, work: true))
    m.set(0, false)
    #expect(m.deleteTitle == "Delete work history" && m.confirm() == .delete(notes: false, work: true))
    #expect(m.notesHelp == "29 notes Glauka wrote (topics, preferences, decisions) and your saved prompts.")
    #expect(m.workHelp == "8 entries: what your finished agents did, by project. Kept for 180 days.")
  }

  // MARK: Learn › „Delete everything…”

  /// Pada, gdy Enter, spacja albo `⌘⌫` znowu usuwają, gdy klik w przycisk usuwania przestaje działać albo gdy `esc`
  /// usuwa zamiast zamknąć.
  @Test func learnDeleteTylkoKlikiem() throws {
    var got: [LearnDelete.Outcome] = []
    let w = LearnDeleteSheet.makeWindow(model: LearnDelete(notesCount: 3, workCount: 2)) { got.append($0) }
    w.stageKeyAndFront()
    defer { w.close() }
    plainKeys(w)
    #expect(got.isEmpty, "klawisz usunął: \(got)")
    let b = footer(w)
    #expect(b.count == 2, "stopka: Cancel i przycisk usuwania, znaleziono \(b)")
    click(w, at: try #require(b.last))
    #expect(got == [.delete(notes: true, work: false)], "klik w „Delete notes”: \(got)")

    var esc: [LearnDelete.Outcome] = []
    let w2 = LearnDeleteSheet.makeWindow(model: LearnDelete(notesCount: 3, workCount: 2)) { esc.append($0) }
    w2.stageKeyAndFront()
    defer { w2.close() }
    send(w2, "\u{1b}", 53)
    send(w2, "\u{1b}", 53)
    #expect(esc == [.cancel], "esc zamyka raz i nic nie usuwa: \(esc)")

    var cancel: [LearnDelete.Outcome] = []
    let w3 = LearnDeleteSheet.makeWindow(model: LearnDelete(notesCount: 3, workCount: 2)) { cancel.append($0) }
    w3.stageKeyAndFront()
    defer { w3.close() }
    click(w3, at: try #require(footer(w3).first))
    #expect(cancel == [.cancel], "klik w Cancel: \(cancel)")
  }

  /// Bez wyboru zakresu przycisk usuwania jest wygaszony: klik nic nie usuwa.
  @Test func learnDeleteBezWyboruNicNieUsuwa() throws {
    var m = LearnDelete(notesCount: 3, workCount: 2)
    m.set(0, false)
    #expect(m.deleteTitle == nil && m.confirm() == .none)
    var got: [LearnDelete.Outcome] = []
    let w = LearnDeleteSheet.makeWindow(model: m) { got.append($0) }
    w.stageKeyAndFront()
    defer { w.close() }
    let b = footer(w)
    #expect(b.count == 2, "\(b)")
    click(w, at: try #require(b.last))
    #expect(got.isEmpty, "wygaszony przycisk usunął: \(got)")
  }

  // MARK: „Update modularOS”

  /// Pytanie o restart: Enter, spacja, ⌘Enter, Tab nic nie robią; `esc` = „Later”; jeden klik w „Restart now” restartuje.
  /// Pada po powrocie przycisku domyślnego na Enter albo fokusu klawiatury na „Restart now”.
  @Test func restartTylkoKlikiem() throws {
    var got: [String] = []
    let m = GitUpdateModel(.restart(.update(changes: 2, impact: RestartImpact(working: 1, waiting: 0, tasks: 0))))
    let w = GitUpdater.makeWindow(model: m) { got.append("\($0)") }
    w.stageKeyAndFront()
    defer { w.close() }
    plainKeys(w)
    #expect(got.isEmpty, "klawisz uruchomił akcję: \(got)")
    send(w, "\u{1b}", 53)
    #expect(got == ["later"], "esc = Later: \(got)")
    got.removeAll()
    let b = footer(w)
    #expect(b.count == 2, "Later i Restart now, znaleziono \(b)")
    click(w, at: try #require(b.last))
    #expect(got == ["restartNow"], "klik w Restart now: \(got)")
  }

  /// Potwierdzenie aktualizacji: Enter i spacja nie startują aktualizacji; klik w „Update and Restart” tak.
  @Test func aktualizacjaTylkoKlikiem() throws {
    var got: [String] = []
    let check = GitUpdateCheck(state: .available, installed: "a1b2c3d", target: "c4f81d6", changes: 1,
                               titles: ["c4f81d6 Fix: hooks status after sleep"])
    let w = GitUpdater.makeWindow(model: GitUpdateModel(.confirm(check))) { got.append("\($0)") }
    w.stageKeyAndFront()
    defer { w.close() }
    plainKeys(w)
    #expect(got.isEmpty, "klawisz uruchomił akcję: \(got)")
    let b = footer(w)
    #expect(b.count == 2, "Not Now i Update and Restart, znaleziono \(b)")
    click(w, at: try #require(b.last))
    #expect(got == ["update"], "klik w Update and Restart: \(got)")
  }

  // MARK: „Report a problem”

  /// Wysyłka wyłącznie kliknięciem w „Send”: ⌘Enter, Enter i spacja (w polu i poza nim) nic nie wysyłają; przed
  /// kliknięciem do usługi idzie tylko podgląd. Pada, gdy klawisz wysyłki wraca albo klik przestaje wysyłać.
  @Test func zgloszenieTylkoKlikiem() throws {
    let svc = ReportAtrapa()
    let c = svc.controller()
    let rw = ReportWindow(controller: c)
    let w = rw.window
    w.stageKeyAndFront()
    defer { w.close() }
    c.start()
    c.setText("The widget stayed open after I answered.")
    settle(w)
    plainKeys(w)
    w.makeFirstResponder(nil)
    plainKeys(w)
    #expect(svc.sends == 0, "klawisz wysłał zgłoszenie")
    #expect(svc.paths.allSatisfy { $0 == "/api/feedback/preview" }, "\(svc.paths)")
    #expect(c.key(MPKeyEvent(.enter, command: true)), "⌘↵ pochłonięte bez skutku")
    #expect(svc.sends == 0)
    let b = footer(w)
    #expect(b.count == 2, "Cancel i Send, znaleziono \(b)")
    click(w, at: try #require(b.last))
    #expect(svc.sends == 1, "klik w Send nie wysłał: \(svc.paths)")
    #expect(c.state.phase == .sent(code: "MO-7F3K9Q"), "\(c.state.phase)")
  }
}

/// Usługa w pamięci dla formularza zgłoszenia: podgląd z treścią z żądania (bez maski), wysyłka odpowiada „sent”.
private final class ReportAtrapa: TelemetryTransport {
  var paths: [String] = []
  var sends: Int { paths.filter { $0 == "/api/feedback" }.count }

  func get(path: String, completion: @escaping (Int?, Data) -> Void) { completion(200, Data(#"{"ok":true,"reports":{}}"#.utf8)) }
  func postJSON(path: String, body: Data, completion: @escaping (Int?) -> Void) { completion(202) }
  func postJSONBody(path: String, body: Data, completion: @escaping (Int?, Data) -> Void) {
    paths.append(path)
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    if path == "/api/feedback/preview" {
      let msg = o["message"] as? String ?? ""
      let props: [String: TelemetryJSON] = [
        "kind": .string(o["kind"] as? String ?? ""), "message": .string(msg), "has_diagnostics": .bool(o["attach"] as? Bool ?? false),
        "feedback_code": .string(o["code"] as? String ?? ""), "entry": .string(o["entry"] as? String ?? ""),
        "linked_install": .bool(o["linked"] as? Bool ?? false),
      ]
      let r: [String: Any] = ["ok": true, "active": true, "gateOpen": true, "properties": TelemetryJSON.object(props).foundation,
                              "digest": TelemetrySealer.propsDigest(props), "message": msg, "masked": 0]
      completion(200, try! JSONSerialization.data(withJSONObject: r))
      return
    }
    completion(202, try! JSONSerialization.data(withJSONObject: ["ok": true, "outcome": "sent"]))
  }

  final class Mem: SecretStore {
    var items: [String: Data] = [:]
    func read(account: String) -> SecretRead { items[account].map { .found($0) } ?? .missing }
    func replace(account: String, label: String, data: Data) -> Bool { items[account] = data; return true }
    func update(account: String, data: Data) -> Bool { items[account] = data; return true }
    func delete(account: String) -> Bool { items[account] = nil; return true }
  }

  final class Ledger: ReportLedgerStore {
    var d: [String: [String]] = [:]
    func strings(_ key: String) -> [String] { d[key] ?? [] }
    func set(_ value: [String], _ key: String) { d[key] = value }
  }

  func controller() -> ReportFormController {
    let vault = TelemetryVault(store: Mem(), random: { Data(repeating: 9, count: $0) })
    _ = vault.sealKey(create: true)
    let files = TelemetryFiles(dir: FileManager.default.temporaryDirectory
      .appendingPathComponent("mo-okna-klik-\(UUID().uuidString)/telemetry").path)
    let client = TelemetryReportClient(transport: self, vault: vault, files: files, ledger: ReportLedger(store: Ledger()),
                                       lastKnownActive: { true },
                                       scrub: TelemetryScrubContext(homes: ["/tmp/atrapa-home"], userNames: ["sam"], hostNames: []))
    var t = 10_000
    return ReportFormController(entry: .widgetMenu, client: client, code: "MO-7F3K9Q", nowMs: { t += 1_500; return t },
                                formatTime: { _ in "15:02" })
  }
}
