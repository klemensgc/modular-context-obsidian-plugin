// Pierwsze otwarcie aplikacji = ekran „Connect your agents”: podłączenie agentów, „nic do pokazania” i pierwsza
// własna kropka.
//
// Tu bez AppKit, procesów i zegara:
//   · `FirstRun` — co pokazać przy starcie (Connect albo nic; po v1 nic) i migracja stanu przewodnika,
//   · `WidgetGate` — widget włącza się, gdy usługa żyje i hooki są założone, niezależnie od przewodnika;
//     kto ukończył przewodnik (albo minął w nim kroki konfiguracji), ma widget jak dotąd,
//   · `CodexChoice` — Codex wykryty = wiersz zaznaczony, wybór użytkownika pod `hooks.codexSelected`,
//   · `ConnectFlow` — automat okna Connect: zdarzenie → stan + efekty (podgląd `install --dry-run`, zapis z `--expect`,
//     cofnięcie przez `uninstall`, Terminal z pierwszą sesją, przewodnik), wykonuje je `ConnectController` w aplikacji;
//     obok hooków polecenie `modularos` i notka dla Claude (`dockd agent-link`, osobny instalator): podgląd `.preview`
//     to oba podglądy, zapis najpierw hooki, potem agent-link, Undo w odwrotnej kolejności. Udana instalacja agent-link
//     z kliknięcia stawia znacznik gestu przełącznika (`AgentSwitch`), Undo go zdejmuje od razu. Wyniki agent-link
//     przychodzą osobnym zdarzeniem (`AgentLinkEvent`, `handle(link:)`),
//   · `ConnectScreen` — co narysować dla stanu (teksty EN; onboarding nie ma wersji PL, jak `OnboardingCopy`),
//   · `FirstSession` — treść pliku `.command` dla „Start a session” (Claude Code albo Codex) i „Install Claude Code”
//     (bez zgody Automatyzacji).
// Liczby na ekranie („Adds 13 entries…”, „Your 13 own hooks stay”) z `files[].changes`, nigdy z `summary`.
//   · `AgentLinkCall` / `DaemonCLI.agentLink` — `dockd agent-link install|uninstall|status --json` tym samym node,
//     `dockd.cjs`, env i `cwd` co `dockd hooks`; dokument ma kształt dokumentu hooków (`HooksDocument`).
import Foundation

// MARK: - klucze

public enum ConnectKeys {
  /// Okno Connect zamknięte po decyzji (Connect, Not now, Done) — nie otwiera się samo drugi raz.
  public static let connectDone = "onboarding.connectDone"
  /// Widget raz włączony warunkiem technicznym — przy następnym starcie od razu, bez czekania na `hooks status`.
  public static let widgetUnlocked = "widget.unlocked"
  /// Wybór wiersza Codexa; brak = domyślnie „wykryty”.
  public static let codexSelected = "hooks.codexSelected"
}

// MARK: - start aplikacji

public enum FirstRunStart: Equatable, Sendable {
  /// Okno „Connect your agents”.
  case connect
  /// Hooki już aktualne przy pierwszym starcie: żadnego okna, widget działa od razu; zapisz `connectDone`.
  case alreadyConnected
  case none
}

public enum FirstRun {
  /// Decyzja przy starcie. `hooks` = pierwszy werdykt `HooksMonitor` (nil = nieznany: brak CLI albo błąd — wtedy
  /// Connect, bo ekran sam pokaże stan). Ukończony przewodnik (`completedVersion` ≥ bieżąca) albo zamknięte okno
  /// Connect = nic. Okno Set Up This Mac nie otwiera się samo (zostaje w menu).
  public static func decide(storage: FlagStorage, hooks: HooksState?) -> FirstRunStart {
    let v = OnboardingFlow.completedVersion(storage: storage)
    if v >= OnboardingFlow.currentVersion { return .none }
    // Kto przeszedł onboarding v1: bez okna.
    if v >= 1 { markConnectDone(storage: storage); return .none }
    if connectDone(storage: storage) { return .none }
    return hooks == .current ? .alreadyConnected : .connect
  }

  /// Czy decyzja potrzebuje werdyktu hooków (inaczej można zdecydować od razu, bez czekania na CLI).
  public static func needsHooksVerdict(storage: FlagStorage) -> Bool {
    OnboardingFlow.completedVersion(storage: storage) == 0 && !connectDone(storage: storage)
  }

  public static func connectDone(storage: FlagStorage) -> Bool {
    storage.object(forKey: ConnectKeys.connectDone) as? Bool ?? false
  }

  public static func markConnectDone(storage: FlagStorage) { storage.set(true, forKey: ConnectKeys.connectDone) }
}

// MARK: - widget

public enum WidgetGate {
  /// Hooki „założone”: aktualne, nieaktualne po aktualizacji aplikacji (nadal wysyłają zdarzenia) albo świadomie
  /// pominięte („Not now”: widget pokazuje sesje z listy Claude Code, bez stanu na żywo).
  public static func hooksReady(_ s: HooksState?) -> Bool {
    switch s {
    case .current?, .outdated?, .skipped?: return true
    case .missing?, .failed?, nil: return false
    }
  }

  /// Czy widget wolno pokazać. Zgodność wsteczna: ukończony przewodnik albo przewodnik za krokami konfiguracji
  /// i wcześniejsze odblokowanie (`widget.unlocked`) — od razu. Inaczej
  /// warunek techniczny: usługa żyje i hooki założone.
  public static func allowed(storage: FlagStorage, hooks: HooksState?, daemonRunning: Bool) -> Bool {
    if OnboardingFlow.widgetAllowed(storage: storage) || unlocked(storage: storage) { return true }
    return daemonRunning && hooksReady(hooks)
  }

  public static func unlocked(storage: FlagStorage) -> Bool {
    storage.object(forKey: ConnectKeys.widgetUnlocked) as? Bool ?? false
  }

  public static func markUnlocked(storage: FlagStorage) { storage.set(true, forKey: ConnectKeys.widgetUnlocked) }
}

// MARK: - Codex

public enum CodexChoice {
  /// Codex jest na Macu: katalog `~/.codex` albo `codex` w PATH powłoki logowania.
  public static func detected(codexDirExists: Bool, codexOnPath: Bool) -> Bool { codexDirExists || codexOnPath }

  /// Zaznaczenie wiersza: zapisany wybór, a bez niego = wykryty.
  public static func selected(storage: FlagStorage, detected: Bool) -> Bool {
    storage.object(forKey: ConnectKeys.codexSelected) as? Bool ?? detected
  }

  public static func save(_ on: Bool, storage: FlagStorage) { storage.set(on, forKey: ConnectKeys.codexSelected) }

  /// `codex` w którymś katalogu PATH (`exists` podaje wołający — w testach bez dysku).
  public static func onPath(_ path: String?, exists: (String) -> Bool) -> Bool {
    guard let path else { return false }
    return path.split(separator: ":").contains { dir in !dir.isEmpty && exists(String(dir) + "/codex") }
  }
}

// MARK: - podgląd i kopia

/// Co zmieni zapis (z dokumentu `install --dry-run`): liczby z `files[].changes`.
public struct ConnectFileChange: Equatable, Sendable {
  public var path: String
  /// `claude` albo `codex` (pole `target`; brak = z nazwy pliku).
  public var target: String
  public var added: Int
  public var replaced: Int
  public var removed: Int
  public var foreignKept: Int
  public var isNew: Bool

  public init(path: String, target: String, added: Int, replaced: Int = 0, removed: Int = 0, foreignKept: Int = 0,
              isNew: Bool = false) {
    self.path = path
    self.target = target
    self.added = added
    self.replaced = replaced
    self.removed = removed
    self.foreignKept = foreignKept
    self.isNew = isNew
  }

  /// Plik agent-link (polecenie albo notka), nie plik hooków.
  public var isLink: Bool { target == "command" || target == "note" }
}

public struct ConnectPreview: Equatable, Sendable {
  /// Suma: pliki hooków i pliki agent-link (`target` `command` / `note`).
  public var files: [ConnectFileChange]
  /// Para `--expect`: hooki (`expect`) i agent-link (`linkExpect`).
  public var expect: String?
  public var linkExpect: String?
  public var diff: String

  public init(files: [ConnectFileChange], expect: String?, linkExpect: String? = nil, diff: String) {
    self.files = files
    self.expect = expect
    self.linkExpect = linkExpect
    self.diff = diff
  }

  /// Pliki agent-link do zapisu (nowe i zmienione) z dokumentu `agent-link install --dry-run`.
  public static func linkFiles(_ d: HooksDocument) -> [ConnectFileChange] {
    d.files.compactMap { f -> ConnectFileChange? in
      guard f.status == .new || f.status == .change, let t = f.target, t == "command" || t == "note" else { return nil }
      return ConnectFileChange(path: ConnectPreview.tilde(f.path), target: t, added: 1, isNew: f.status == .new)
    }
  }

  /// Pliki hooków (bez agent-link).
  public var hookFiles: [ConnectFileChange] { files.filter { !$0.isLink } }
  public var linkFiles: [ConnectFileChange] { files.filter(\.isLink) }

  /// Z dokumentu podglądu; pliki bez zmian pominięte.
  public static func from(_ d: HooksDocument) -> ConnectPreview {
    let files = d.files.compactMap { f -> ConnectFileChange? in
      guard f.status == .new || f.status == .change else { return nil }
      let c = f.changes
      let target = f.target ?? (f.path.contains("/.codex/") ? "codex" : "claude")
      return ConnectFileChange(path: ConnectPreview.tilde(f.path), target: target, added: c?.added.count ?? 0,
                               replaced: c?.replaced.count ?? 0, removed: (c?.removed.count ?? 0) + (c?.legacyRemoved ?? 0),
                               foreignKept: c?.foreignKept ?? 0, isNew: f.status == .new)
    }
    let diff = d.files.compactMap(\.diff).filter { !$0.isEmpty }.joined(separator: "\n")
    return ConnectPreview(files: files, expect: d.expect, diff: diff)
  }

  public var isEmpty: Bool { files.isEmpty }

