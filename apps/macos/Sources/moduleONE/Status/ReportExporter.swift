// Raport diagnostyczny ze Stanu (D3 v2 §6.2, K0-32; WP2-16): **Stan** (`DiagnosticReport` z MOCore — JSON
// `moduleone-diagnostics/1` i wersja tekstowa z tymi samymi wierszami) **+ 400 ostatnich linii logu po redakcji**
// (`LogTail` scala `moduleone-app.log`, `dockd.log`, `dockd.stderr.log` po czasie; `Redaction`: `~`, `<user>`,
// `<owner>`, sekrety, tytuły okien i tekst spod palca ze starych formatów). Bez treści poleceń, transkrypcji, audio,
// zrzutów, tytułów sesji i okien; imię właściciela tylko jako `ownerNameSet`.
//
// „Kopiuj raport” — tekst do schowka. „Zapisz raport…” — `NSSavePanel` (domyślnie Biurko,
// `moduleONE-raport-RRRRMMDD-HHMM.zip`), w katalogu tymczasowym `raport.txt` + `raport.json`, potem
// `/usr/bin/ditto -c -k` do wybranego pliku (argv bez powłoki), katalog tymczasowy usuwany. „Napisz do wsparcia” —
// szkic maila (`NSSharingService(.composeEmail)`, adres `AppConfig.supportEmail`, załącznik = zapisany raport);
// wysyła użytkownik. Log: tylko klasy wyników, bez ścieżek.
import AppKit
import MOCore
import UniformTypeIdentifiers

enum ReportExporter {
  /// Raport z bieżącego Stanu.
  static func make(_ model: StatusModel = .shared) -> DiagnosticReport {
    let paths = StatusModel.supervisor?.paths ?? AppConfig.paths
    let lines = LogTail.tail(files: [(.app, AppLog.path), (.daemon, paths.daemonLog), (.daemonStderr, paths.daemonStderrLog)])
    let redaction = Redaction(home: NSHomeDirectory(), userName: NSUserName(), ownerName: model.ownerNameForRedaction)
    let info = Bundle.main.infoDictionary ?? [:]
    // WP-ONBOARDING2 §4.1: „Is it working” na początku raportu (grupa `health`), potem szczegóły.
    return DiagnosticReport.make(rows: model.healthRows + model.rows, log: lines, redaction: redaction,
                                 buildInfo: BuildInfoLoad.load(resourcesDirectory: Bundle.main.resourceURL),
                                 appVersion: info["CFBundleShortVersionString"] as? String,
                                 appBuild: info["CFBundleVersion"] as? String, projectCount: nil,
                                 generatedAt: Date().timeIntervalSince1970 * 1000)
  }

  /// „Kopiuj raport”.
  static func copy(_ model: StatusModel = .shared) {
    let r = make(model)
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(r.text(), forType: .string)
    log("stan: raport skopiowany (\(r.rows.count) wierszy, \(r.log.count) linii logu)")
  }

  /// „Zapisz raport…”: panel zapisu przy oknie Stanu; `done(url)` po spakowaniu (nil = anulowane albo błąd).
  static func save(_ model: StatusModel = .shared, from window: NSWindow?, done: ((URL?) -> Void)? = nil) {
    let r = make(model)
    let panel = NSSavePanel()
    panel.nameFieldStringValue = DiagnosticReport.fileName(at: Date())
    panel.allowedContentTypes = [.zip]
    panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    let finish: (NSApplication.ModalResponse) -> Void = { resp in
      guard resp == .OK, let url = panel.url else { done?(nil); return }
      zip(r, to: url) { ok in
        log("stan: raport zapisany — \(ok ? "ok" : "błąd")")
        done?(ok ? url : nil)
      }
    }
    if let window { Modals.sheet(panel, on: window, .savePanel, done: finish) } else { finish(Modals.run(panel, .savePanel)) }
  }

  /// „Napisz do wsparcia”: raport do pliku tymczasowego, szkic maila z załącznikiem (wysyła użytkownik).
  static func mailSupport(_ model: StatusModel = .shared) {
    guard let address = AppConfig.supportEmail else { return }
    let r = make(model)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("moduleONE-raport-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent(DiagnosticReport.fileName(at: Date()))
    zip(r, to: url) { ok in
      guard ok, let svc = NSSharingService(named: .composeEmail) else {
        log("stan: szkic maila do wsparcia — niedostępny")
        return
      }
      svc.recipients = [address]
      svc.subject = L10n.t("status.report.mailSubject", "modularOS — diagnostic report")
      svc.perform(withItems: [L10n.t("status.report.mailBody", "The modularOS diagnostic report is attached."), url])
      log("stan: szkic maila do wsparcia otwarty")
    }
  }

  /// `raport.txt` + `raport.json` → zip przez `/usr/bin/ditto -c -k` (poza wątkiem głównym); `done` na głównym.
  static func zip(_ r: DiagnosticReport, to target: URL, done: @escaping (Bool) -> Void) {
    let text = r.text()
    let json = r.jsonData()
    DispatchQueue.global(qos: .userInitiated).async {
      let fm = FileManager.default
      let tmp = fm.temporaryDirectory.appendingPathComponent("moduleONE-raport-\(UUID().uuidString)")
      let folder = tmp.appendingPathComponent((target.lastPathComponent as NSString).deletingPathExtension)
      defer { try? fm.removeItem(at: tmp) }
      var ok = false
      do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: folder.appendingPathComponent("raport.txt"), options: .atomic)
        try json.write(to: folder.appendingPathComponent("raport.json"), options: .atomic)
        try AtomicFileOutput.replace(at: target) { staged in
          let p = Process()
          p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
          p.arguments = ["-c", "-k", "--keepParent", folder.path, staged.path]
          p.standardInput = FileHandle.nullDevice
          p.standardOutput = FileHandle.nullDevice
          p.standardError = FileHandle.nullDevice
          try p.run()
          p.waitUntilExit()
          guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        ok = true
      } catch {
        ok = false
      }
      DispatchQueue.main.async { done(ok) }
    }
  }

  /// „Pokaż logi”: katalog logów w Finderze.
  static func showLogs() {
    let dir = ((StatusModel.supervisor?.paths ?? AppConfig.paths).logDir as NSString).expandingTildeInPath
    NSWorkspace.shared.open(URL(fileURLWithPath: dir, isDirectory: true))
  }
}
