// Działające sesje Claude Code dla kroku 3 onboardingu (DT-18; artboardy `Onb-3`, `Onb-3-polaczony`,
// `Onb-3-restart`): z `GET /api/agents?monitor=1` (R1: zawsze `monitor=1`, bez efektu widza) zostają wyłącznie żywe
// sesje interaktywne — wiersz nie zamknięty (`closed`), nie pusty (`empty`), nie w tle (`kind: "background"`: sędzia,
// komendant, agenci bez terminala). Z wiersza czytamy nazwę, `sessionId` i `cwd` (ONB3: polecenie wznowienia TEJ
// sesji, `claude --resume <id>` w jej folderze), identyfikator wiersza (`id`, skok do terminala z kroku 3) i dwa
// liczniki usługi dla kroku 3 okna „Get started”: `usedModularos` (sesja wywołała polecenie `modularos`) i `turnsDone`
// (zakończone tury); reszta wiersza (`feed`, `activity`, …) nie jest czytana.
// Nazwy, identyfikatory i ścieżki trafiają tylko do okna onboardingu i do schowka na prośbę („Copy”), nigdy do logu
// (K0-32). Zły korzeń albo zły typ wiersza = pusta lista (onboarding wtedy po prostu nie pokazuje nazw; liczba z tej
// samej listy idzie do `OnboardingEvent.sessions`).
import Foundation

/// Jedna żywa sesja z `/api/agents?monitor=1` (tylko do okna onboardingu).
public struct OnboardingSession: Equatable, Sendable {
  public var name: String
  /// Identyfikator sesji Claude Code (`sessionId` wiersza); nil = brak albo nie wygląda na identyfikator.
  public var sessionId: String?
  /// Folder sesji (`cwd` wiersza, ścieżka bezwzględna); nil = brak albo podejrzany.
  public var cwd: String?
  /// Identyfikator wiersza widoku usługi (`id`, ten sam co w linii wcięcia); nil = brak albo podejrzany.
  public var id: String?
  /// Sesja wywołała polecenie `modularos` (usługa liczy wywołania tras `/api/agent/*`).
  public var usedModularos: Bool
  /// Zakończone tury sesji widziane przez usługę.
  public var turnsDone: Int

  public init(name: String, sessionId: String? = nil, cwd: String? = nil, id: String? = nil, usedModularos: Bool = false,
              turnsDone: Int = 0) {
    self.name = name
    self.sessionId = sessionId
    self.cwd = cwd
    self.id = id
    self.usedModularos = usedModularos
    self.turnsDone = turnsDone
  }
}

public enum OnboardingSessions {
  /// Ścieżka odczytu (jedyne miejsce; `grep '/api/agents'` w strażniku wymaga `monitor=1`).
  public static let path = "/api/agents?monitor=1"

