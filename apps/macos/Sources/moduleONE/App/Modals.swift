// Alerty, panele plików i arkusze aplikacji: jedna droga przez `WindowRegistry` (`modal` i `sheet`). Gołe `runModal`
// w nieaktywnej aplikacji paska menu potrafiło stanąć pod cudzym oknem albo poza bieżącym pulpitem i zablokować całą
// aplikację bez śladu na ekranie (#343); arkusz przy oknie schowanym pod cudzą aplikacją był niewidoczny, a okno
// zablokowane. Tu: alert i panel modalny dostają kroki `WindowRaise.modalSteps` (wymuszona aktywacja od człowieka,
// bieżący pulpit, `orderFrontRegardless`), arkusz najpierw wysuwa okno-rodzica. Plik nie woła aktywacji ani `stage*`
// sam; strażnik źródeł (`TestRunTests`) pilnuje, że `runModal` / `beginSheetModal` / `beginSheet` stoją tylko tutaj.
//
// W przebiegu testów nic nie trafia na ekran i nic nie blokuje: odpowiedź daje atrapa (`sources.respond`), a bez niej
// `.abort` (anulowanie), arkusz się nie zaczyna. Tylko wątek główny.
import Cocoa

/// Rodzaj okna modalnego do dziennika (`lifecycle.window raise what=…`) i do atrap testów.
enum ModalKind: String, CaseIterable {
  case quitBusy, relaunchBusy, relaunchFailed, screenshotRelaunch, updateBusy, multiplayerRemove, glaukaDeletePrompts,
       moveToApplications, learnDelete, openPanel, savePanel
}

enum Modals {
  struct Sources {
    /// Odpowiedź atrapy (testy); nil = prawdziwe okno (poza przebiegiem testów).
    var respond: ((ModalKind) -> NSApplication.ModalResponse)?
  }
  static var sources = Sources()
  /// Okna modalne, które przebieg testów pominął (w kolejności).
  private(set) static var skipped: [ModalKind] = []

  /// Odpowiedź bez okna: atrapa albo `.abort` w przebiegu testów; nil = pokaż prawdziwe okno.
  private static func stand(in k: ModalKind) -> NSApplication.ModalResponse? {
    if let f = sources.respond { skipped.append(k); return f(k) }
    guard TestRun.isActive else { return nil }
    skipped.append(k)
    return .abort
  }

  /// Alert modalny (`runModal`) na wierzchu bieżącego pulpitu.
  @discardableResult
  static func run(_ a: NSAlert, _ k: ModalKind) -> NSApplication.ModalResponse {
    if let r = stand(in: k) { return r }
    return WindowRegistry.shared.modal(a.window, what: k.rawValue) { a.runModal() }
  }

  /// Panel otwierania albo zapisu (`NSOpenPanel` dziedziczy po `NSSavePanel`) jako okno modalne.
  static func run(_ p: NSSavePanel, _ k: ModalKind = .openPanel) -> NSApplication.ModalResponse {
    if let r = stand(in: k) { return r }
    return WindowRegistry.shared.modal(p, what: k.rawValue) { p.runModal() }
  }

  /// Alert jako arkusz okna `host` (rodzic najpierw na wierzch).
  static func sheet(_ a: NSAlert, on host: NSWindow, _ k: ModalKind,
                    done: @escaping (NSApplication.ModalResponse) -> Void) {
    if let r = stand(in: k) { return done(r) }
    WindowRegistry.shared.sheet(on: host, what: k.rawValue) { a.beginSheetModal(for: host, completionHandler: done) }
  }

  /// Alert jako arkusz okna `host` bez odpowiedzi (sam komunikat).
  static func sheet(_ a: NSAlert, on host: NSWindow, _ k: ModalKind) {
    sheet(a, on: host, k) { _ in }
  }

  /// Panel otwierania albo zapisu jako arkusz okna `host` (rodzic najpierw na wierzch).
  static func sheet(_ p: NSSavePanel, on host: NSWindow, _ k: ModalKind = .openPanel,
                    done: @escaping (NSApplication.ModalResponse) -> Void) {
    if let r = stand(in: k) { return done(r) }
    WindowRegistry.shared.sheet(on: host, what: k.rawValue) { p.beginSheetModal(for: host, completionHandler: done) }
  }

  /// Własne okno jako arkusz okna `host` (np. „Delete everything…”); zamyka je właściciel arkusza.
  static func sheet(_ s: NSWindow, on host: NSWindow, _ k: ModalKind) {
    if stand(in: k) != nil { return }
    WindowRegistry.shared.sheet(on: host, what: k.rawValue) { host.beginSheet(s) }
  }

  /// Alert jako arkusz przy oknie `host`, a bez okna jako alert modalny na bieżącym pulpicie.
  static func present(_ a: NSAlert, on host: NSWindow?, _ k: ModalKind,
                      done: @escaping (NSApplication.ModalResponse) -> Void) {
    if let host { return sheet(a, on: host, k, done: done) }
    done(run(a, k))
  }
}
