// Miejsce aplikacji przy starcie (K0-02, D3 v2 §3.1 pkt 3, D20; WP2-07): werdykt z reguły
// `MOCore/App/AppLocationRule.swift` (ścieżka bundla po `realpath`, katalog domowy przed i po `realpath`,
// `MC_DOCK_DEV=1`). Poza `/Applications` i `~/Applications` aplikacja pokazuje wyłącznie okno „Przenieś moduleONE do
// Aplikacji”: bez kreatora, bez zapisu hooków, bez demona i bez modułu (AppDelegate nie wykonuje dalszych kroków).
// „Przenieś” kopiuje bundel do `/Applications/moduleONE.app` (gdy folder jest zapisywalny) albo do
// `~/Applications/moduleONE.app`, przy istniejącej kopii pyta „Zastąpić?” (poprzednia trafia do Kosza, nie `rm`),
// potem `Relaunch.now(target:)` uruchamia nową kopię po wyjściu tej. Zamknięcie okna = koniec aplikacji. W logu
// tylko klasy (bez ścieżek); ścieżka celu jest wyłącznie w oknie. Tylko wątek główny.
import Cocoa
import MOCore

enum AppLocation {
  static func check() -> AppLocationVerdict {
    let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath().path
    let home = NSHomeDirectory()
    let resolvedHome = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
    let dev = ProcessInfo.processInfo.environment["MC_DOCK_DEV"] == "1"
    return AppLocationRule.classify(bundlePath: bundle, home: home, resolvedHome: resolvedHome, devOverride: dev)
  }

  static func showMoveScreen(_ problem: AppLocationProblem) { MoveToApplicationsWindow.show(problem) }
}

/// Okno „Przenieś moduleONE do Aplikacji”.
final class MoveToApplicationsWindow: NSObject, NSWindowDelegate {
  private static var current: MoveToApplicationsWindow?

  let window: NSWindow
  private let problem: AppLocationProblem
  private let destination: String
  private let moveButton = NSButton()
  private let quitButton = NSButton()
  private let spinner = NSProgressIndicator()
  private let progress = NSTextField(labelWithString: "")
  private var moving = false

  static func show(_ problem: AppLocationProblem) {
    let w = current ?? MoveToApplicationsWindow(problem: problem)
    current = w
    WindowRegistry.shared.show(w.window, kind: .moveToApplications)
  }

