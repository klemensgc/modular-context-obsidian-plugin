// Sejf: wszystkie teksty interfejsu (angielski, prosty język; makiety §1–§5). Jedno miejsce — test pilnuje, że
// żaden tekst nie zawiera wartości, a nagłówki nazywają sekrety po nazwie.
import Foundation

public enum VaultCopy {
  public static let windowTitle = "Secrets"
  public static let tabs = ["Secrets", "Access", "Activity", "Import", "Settings"]

  // Menu paska
  public static func menuItem(active: Int) -> String { active == 0 ? "Secrets…" : "Secrets — \(active) active" }

  // Karta pytania
  public static func askTitle(_ r: VaultRequest) -> String {
    let who = who(r.subject)
    if r.reveal { return r.names.count == 1 ? "\(who) wants to print \(r.names[0])" : "\(who) wants to print \(r.names.count) secrets" }
    return r.names.count == 1 ? "\(who) wants \(r.names[0])" : "\(who) wants \(r.names.count) secrets"
  }

  public static func who(_ s: VaultSubject) -> String {
    // Korekta bramki 7: nagłówek = rodzaj agenta, nigdy etykieta z katalogu (agent wybiera ją sam).
    switch s.agent {
    case "claude": return "Claude Code"
    case "codex": return "Codex"
    default: return s.kind == .human ? "A terminal command" : "An agent"
    }
  }

  public static func agentKind(_ s: VaultSubject) -> String {
    switch s.agent {
    case "claude": return "Claude Code"
    case "codex": return "Codex"
    default: return s.kind == .human ? "Terminal" : "Agent"
    }
  }

  public static func askSource(_ s: VaultSubject, home: String = NSHomeDirectory()) -> String {
    agentKind(s) + (s.cwd.map { " · " + VaultNames.shortPath($0, home: home) } ?? "")
  }

  public static func agentSays(_ reason: String) -> String { "Agent says: “\(reason)”" }
  public static func runs(_ cmd: String) -> String { "Runs: \(cmd)" }
  /// Szlif 5: wołający bez agenta w łańcuchu procesów. Agent może sam otworzyć okno Terminala — wtedy też tak wygląda.
  public static let humanCheck = "Did you type this yourself? If not, click Deny."
  public static let warnPrint = "The value goes into the conversation. Any agent on this Mac can read it later."
  public static let warnBurst = "This agent asked for 5 different secrets in 10 minutes."
  public static let deny = "Deny"
  public static let allowOnce = "Allow once"
  public static let scopeAgent = "This agent only"
  public static let scopeProject = "Any agent in this project"
  public static func counter(_ i: Int, of n: Int) -> String { "\(i) of \(n)" }

  public static func duration(_ sec: Int) -> String {
    switch sec {
    case ..<3600: return "\(sec / 60) min"
    default: return sec % 3600 == 0 ? "\(sec / 3600) h" : "\(sec / 60) min"
    }
  }

  public static func allowed(_ a: VaultAllowed, clock: (Int64) -> String) -> String {
    a.once ? "Allowed once" : "Allowed for \(duration(a.ttl)) · until \(clock(a.until))"
  }

  public static let notifyTitle = "An agent is asking for a secret"
  public static let notifyBody = "Look under the notch to allow or deny it."
  /// Jedyne zdanie o prośbie, które może trafić do modelu (Glauka): bez nazw sekretów i agentów.
  public static let modelLine = "An agent is asking for a secret."
  public static func glaukaLine(_ headline: String) -> String { "\(headline). The question is under the notch." }

  // Okno
  public static let addSecret = "Add a secret"
  public static let editSecret = "Edit secret"
  public static let search = "Search by name or label"
  public static let emptyList = "No secrets yet. Add one, or import from 1Password or Bitwarden."
  public static let keepValue = "Leave empty to keep the current value"
  public static let agentsToggle = "Agents can ask for this"
  public static let neverPrint = "Never print to agents"
  public static let longestAccess = "Longest access"
  public static let show = "Show"
  public static let hide = "Hide"
  public static let copy = "Copy"
  public static let copied = "Copied. Clears from the clipboard in 60 s."
  public static let delete = "Delete"
  public static func deleteConfirm(_ name: String) -> String { "Delete \(name)? Agents lose access right away." }
  public static let save = "Save"
  public static let cancel = "Cancel"
  public static let tagAgentsOff = "Agents off"
  public static let tagNeverPrint = "Never print"
  public static let tagPrinted = "Printed"
  public static let never = "never"
  public static let lastUsed = "last used"
  public static let touchIDReason = "show or copy a secret"

  public static let revoke = "Revoke"
  public static let revokeAll = "Revoke all"
  public static let noAccess = "No agent has access right now."
  public static let waiting = "Waiting for you"
  public static func left(_ sec: Int64) -> String {
    if sec <= 0 { return "ending" }
    let h = sec / 3600, m = (sec % 3600) / 60, s = sec % 60
    return h > 0 ? "\(h) h \(m) min left" : m > 0 ? "\(m) min \(s) s left" : "\(s) s left"
  }
  public static func uses(_ used: Int, max: Int?) -> String { max.map { "\(used) of \($0) uses" } ?? (used == 1 ? "1 use" : "\(used) uses") }
  public static func scope(_ s: VaultScope) -> String { s == .agent ? "This agent" : "This project" }

  public static let noActivity = "Nothing yet."
  public static func event(_ e: VaultJournalEntry) -> String {
    switch e.event {
    case .allowed: return e.mode == "print" ? "allowed once" : "allowed " + (e.ttl.map { duration($0) } ?? "")
    case .use: return "used"
    case .refused: return "refused"
    default: return e.event.rawValue
    }
  }