  /// Zdanie pod wierszami ekranu Connect.
  public var sentence: String {
    guard !files.isEmpty else { return ConnectCopy.nothingToChange }
    var parts: [String] = []
    for f in hookFiles {
      var s = "\(f.isNew ? "Creates" : "Adds") \(ConnectCopy.entries(f.added)) \(f.isNew ? "in" : "to") \(f.path)."
      if f.replaced > 0 { s += " Updates \(ConnectCopy.entries(f.replaced)) from an older modularOS." }
      if f.foreignKept > 0 {
        s += f.foreignKept == 1 ? " Your own hook stays as it is." : " Your \(f.foreignKept) own hooks stay as they are."
      }
      parts.append(s)
    }
    for f in linkFiles { parts.append(ConnectCopy.linkSentence(f)) }
    let anyExisting = files.contains { !$0.isNew }
    parts.append(anyExisting ? ConnectCopy.copyFirst : ConnectCopy.undoHere)
    return parts.joined(separator: " ")
  }

  /// Nagłówki treści w „Show changes” (`=== <ścieżka>` i cel dowiązanego katalogu `(<katalog> → <cel>)`): ścieżki
  /// w katalogu domowym skrócone do `~/`. Sama treść pliku zostaje bez zmian.
  public static func tildeHeaders(_ diff: String, home: String = NSHomeDirectory()) -> String {
    guard !home.isEmpty else { return diff }
    return diff.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      line.hasPrefix("=== ") ? line.replacingOccurrences(of: home + "/", with: "~/") : String(line)
    }.joined(separator: "\n")
  }

  /// `/Users/x/...` → `~/...` (tylko do wyświetlenia).
  public static func tilde(_ p: String, home: String = NSHomeDirectory()) -> String {
    guard !home.isEmpty, p == home || p.hasPrefix(home + "/") else { return p }
    return "~" + p.dropFirst(home.count)
  }
}

/// Po zapisie: gdzie leży kopia (`~/.modular-context/dock/backups/`), czy był Codex.
public struct ConnectInstalled: Equatable, Sendable {
  public var backups: [String]
  public var codex: Bool

  public init(backups: [String], codex: Bool) {
    self.backups = backups
    self.codex = codex
  }

  /// Zdanie przy „Undo”.
  public var sentence: String {
    guard let first = backups.first else { return ConnectCopy.undoNoBackup }
    let dir = (ConnectPreview.tilde(first) as NSString).deletingLastPathComponent
    return "A copy of your file is in \(dir.isEmpty ? ConnectPreview.tilde(first) : dir + "/")."
  }
}

// MARK: - automat

public enum ConnectPhase: Equatable, Sendable {
  /// Ekran wierszy; podgląd w toku albo jeszcze nie zlecony.
  case rows
  /// Zapis w toku.
  case installing
  /// Zapis nie wyszedł: zdanie z demona (po angielsku) i droga dalej („Try again”, „Not now”).
  case failed(String)
  /// Hooki założone — ekran sterowany stanem usługi (`ConnectedScene`).
  case connected
  /// Cofnięcie w toku.
  case undoing
}

/// Co pokazać po podłączeniu.
public enum ConnectedScene: Equatable, Sendable {
  /// Sesje sprzed podłączenia stoją w widgecie: „Restart running sessions to see live status”.
  case restart(count: Int)
  /// Nic do pokazania: „Start a session”.
  case startSession
  /// Pierwsze zdarzenie hooka po podłączeniu: „That dot is your agent.”
  case firstDot

  /// Sesje = żywe sesje interaktywne z widoku usługi (`/api/agents?monitor=1`, ten sam, który czyta widget);
  /// `liveEvent` = licznik zdarzeń hooków urósł od chwili podłączenia.
  public static func make(sessions: Int, liveEvent: Bool) -> ConnectedScene {
    if liveEvent { return .firstDot }
    return sessions > 0 ? .restart(count: sessions) : .startSession
  }
}

/// Terminal z „Start a session” / „Install Claude Code”.
public enum ConnectTerminal: Equatable, Sendable {
  case idle
  case opened
  /// `open -a Terminal` nie wyszedł (albo odmowa): polecenie do skopiowania.
  case failed(command: String)
}

public enum ConnectEvent: Equatable, Sendable {
  case start
  case claude(OnboardingClaude)
  case daemon(running: Bool)
  case sessions(Int)
  /// Licznik zdarzeń hooków z `/api/health` (`hooks.observed`).
  case hookEvents(Int)
  case codexDetected(Bool)
  case toggleCodex(Bool)
  /// Wynik podglądu `install --dry-run`.
  case previewOutput(Result<HooksDocument, DaemonCLIFailure>)
  case connect
  case installOutput(Result<HooksDocument, DaemonCLIFailure>)
  case notNow
  case undo
  case undoPreviewOutput(Result<HooksDocument, DaemonCLIFailure>)
  case undoOutput(Result<HooksDocument, DaemonCLIFailure>)
  case startSession
  /// „Start a session” bez Claude Code, z podłączonym Codexem: Terminal z Codexem i tym samym krótkim promptem.
  case startCodexSession
  case installClaude
  /// Wynik `open -a Terminal` dla linii `line` (do „Paste this into Terminal” po niepowodzeniu).
  case terminal(opened: Bool, line: String)
  case done
  /// Onboarding 2: „Continue” po podłączeniu — następny krok okna Set Up (Meet Glauka).
  case continueSetup
  case tour
  /// Po podłączeniu bez działającej sesji: „Next: set up with Claude” (albo „Next: start your first agent” bez Claude
  /// Code) — krok 3 okna „Get started” jest jedyną drogą startu pierwszego agenta z onboardingu.
  case meetGuide
  case openSetup
  /// Connect otwarty przed krokiem 1 (z menu): powrót do listy „Get started” z krokiem „Start modularOS”.
  case backToStart
  /// Zamknięcie okna krzyżykiem.
  case closed
}

/// Wyniki `dockd agent-link` i wejście „sam podgląd agent-link” (osobny typ: `ConnectEvent` jest przyciskiem okna).
public enum AgentLinkEvent: Equatable, Sendable {
  case previewOutput(Result<HooksDocument, DaemonCLIFailure>)
  case installOutput(Result<HooksDocument, DaemonCLIFailure>)
  case undoPreviewOutput(Result<HooksDocument, DaemonCLIFailure>)
  case undoOutput(Result<HooksDocument, DaemonCLIFailure>)
  /// `ConnectController.showAgentLink()` (wiersz „Set up…”, `modularos show connect`): sam podgląd polecenia
  /// i notki z Undo. `gesture` = znacznik gestu w chwili otwarcia (zainstalowane gestem → od razu ekran z Undo).
  case show(gesture: Bool)
}

/// Niepowodzenie drugiego zapisu (agent-link po hookach albo hooki po agent-link przy Undo): zdanie z powodem
/// i cichy odnośnik „Try again” (`retry`: `.connect` albo `.undo`). Przyczyna trwała (`permanent`: cudzy plik,
/// dowiązanie w miejscu celu) — zdanie mówi, co zrobić, a „Try again” nie jest pokazywane (powtórka bez zmiany
/// na dysku dałaby tę samą odmowę).
public struct ConnectProblem: Equatable, Sendable {
  public var text: String
  public var retry: ConnectEvent
  public var permanent: Bool

  public init(text: String, retry: ConnectEvent, permanent: Bool = false) {
    self.text = text
    self.retry = retry
    self.permanent = permanent
  }
}

/// Odmowa agent-link, której powtórka nie zmieni: cudzy plik, dowiązanie albo nie-plik w miejscu celu (kody
/// `foreign-file`, `symlink`, `not-a-file` z `error.code`, ścieżka z `error.path`). Ekran Connect obiecuje wtedy tylko
/// ustawienia i mówi jednym zdaniem, dlaczego polecenia nie będzie.
public struct ConnectLinkBlock: Equatable, Sendable {
  public var code: String
  /// Ścieżka do wyświetlenia (`~/...`).
  public var path: String
  /// Odmowę dała notka albo jej katalog (inaczej polecenie): instalacja odmawia w całości, więc nie wchodzi żadne.
  public var note: Bool

  public static let codes: Set<String> = ["foreign-file", "symlink", "not-a-file"]

  public static func from(_ d: HooksDocument) -> ConnectLinkBlock? {
    guard let e = d.error, codes.contains(e.code), let p = e.path, !p.isEmpty else { return nil }
    return ConnectLinkBlock(code: e.code, path: ConnectPreview.tilde(p), note: p.contains("/skills/"))
  }

  /// Jedno zdanie: co nie wejdzie i dlaczego.
  public var sentence: String {
    let what = note ? ConnectCopy.linkBlockedBoth : ConnectCopy.linkBlockedCommand
    switch code {
    case "foreign-file": return "\(what) a different file is already at \(path)."
    case "symlink": return "\(what) \(path) is a link."
    default: return "\(what) \(path) is not a plain file or folder."
    }
  }

  /// Co zrobić (po porażce zapisu): przenieść przeszkodę, potem „Set up…” w Settings › Agents.
  public var whatToDo: String {
    code == "foreign-file" ? ConnectCopy.linkMoveFile : code == "symlink" ? ConnectCopy.linkMoveLink : ConnectCopy.linkMoveIt
  }

  /// To samo na ekranie „Set up…” (tam „Try again” sprawdza jeszcze raz).
  public var whatToDoHere: String {
    (code == "foreign-file" ? "Move that file" : code == "symlink" ? "Move that link" : "Move it") + ", then try again."
  }
}

