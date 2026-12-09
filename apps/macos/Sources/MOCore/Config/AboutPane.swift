// Settings › About w formie jednej kolumny 360 pt (jak Settings › Multiplayer): wiersz tytułu ze stanem po prawej,
// zdanie o aplikacji, wiersze klucz–wartość (aktualizacje, raporty, identyfikator instalacji, `report a problem…`
// otwierający formularz zgłoszenia), pomoc wiersza z fokusem
// i jedna linia klawiszy. Czyste funkcje bez AppKit; widok (`AboutSettingsView`) tylko rysuje model, a klawisze
// przepisuje na `MPKeyEvent`, z którego `AboutPane.action` wybiera akcję wyłącznie spośród klawiszy w linii.
import Foundation

public enum AboutRow: String, CaseIterable, Equatable, Sendable {
  case updates, autoInstall, background, previous, reports, installId, report
}

public enum AboutAction: Equatable, Sendable {
  case none
  case moveUp, moveDown
  case update(AboutUpdatePane.Button)
  case setBackground(Bool)
  /// „Install updates automatically” (Sparkle copies): true = turn on.
  case setAutoInstall(Bool)
  case goBack
  /// Gest przełącznika raportów: true = włącz, false = wyłącz.
  case reports(Bool)
  /// „ok” przy informacji w wierszu raportów (oba zdania stoją w pomocy).
  case acknowledgeNotice
  case copyId
  case armReset, confirmReset, cancelReset
  case whatWeCollect
  /// `report a problem…`: formularz zgłoszenia.
  case openReport
  /// „Show first-launch again” (okno klasyczne): okno „Get started” z pokazem od planszy 1 i listą ze stanem tego Maca.
  /// Niczego nie kasuje ani nie zatrzymuje.
  case showFirstLaunch
  case close
}

public struct AboutKey: Equatable, Sendable {
  /// nil = pozycja tylko do kliknięcia (odnośnik).
  public var stroke: MPStroke?
  public var label: String
  public var word: String
  public var action: AboutAction
  /// Pozycja poboczna: stoi przy prawej krawędzi linii.
  public var side: Bool

  public init(_ stroke: MPStroke?, _ label: String, _ word: String, _ action: AboutAction, side: Bool = false) {
    self.stroke = stroke; self.label = label; self.word = word; self.action = action; self.side = side
  }
}

public struct AboutLine: Equatable, Sendable, Identifiable {
  public var row: AboutRow
  public var label: String
  public var value: String
  public var valueTone: MPTone
  /// Wiersz wyszarzony (przełącznik nie działa albo nic tu nie ma).
  public var dimmed: Bool
  public var focused: Bool
  public var id: String { row.rawValue }
}

public struct AboutHelpLine: Equatable, Sendable {
  public var text: String
  public var tone: MPTone
  public init(_ text: String, _ tone: MPTone = .tx2) { self.text = text; self.tone = tone }
}

public struct AboutPaneModel: Equatable, Sendable {
  public var title = "settings › about"
  public var titleRight: String
  public var lead = AboutPane.lead
  /// Grupy wierszy oddzielone odstępem 6 pt (aktualizacje, raporty).
  public var groups: [[AboutLine]]
  public var footer = "receptionOS"
  public var help: [AboutHelpLine]
  public var keys: [AboutKey]

  public var lines: [AboutLine] { groups.flatMap { $0 } }
  public func line(_ r: AboutRow) -> AboutLine? { lines.first { $0.row == r } }
}

public struct AboutPaneInput: Equatable, Sendable {
  /// Krótka wersja do wiersza tytułu (`1.0.0-beta.5`).
  public var version: String
  /// Pełny opis budowy (`2030-03-14 12:00 · 2c3b4a5`), w pomocy wiersza aktualizacji.
  public var versionLabel: String?
  public var update: AboutUpdatePane?
  /// „Install updates automatically”: nil = this copy does not update through Sparkle (row hidden).
  public var autoInstall: Bool?
  public var telemetry: TelemetryAboutInput
  /// Ścieżka pliku blokady do pokazania (`~` zamiast katalogu domowego).
  public var lockPath: String
  public var focus: AboutRow?
  public var resetArmed: Bool
  public var resetFailed: Bool