  /// Żywe sesje interaktywne w kolejności demona (pusta nazwa → „session”).
  public static func sessions(fromAgents data: Data) -> [OnboardingSession] {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let rows = root["agents"] as? [Any] else { return [] }
    var out: [OnboardingSession] = []
    for case let r as [String: Any] in rows {
      if r["closed"] as? Bool == true || r["empty"] as? Bool == true { continue }
      if r["kind"] as? String == "background" { continue }
      let name = (r["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let turns = (r["turnsDone"] as? NSNumber).map { max(0, $0.intValue) } ?? 0
      out.append(OnboardingSession(name: name.isEmpty ? "session" : name,
                                   sessionId: sessionId(r["sessionId"]), cwd: cwd(r["cwd"]), id: rowId(r["id"]),
                                   usedModularos: r["usedModularos"] as? Bool == true, turnsDone: turns))
    }
    return out
  }

  /// Krok 3 zaliczony: sesja w folderze przewodnika wywołała `modularos` albo dowolna sesja skończyła turę. Sama żywa
  /// sesja (Claude czeka na zaufanie do folderu albo na logowanie) tego nie daje.
  public static func answered(_ sessions: [OnboardingSession], guideFolder: String) -> Bool {
    sessions.contains { ($0.cwd == guideFolder && $0.usedModularos) || $0.turnsDone >= 1 }
  }

  /// Sesja do „Show Terminal”: wyłącznie sesja w folderze przewodnika. Bez niej nil, a „Show Terminal” otwiera sam
  /// Terminal (okno niezwiązanej sesji nie jest tym, na co czeka człowiek).
  public static func terminalTarget(_ sessions: [OnboardingSession], guideFolder: String) -> String? {
    sessions.first { $0.cwd == guideFolder && $0.id != nil }?.id
  }

  /// Same nazwy (wiersz „N sessions running”).
  public static func names(fromAgents data: Data) -> [String] { sessions(fromAgents: data).map(\.name) }

  /// Identyfikator sesji: litery, cyfry i `-`, 1…64 znaki (UUID Claude Code). Inaczej nil — do polecenia powłoki
  /// trafia tylko to, co nie wymaga cytowania.
  static func sessionId(_ v: Any?) -> String? {
    guard let s = v as? String, !s.isEmpty, s.count <= 64, s.first != "-",
          s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" })
    else { return nil }
    return s
  }

  /// Identyfikator wiersza: 1…128 znaków ASCII bez spacji i znaków sterujących (np. `c:<uuid>`). Inaczej nil.
  static func rowId(_ v: Any?) -> String? {
    guard let s = v as? String, !s.isEmpty, s.count <= 128,
          s.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && $0.value < 0x7f }) else { return nil }
    return s
  }

  /// Folder sesji: ścieżka bezwzględna bez znaków sterujących, do 4096 znaków. Inaczej nil.
  static func cwd(_ v: Any?) -> String? {
    guard let s = v as? String, s.hasPrefix("/"), s.count <= 4096,
          !s.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
    return s
  }
}

/// Polecenia wznowienia sesji z ekranu „Hooks are in” (ONB3). `claude --resume <id>` wznawia dokładnie tę sesję, ale
/// tylko z jej folderu (rozmowy leżą w `~/.claude/projects/<folder>/`), więc przy znanym `cwd` polecenie zaczyna się
/// od `cd`. Bez identyfikatora zostaje `claude --continue` (ostatnia rozmowa w folderze) — tylko zapas.
public enum OnboardingResume {
  /// Polecenie dla jednej sesji (to kopiuje „Copy”).
  public static func command(_ s: OnboardingSession) -> String {
    let base = s.sessionId.map { "claude --resume \($0)" } ?? "claude --continue"
    guard let cwd = s.cwd else { return base }
    return "cd \(shellQuote(cwd)) && \(base)"
  }

  /// Skrót polecenia na wiersz listy (pełne w podpowiedzi i w schowku): identyfikator do 8 znaków.
  public static func display(_ s: OnboardingSession) -> String {
    guard let id = s.sessionId else { return "claude --continue" }
    return id.count > 8 ? "claude --resume \(id.prefix(8))…" : "claude --resume \(id)"
  }

  /// „Copy all”: same polecenia z `cd`, po jednym na linię — bez linii komentarzy, bo domyślny zsh na macOS
  /// (bez `interactive_comments`) zgłasza `command not found: #` przy wklejeniu. Każde polecenie otwiera
  /// sesję, więc wkleja się je pojedynczo do osobnych kart Terminala.
  public static func copyAll(_ sessions: [OnboardingSession]) -> String {
    sessions.map { command($0) }.joined(separator: "\n") + "\n"
  }

  /// Cytowanie dla powłoki: bez cytowania tylko `[A-Za-z0-9_./-]`, inaczej `'…'` z `'` → `'\''`.
  public static func shellQuote(_ s: String) -> String {
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-")
    if !s.isEmpty, s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func oneLine(_ s: String) -> String {
    String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
  }
}