public enum ConnectEffect: Equatable, Sendable {
  /// Oba podglądy: `hooks install --dry-run` i `agent-link install --dry-run` (wyniki: `.previewOutput`,
  /// `AgentLinkEvent.previewOutput`).
  case preview(codex: Bool)
  /// Sam podgląd agent-link (tryb „Set up…”).
  case linkPreview
  case linkInstall(expect: String?)
  case linkUninstallPreview
  case linkUninstall(expect: String?)
  /// Znacznik gestu przełącznika sterowania przez agenta (`AgentSwitch.installedByGesture`).
  case setLinkedByGesture(Bool)
  case install(expect: String?, codex: Bool)
  case uninstallPreview
  case uninstall(expect: String?)
  case setHooksSkipped(Bool)
  case saveCodex(Bool)
  /// Plik `.command` z `FirstSession` (treść) i linia do pokazania przy niepowodzeniu.
  case openTerminal(file: String, line: String)
  case markConnectDone
  /// Odśwież stan hooków (`HooksMonitor.recheck`) — widget reaguje na werdykt.
  case recheckHooks
  case close
  case showTour
  /// Krok 3 okna „Get started” (ekran przewodnika albo lista z „Show me”).
  case meetGuide
  case openSetup
  /// Lista „Get started” w tym samym oknie (krok 1 „Start modularOS”); okno zostaje otwarte, hooki bez zmian.
  case showList
  /// Onboarding 2: następny krok okna Set Up (okno zostaje otwarte).
  case next
}

public struct ConnectFlow: Equatable, Sendable {
  public private(set) var phase: ConnectPhase = .rows
  public private(set) var claude: OnboardingClaude = .unknown
  public private(set) var daemonRunning = false
  public private(set) var sessions = 0
  public private(set) var codexFound = false
  public private(set) var codexSelected = false
  public private(set) var preview: ConnectPreview?
  /// Podgląd zlecony, wyniku jeszcze nie ma.
  public private(set) var previewing = false
  /// Podgląd nie wyszedł (np. odmowa demona) — Connect i tak próbuje zapisu bez `--expect`.
  public private(set) var previewError: String?
  public private(set) var installed: ConnectInstalled?
  public private(set) var terminal: ConnectTerminal = .idle
  /// Licznik zdarzeń w chwili podłączenia (nil przed podłączeniem albo bez odczytu).
  public private(set) var eventsBaseline: Int?
  public private(set) var liveEvent = false
  /// Jeden ponowny podgląd po `changed-since-preview` na okno; drugi raz = komunikat i „Try again”.
  private var retriedStale = false
  /// Zamknięcie okna zlecone przez automat (efekt `.close`): następne `.closed` nie jest krzyżykiem.
  private var closing = false
  let hasNotch: Bool
  /// Zapisany wybór Codexa (`hooks.codexSelected`); nil = zaznaczony, gdy wykryty.
  private var codexChoice: Bool?
  /// Podgląd hooków (bez agent-link); `preview` = ten podgląd z doklejonymi plikami agent-link.
  private var hooksPart: ConnectPreview?
  /// Podgląd agent-link: pliki do zapisu, suma `--expect`, treść do „Show changes”.
  public private(set) var linkPart: ConnectPreview?
  public private(set) var linkPreviewing = false
  public private(set) var linkPreviewError: String?
  /// Podgląd agent-link odmówił z przyczyny trwałej: ekran nie obiecuje polecenia ani notki, zapis po hookach nie idzie.
  public private(set) var linkBlocked: ConnectLinkBlock?
  /// Kod ostatniej porażki zapisu agent-link w trybie „Set up…” (`changed-since-preview` → „Try again” = nowy podgląd).
  private var lastLinkErrorCode: String?
  /// Zapis polecenia i notki w toku.
  public private(set) var linking = false
  /// Polecenie i notka zapisane z tego okna (albo już były zainstalowane gestem przy `show`).
  public private(set) var linked = false
  public private(set) var problem: ConnectProblem?
  /// Tryb „Set up…”: tylko polecenie i notka, bez hooków.
  public private(set) var linkOnly = false
  /// Undo: najpierw agent-link (`.link`), potem hooki (`.hooks`).
  private var undoStage: UndoStage?
  private var gestureAtShow = false
  /// Stan zwykłego Connect sprzed „Set up…” (wraca po zamknięciu).
  private var phaseBeforeLink: ConnectPhase = .rows
  private var installedBeforeLink: ConnectInstalled?

  enum UndoStage: Equatable, Sendable { case link, hooks }

  public init(hasNotch: Bool, codexFound: Bool = false, codexChoice: Bool? = nil) {
    self.hasNotch = hasNotch
    self.codexFound = codexFound
    self.codexChoice = codexChoice
    self.codexSelected = codexFound && (codexChoice ?? true)
  }

  public var scene: ConnectedScene { ConnectedScene.make(sessions: sessions, liveEvent: liveEvent) }
  /// Brak Claude Code i Codexa: jedna akcja „Install Claude Code”.
  public var nothingToConnect: Bool { claude == .missing && !codexFound }

  public mutating func handle(_ e: ConnectEvent) -> [ConnectEffect] {
    switch e {
    case .start:
      return requestPreview()
    case let .claude(c):
      let was = claude
      claude = c
      // Claude Code doinstalowany w trakcie: nowy podgląd (zmienia się plik i liczby).
      if was == .missing, case .found = c, phase == .rows { return requestPreview() }
      return []
    case let .daemon(r):
      let was = daemonRunning
      daemonRunning = r
      // Pomocnik właśnie ruszył (okno otwarte przed „Start modularOS”): podgląd sprzed startu nie wyszedł, więc nowy.
      if r, !was, phase == .rows, preview == nil, !previewing { return requestPreview() }
      return []
    case let .sessions(n):
      sessions = max(0, n)
      return []
    case let .hookEvents(n):
      if phase == .connected {
        if let b = eventsBaseline { if n > b { liveEvent = true } } else { eventsBaseline = n }
      }
      return []
    case let .codexDetected(found):
      guard found != codexFound else { return [] }
      codexFound = found
      codexSelected = found && (codexChoice ?? true)
      return phase == .rows ? requestPreview() : []
    case let .toggleCodex(on):
      guard codexFound, phase == .rows || isFailed, on != codexSelected else { return [] }
      codexSelected = on
      codexChoice = on
      return [.saveCodex(on)] + requestPreview()
    case let .previewOutput(r):
      guard previewing else { return [] }
      previewing = false
      switch r {
      case let .success(d) where d.result == .preview || d.result == .unchanged:
        hooksPart = ConnectPreview.from(d)
        previewError = nil
      case let .success(d):
        hooksPart = nil
        previewError = ConnectFlow.message(d)
      case let .failure(f):
        hooksPart = nil
        previewError = ConnectCopy.failure(f)
      }
      rebuildPreview()
      return []
    case .connect:
      if linkOnly {
        guard phase == .rows || isFailed, !linkPreviewing, !linking else { return [] }
        // Pliki zmieniły się po podglądzie albo coś stoi w miejscu celu: „Try again” to nowy podgląd (bez starej sumy),
        // nie ta sama odmowa jeszcze raz.
        if linkBlocked != nil || (isFailed && lastLinkErrorCode.map { $0 == "changed-since-preview" || ConnectLinkBlock.codes.contains($0) } == true) {
          phase = .rows
          lastLinkErrorCode = nil
          linkPart = nil
          rebuildPreview()
          return requestPreview()
        }
        phase = .installing
        linking = true
        return [.linkInstall(expect: linkPart?.linkExpect)]
      }
      // Polecenie i notka nie weszły po hookach: „Try again” zapisuje tylko je (przy przyczynie trwałej — nic).
      if phase == .connected, problem?.retry == .connect, problem?.permanent == false, !linking {
        problem = nil
        linking = true
        return [.linkInstall(expect: nil)]
      }
      guard phase == .rows || isFailed, !previewing else { return [] }
      phase = .installing
      return [.setHooksSkipped(false), .install(expect: preview?.expect, codex: codexSelected)]
    case let .installOutput(r):
      guard phase == .installing else { return [] }
      switch r {
      case let .success(d) where d.result == .installed || d.result == .unchanged:
        phase = .connected
        installed = ConnectInstalled(backups: d.backups, codex: codexSelected)
        // Podgląd już powiedział, że polecenia nie będzie (cudzy plik): bez drugiego zapisu, zdanie mówi, co zrobić.
        if let b = linkBlocked {
          problem = ConnectProblem(text: b.sentence + " " + b.whatToDo, retry: .connect, permanent: true)
          return [.markConnectDone, .recheckHooks]
        }
        // Drugi zapis: polecenie i notka (suma z podglądu agent-link; bez podglądu zapis i tak odmawia przy cudzym pliku).
        linking = true
        problem = nil
        return [.markConnectDone, .recheckHooks, .linkInstall(expect: linkPart?.linkExpect)]
      case let .success(d) where d.error?.code == "changed-since-preview" && !retriedStale:
        // Plik zmienił się między podglądem a zapisem: nowy podgląd, użytkownik klika Connect jeszcze raz.
        retriedStale = true
        phase = .rows
        return requestPreview()
      case let .success(d):
        phase = .failed(ConnectFlow.message(d))
        return []
      case let .failure(f):
        phase = .failed(ConnectCopy.failure(f))
        return []
      }
    case .notNow:
      guard phase != .installing, phase != .undoing else { return [] }
      if linkOnly { closing = true; return [.close] }
      // Hooki świadomie pominięte: widget pokazuje sesje bez stanu na żywo; Setup pozwala wrócić.
      closing = true
      return phase == .connected ? [.close] : [.setHooksSkipped(true), .markConnectDone, .recheckHooks, .close]
    case .undo:
      guard phase == .connected, !linking else { return [] }
      phase = .undoing
      undoStage = .link
      problem = nil
      // Przełącznik zamyka się od razu przy kliknięciu, zanim cokolwiek zostanie usunięte.
      return [.setLinkedByGesture(false), .linkUninstallPreview]
    case let .undoPreviewOutput(r):
      guard phase == .undoing, undoStage == .hooks else { return [] }
      if case let .success(d) = r, d.result == .preview || d.result == .nothingToRemove {
        if d.result == .nothingToRemove { return finishUndo() }
        return [.uninstall(expect: d.expect)]
      }
      return undoFailed(ConnectFlow.hooksUndoMessage(r))
    case let .undoOutput(r):
      guard phase == .undoing, undoStage == .hooks else { return [] }
      if case let .success(d) = r, d.result == .uninstalled || d.result == .nothingToRemove { return finishUndo() }
      return undoFailed(ConnectFlow.hooksUndoMessage(r))
    case .startSession:
      let f = FirstSession.self
      return [.openTerminal(file: f.commandFile(f.sessionLine), line: f.sessionLine)]
    case .startCodexSession:
      // Tylko z ekranu, który pokazuje ten przycisk: Codex jest na Macu i zaznaczony.
      guard codexFound, codexSelected else { return [] }
      let f = FirstSession.self
      return [.openTerminal(file: f.commandFile(f.codexSessionLine), line: f.codexSessionLine)]
    case .installClaude:
      let f = FirstSession.self
      return [.openTerminal(file: f.commandFile(f.installLine), line: f.installLine)]
    case let .terminal(opened, line):
      terminal = opened ? .opened : .failed(command: line)
      return []
    case .done:
      closing = true
      if linkOnly { return [.close] }
      return phase == .connected ? [.markConnectDone, .close] : [.close]
    case .continueSetup:
      return phase == .connected ? [.markConnectDone, .next] : [.next]
    case .tour:
      closing = true
      return (phase == .connected ? [.markConnectDone] : []) + [.close, .showTour]
    case .meetGuide:
      return phase == .connected ? [.markConnectDone, .meetGuide] : [.meetGuide]
    case .openSetup:
      // Okno Set Up nie staje nad „Get started”: najpierw zamknięcie (bez decyzji o hookach), potem Set Up.
      closing = true
      return [.close, .openSetup]
    case .backToStart:
      // Ten sam ekran listy co „‹ Get started”: żadnej decyzji o hookach, żadnego startu.
      return [.showList]
    case .closed:
      // Tryb „Set up…” nie dotyczy hooków ani okna pierwszego startu; zamknięcie wraca do zwykłego Connect.
      if linkOnly {
        closing = false
        guard phase != .installing, phase != .undoing, !linking else { return [] }
        linkOnly = false
        phase = phaseBeforeLink
        installed = installedBeforeLink
        problem = nil
        rebuildPreview()
        return []
      }
      // Zamknięcie, które zleciło samo okno (Not now, Done, przewodnik, Set Up): decyzja już zapadła albo nie dotyczy hooków.
      if closing { closing = false; return phase == .connected ? [.markConnectDone] : [] }
      // Krzyżyk po decyzji: jak „Done”.
      if phase == .connected { return [.markConnectDone] }
      // W trakcie zapisu albo cofania: nic (wynik i tak przyjdzie).
      if phase == .installing || phase == .undoing { return [] }
      // Krzyżyk przed decyzją = „Not now”: widget włącza się z podstawowym stanem, okno nie wraca samo przy starcie.
      return [.setHooksSkipped(true), .markConnectDone, .recheckHooks]
    }
  }

