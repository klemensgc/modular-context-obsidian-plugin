// Środowisko pracy dla polecenia `modularos` (strona `this-mac` listy operacji): zamknięta lista programów do pracy
// z agentami i liczniki sesji według klienta. Wychodzi wyłącznie fakt (`installed` / `not installed`) i liczby:
// żadnych ścieżek, wersji, nazw spoza tej listy, nazw sesji ani tytułów. Program spoza listy nie jest sprawdzany, a klient
// sesji spoza listy liczy się jako `other`. Czysty kod bez AppKit: sprawdzenie pliku i katalog domowy podaje wołający.
import Foundation

public enum AgentWorkplace {
  /// Program do pracy z agentami: jeden klucz `mac.<id>` na pozycję. Lista jest zamknięta.
  public enum App: String, CaseIterable, Sendable {
    case terminal, iterm, warp, ghostty, vscode, cursor, claudeApp = "claude-app", codexApp = "codex-app"

    public var key: AgentOpKey {
      switch self {
      case .terminal: return .macTerminal
      case .iterm: return .macIterm
      case .warp: return .macWarp
      case .ghostty: return .macGhostty
      case .vscode: return .macVscode
      case .cursor: return .macCursor
      case .claudeApp: return .macClaudeApp
      case .codexApp: return .macCodexApp
      }
    }

    /// Nazwa programu (etykieta klucza w liście operacji).
    public var title: String {
      switch self {
      case .terminal: return "Terminal"
      case .iterm: return "iTerm"
      case .warp: return "Warp"
      case .ghostty: return "Ghostty"
      case .vscode: return "VS Code"
      case .cursor: return "Cursor"
      case .claudeApp: return "Claude app"
      case .codexApp: return "Codex app"
      }
    }

    /// Nazwy pakietów `.app`, które znaczą ten program.
    var bundles: [String] {
      switch self {
      case .terminal: return ["Terminal.app"]
      case .iterm: return ["iTerm.app"]
      case .warp: return ["Warp.app"]
      case .ghostty: return ["Ghostty.app"]
      case .vscode: return ["Visual Studio Code.app"]
      case .cursor: return ["Cursor.app"]
      case .claudeApp: return ["Claude.app"]
      case .codexApp: return ["Codex.app"]
      }
    }

    /// Miejsca, w których program może leżeć (Terminal także w katalogu systemowym).
    public func places(home: String) -> [String] {
      var dirs = ["/Applications", home + "/Applications"]
      if self == .terminal { dirs = ["/System/Applications/Utilities", "/Applications/Utilities"] + dirs }
      return dirs.flatMap { d in bundles.map { d + "/" + $0 } }
    }
  }

  /// Czy program z listy jest na tym Macu. Sprawdza tylko istnienie pakietu w znanych miejscach; nic nie uruchamia
  /// i niczego nie czyta z pakietu.
  public static func installed(_ app: App, home: String, exists: (String) -> Bool) -> Bool {
    app.places(home: home).contains(where: exists)
  }

  /// Wszystkie programy z listy naraz.
  public static func installedApps(home: String, exists: (String) -> Bool) -> [App: Bool] {
    var out: [App: Bool] = [:]
    for a in App.allCases { out[a] = installed(a, home: home, exists: exists) }
    return out
  }

  /// Klient żywej sesji: zamknięta lista (`client` wiersza `GET /api/agents`).
  public enum SessionClient: String, CaseIterable, Sendable {
    case terminal, obsidian, claudeApp = "claude-app", codexApp = "codex-app", other

    public var key: AgentOpKey {
      switch self {
      case .terminal: return .macSessionsTerminal
      case .obsidian: return .macSessionsObsidian
      case .claudeApp: return .macSessionsClaudeApp
      case .codexApp: return .macSessionsCodexApp
      case .other: return .macSessionsOther
      }
    }

    public var title: String {
      switch self {
      case .terminal: return "Sessions in a terminal"
      case .obsidian: return "Sessions in Obsidian"
      case .claudeApp: return "Sessions in the Claude app"
      case .codexApp: return "Sessions in the Codex app"
      case .other: return "Other sessions"
      }
    }

    /// Klient z wiersza; brak albo wartość spoza listy (także `background`) = `other`.
    public init(client: String?) {
      self = client.flatMap(SessionClient.init(rawValue:)) ?? .other
    }
  }

  /// Liczby sesji według klienta (każdy klient z listy ma wpis, także zero).
  public static func sessionCounts(clients: [String?]) -> [SessionClient: Int] {
    var out: [SessionClient: Int] = [:]
    for c in SessionClient.allCases { out[c] = 0 }
    for c in clients { out[SessionClient(client: c), default: 0] += 1 }
    return out
  }

  /// Liczby sesji z migawki listy agentów (tylko pole `client`; nazwy, foldery i tytuły zostają w migawce).
  public static func sessionCounts(_ s: AgentsSnapshot) -> [SessionClient: Int] {
    sessionCounts(clients: s.agents.map(\.client))
  }
}

/// Zgoda macOS na sterowanie Terminalem („Jump to terminal”) jako wartość klucza `mac.terminal-control`.
public enum AgentTerminalControl: String, Sendable {
  case allowed, notAllowed = "not allowed", notAsked = "not asked"
}

/// Teksty okien otwieranych przez polecenie na stronach środowiska.
public enum AgentWorkplaceCopy {
  /// Zdanie systemowego okna wyboru folderu (`modularos show add-folder`).
  public static let addFolderMessage = "Choose a folder to add as a project."
}
