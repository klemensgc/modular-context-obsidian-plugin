// Stan widoku okna „Set Up This Mac” (WP-ENABLER etap 2): czyste dane, z których `SetupView` rysuje cztery strony
// w jednej kolumnie (`SetupColumnModel`), i akcje, które oddaje kontrolerowi. Kontroler (`SetupController`) składa ten stan
// z automatu `SetupSession`, zgód, rejestru i budowniczego; uprząż zrzutów składa go ręcznie. Widok nie decyduje o niczym.
// Plik bez typów aplikacji poza SwiftUI — kompiluje go też uprząż zrzutów.
import Foundation
import MOCore

/// Przycisk w wierszu.
struct SetupButtonVM: Equatable, Identifiable {
  enum Role: Equatable { case secondary, quiet, accent }
  var label: String
  var action: SetupAction
  var role: Role = .secondary
  var enabled = true
  var id: String { label }
}

/// Wiersz listy (strona „Your Mac”, źródła budowniczego).
struct SetupRowVM: Equatable, Identifiable {
  var id: String
  var title: String
  var detail: String
  var level: StatusLevel
  /// Kropka pomarańczowa = krok w toku.
  var running = false
  var chip: String?
  var buttons: [SetupButtonVM] = []
  /// Wyszarzony (czeka na inny krok, niedostępny).
  var dimmed = false
  /// Zdanie pod wierszem (uwaga po nieudanym kroku).
  var attention: String?
}

/// Szuflada „What I'm running” (S2a).
struct SetupDrawerVM: Equatable {
  var step: SetupStepID
  var stepTitle: String
  var commands: [String]
  var why: String
  var output: [String]
  /// „About 1–2 min”.
  var time: String
  var mode: Mode
  var message: String?
  /// Po nieudanym kroku: „Try again” w szufladzie.
  var canRetry = false
  /// Etykieta przycisku po planie: „Run”, a dla kroku w Terminalu „Open Terminal”.
  var runLabel = SetupCopy.run
  /// Krok skończył się błędem: najpierw ludzkie zdanie, potem szczegóły i „Copy details” (recenzja, must 1).
  var failed = false
  /// Tekst do schowka przy „Copy details”: krok, kod, polecenia, ostatnie wiersze wyjścia, folder logów.
  var details = ""

  enum Mode: Equatable {
    /// Plan na sucho, czeka na „Run”.
    case preview
    case running
    /// Krok przekazany do Terminala.
    case terminal
    /// Kolejka doszła do kroku w Terminalu: „Open Terminal” (nic jeszcze nie otwarto).
    case yourTurn
    case finished
  }
}

/// Ramka „Your turn” w Obsidianie (S4 jako stan strony „Your Mac”).
struct SetupObsidianTurnVM: Equatable {
  var vaultPath: String
}

/// Strona „Permissions”.
struct SetupPermissionsVM: Equatable {
  struct Field: Equatable, Identifiable {
    var id: SetupConsentID
    var title: String
    var body: String
    var on: Bool
    var doneInTerminal: Bool
    var advanced: Bool
    var enabled = true
    /// Zgoda `t.claude` przy Codexie na tym Macu (Claude Code opcjonalny): zdanie przy źródle ma wariant z Codexem.
    var codexOnMac = false
  }
  /// Zapis zgód przerwany przez silnik: czy coś się zapisało i zdanie po ludzku pod nim (tytuł źródła, które nie
  /// przeszło, albo prośba o aktualizację, gdy silnik nie podał powodu). Surowy powód silnika idzie tylko do logu.
  struct SaveFailure: Equatable {
    var partial: Bool
    var detail: String
  }
  var tech: [Field] = []
  /// Zgody techniczne spełnione w Terminalu są zwinięte do jednego wiersza; „Show” je rozwija.
  var techOpen = false
  var data: [Field] = []
  var folders: [String] = []
  var missingFolders: Set<String> = []
  var folderError: String?
  var note: String?
  /// nil = ostatni zapis się udał albo go nie było. Osobne pole, nie zdanie w `note`.
  var saveFailure: SaveFailure?
  var saving = false
  var loadError: String?
  /// Wybór w oknie różni się od zapisanego stanu zgód (albo jego zapis odrzuci walidacja folderów): „Save” ma co
  /// zapisać. Bez zmian „Save” jest nieaktywny.
  var changed = false
  /// Zgody zapisane jako włączone (przełącznik danych przy zapisanym „on” wyłącza od razu, z prawdziwym zdaniem).
  var saved: Set<SetupConsentID> = []
}