  private var isFailed: Bool { if case .failed = phase { return true }; return false }

  private mutating func requestPreview() -> [ConnectEffect] {
    linkPreviewing = true
    if linkOnly { return [.linkPreview] }
    previewing = true
    return [.preview(codex: codexSelected)]
  }

  private mutating func finishUndo() -> [ConnectEffect] {
    phase = .rows
    installed = nil
    eventsBaseline = nil
    liveEvent = false
    undoStage = nil
    if linkOnly { return requestPreview() }
    return [.recheckHooks] + requestPreview()
  }

  private mutating func undoFailed(_ text: String) -> [ConnectEffect] {
    phase = .connected
    undoStage = nil
    problem = ConnectProblem(text: text, retry: .undo)
    return []
  }

  private mutating func rebuildPreview() {
    if linkOnly { preview = linkPart; return }
    preview = hooksPart.map { h in
      var p = h
      if let l = linkPart {
        p.files += l.files
        p.linkExpect = l.linkExpect
        p.diff = [h.diff, l.diff].filter { !$0.isEmpty }.joined(separator: "\n")
      }
      return p
    }
  }

  // MARK: agent-link

  public mutating func handle(link e: AgentLinkEvent) -> [ConnectEffect] {
    switch e {
    case let .show(gesture):
      guard phase != .installing, phase != .undoing, !linking else { return [] }
      if !linkOnly { phaseBeforeLink = phase == .connected ? .connected : .rows; installedBeforeLink = installed }
      linkOnly = true
      gestureAtShow = gesture
      phase = .rows
      installed = nil
      linked = false
      problem = nil
      preview = nil
      return requestPreview()
    case let .previewOutput(r):
      guard linkPreviewing else { return [] }
      linkPreviewing = false
      switch r {
      case let .success(d) where d.result == .preview || d.result == .unchanged:
        linkPart = ConnectPreview(files: ConnectPreview.linkFiles(d), expect: nil, linkExpect: d.expect,
                                  diff: ConnectPreview.tildeHeaders(d.files.compactMap(\.diff).filter { !$0.isEmpty }.joined(separator: "\n")))
        linkPreviewError = nil
        linkBlocked = nil
        // „Set up…” przy poleceniu i notce już zainstalowanych gestem: od razu ekran z Undo.
        if linkOnly, d.result == .unchanged, gestureAtShow, phase == .rows { phase = .connected; linked = true }
      case let .success(d):
        linkPart = nil
        linkPreviewError = ConnectFlow.linkMessage(d)
        linkBlocked = ConnectLinkBlock.from(d)
      case let .failure(f):
        linkPart = nil
        linkPreviewError = ConnectCopy.failure(f)
        linkBlocked = nil
      }
      rebuildPreview()
      return []
    case let .installOutput(r):
      guard linking else { return [] }
      linking = false
      if case let .success(d) = r, d.result == .installed || d.result == .unchanged {
        linked = true
        problem = nil
        lastLinkErrorCode = nil
        if linkOnly { phase = .connected }
        // Jedyne miejsce, które stawia znacznik gestu: udany zapis po kliknięciu (Connect, Try again, Set up).
        return [.setLinkedByGesture(true)]
      }
      var text: String
      var block: ConnectLinkBlock?
      switch r {
      case let .success(d):
        text = ConnectFlow.linkMessage(d)
        block = ConnectLinkBlock.from(d)
        lastLinkErrorCode = d.error?.code
      case let .failure(f):
        text = ConnectCopy.linkFailure(f)
        lastLinkErrorCode = nil
      }
      // „Set up…”: coś stoi w miejscu celu (zapis odmówił po podglądzie) — ten sam ekran co przy odmowie podglądu.
      if linkOnly, let b = block {
        linkBlocked = b
        linkPart = nil
        phase = .rows
        rebuildPreview()
        return []
      }
      if let b = block { text += " " + (linkOnly ? b.whatToDoHere : b.whatToDo) }
      if linkOnly { phase = .failed(text) } else { problem = ConnectProblem(text: text, retry: .connect, permanent: block != nil) }
      return []
    case let .undoPreviewOutput(r):
      guard phase == .undoing, undoStage == .link else { return [] }
      if case let .success(d) = r, d.result == .preview || d.result == .nothingToRemove {
        if d.result == .nothingToRemove { return linkRemoved() }
        return [.linkUninstall(expect: d.expect)]
      }
      return undoFailed(ConnectFlow.linkUndoMessage(r))
    case let .undoOutput(r):
      guard phase == .undoing, undoStage == .link else { return [] }
      if case let .success(d) = r, d.result == .uninstalled || d.result == .nothingToRemove { return linkRemoved() }
      return undoFailed(ConnectFlow.linkUndoMessage(r))
    }
  }

  /// Polecenie i notka zdjęte: w trybie „Set up…” koniec, inaczej hooki.
  private mutating func linkRemoved() -> [ConnectEffect] {
    linked = false
    if linkOnly { return finishUndo() }
    undoStage = .hooks
    return [.uninstallPreview]
  }

  /// Zdanie z dokumentu agent-link (kod odmowy → własne zdanie EN, ścieżka z `error.path`).
  public static func linkMessage(_ d: HooksDocument) -> String {
    guard let e = d.error else { return ConnectCopy.linkGeneric }
    if let b = ConnectLinkBlock.from(d) { return b.sentence }
    switch e.code {
    case "foreign-file", "symlink", "not-a-file": return ConnectCopy.linkGeneric
    case "no-app", "bad-app": return ConnectCopy.linkNoApp
    case "changed-since-preview": return ConnectCopy.linkChanged
    case "locked": return ConnectCopy.linkLocked
    default: return ConnectCopy.linkGeneric
    }
  }

  static func linkUndoMessage(_ r: Result<HooksDocument, DaemonCLIFailure>) -> String {
    switch r {
    case let .success(d): return linkMessage(d)
    case let .failure(f): return ConnectCopy.linkFailure(f)
    }
  }

  static func hooksUndoMessage(_ r: Result<HooksDocument, DaemonCLIFailure>) -> String {
    switch r {
    case let .success(d): return message(d)
    case let .failure(f): return ConnectCopy.failure(f)
    }
  }

  static let lowLevel: [String: String] = [
    "symlink": "The settings file is a link to another file, so modularOS left it alone. Edit it by hand or replace the link with a file.",
    "node-missing": "Node.js was not found on this Mac. Run the setup line again, then try again.",
    "shim-missing": "Part of modularOS is missing. Run the setup line again, then try again.",
    "app-location": "modularOS is not in the Applications folder. Move it there, then try again.",
    "launcher-edited": "The hook launcher was edited by hand, so modularOS left it alone. Run the setup line again to restore it.",
    "bad-json": "The settings file is not valid JSON, so modularOS left it alone. Fix the file, then try again.",
  ]

  /// Błąd pliku (zły JSON, zła struktura, dowiązanie) z nazwą pliku z `error.path`: który z dwóch plików
  /// poprawić. Plik Codexa: jedna droga dla każdego Maca — poprawić plik (`install --codex` kończy się kodem 3 i nie
  /// podłącza też Claude Code; bez Claude Code odznaczenie Codexa nie zostawia niczego do podłączenia).
  static func fileProblem(_ e: DaemonCLIErrorInfo) -> String? {
    let what: String
    switch (e.kind, e.code) {
    case (_, "symlink"): what = "is a link to another file"
    case ("bad-json", _): what = "is not valid JSON"
    case ("bad-structure", _): what = "has an unexpected structure"
    default: return nil
    }
    guard let path = e.path, !path.isEmpty else { return nil }
    let shown = ConnectPreview.tilde(path)
    if path.contains("/.codex/") {
      return "Codex's hooks file (\(shown)) \(what), so modularOS left it alone. Fix the file, then try again."
    }
    return "Claude Code's settings file (\(shown)) \(what), so modularOS left it alone. Fix the file, then try again."
  }