  public static let defaultDuration = "Default duration"
  public static let whenLocked = "When the screen locks"
  public static func lockPolicy(_ p: VaultLockPolicy) -> String {
    switch p {
    case .keep: return "Keep access"
    case .pause: return "Pause until unlock"
    case .revokeAll: return "Revoke all"
    }
  }
  public static let touchIDToAllow = "Require Touch ID to allow"
  public static let installMo = "Install the mo command"
  public static let opShim = "Use mo for op commands"
  public static let opShimLater = "Off. Turn it on only after mo has worked for a few days. See docs/SEJF.md."
  public static let notRunning = "modularOS agent service is not running. Agents can't ask for secrets right now."
  /// Szlif 13: funkcja wyłączona to nie awaria usługi.
  public static let turnedOff = "Secrets for agents are turned off — turn it on in Settings."
  /// Szlif 14: sufit rekordu ukrywa dłuższe przyciski.
  public static func capLine(_ longest: Int) -> String { "\(duration(longest)) is the longest for these secrets" }
  /// Szlif 11: kto w dzienniku i Access — rodzaj agenta i pid, katalog/etykieta dopiero w drugim planie.
  /// „You” tylko dla działań właściciela (wpis bez podmiotu).
  public static func actor(_ s: VaultSubject?) -> String {
    guard let s else { return "You" }
    return agentKind(s) + " · pid \(s.pid)"
  }
  public static func actorDetail(_ s: VaultSubject?, home: String = NSHomeDirectory()) -> String? {
    guard let s else { return nil }
    let parts = [s.label.map { "“\($0)”" }, s.cwd.map { VaultNames.shortPath($0, home: home) }].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  public static func actor(_ w: VaultJournalEntry.Who?) -> String {
    guard let w else { return "You" }
    let kind = w.agent == "claude" ? "Claude Code" : w.agent == "codex" ? "Codex" : (w.kind == "human" ? "Terminal" : "Agent")
    return kind + (w.pid.map { " · pid \($0)" } ?? "")
  }
  public static func actorDetail(_ w: VaultJournalEntry.Who?) -> String? {
    guard let w else { return nil }
    let parts = [w.label.map { "“\($0)”" }, w.folder].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  /// Szlif 10: krok po imporcie.
  public static let deleteExportTitle = "Delete the export file?"
  public static let deleteExportBody = "It holds the exported passwords as plain text. If Time Machine ran while it was on disk, a copy may still be in your backup."
  public static let keepFile = "Keep"
  public static let deleteFile = "Delete file"

  public static func error(_ e: VaultError) -> String {
    switch e {
    case .badName: return "Use letters, digits, _ . or -, starting with a letter (64 max)."
    case .nameTaken: return "A secret with this name already exists."
    case .badLabel: return "Labels: lowercase letters, digits and -, up to 8."
    case .missingField: return "Fill in the value."
    case .tooLarge: return "Too long. A field can hold up to 64 KB."
    case .tooMany: return "Secrets is full (2000 secrets)."
    case .badTtl: return "Pick one of the durations."
    case .notFound: return "This secret no longer exists."
    case .storeFailed: return "Couldn't save to the keychain."
    case .unreadable: return "Secrets can't read the keychain. Nothing was changed."
    }
  }

  public static func fieldLabel(_ f: String) -> String {
    switch f {
    case "value": return "Value"
    case "username": return "Username"
    case "password": return "Password"
    case "url": return "Website"
    case "text": return "Text"
    default: return f
    }
  }

  public static func kindLabel(_ k: VaultKind) -> String {
    switch k {
    case .password: return "Password"
    case .apiKey: return "API key"
    case .token: return "Token"
    case .login: return "Login"
    case .note: return "Note"
    }
  }
}

/// Wiersz tytułu karty pytania: kto prosi i o co, zawsze w całości (zawijany po słowach, nigdy ucięty), bo przy tym
/// tekście pada zgoda. Licznik oczekujących stoi z prawej i nie zabiera słów. „Allow” tylko na to, co widać: gdy pełny
/// opis nie mieści się w `maxLines` wierszach (albo słowo jest szersze niż wiersz), zgoda nieaktywna.
public enum VaultAskTitle {
  public static let maxLines = 3

  public static func verb(_ r: VaultRequest) -> String {
    r.reveal ? "asks to print a secret" : r.names.count == 1 ? "asks for a secret" : "asks for secrets"
  }

  /// Szerokość na tytuł: wnętrze karty bez licznika i odstępu przed nim.
  public static func width(card: CGFloat, counter: String?, measure: (String) -> CGFloat) -> CGFloat {
    card - 2 * SurfaceTokens.padSide - (counter.map { measure($0) + SurfaceTokens.dotToName } ?? 0)
  }

  /// Wiersze tekstu zawiniętego po słowach; nil = słowo szersze niż wiersz.
  public static func lines(_ text: String, width: CGFloat, measure: (String) -> CGFloat) -> Int? {
    var n = 0, line = ""
    for w in text.split(separator: " ").map(String.init) {
      guard measure(w) <= width else { return nil }
      if !line.isEmpty, measure(line + " " + w) <= width { line += " " + w } else { n += 1; line = w }
    }
    return n
  }

  public static func allowVisible(_ r: VaultRequest, card: CGFloat, counter: String?, measure: (String) -> CGFloat) -> Bool {
    let text = VaultCopy.who(r.subject) + " " + verb(r)
    return lines(text, width: width(card: card, counter: counter, measure: measure), measure: measure).map { $0 <= maxLines } ?? false
  }
}