/// Strona „Your Mac”.
struct SetupMacVM: Equatable {
  var title: String = SetupCopy.checking
  var lead: String = SetupCopy.macLead
  var rows: [SetupRowVM] = []
  var group: [SetupRowVM] = []
  var groupOpen = false
  var groupSummary = ""
  var drawer: SetupDrawerVM?
  var obsidianTurn: SetupObsidianTurnVM?
  /// Jedno zdanie zamiast listy (konto bez administratora, Mac niewspierany, kod 2, pusty strumień).
  var failure: String?
  var failureDetail: String?
  var showMeFirst = false
  var busy = false
  var ready = false
  var canContinue = false
  /// Czy jest coś, co „Fix everything” może zrobić (inaczej główny przycisk prowadzi dalej).
  var canFix = true
  /// Gotowa aplikacja przed gestem usługi (`ReadyAppStart.mainButtonTakesEnter` = false). „Fix everything” w kolumnie
  /// nigdy nie bierze gołego Entera (tylko `⌘↵` albo klik w słowo); przy false jego pomoc mówi też, gdzie usługa trzyma dane.
  var fixTakesEnter = true
  /// Gotowa aplikacja przy instalacji ze źródeł: jeden wiersz wyboru nad listą (przy braku wyboru jedyny na stronie).
  var choice: SetupRowVM?
}

/// Etap budowniczego na stronie „Your vault”.
struct SetupStageVM: Equatable, Identifiable {
  var id: String
  var agent: String
  var detail: String
  var level: StatusLevel
  var running = false
  var trailing = ""
}

/// Strona „Your vault”.
struct SetupVaultVM: Equatable {
  enum Mode: Equatable { case sources, running, drafts }
  var mode: Mode = .sources
  var sources: [SetupRowVM] = []
  var stages: [SetupStageVM] = []
  var totals: [(String, Int)] = []
  var message: String?
  var canStart = true
  var startBlocked: String?
  /// Któryś konektor (Gmail, Kalendarz) czeka na włączenie w Claude: zdanie, co tam kliknąć.
  var connectorsNeeded = false

  static func == (a: SetupVaultVM, b: SetupVaultVM) -> Bool {
    a.mode == b.mode && a.sources == b.sources && a.stages == b.stages && a.message == b.message
      && a.canStart == b.canStart && a.startBlocked == b.startBlocked && a.connectorsNeeded == b.connectorsNeeded
      && a.totals.map(\.0) == b.totals.map(\.0) && a.totals.map(\.1) == b.totals.map(\.1)
  }
}

/// Strona „Installed”.
struct SetupInstalledVM: Equatable {
  struct Row: Equatable, Identifiable {
    var id: String
    var what: String
    var when: String
    var canUndo: Bool
    var copy: String
    /// Szary wiersz pod nazwą zamiast „No command to copy.” (np. ścieżka polecenia `modularos`).
    var detail: String? = nil
  }
  var rows: [Row] = []
  /// Arkusz potwierdzenia cofnięcia (polecenia z planu na sucho).
  var confirm: (what: String, commands: [String])?
  /// Ostrzeżenie w arkuszu cofania (co jeszcze przestanie działać).
  var confirmWarning: String?
  /// Zdanie arkusza zamiast „modularOS will run exactly this:” (cofanie bez polecenia w Terminalu).
  var confirmLead: String?
  var message: String?
  var busy = false

  static func == (a: SetupInstalledVM, b: SetupInstalledVM) -> Bool {
    a.rows == b.rows && a.confirm?.what == b.confirm?.what && a.confirm?.commands == b.confirm?.commands
      && a.confirmWarning == b.confirmWarning && a.confirmLead == b.confirmLead && a.message == b.message && a.busy == b.busy
  }
}

/// Arkusz „Change…” przy wierszu vaulta.
struct SetupVaultSheetVM: Equatable {
  var createNew = true
  var name = SetupVaultDefault.name
  var existingPath = ""
  var path = ""
  var warnings: [String] = []
  var error: String?
}

struct SetupViewState: Equatable {
  var page: SetupPage = .permissions
  var firstRun = false
  /// Build bez silnika w `Contents/Resources/enabler/` (setup-16).
  var noEngine = false
  var permissions = SetupPermissionsVM()
  var mac = SetupMacVM()
  var vault = SetupVaultVM()
  var installed = SetupInstalledVM()
  var vaultSheet: SetupVaultSheetVM?
  /// Ekran i fokus kolumny okna (`SetupColumn`).
  var column = SetupColumn()
}

/// Akcje widoku (wykonawca: `SetupController`).
enum SetupAction: Equatable {
  case page(SetupPage)
  case toggleConsent(SetupConsentID, Bool)
  case toggleTechDone
  case addFolder
  case removeFolder(String)
  case continueConsents
  case fix(SetupStepID)
  case run(SetupStepID)
  case fixEverything
  case stop
  case recheck
  case showMeFirst(Bool)
  case toggleGroup
  case hideDrawer
  case openTerminal(SetupStepID)
  case changeVault
  case openObsidian
  case skipPluginOn
  case continueToTour
  case done
  case copy(String)
  case openConnectors
  case openFullDiskAccess
  case startBuilder
  case stopBuilder
  case undo(String)
  case confirmUndo
  case cancelUndo
  case sheetMode(Bool)
  case sheetName(String)
  case sheetChooseFolder
  case sheetSave
  case sheetCancel
  // Wiersz wyboru wobec instalacji ze źródeł (gotowa aplikacja).
  case useThisApp
  case keepSourceBuild
  case confirmSwitch
  case cancelSwitch
  case revertSwitch
  case quitThisCopy
  /// Nawigacja okna (ekran, fokus, edycja): bez zapisu i bez skutków na Macu.
  case nav(SetupNav)
}