  /// Zdanie z dokumentu demona (`error.message`, potem `summary`), po angielsku.
  public static func message(_ d: HooksDocument) -> String {
    if let e = d.error, let own = fileProblem(e) { return own }
    // Komunikaty niskopoziomowe rdzenia nie są tłumaczone: okno pokazuje własne zdanie EN dobrane po kodzie błędu.
    if let e = d.error, let own = lowLevel[e.code] ?? lowLevel[e.kind] { return own }
    if let m = d.error?.message, !m.isEmpty { return m }
    return d.summary.isEmpty ? ConnectCopy.genericFailure : d.summary
  }
}

// MARK: - Terminal: pierwsza sesja i instalacja Claude Code

public enum FirstSession {
  /// Folder pierwszej sesji (nowy, pusty: Claude Code może raz zapytać o zaufanie do folderu).
  public static let folder = "modularOS-first-session"
  /// Krótkie, nieszkodliwe polecenie (kilka sekund planu Claude).
  public static let prompt = "Say hello in one short sentence."
  public static let sessionLine = "mkdir -p ~/\(folder) && cd ~/\(folder) && claude \"\(prompt)\""
  /// To samo dla Codexa (kilka sekund planu ChatGPT); Codex może raz zapytać o logowanie albo zaufanie do folderu.
  public static let codexSessionLine = "mkdir -p ~/\(folder) && cd ~/\(folder) && codex \"\(prompt)\""
  public static let installLine = OnboardingFlow.claudeInstallHint

  /// Treść pliku `.command`: interaktywna powłoka logowania użytkownika (ta sama PATH co jego Terminal, więc ten sam
  /// `claude`), po zakończeniu polecenia zostaje otwarta. `line` = stała z tego pliku (bez apostrofów).
  public static func commandFile(_ line: String) -> String {
    precondition(!line.contains("'") && !line.contains("\n"), "linia z apostrofem albo nowym wierszem")
    return """
    #!/bin/sh
    # modularOS: opened from the app. Close this window when you are done.
    clear
    echo '\(line)'
    exec "${SHELL:-/bin/zsh}" -l -i -c '\(line.replacingOccurrences(of: "~/", with: "\"$HOME\"/")); exec "${SHELL:-/bin/zsh}" -l -i'

    """
  }
}

// MARK: - ekran

public struct ConnectTip: Equatable, Sendable {
  public var title: String
  public var text: String
}

/// Co narysować (krok Connect okna Set Up; w kolumnie układa to `HubConnectLines`).
public struct ConnectScreen: Equatable, Sendable {
  public var title: String
  public var lead: String
  public var rows: [OnbRow] = []
  /// Wiersz Codexa z przełącznikiem (nil = Codexa nie ma na Macu).
  public var codex: OnbRow?
  public var codexOn = false
  public var codexEnabled = true
  public var tips: [ConnectTip] = []
  /// Komunikat z kółkiem (restart sesji, błąd, Terminal otwarty).
  public var message: OnbMessage?
  /// Zdanie pod wierszami (podgląd, kopia).
  public var note: String?
  /// Jedno ciche zdanie pod tym, co doda Connect: czego nie da się dodać i dlaczego, albo powód porażki drugiego
  /// zapisu (z cichym odnośnikiem `quietLink`, np. „Try again”). Nie blokuje głównego przycisku.
  public var quiet: String?
  public var quietLink: ConnectLink?
  /// Polecenie do skopiowania (Terminal się nie otworzył, brak Claude Code).
  public var command: String?
  /// Polecenie schowane pod odnośnikiem „Show command” (ekran instalacji Claude Code); błąd Terminala pokazuje je od razu.
  public var commandHidden = false
  public var primary: ConnectButton?
  public var secondary: ConnectButton?
  public var small: String?
  public var links: [ConnectLink] = []
  /// „Show changes” ma co pokazać.
  public var diff: String?
  /// Prompt do skopiowania pod „Copy prompt” (ekran instalacji Claude Code): rozmowa z ChatGPT, Claude albo Codexem
  /// prowadzi przez instalację. Kopiowanie niczego nie zmienia na Macu.
  public var helpPrompt: String?

  public init(title: String, lead: String) {
    self.title = title
    self.lead = lead
  }
}

public struct ConnectButton: Equatable, Sendable {
  public var label: String
  public var enabled: Bool
  public var event: ConnectEvent

  public init(_ label: String, enabled: Bool = true, _ event: ConnectEvent) {
    self.label = label
    self.enabled = enabled
    self.event = event
  }
}

public struct ConnectLink: Equatable, Sendable, Identifiable {
  public var label: String
  public var event: ConnectEvent?
  /// `true` = „Show changes” (arkusz w oknie, nie zdarzenie automatu).
  public var showsDiff: Bool
  public var id: String { label }

  public init(_ label: String, _ event: ConnectEvent?, showsDiff: Bool = false) {
    self.label = label
    self.event = event
    self.showsDiff = showsDiff
  }
}

extension ConnectScreen {
  /// `hooks` = werdykt `HooksMonitor` (okno Set Up). `.outdated` przed zapisem = wariant „po aktualizacji” (szlif 4):
  /// osoba już jest podłączona, więc ekran mówi o aktualizacji, nie o pierwszym podłączeniu. `serviceWaits` = gotowa
  /// aplikacja przed gestem „Start” w oknie Set Up (usługa sama nie ruszy).
  public static func make(_ f: ConnectFlow, hooks: HooksState? = nil,
                          serviceWaits: Bool = ConnectScreen.serviceWaitsForStart(),
                          serviceFailure: String? = ConnectScreen.serviceFailure()) -> ConnectScreen {
    if f.linkOnly { return linkOnly(f) }
    switch f.phase {
    case .connected, .undoing: return connected(f)
    case .rows, .installing, .failed:
      let s = rows(f, serviceWaits: serviceWaits, serviceFailure: serviceFailure)
      return hooks == .outdated && f.phase == .rows && !f.nothingToConnect ? outdated(s, f) : s
    }
  }

  /// Szlif 4 (kadr 1.7): zdanie o aktualizacji, wiersz Claude Code „Needs you”, notatka „Replaces N entries…”,
  /// przycisk „Update”, bez „Not now. The widget stays empty” (widget już działa).
  static func outdated(_ base: ConnectScreen, _ f: ConnectFlow) -> ConnectScreen {
    var s = base
    s.lead = HubCopy.hooksOutdatedLead
    if let i = s.rows.firstIndex(where: { $0.id == "claude" }) {
      s.rows[i].subtitle = HubCopy.hooksOutdatedRow
      s.rows[i].hint = false
      s.rows[i].trailing = .status(HubCopy.needsYou, .waiting, dot: true)
    }
    if let c = f.preview?.files.first(where: { $0.target == "claude" }) {
      s.note = HubCopy.hooksOutdatedNote(c.added + c.replaced, path: c.path)
    } else if !f.previewing {
      s.note = HubCopy.hooksOutdatedNote(nil, path: nil)
    }
    if let p = s.primary, p.event == .connect { s.primary = ConnectButton(HubCopy.update, enabled: p.enabled, .connect) }
    s.links.removeAll { $0.event == .notNow }
    return s
  }

  /// Gotowa aplikacja przed gestem „Start” w oknie Set Up (podaje aplikacja; w testach i bez aplikacji: nie).
  public static var serviceWaitsForStart: () -> Bool = { false }

  /// Pomocnik nie ruszył: prawdziwe zdanie (podaje aplikacja ze stanu nadzorcy; nil = brak błędu).
  public static var serviceFailure: () -> String? = { nil }

  static func rows(_ f: ConnectFlow, serviceWaits: Bool, serviceFailure: String? = nil) -> ConnectScreen {
    var s = rowsScreen(f, serviceWaits: serviceWaits, serviceFailure: serviceFailure)
    // Przycisk do miejsca, gdzie usługę się uruchamia (wiersz usługi mówi, że jeszcze nie ruszyła): lista „Get started”
    // z krokiem 1 w tym samym oknie, nie okno Repair. Sam przycisk niczego nie uruchamia.
    if !f.nothingToConnect, !f.daemonRunning, serviceWaits, serviceFailure == nil {
      if s.secondary == nil { s.secondary = ConnectButton(ConnectCopy.backToStart, .backToStart) }
      else { s.links.insert(ConnectLink(ConnectCopy.backToStart, .backToStart), at: 0) }
    }
    return s
  }

