// Uprząż próby aktualizacji jednym przyciskiem (scripts/test-aktualizacja-e2e.sh): PRAWDZIWA klasa `GitUpdater`
// (wszystkie źródła celu moduleONE poza main.swift), uruchomiona jako bundel w atrapie Aplikacji przez `env -i … open`.
// Tryby (pierwszy argument):
//   klik         „Check for Updates…” (checkNow(manual:)) → okno potwierdzenia → to samo wywołanie co przycisk
//                „Update and Restart” (`perform(.update)`) → postęp → na „@@ zamknij” aplikacja kończy się sama
//                (NSApp.terminate), resztę robi skrypt.
//   po-restarcie `GitUpdater.start()` → ekran wyniku z ostatnia.json.
//   blad         klik, ale start ma paść (próba ustawia warunki); oczekiwany ekran błędu z logiem.
// Każdy ekran: zrzut PNG do $MO_E2E_OUT i kontrola, że okno mieści całą treść (16.11: ucięty przycisk).
import AppKit
import MOCore
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let mode = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) ?? "klik"
let out = ProcessInfo.processInfo.environment["MO_E2E_OUT"] ?? "/private/tmp"
let g = GitUpdater.shared
var bledy = 0
func say(_ s: String) { print("e2e[\(mode)] \(s)") }
func fail(_ s: String) { bledy += 1; say("FAIL \(s)") }

typealias CI = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
let ci: CI? = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
  .flatMap { dlsym($0, "CGWindowListCreateImage") }.map { unsafeBitCast($0, to: CI.self) }

func screenName(_ s: GitUpdateScreen) -> String {
  switch s {
  case .confirm: return "potwierdzenie"
  case .progress: return "postep"
  case .failed: return "blad"
  case .done: return "gotowe"
  case .message: return "komunikat"
  }
}

/// Okno mieści treść (przyciski widoczne) + zrzut.
func check(_ tag: String) {
  guard let w = g.currentWindow, let host = w.contentView else { fail("\(tag): brak okna"); return }
  host.layoutSubtreeIfNeeded()
  let need = NSHostingView(rootView: GitUpdateView(model: GitUpdateModel(g.currentScreen)) { _ in }).fittingSize.height
  let have = host.frame.height
  if have + 0.5 < need { fail("\(tag): okno \(Int(have)) pt < treść \(Int(need)) pt (przyciski ucięte)") }
  else { say("\(tag): okno \(Int(have)) pt mieści treść \(Int(need)) pt") }
  if let f = ci, let img = f(.null, 1 << 3, UInt32(w.windowNumber), 1)?.takeRetainedValue(),
     let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
    try? png.write(to: URL(fileURLWithPath: "\(out)/\(mode)-\(tag).png"))
  }
}

func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
func finish() { say(bledy == 0 ? "OK" : "\(bledy) błędów"); exit(bledy == 0 ? 0 : 1) }

NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
  say("zamknięcie na prośbę aktualizatora (@@ zamknij) — stage \(screenName(g.currentScreen))")
  if case let .progress(p, _) = g.currentScreen, !p.quitRequested { fail("zamknięcie bez @@ zamknij") }
  fflush(stdout)
}

func klik(expectFailure: Bool) {
  guard g.enabled else { fail("GitUpdater wyłączony (bramka) — bundel poza MO_UPDATE_APPS_DIR albo bez skryptu/BUILDINFO"); finish(); return }
  say("PATH procesu: \(ProcessInfo.processInfo.environment["PATH"] ?? "-")")
  g.checkNow(manual: true)
  var waited = 0.0
  func waitConfirm() {
    if case let .confirm(c) = g.currentScreen, g.currentWindow?.isVisible == true {
      say("potwierdzenie: \(c.changes.map(String.init) ?? "?") zmian, tytuły: \(c.titles.prefix(3).joined(separator: " | "))")
      if c.titles.isEmpty { fail("potwierdzenie bez tytułów commitów") }
      check("1-potwierdzenie")
      after(0.5) { clickUpdate(expectFailure: expectFailure) }
      return
    }
    if case let .message(t, x) = g.currentScreen, !g.checking, g.lastCheck != nil {
      fail("zamiast potwierdzenia komunikat: \(t) — \(x) (sprawdzenie: \(g.lastCheck.map { "\($0.state.rawValue) \($0.errorClass ?? "")" } ?? "-"))")
      check("1-komunikat"); finish(); return
    }
    waited += 0.5
    if waited > 150 { fail("brak potwierdzenia po 150 s"); finish(); return }
    after(0.5, waitConfirm)
  }
  waitConfirm()
}

func clickUpdate(expectFailure: Bool) {
  g.perform(.update)                                   // to samo wywołanie co przycisk „Update and Restart”
  guard case .progress = g.currentScreen, g.currentWindow?.isVisible == true else {
    fail("po kliknięciu nie ma od razu okna postępu (\(screenName(g.currentScreen)))"); finish(); return
  }
  say("po kliknięciu: okno postępu od razu")
  after(0.4) { if case .progress = g.currentScreen { check("2-postep-start") } }   // po jednym przebiegu układu okna
  var last: GitUpdateStage?
  var shotBuild = false
  let t0 = Date()
  func poll() {
    switch g.currentScreen {
    case let .progress(p, est):
      if p.stage != last { last = p.stage; say("etap \(p.stage?.rawValue ?? "-") · \(est)") }
      if p.stage == .building, !shotBuild, Date().timeIntervalSince(t0) > 5 { shotBuild = true; check("3-postep-budowa") }
    case let .failed(s, cls, log, lines):
      check("4-blad")
      say("błąd: \(cls) · \(s) · log \(log) · \(lines.count) wierszy")
      if !expectFailure { fail("aktualizacja nie przeszła") }
      else {
        if log.isEmpty || !FileManager.default.fileExists(atPath: log) { fail("ekran błędu bez istniejącego logu") }
        if !log.contains("/Library/Logs/modular-context/aktualizacja-") { fail("log poza ~/Library/Logs/modular-context") }
      }
      finish(); return
    default:
      say("ekran \(screenName(g.currentScreen))")
    }
    if Date().timeIntervalSince(t0) > 1800 { fail("limit 30 min"); finish(); return }
    after(1, poll)
  }
  poll()
}

switch mode {
case "klik": after(0.2) { klik(expectFailure: false) }
case "blad": after(0.2) { klik(expectFailure: true) }
case "po-restarcie":
  after(0.2) {
    g.start()
    after(4) {
      if case let .done(o, _) = g.currentScreen { say("po restarcie: \(GitUpdateCopy.doneSentence(to: o.to, changes: o.changes))") }
      else { fail("po restarcie ekran \(screenName(g.currentScreen)) zamiast gotowe") }
      check("5-gotowe")
      finish()
    }
  }
default: say("nieznany tryb"); exit(2)
}
app.run()