  public init(version: String, versionLabel: String? = nil, update: AboutUpdatePane?, autoInstall: Bool? = nil,
              telemetry: TelemetryAboutInput,
              lockPath: String = "~/.modular-context/telemetry/disabled", focus: AboutRow? = nil, resetArmed: Bool = false,
              resetFailed: Bool = false) {
    self.version = version; self.versionLabel = versionLabel; self.update = update; self.autoInstall = autoInstall
    self.telemetry = telemetry
    self.lockPath = lockPath; self.focus = focus; self.resetArmed = resetArmed; self.resetFailed = resetFailed
  }
}

public enum AboutPane {
  public static let lead = "Your agents next to the camera, the superagent one click away. The desk device is called moduleONE."
  public static let autoInstallTitle = "Install updates automatically"
  public static let autoInstallHelp = "New versions download and install on their own. modularOS restarts when your agents are idle."

  /// Widoczne wiersze w kolejności (wiersze tła i poprzedniej wersji tylko przy aktualizacji ze źródła).
  public static func rows(_ i: AboutPaneInput) -> [AboutRow] {
    var r: [AboutRow] = []
    if let u = i.update {
      r.append(.updates)
      if i.autoInstall != nil { r.append(.autoInstall) }
      if u.showsToggle { r += [.background, .previous] }
    } else if i.autoInstall != nil {
      r.append(.autoInstall)
    }
    return r + [.reports, .installId, .report]
  }

  /// Wiersz z fokusem: podany, jeśli jest widoczny; inaczej pierwszy.
  public static func focus(_ i: AboutPaneInput) -> AboutRow {
    let r = rows(i)
    return i.focus.flatMap { r.contains($0) ? $0 : nil } ?? r[0]
  }

  /// Następny wiersz w górę albo w dół (bez zawijania).
  public static func move(_ i: AboutPaneInput, by d: Int) -> AboutRow {
    let r = rows(i)
    let at = r.firstIndex(of: focus(i)) ?? 0
    return r[max(0, min(r.count - 1, at + d))]
  }

  /// `3f9a61d2…c21e`.
  public static func shortId(_ id: String) -> String { String(id.prefix(8)) + "…" + String(id.suffix(4)) }

  static func lowerFirst(_ s: String) -> String { s.isEmpty ? s : s.prefix(1).lowercased() + s.dropFirst() }

  /// Wartość i barwa wiersza raportów oraz to, czy jest wyszarzony.
  static func reportsValue(_ reason: TelemetrySwitchReason, _ t: TelemetryAboutInput) -> (String, MPTone, Bool) {
    switch reason {
    case .on: return ("on", .tx, false)
    case .off: return ("off", .dim, false)
    case .lockFile, .env, .buildSendsNothing: return ("off", .dim, true)
    case .paused: return ("paused", .tx2, false)
    case .noticePending: return (TelemetryCopy.notYet, .tx2, false)
    case .serviceDown:
      return onWithoutService(t) ? ("on", .tx, false) : ("off", .dim, false)
    }
  }

  /// Usługa nie odpowiada: wiersz mówi „on”, gdy nic nie wyłącza i informacja była pokazana (raporty wyjdą, gdy
  /// usługa ruszy).
  static func onWithoutService(_ t: TelemetryAboutInput) -> Bool { t.vaultReady && !t.vaultOff && t.noticeSeen }