  private static func rowsScreen(_ f: ConnectFlow, serviceWaits: Bool, serviceFailure: String?) -> ConnectScreen {
    let C = ConnectCopy.self
    if f.nothingToConnect {
      // Wymaganie wprost na początku, instalacja jednym przyciskiem; polecenie pod „Show command” (z „Copy”).
      var s = ConnectScreen(title: C.title, lead: C.leadNothing)
      s.rows = [OnbRow(id: "claude", icon: .terminal, title: "Claude Code", subtitle: C.claudeMissing, hint: true)]
      s.command = FirstSession.installLine
      s.commandHidden = true
      s.note = C.installTerminal
      s.primary = ConnectButton(C.installClaude, .installClaude)
      s.links = [ConnectLink(C.notNow, .notNow)]
      s.helpPrompt = ClaudeInstallPrompt.text
      switch f.terminal {
      case .opened: s.message = OnbMessage(tone: .waiting, bold: C.terminalOpenBold, text: C.installWaiting)
      case .failed:
        // Terminal się nie otworzył: polecenie od razu widoczne, komunikat o porażce i bez zdania „A Terminal window
        // opens…”, które przestało być prawdą.
        s.message = OnbMessage(tone: .bad, bold: C.terminalFailedBold, text: C.terminalFailedText)
        s.commandHidden = false
        s.note = nil
      case .idle: break
      }
      return s
    }
    var s = ConnectScreen(title: C.title, lead: C.lead)
    s.rows.append(claudeRow(f))
    if f.codexFound {
      s.codex = OnbRow(id: "codex", icon: .terminal, title: "Codex",
                       subtitle: f.codexSelected ? C.codexOn : C.codexOff)
      s.codexOn = f.codexSelected
      s.codexEnabled = f.phase != .installing
    }
    // Gotowa aplikacja przed gestem „Start” w oknie Set Up: usługa sama nie ruszy, więc bez „Starting”.
    let waitsForStart = !f.daemonRunning && serviceWaits
    // Nieudany start pomocnika: prawdziwe zdanie zamiast „Starting” bez końca.
    if !f.daemonRunning, let fail = serviceFailure {
      s.rows.append(OnbRow(id: "service", icon: .sessions, title: C.helper, subtitle: fail, hint: true,
                           trailing: .status("Not running", .neutral, dot: false)))
    } else {
      s.rows.append(OnbRow(id: "service", icon: .sessions, title: "Agents service",
                           subtitle: f.daemonRunning ? C.serviceOn : waitsForStart ? C.serviceNotStarted : C.serviceStarting,
                           trailing: .status(f.daemonRunning ? "Ready" : waitsForStart ? "Not started" : "Starting",
                                             f.daemonRunning ? .ok : waitsForStart ? .neutral : .waiting, dot: !waitsForStart)))
    }
    s.rows.append(OnbRow(id: "widget", icon: .module, title: "Widget", subtitle: f.hasNotch ? C.widgetNotch : C.widgetNoNotch,
                         trailing: .status("Ready", .ok, dot: true)))
    // Trzy rzeczy, które dodaje Connect, i zdanie o zgodzie: widoczne przed kliknięciem, niezależnie od podglądu.
    s.tips = things(f)
    s.lead = s.tips.count == 3 ? C.leadThree : s.tips.count == 2 ? C.leadTwo : C.leadOne
    // Polecenia nie będzie (cudzy plik w miejscu celu): bez zdania o zgodzie na jego użycie, za to jedno ciche zdanie
    // dlaczego. Connect dla ustawień działa jak zwykle.
    if let b = f.linkBlocked { s.quiet = b.sentence } else { s.small = C.allowSmall }
    switch f.phase {
    case .installing:
      s.note = f.preview?.sentence
      s.primary = ConnectButton(C.connecting, enabled: false, .connect)
    case let .failed(msg):
      s.message = OnbMessage(tone: .bad, bold: C.failedBold, text: msg)
      // „Try again” to znów zapis hooków: zdanie ostatniego podglądu (pełne ścieżki plików) zostaje przy nim, więc
      // ponowny zapis nie idzie bez pokazanych ścieżek.
      s.note = f.previewing ? C.checkingChanges : (f.preview?.sentence ?? f.previewError)
      s.primary = ConnectButton(C.tryAgain, .connect)
      s.links = [ConnectLink(C.notNow, .notNow)]
    default:
      // Bez Claude Code i z odznaczonym Codexem nie ma czego podłączyć: Connect nieaktywny, notatka mówi, co zrobić.
      let nothingSelected = f.claude == .missing && !f.codexSelected
      s.note = nothingSelected ? C.turnCodexOn : f.previewing ? C.checkingChanges : (f.preview?.sentence ?? f.previewError)
      s.primary = ConnectButton(C.connect, enabled: !f.previewing && !nothingSelected, .connect)
      if let p = f.preview, !p.diff.isEmpty {
        s.diff = p.diff
        // Przy odmowie polecenia „Show changes” stoi obok cichego zdania: osoba widzi, co Connect jednak zapisze.
        if f.linkBlocked != nil { s.quietLink = ConnectLink(C.showChanges, nil, showsDiff: true) }
        else { s.links.append(ConnectLink(C.showChanges, nil, showsDiff: true)) }
      }
      if f.claude == .missing { s.secondary = ConnectButton(C.installClaude, .installClaude) }
      s.links.append(ConnectLink(C.notNow, .notNow))
    }
    return s
  }

  /// Co dodaje Connect: ustawienia (hooki), polecenie i notka. Bez Claude Code (sam Codex): ustawienia Codexa
  /// i polecenie, bez notki. Podgląd agent-link odmówił z przyczyny trwałej: same ustawienia (tylko to się zapisze).
  static func things(_ f: ConnectFlow) -> [ConnectTip] {
    let C = ConnectCopy.self
    let claude = f.claude != .missing
    var out = [ConnectTip(title: claude ? C.thingSettings : C.thingCodexSettings, text: C.thingSettingsText)]
    if f.linkBlocked != nil { return out }
    out.append(ConnectTip(title: C.thingCommand, text: C.thingCommandText))
    if claude { out.append(ConnectTip(title: C.thingNote, text: C.thingNoteText)) }
    return out
  }

  /// Tryb „Set up…”: sam podgląd polecenia i notki („Set up”), po zapisie ekran z Undo.
  static func linkOnly(_ f: ConnectFlow) -> ConnectScreen {
    let C = ConnectCopy.self
    switch f.phase {
    case .connected, .undoing:
      var s = ConnectScreen(title: C.linkDoneTitle, lead: C.linkDoneLead)
      s.small = C.allowSmall
      s.primary = ConnectButton(C.done, .done)
      if let p = f.problem {
        s.quiet = p.text
        if !p.permanent { s.quietLink = ConnectLink(C.tryAgain, p.retry) }
      }
      if f.phase == .undoing { s.note = C.linkRemoving } else { s.links = [ConnectLink(C.undo, .undo)] }
      return s
    case .rows where f.linkBlocked != nil:
      // Coś stoi w miejscu celu: bez obietnicy dwóch rzeczy i bez zdania o zgodzie, także w trakcie ponownego
      // sprawdzania. Jedno zdanie, co blokuje i co zrobić, z cichym „Try again” (nowy podgląd, zapisu nie próbuje).
      let b = f.linkBlocked!
      var s = ConnectScreen(title: C.linkTitle, lead: AgentCopy.setUpBlockedLead)
      if f.linkPreviewing { s.note = C.checkingChanges } else {
        s.quiet = b.sentence + " " + b.whatToDoHere
        s.quietLink = ConnectLink(C.tryAgain, .connect)
      }
      s.links = [ConnectLink(AgentCopy.notNow, .notNow)]
      return s
    case .rows, .installing, .failed:
      var s = ConnectScreen(title: C.linkTitle, lead: C.linkLead)
      s.tips = [ConnectTip(title: C.thingCommand, text: C.thingCommandText)]
      if f.claude != .missing { s.tips.append(ConnectTip(title: C.thingNote, text: C.thingNoteText)) }
      s.small = C.allowSmall
      s.note = f.linkPreviewing ? C.checkingChanges
        : f.linkBlocked.map { $0.sentence + " " + $0.whatToDoHere } ?? (f.linkPart?.sentence ?? f.linkPreviewError)
      if let d = f.linkPart?.diff, !d.isEmpty { s.diff = d; s.links.append(ConnectLink(C.showChanges, nil, showsDiff: true)) }
      switch f.phase {
      case .installing: s.primary = ConnectButton(C.connecting, enabled: false, .connect)
      case let .failed(msg):
        s.message = OnbMessage(tone: .bad, bold: C.failedBold, text: msg)
        s.primary = ConnectButton(C.tryAgain, .connect)
      default:
        // Coś stoi w miejscu celu: „Try again” sprawdza jeszcze raz (nowy podgląd), zapisu nie próbuje.
        s.primary = f.linkBlocked != nil && !f.linkPreviewing ? ConnectButton(C.tryAgain, .connect)
          : ConnectButton(C.linkSetUp, enabled: !f.linkPreviewing, .connect)
      }
      s.links.append(ConnectLink(AgentCopy.notNow, .notNow))
      return s
    }
  }

  static func claudeRow(_ f: ConnectFlow) -> OnbRow {
    let C = ConnectCopy.self
    switch f.claude {
    case let .found(version, minOk):
      let sub = minOk == false ? C.claudeTooOld : C.claudeFound(sessions: f.sessions)
      return OnbRow(id: "claude", icon: .terminal, title: "Claude Code", chip: version, subtitle: sub, hint: minOk == false,
                    trailing: .status("Found", .ok, dot: true))
    case .missing:
      return OnbRow(id: "claude", icon: .terminal, title: "Claude Code", subtitle: C.claudeMissingWithCodex, hint: true,
                    trailing: .status("Not installed", .neutral, dot: false))
    case .unknown:
      return OnbRow(id: "claude", icon: .terminal, title: "Claude Code", subtitle: C.claudeChecking,
                    trailing: .status("Checking", .neutral, dot: false))
    }
  }