  init(problem: AppLocationProblem) {
    self.problem = problem
    destination = AppLocationRule.moveDestination(
      home: NSHomeDirectory(), systemApplicationsWritable: FileManager.default.isWritableFile(atPath: AppLocationRule.systemApplications))
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 260), styleMask: [.titled, .closable],
                      backing: .buffered, defer: false)
    super.init()
    window.title = AppName.display
    window.delegate = self
    build()
    // Na środku ekranu, po ustaleniu rozmiaru z treści: bez tego okno stałoby w punkcie (0,0), czyli w lewym dolnym
    // rogu, częściowo pod Dockiem (to pierwsze okno osoby, która otworzyła aplikację prosto z obrazu dysku).
    window.center()
  }

  private func build() {
    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 64).isActive = true

    let title = NSTextField(labelWithString: L10n.t("move.title", "Move modularOS to Applications"))
    title.font = .boldSystemFont(ofSize: 17)
    let why: String
    switch problem {
    case .diskImage:
      why = L10n.t("move.why.diskImage", "modularOS is running from a disk image or an external drive.")
    case .translocated:
      why = L10n.t("move.why.translocated", "macOS opened modularOS from a temporary copy because the app isn't in the Applications folder.")
    case .elsewhere:
      why = L10n.t("move.why.elsewhere", "modularOS is outside the Applications folder.")
    }
    let body = NSTextField(wrappingLabelWithString: why + " "
      + L10n.t("move.body", "The board, agent hooks and updates work only from the Applications folder. Setup continues after the move."))
    let target = NSTextField(wrappingLabelWithString: String(format: L10n.t("move.destination", "Destination: %@"), destination))
    target.textColor = .secondaryLabelColor
    target.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    target.isSelectable = true

    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    progress.textColor = .secondaryLabelColor
    quitButton.title = L10n.t("move.quit", "Quit")
    quitButton.bezelStyle = .rounded
    quitButton.target = self
    quitButton.action = #selector(quit(_:))
    quitButton.keyEquivalent = "\u{1b}"
    moveButton.title = L10n.t("move.action", "Move to Applications")
    moveButton.bezelStyle = .rounded
    moveButton.target = self
    moveButton.action = #selector(move(_:))
    moveButton.keyEquivalent = "\r"
    let buttons = NSStackView(views: [spinner, progress, NSView(), quitButton, moveButton])
    buttons.orientation = .horizontal
    buttons.spacing = 8

    let text = NSStackView(views: [title, body, target])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 8
    let top = NSStackView(views: [icon, text])
    top.orientation = .horizontal
    top.alignment = .top
    top.spacing = 16
    let all = NSStackView(views: [top, buttons])
    all.orientation = .vertical
    all.alignment = .leading
    all.spacing = 20
    all.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    all.translatesAutoresizingMaskIntoConstraints = false
    let content = NSView()
    content.addSubview(all)
    NSLayoutConstraint.activate([
      all.leadingAnchor.constraint(equalTo: content.leadingAnchor), all.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      all.topAnchor.constraint(equalTo: content.topAnchor), all.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      content.widthAnchor.constraint(equalToConstant: 480),
      buttons.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -40),
      text.widthAnchor.constraint(equalToConstant: 360),
    ])
    window.contentView = content
    window.setContentSize(content.fittingSize)
  }

  @objc private func quit(_ sender: Any?) { NSApp.terminate(nil) }

  @objc private func move(_ sender: Any?) {
    guard !moving else { return }
    let fm = FileManager.default
    if fm.fileExists(atPath: destination) {
      let a = NSAlert()
      a.messageText = L10n.t("move.replace.title", "modularOS is already in the Applications folder")
      a.informativeText = L10n.t("move.replace.body", "Replace it with this copy? The previous one goes to the Trash.")
      a.addButton(withTitle: L10n.t("move.replace.confirm", "Replace"))
      a.addButton(withTitle: L10n.t("common.cancel", "Cancel"))
      Modals.sheet(a, on: window, .moveToApplications) { [weak self] r in
        if r == .alertFirstButtonReturn { self?.copy(replacing: true) }
      }
      return
    }
    copy(replacing: false)
  }

  private func copy(replacing: Bool) {
    moving = true
    moveButton.isEnabled = false
    quitButton.isEnabled = false
    spinner.startAnimation(nil)
    progress.stringValue = L10n.t("move.progress", "Copying…")
    let src = Bundle.main.bundlePath, dst = destination
    DispatchQueue.global(qos: .userInitiated).async {
      let fm = FileManager.default
      var failure: String?
      do {
        if replacing { try fm.trashItem(at: URL(fileURLWithPath: dst), resultingItemURL: nil) }
        try fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.copyItem(atPath: src, toPath: dst)
      } catch {
        failure = error.localizedDescription
        Telemetry.noteError(site: .appLocation, class: Telemetry.errorClass(error))
      }
      DispatchQueue.main.async { [weak self] in self?.finished(failure: failure) }
    }
  }

  private func finished(failure: String?) {
    spinner.stopAnimation(nil)
    if let failure {
      log("lifecycle.location przeniesienie nieudane (kopia bundla)")
      moving = false
      moveButton.isEnabled = true
      quitButton.isEnabled = true
      progress.stringValue = ""
      let a = NSAlert()
      a.messageText = L10n.t("move.failed.title", "Couldn't move modularOS")
      a.informativeText = failure + "\n\n" + L10n.t("move.failed.body", "Drag modularOS to the Applications folder in Finder and open it from there.")
      Modals.sheet(a, on: window, .moveToApplications)
      return
    }
    log("lifecycle.location skopiowane do folderu Aplikacje — uruchamiam nową kopię")
    progress.stringValue = L10n.t("move.relaunch", "Opening modularOS from the Applications folder…")
    Relaunch.now(reason: .moveToApplications, target: .bundle(destination), askIfBusy: false) { [weak self] ok in
      guard let self, !ok else { return }
      self.moving = false
      self.quitButton.isEnabled = true
      self.progress.stringValue = ""
    }
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool { !moving }

  func windowWillClose(_ notification: Notification) {
    // W tym trybie poza tym oknem nic nie działa: zamknięcie = koniec aplikacji.
    if MoveToApplicationsWindow.current === self { MoveToApplicationsWindow.current = nil }
    Relaunch.terminateOutsideMainQueue()
  }
}