  public static func make(_ i: AboutPaneInput) -> AboutPaneModel {
    let focus = focus(i)
    let reason = TelemetryAbout.reason(i.telemetry)
    let id = i.telemetry.status?.installId
    let build = reason == .buildSendsNothing
    var groups: [[AboutLine]] = []
    if let u = i.update {
      var g = [AboutLine(row: .updates, label: "updates", value: lowerFirst(u.title), valueTone: .tx2, dimmed: false,
                         focused: focus == .updates)]
      if let on = i.autoInstall { g.append(autoInstallLine(on, focus)) }
      if u.showsToggle {
        g.append(AboutLine(row: .background, label: lowerFirst(BackgroundUpdateCopy.toggleTitle), value: u.toggleOn ? "on" : "off",
                           valueTone: u.toggleOn ? .tx : .dim, dimmed: false, focused: focus == .background))
        g.append(AboutLine(row: .previous, label: "previous version", value: u.goBackEnabled ? "available" : "none",
                           valueTone: .tx2, dimmed: !u.goBackEnabled, focused: focus == .previous))
      }
      groups.append(g)
    } else if let on = i.autoInstall {
      groups.append([autoInstallLine(on, focus)])
    }
    let (value, tone, dimmed) = reportsValue(reason, i.telemetry)
    groups.append([
      AboutLine(row: .reports, label: TelemetryCopy.switchTitle, value: value, valueTone: tone, dimmed: dimmed,
                focused: focus == .reports),
      AboutLine(row: .installId, label: TelemetryCopy.idTitle, value: id.map(shortId) ?? "none",
                valueTone: id == nil ? .dim : .tx2, dimmed: id == nil && (dimmed || build), focused: focus == .installId),
      AboutLine(row: .report, label: ReportCopy.aboutRow, value: "", valueTone: .tx2, dimmed: false, focused: focus == .report),
    ])
    var m = AboutPaneModel(titleRight: "modularOS " + i.version, groups: groups, help: [], keys: [])
    let move = AboutKey(.down, "↑↓", "row", AboutAction.none)
    let esc = AboutKey(.esc, "esc", "close", .close)
    let escBare = AboutKey(.esc, "esc", "", .close)
    let link = AboutKey(nil, "", TelemetryCopy.whatWeCollect, .whatWeCollect, side: true)

    if i.resetArmed, id != nil {
      m.titleRight = TelemetryCopy.resetTitle
      m.help = [AboutHelpLine(reason == .on || reason == .paused ? TelemetryCopy.resetText : TelemetryCopy.resetTextOff, .tx)]
      m.keys = [AboutKey(.cmdEnter, "⌘↵", "reset ID", .confirmReset), AboutKey(.esc, "esc", "cancel", .cancelReset)]
      return m
    }

    switch focus {
    case .updates:
      guard let u = i.update else { break }
      m.help = [AboutHelpLine(u.detail)] + (i.versionLabel.map { [AboutHelpLine("Version \($0)", .dim)] } ?? [])
      m.keys = [move] + (u.button.map { [AboutKey(.enter, "↵", (u.buttonTitle ?? "").lowercased(), .update($0))] } ?? []) + [esc]
    case .autoInstall:
      guard let on = i.autoInstall else { break }
      m.help = [AboutHelpLine(autoInstallHelp)]
      m.keys = [move, AboutKey(.space, "space", on ? "turn off" : "turn on", .setAutoInstall(!on)), esc]
    case .background:
      guard let u = i.update else { break }
      m.help = [AboutHelpLine(BackgroundUpdateCopy.toggleNote)]
      m.keys = [move, AboutKey(.space, "space", u.toggleOn ? "turn off" : "turn on", .setBackground(!u.toggleOn)), esc]
    case .previous:
      guard let u = i.update else { break }
      m.help = [AboutHelpLine(u.goBackDetail)]
      m.keys = [move] + (u.goBackEnabled ? [AboutKey(.enter, "↵", "go back…", .goBack)] : []) + [esc]
    case .reports:
      let t = i.telemetry
      let turnOff = AboutKey(.space, "space", "turn off", .reports(false))
      let turnOn = AboutKey(.space, "space", "turn on", .reports(true))
      var keys: [AboutKey] = []
      switch reason {
      case .on:
        m.help = [AboutHelpLine(TelemetryCopy.never)]
        keys = [turnOff]
      case .off:
        m.help = t.noticeSeen ? [AboutHelpLine(TelemetryCopy.cost)] : [AboutHelpLine(TelemetryCopy.s1), AboutHelpLine(TelemetryCopy.s2)]
        keys = [turnOn]
      case .lockFile:
        m.help = [AboutHelpLine(TelemetryCopy.lockFile), AboutHelpLine(i.lockPath, .dim)]
      case let .env(name):
        m.help = [AboutHelpLine(TelemetryCopy.env(name))]
      case .paused:
        m.help = [AboutHelpLine(TelemetryCopy.paused)]
        keys = [turnOff]
      case .noticePending:
        m.help = [AboutHelpLine(TelemetryCopy.s1), AboutHelpLine(TelemetryCopy.s2)]
        keys = [AboutKey(.enter, "↵", "ok", .acknowledgeNotice), turnOff]
      case .buildSendsNothing:
        m.help = [AboutHelpLine(TelemetryCopy.build)]
      case .serviceDown:
        m.help = [AboutHelpLine(TelemetryCopy.serviceDown)]
        if onWithoutService(t) { keys = [turnOff] } else if t.vaultOff, t.noticeSeen { keys = [turnOn] }
      }
      // Przy dwóch klawiszach wiersza `esc` ustępuje (działa dalej), żeby linia zmieściła się bez ucinania.
      m.keys = [move] + keys + (keys.count > 1 ? [] : [escBare]) + [link]
    case .installId:
      if let id {
        m.help = [AboutHelpLine(id, .tx), AboutHelpLine(TelemetryCopy.idHelp)]
        m.keys = [move, AboutKey(.cmdC, "⌘C", "copy", .copyId)]
          + (i.telemetry.status != nil ? [AboutKey(.cmdDelete, "⌘⌫", "reset…", .armReset)] : []) + [esc]
      } else {
        m.help = [AboutHelpLine(build ? TelemetryCopy.build : TelemetryCopy.idNone)]
        m.keys = [move, esc]
      }
      if i.resetFailed { m.help.append(AboutHelpLine(TelemetryCopy.resetFailed, .tx2)) }
    case .report:
      m.help = [AboutHelpLine(ReportCopy.aboutHelp)]
      m.keys = [move, AboutKey(.enter, "↵", "open", .openReport), esc]
    }
    return m
  }