  static func connected(_ f: ConnectFlow) -> ConnectScreen {
    let C = ConnectCopy.self
    // Bez Claude Code podłączony jest tylko Codex: podpowiedzi mówią, gdzie mu odpowiedzieć, a „Continue” prowadzi do Learn.
    let codexOnly = f.claude == .missing
    var s: ConnectScreen
    switch f.scene {
    case let .restart(n):
      s = ConnectScreen(title: C.lookUp, lead: C.showing(n))
      s.tips = codexOnly ? C.tipsCodex : C.tips
      s.message = OnbMessage(tone: .waiting, bold: C.restartBold, text: codexOnly ? C.restartTextCodex : C.restartText)
      s.primary = ConnectButton(C.continueSetup, .continueSetup)
      s.secondary = ConnectButton(C.doneForNow, .done)
    case .startSession:
      let claudeHere: Bool = { if case .found = f.claude { return true }; return false }()
      // Bez Claude Code, z Codexem na Macu i zaznaczonym: ten sam przycisk, Terminal otwiera Codexa.
      let codexStart = !claudeHere && f.codexFound && f.codexSelected
      // Pierwszy agent startuje w kroku 3 okna „Get started” (przewodnik, a bez Claude Code przykładowe zdanie w „+”):
      // stąd żadnej osobnej sesji, tylko prowadzenie do tego kroku. Dawne „Start a session” zostaje w automacie.
      s = ConnectScreen(title: claudeHere ? C.guideTitle : C.startTitle,
                        lead: claudeHere ? AgentCopy.connectedLead : C.startLeadCodexNotch)
      if claudeHere {
        s.primary = ConnectButton(C.meetGuide, .meetGuide)
      } else if codexStart {
        s.primary = ConnectButton(C.firstAgentNext, .meetGuide)
        s.secondary = ConnectButton(C.continueSetup, .continueSetup)
      } else {
        s.primary = ConnectButton(C.continueSetup, .continueSetup)
      }
      switch f.terminal {
      case .opened: s.message = OnbMessage(tone: .waiting, bold: C.terminalOpenBold, text: claudeHere ? C.terminalOpenText : C.terminalOpenTextCodex)
      case let .failed(cmd):
        s.message = OnbMessage(tone: .bad, bold: C.terminalFailedBold, text: C.terminalFailedText)
        s.command = cmd
      case .idle: break
      }
      if claudeHere { s.secondary = ConnectButton(C.doneForNow, .done) }
    case .firstDot:
      s = ConnectScreen(title: C.dotTitle, lead: C.dotLead)
      s.tips = codexOnly ? C.tipsCodex : C.tips
      s.primary = ConnectButton(C.continueSetup, .continueSetup)
      s.secondary = ConnectButton(C.doneForNow, .done)
      // „Continue” prowadzi do następnej pozycji listy: Learn (krok Glauki jest schowany).
      s.small = C.nextLearn
    }
    // Onboarding 2 (projekt §4.1): stopka Continue · Done for now · Take the tour · Undo; bez „More you can add in
    // Setup” (to już jest Set Up).
    s.links.append(ConnectLink(C.tour, .tour))
    if f.phase == .undoing {
      s.note = C.undoing
    } else if let i = f.installed {
      s.note = i.sentence + (i.codex ? " " + C.codexApprove : "")
      // Undo czeka na koniec zapisu polecenia i notki (inaczej oba zapisy biegłyby naraz).
      if !f.linking { s.links.append(ConnectLink(C.undo, .undo)) }
    }
    // Drugi zapis nie wyszedł (polecenie i notka po hookach albo hooki po Undo polecenia): jedno ciche zdanie
    // z powodem i cichy „Try again” obok; główny przycisk dalej prowadzi dalej. Przyczyna trwała: zdanie mówi, co
    // zrobić, bez „Try again”.
    if let p = f.problem, f.phase == .connected {
      s.quiet = p.text
      if !p.permanent { s.quietLink = ConnectLink(C.tryAgain, p.retry) }
    }
    return s
  }
}

// MARK: - teksty (EN)

public enum ConnectCopy {
  public static let title = "Connect your agents"
  public static let lead = "modularOS found these on this Mac. One click connects them and turns the widget on."
  public static let leadNothing = HubCopy.claudeRequired
  /// Ekran instalacji: co się stanie po „Install Claude Code”.
  public static let installTerminal = "A Terminal window opens for the install and sign-in. Follow what it says, then come back here."
  public static let showCommand = "Show command"
  public static let helper = "modularOS helper"
  public static let claudeMissing = "Not installed. Takes 1–2 minutes, then you sign in with your Claude account. "
    + "A paid plan is needed."
  public static let claudeMissingWithCodex = "Not installed. Your Codex sessions show without it, and Glauka thinks with Codex."
  public static let claudeTooOld = "This version is older than modularOS needs. In Terminal: claude update"
  public static let claudeChecking = "Looking for Claude Code on this Mac."
  public static func claudeFound(sessions n: Int) -> String {
    n == 0 ? "Found. No sessions running." : n == 1 ? "Found. 1 session running." : "Found. \(n) sessions running."
  }
  public static let codexOn = "Found. After this, approve the hooks once in Codex with /hooks."
  public static let codexOff = "Found. Not connected. Turn on to show your Codex sessions."
  /// Bez Claude Code i z odznaczonym Codexem (Connect nieaktywny).
  public static let turnCodexOn = "Turn Codex on to connect it."
  /// co zrobić, gdy Codex poprosi o zatwierdzenie (zdanie przy kopii po zapisie).
  public static let codexApprove = "If Codex asks to approve the hooks, type /hooks in Codex and approve the modularOS ones."
  public static let serviceOn = "Running on this Mac only."
  public static let serviceStarting = "Starting on this Mac. Connect works while it starts."
  /// Gotowa aplikacja przed gestem: usługę uruchamia krok 1 listy „Get started” (przycisk „Back to Start modularOS”).
  public static let serviceNotStarted = "modularOS is not started yet. Start it from the Get started list."
  public static let backToStart = "Back to Start modularOS"
  public static let widgetNotch = "This screen has a notch. The widget turns on when you connect."
  /// bez wcięcia widget działa, tylko siada u góry na środku.
  public static let widgetNoNotch = "This screen has no notch. The widget sits at the top center of the screen and "
    + "turns on when you connect."
  public static let checkingChanges = "Checking what would change…"
  public static let nothingToChange = "Everything is already in place. Connect turns the widget on."
  public static let copyFirst = "A copy of the file is saved first, and you can undo this here."
  public static let undoHere = "You can undo this here."
  public static let undoNoBackup = "Your files had no modularOS entries before, so Undo simply removes them."
  public static let undo = "Undo"
  public static let undoing = "Removing the modularOS entries…"
  public static let connect = "Connect"
  public static let connecting = "Connecting…"
  public static let showChanges = "Show changes"
  /// Pominięte hooki wpuszczają widget (`WidgetGate.hooksReady(.skipped)`): sesje bez stanu na żywo.
  public static let notNow = "Not now. The widget shows basic status only"
  public static let installClaude = "Install Claude Code"
  public static let installWaiting = "When Claude Code is installed, sign in once in Terminal. This window moves on by itself."
  public static let tryAgain = "Try again"
  public static let failedBold = "That didn't work."
  public static let genericFailure = "modularOS could not change the settings file. Nothing was changed."

  public static let lookUp = "Connected. Look up."
  public static func showing(_ n: Int) -> String {
    n == 1 ? "1 session is showing at the notch." : "\(n) sessions are showing at the notch."
  }
  public static let tips = [
    ConnectTip(title: "Rest the pointer on the notch", text: "The list of your agents opens. The one that needs you is first."),
    ConnectTip(title: "Click a line", text: "You jump to that agent’s terminal."),
    ConnectTip(title: "Answer from the widget", text: "When an agent asks for permission, Allow and Deny are right there."),
  ]
  public static let restartBold = "Restart running sessions to see live status."
  public static let restartText = "They started before modularOS, so they show basic status only and cannot be answered "
    + "from the widget yet. Sessions you start from now on report live."
  public static let restartTextCodex = "They started before modularOS, so they show after their next step. Sessions you "
    + "start from now on report live."
  /// Podłączony tylko Codex: trzecia podpowiedź mówi, gdzie odpowiedzieć (Codex nie przyjmuje odpowiedzi z widgetu).
  public static let tipsCodex = [
    ConnectTip(title: "Rest the pointer on the notch", text: "The list of your agents opens. The one that needs you is first."),
    ConnectTip(title: "Click a line", text: "You jump to that agent’s terminal."),
    ConnectTip(title: "Jump to the question", text: "When Codex asks, its line says answer in Codex. Click it."),
  ]
  public static let done = "Done"
  /// Odnośnik po kroku Connect: pokaz „How modularOS works” w tym samym oknie.
  public static let tour = HowItWorksCopy.link
  public static let continueSetup = "Continue"
  public static let doneForNow = "Done for now"
  public static let nextLearn = HubCopy.connectNextLearn
  public static let startTitle = "Connected. Now start a session."
  public static let startLead = "No agent is running yet. Start one and watch the notch."
  public static let startLeadCodex = "No session is running. Start Codex and watch the notch."
  public static let startSession = "Start a session"
  /// Po podłączeniu z Claude Code: prowadzenie do kroku 3 (przewodnik).
  public static let guideTitle = AgentCopy.connectedTitle
  public static let meetGuide = AgentCopy.nextSetUpWithClaude
  /// Bez Claude Code (sam Codex): krok 3 otwiera „+” z przykładowym zdaniem.
  public static let firstAgentNext = "Next: start your first agent"
  public static let startLeadCodexNotch = "No session is running. Start your first agent from the notch, then watch it there."
  public static let startSmall = "Opens Terminal with Claude Code and one short prompt. It uses a few seconds of your "
    + "Claude plan. Claude Code may first ask you to sign in or to trust the new folder."
  public static let startSmallCodex = "Opens Terminal with Codex and one short prompt. It uses a few seconds of your "
    + "ChatGPT plan. Codex may first ask you to sign in or to trust the new folder."
  public static let terminalOpenBold = "Terminal is open."
  public static let terminalOpenText = "Answer Claude Code there, then look at the top of your screen."
  public static let terminalOpenTextCodex = "Answer Codex there, then look at the top of your screen."
  public static let terminalFailedBold = "Terminal did not open."
  public static let terminalFailedText = "Paste this into Terminal yourself:"
  public static let dotTitle = "That dot is your agent."
  public static let dotLead = "Orange means working. It turns green when the agent is done and amber when it needs you."

  public static func entries(_ n: Int) -> String { n == 1 ? "1 entry" : "\(n) entries" }

  // MARK: polecenie i notka (agent-link)

  /// Trzy rzeczy, które dodaje Connect (pod wierszami ekranu).
  public static let leadThree = "Connect adds three things to this Mac. Nothing else changes."
  public static let leadTwo = "Connect adds two things to this Mac. Nothing else changes."
  public static let leadOne = "Connect adds one thing to this Mac. Nothing else changes."
  public static let thingSettings = "Claude Code settings"
  public static let thingCodexSettings = "Codex settings"
  public static let thingCommand = "A small command"
  public static let thingNote = "A short note"
  public static let thingSettingsText = "So the notch can show your agents. A copy of the old file is kept."
  public static let thingCommandText = "Lets Claude read and change modularOS settings."
  public static let thingNoteText = "Tells Claude the command exists."
  public static let allowFirst = "Claude changes a setting only after you allow its command."
  public static let askHere = "Some changes, like remote access, also ask you here at the top of the screen."
  /// Zdanie pod przyciskami ekranu Connect i „Set up…”.
  public static let allowSmall = allowFirst + " " + askHere