  static func autoInstallLine(_ on: Bool, _ focus: AboutRow) -> AboutLine {
    AboutLine(row: .autoInstall, label: lowerFirst(autoInstallTitle), value: on ? "on" : "off", valueTone: on ? .tx : .dim,
              dimmed: false, focused: focus == .autoInstall)
  }

  /// Klawisz jako akcja: strzałki przesuwają fokus (poza stanem uzbrojonym), reszta tylko wtedy, gdy klawisz stoi
  /// w linii klawiszy. nil = klawisz nie należy do sekcji.
  public static func action(_ e: MPKeyEvent, _ m: AboutPaneModel) -> AboutAction? {
    let stroke: MPStroke?
    switch e.key {
    case .up: stroke = .up
    case .down: stroke = .down
    case .escape: stroke = .esc
    case .space: stroke = e.command ? nil : .space
    case .enter: stroke = e.command ? .cmdEnter : (e.shift ? nil : .enter)
    case .delete: stroke = e.command ? .cmdDelete : nil
    case .character: stroke = e.command && e.characters.lowercased() == "c" ? .cmdC : nil
    case .tab: stroke = nil
    }
    guard let stroke else { return nil }
    let armed = m.keys.contains { $0.action == .confirmReset }
    // Klawisz należący do sekcji, który teraz nic nie robi, jest pochłaniany (`AboutAction.none`, nie nil).
    if stroke == .up || stroke == .down { return armed ? AboutAction.none : (stroke == .up ? .moveUp : .moveDown) }
    if e.isRepeat { return AboutAction.none }
    // `esc` zamyka zawsze, także gdy ustąpił miejsca w linii klawiszy.
    if stroke == .esc, !m.keys.contains(where: { $0.stroke == .esc }) { return .close }
    return m.keys.first { $0.stroke == stroke && $0.action != AboutAction.none }?.action
  }
}

// MARK: okno klasyczne

/// Przycisk wiersza About w oknie klasycznym: słowo i akcja z tej samej listy co klawisze kolumny.
public struct AboutClassicButton: Equatable, Sendable {
  public var word: String
  public var action: AboutAction
  /// Odnośnik (sam tekst), np. „What we collect”.
  public var quiet: Bool
  public init(_ word: String, _ action: AboutAction, quiet: Bool = false) {
    self.word = word; self.action = action; self.quiet = quiet
  }
}

/// Kontrolka po prawej: przełącznik (klik robi `action`), sama wartość albo nic.
public enum AboutClassicControl: Equatable, Sendable {
  case none
  case value(String)
  case toggle(on: Bool, action: AboutAction)
}

/// Wiersz About w oknie klasycznym: nazwa, zdania opisu (zawsze widoczne), kontrolka i przyciski po prawej.
public struct AboutClassicRow: Equatable, Sendable, Identifiable {
  public var id: String
  /// Wiersz kolumny, z którego powstał; nil = wiersz wersji.
  public var row: AboutRow?
  public var title: String
  public var help: [AboutHelpLine]
  public var control: AboutClassicControl
  public var buttons: [AboutClassicButton]
  public var dimmed: Bool
}

public struct AboutClassicModel: Equatable, Sendable {
  public var rows: [AboutClassicRow]
  public var footer = "© receptionOS"
  public func row(_ r: AboutRow) -> AboutClassicRow? { rows.first { $0.row == r } }
}

extension AboutPane {
  static func upperFirst(_ s: String) -> String { s.isEmpty ? s : s.prefix(1).uppercased() + s.dropFirst() }

  /// Słowo przycisku z klawisza kolumny („ok” → „OK”, „go back…” → „Go back…”).
  static func classicWord(_ k: AboutKey) -> String { k.word == "ok" ? "OK" : upperFirst(k.word) }

  /// About w oknie klasycznym: wiersz wersji, potem te same wiersze co kolumna. Każdy wiersz powstaje z modelu kolumny
  /// z fokusem na nim (`make`), więc przełącznik i przyciski to dokładnie akcje z jego linii klawiszy: te same gesty
  /// zgody na raporty, ta sama informacja z „OK”, to samo dwustopniowe „Reset…” → „Reset ID” / „Cancel”.
  public static func classic(_ i: AboutPaneInput) -> AboutClassicModel {
    var out = [AboutClassicRow(id: "version", row: nil, title: "modularOS", help: [AboutHelpLine(lead)],
                               control: .value(i.version), buttons: [], dimmed: false)]
    for r in rows(i) {
      var f = i
      f.focus = r
      // Uzbrojony reset dotyczy tylko wiersza identyfikatora (tylko on ma „Reset…”).
      f.resetArmed = i.resetArmed && r == .installId
      if r != .installId { f.resetFailed = false }
      let m = make(f)
      guard let line = m.line(r) else { continue }
      var control: AboutClassicControl
      switch r {
      case .updates: control = .value(i.update?.title ?? upperFirst(line.value))
      case .installId: control = .value(line.value == "none" ? "None" : line.value)
      case .report: control = .none
      default: control = line.value.isEmpty ? .none : .value(upperFirst(line.value))
      }
      var buttons: [AboutClassicButton] = []
      for k in m.keys {
        switch k.action {
        case .none, .close, .moveUp, .moveDown: continue
        // Przełącznik pokazuje stan, który gest zmienia: „turn off” = teraz włączone.
        case let .reports(on): control = .toggle(on: !on, action: k.action)
        case let .setBackground(on): control = .toggle(on: !on, action: k.action)
        case let .setAutoInstall(on): control = .toggle(on: !on, action: k.action)
        default: buttons.append(AboutClassicButton(classicWord(k), k.action, quiet: k.side))
        }
      }
      out.append(AboutClassicRow(id: r.rawValue, row: r, title: upperFirst(line.label), help: m.help, control: control,
                                 buttons: buttons, dimmed: line.dimmed))
    }
    // Pierwsze uruchomienie jeszcze raz: tylko okno klasyczne (kolumna nie ma tego wiersza).
    out.append(AboutClassicRow(id: "firstLaunch", row: nil, title: HowItWorksCopy.aboutTitle,
                               help: [AboutHelpLine(HowItWorksCopy.aboutHelp)], control: .none,
                               buttons: [AboutClassicButton(HowItWorksCopy.aboutButton, .showFirstLaunch)], dimmed: false))
    return AboutClassicModel(rows: out)
  }
}