  public static func linkSentence(_ f: ConnectFileChange) -> String {
    let verb = f.isNew ? "Adds" : "Updates"
    return f.target == "command" ? "\(verb) the modularos command at \(f.path)." : "\(verb) a short note for Claude at \(f.path)."
  }

  /// Początek zdania `ConnectLinkBlock.sentence`.
  public static let linkBlockedCommand = "The modularos command can't be added:"
  public static let linkBlockedBoth = "The modularos command and note can't be added:"
  public static let linkMoveFile = "Move that file, then choose " + AgentCopy.setUpRow + " in Settings › Agents."
  public static let linkMoveLink = "Move that link, then choose " + AgentCopy.setUpRow + " in Settings › Agents."
  public static let linkMoveIt = "Move it, then choose " + AgentCopy.setUpRow + " in Settings › Agents."
  public static let linkNoApp = "modularOS could not find its own app folder, so the command for Claude was not added."
  public static let linkChanged = "The files changed after the preview, so modularOS wrote nothing; try again."
  public static let linkLocked = "Another modularOS step was writing at the same time, so nothing was written; try again."
  public static let linkGeneric = "modularOS could not change its command for Claude, and nothing else changed."

  /// Awaria wywołania `agent-link` (klasy, bez treści): jedno zdanie.
  public static func linkFailure(_ f: DaemonCLIFailure) -> String {
    switch f {
    case .timeout: return "The agents service did not answer in time, so the command for Claude was not changed."
    case .launchFailed: return "The agents service is not available yet, so the command for Claude was not changed."
    case .decode, .exitMismatch: return "This app and its agents service do not match, so update modularOS and try again."
    default: return linkGeneric
    }
  }

  /// Tryb „Set up…” (Settings › Agents, `modularos show connect`).
  public static let linkTitle = "Let Claude use modularOS"
  public static let linkLead = "Set up adds two things to this Mac. Nothing else changes."
  public static let linkSetUp = "Set up"
  public static let linkDoneTitle = "Claude can use modularOS."
  public static let linkDoneLead = "The command and the note are in place. Undo removes both and turns agent changes off."
  public static let linkRemoving = "Removing the command and the note…"

  /// Prośba o pomoc przy instalacji Claude Code (ekran bez Claude Code i Codexa).
  public static let copyPrompt = AgentCopy.copyPrompt
  public static let promptHelp = "Stuck? Copy this prompt into ChatGPT, Claude or Codex. It walks you through the install."

  /// Awaria wywołania CLI (klasy, bez treści).
  public static func failure(_ f: DaemonCLIFailure) -> String {
    switch f {
    case .timeout: return "The agents service did not answer in time. Nothing was changed."
    case .launchFailed: return "The agents service is not available yet. Wait a moment, then try again."
    case .decode, .exitMismatch: return "This app and its agents service do not match. Update modularOS, then try again."
    default: return genericFailure
    }
  }
}

// MARK: - dockd agent-link (CLI)

/// `dockd agent-link …` (polecenie `modularos` w `~/.local/bin` i notka dla Claude).
public enum AgentLinkCall: Equatable, Sendable {
  case install(dryRun: Bool, expect: String?)
  case uninstall(dryRun: Bool, expect: String?)
  case status

  public var writes: Bool {
    switch self {
    case let .install(d, _), let .uninstall(d, _): return !d
    case .status: return false
    }
  }

  /// Klasa do logu.
  public var logClass: String {
    switch self {
    case let .install(d, _): return d ? "link-preview" : "link-install"
    case let .uninstall(d, _): return d ? "link-uninstall-preview" : "link-uninstall"
    case .status: return "link-status"
    }
  }
}

/// Odświeżenie ścieżki aplikacji w `~/.local/bin/modularos` przy starcie: tylko po instalacji gestem (polecenie
/// założone z Connect albo „Set up…”) i nie z tymczasowej kopii App Translocation (usługa i tak jej nie zapisze).
public enum AgentLinkRefresh {
  public static func shouldRun(installedByGesture: Bool, appPath: String) -> Bool {
    installedByGesture && appPath.hasPrefix("/") && appPath.hasSuffix(".app") && !appPath.contains("/AppTranslocation/")
  }
}

/// Stan polecenia i notki z `agent-link status --json` (`files[].state`): `installed`, `outdated`, `missing`,
/// `foreign`, `not-needed`.
public struct AgentLinkState: Equatable, Sendable {
  public var result: HooksResult
  public var command: String
  public var note: String
  public var commandPath: String?
  public var notePath: String?

  public init(result: HooksResult, command: String, note: String, commandPath: String? = nil, notePath: String? = nil) {
    self.result = result
    self.command = command
    self.note = note
    self.commandPath = commandPath
    self.notePath = notePath
  }

  /// Oba zainstalowane (notka niepotrzebna bez katalogu Claude).
  public var installed: Bool { result == .ok }

  public static func from(_ data: Data) throws -> AgentLinkState {
    let d = try HooksDocument.decode(data)
    guard d.command == .status else { throw DaemonJSONError.badValue("command") }
    let raw = try DaemonJSON.rootObject(data)
    var states: [String: (String, String?)] = [:]
    for case let f as [String: Any] in raw["files"] as? [Any] ?? [] {
      if let t = f["target"] as? String, let st = f["state"] as? String { states[t] = (st, f["path"] as? String) }
    }
    return AgentLinkState(result: d.result, command: states["command"]?.0 ?? "missing", note: states["note"]?.0 ?? "missing",
                          commandPath: states["command"]?.1, notePath: states["note"]?.1)
  }
}

extension DaemonCLI {
  /// Argumenty po `dockd.cjs`. Pakiet aplikacji (pierwszy kandydat skryptu) bierze usługa z miejsca `dockd.cjs`.
  public func arguments(_ call: AgentLinkCall) throws -> [String] {
    func expectArgs(_ e: String?) throws -> [String] {
      guard let e else { return [] }
      guard DaemonJSON.isSha256Hex(e) else { throw DaemonCLIFailure.badInput("expect") }
      return ["--expect", e]
    }
    switch call {
    case let .install(dryRun, expect):
      return ["agent-link", "install", "--json"] + (dryRun ? ["--dry-run"] : []) + (try expectArgs(expect))
    case let .uninstall(dryRun, expect):
      return ["agent-link", "uninstall", "--json"] + (dryRun ? ["--dry-run"] : []) + (try expectArgs(expect))
    case .status:
      return ["agent-link", "status", "--json"]
    }
  }

  /// Wywołanie blokuje do 15 s — nie z wątku głównego. Wynik: dokument i bajty stdout (stan z `files[].state`).
  public func agentLinkRaw(_ call: AgentLinkCall) -> Result<(HooksDocument, Data), DaemonCLIFailure> {
    let args: [String]
    do { args = try arguments(call) } catch { return .failure(error as? DaemonCLIFailure ?? .badInput("argv")) }
    let r = runner.run(executable: location.node, arguments: [location.dockd] + args, environment: environment,
                       cwd: cwd, timeoutMs: timeoutMs, maxBytes: maxBytes)
    if let e = r.error { return .failure(.launchFailed(e)) }
    if r.timedOut { return .failure(.timeout) }
    if r.truncated { return .failure(.tooBig) }
    guard let exit = r.exit else { return .failure(.noExit) }
    let code: Int32
    switch exit {
    case let .code(c): code = c
    case let .signal(s): return .failure(.signal(s))
    }
    let doc: HooksDocument
    do {
      doc = try HooksDocument.decode(r.stdout)
      let sub = HooksCommand(rawValue: args[1])
      if let c = doc.command, c != sub { throw DaemonJSONError.badValue("command") }
    } catch {
      return .failure(.decode(error as? DaemonJSONError ?? .notJSON, exit: code))
    }
    guard doc.exitCode == Int(code) else { return .failure(.exitMismatch(json: doc.exitCode, process: code)) }
    return .success((doc, r.stdout))
  }

  public func agentLink(_ call: AgentLinkCall) -> Result<HooksDocument, DaemonCLIFailure> {
    agentLinkRaw(call).map(\.0)
  }

  /// `dockd agent-link refresh --json --app <abs>`: pierwszy kandydat w naszym skrypcie = ten pakiet (tylko własny
  /// plik, bez zakładania czegokolwiek). Wynik: pole `result` (`refreshed`, `unchanged`, `not-installed`, `skipped`).
  /// Blokuje — tylko poza wątkiem głównym.
  public func agentLinkRefresh(app: String) -> Result<String, DaemonCLIFailure> {
    guard app.hasPrefix("/"), !app.contains("\0"), !app.contains("\n") else { return .failure(.badInput("app")) }
    let r = runner.run(executable: location.node, arguments: [location.dockd, "agent-link", "refresh", "--json", "--app", app],
                       environment: environment, cwd: cwd, timeoutMs: timeoutMs, maxBytes: maxBytes)
    if let e = r.error { return .failure(.launchFailed(e)) }
    if r.timedOut { return .failure(.timeout) }
    if r.truncated { return .failure(.tooBig) }
    guard let exit = r.exit else { return .failure(.noExit) }
    let code: Int32
    switch exit {
    case let .code(c): code = c
    case let .signal(s): return .failure(.signal(s))
    }
    guard let root = try? DaemonJSON.rootObject(r.stdout), root["command"] as? String == "refresh",
          let result = root["result"] as? String else { return .failure(.decode(.notJSON, exit: code)) }
    guard (root["exitCode"] as? Int).map({ $0 == Int(code) }) == true else {
      return .failure(.exitMismatch(json: root["exitCode"] as? Int ?? -1, process: code))
    }
    return .success(result)
  }

  public func agentLinkStatus() -> Result<AgentLinkState, DaemonCLIFailure> {
    agentLinkRaw(.status).flatMap { _, data in
      do { return .success(try AgentLinkState.from(data)) } catch {
        return .failure(.decode(error as? DaemonJSONError ?? .notJSON, exit: 0))
      }
    }
  }
}
