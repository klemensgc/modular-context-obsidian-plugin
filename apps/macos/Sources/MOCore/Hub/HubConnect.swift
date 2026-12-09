// Krok „Connect your agents” okna Set Up w kolumnie (kadr B8): `ConnectScreen` (MOCore/Onboarding, te same teksty
// i zdarzenia automatu `ConnectFlow`) ułożony jak każdy inny krok: tytuł, zdanie, wiersze 22 pt z wartością po prawej
// (agenci, usługa, widget; Codex jako przełącznik), komunikat ze znakiem, akcje jako wiersze. Zdanie o tym, co zapis
// zmieni (pełne ścieżki plików z podglądu `install --dry-run`), stoi w stałej stopce okna poza przewijaniem, więc
// w chwili zatwierdzania jest na ekranie przy każdym fokusie. Zmiana na Macu (zapis i cofnięcie hooków, Terminal
// z poleceniem) idzie wyłącznie przez ⌘↵ albo klik w wiersz z fokusem postawionym przez człowieka. Główną zmianą
// ekranu (⌘↵ także przy fokusie na innym wierszu) bywa wyłącznie zapis hooków (`.connect`), bo tylko jego treść niesie
// stała stopka; akcje z Terminalem (polecenie i zdanie o zużyciu planu stoją w pomocy ich wiersza) działają pod ⌘↵
// tylko z fokusem na ich wierszu.
// Także: „What's new” z opisem pod każdą nowością (bez fokusu).
import Foundation

public struct HubConnectLayout: Equatable, Sendable {
  public var parts: [HubPart]
  /// Stała stopka (nad linią klawiszy, poza przewijaniem): co zmieni zapis (pełne ścieżki), gdzie leży kopia.
  public var footer: [String]
  /// Główna zmiana na Macu ekranu (⌘↵ także bez fokusu na niej): wyłącznie zapis hooków (`.connect`), którego treść
  /// niesie stała stopka; nil, gdy akcją główną jest Terminal albo zdarzenie bez skutku na Macu.
  public var mainWrite: HubLine?
  /// Wiersz, na którym staje fokus po wejściu w krok.
  public var primaryID: String?
}

public enum HubConnectLines {
  /// Zdarzenia, które zmieniają coś na Macu albo uruchamiają polecenie w Terminalu.
  public static func writes(_ e: ConnectEvent) -> Bool {
    switch e {
    case .connect, .undo, .startSession, .startCodexSession, .installClaude: return true
    default: return false
    }
  }

  public static func layout(_ s: ConnectScreen) -> HubConnectLayout {
    var out: [HubPart] = [.title(s.title, owl: false), .lead(s.lead)]
    if !s.rows.isEmpty || s.codex != nil { out.append(.gap) }
    for (i, r) in s.rows.enumerated() {
      out.append(.line(row(r)))
      if i == 0, let c = s.codex {
        out.append(.line(HubLine(id: "r:codex", kind: .connectToggle(on: s.codexOn), label: c.title, value: s.codexOn ? "on" : "off",
                                 tone: s.codexOn ? .value : .muted, help: c.subtitle, enabled: s.codexEnabled, verb: "switch")))
      }
    }
    if !s.tips.isEmpty {
      out.append(.gap)
      for t in s.tips { out.append(.item(HubItem(t.title, text: t.text))) }
    }
    if let m = s.message {
      out.append(.gap)
      let tone: HubTone = m.tone == .bad ? .failed : m.tone == .ok ? .value : .waiting
      out.append(.sign(m.tone == .bad || m.tone == .waiting ? "!" : "·", [m.bold, m.text].filter { !$0.isEmpty }.joined(separator: " "), tone))
    }
    // Polecenie w całości; gdy niesie je już pomoc akcji głównej (instalator), tylko wiersz kopiowania.
    if let c = s.command {
      if s.primary.map({ help($0.event, s) != c }) ?? true { out.append(.sign("$", c, .muted)) }
      out.append(.line(HubLine(id: "copy", kind: .copy(c), label: "copy command", help: c, verb: "copy")))
    }
    var main: HubLine?
    var primaryID: String?
    let buttons = [s.primary, s.secondary].compactMap { $0 }
    if !buttons.isEmpty || !s.links.isEmpty { out.append(.gap) }
    for (i, b) in buttons.enumerated() {
      // Drobne zdanie ekranu mówi, co zrobi akcja główna (np. ile planu zużyje pierwsza sesja): w jej pomocy.
      let extra = i == 0 ? s.small : nil
      let l = action(b.label, b.event, enabled: b.enabled, help: [help(b.event, s), extra ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"))
      out.append(.line(l))
      if i == 0 {
        primaryID = l.id
        if case .connectWrite(.connect) = l.kind { main = l }
      }
    }
    for k in s.links {
      if k.showsDiff {
        out.append(.line(HubLine(id: "a:diff", kind: .diff, label: HubWindowText.lower(k.label), value: "›", verb: "show")))
      } else if let e = k.event {
        out.append(.line(action(k.label, e, enabled: true, help: help(e, s))))
      }
    }
    return HubConnectLayout(parts: out, footer: [s.note].compactMap { $0 }.filter { !$0.isEmpty }, mainWrite: main,
                            primaryID: primaryID)
  }

  static func row(_ r: OnbRow) -> HubLine {
    var value = "", tone = HubTone.value
    if case let .status(t, st, _) = r.trailing {
      value = HubWindowText.lower(t)
      tone = st == .waiting ? .waiting : st == .bad ? .failed : st == .ok ? .value : .muted
    }
    return HubLine(id: "r:\(r.id)", kind: .info, label: r.title + (r.chip.map { " \($0)" } ?? ""), value: value, tone: tone,
                   help: r.subtitle)
  }

  static func action(_ label: String, _ e: ConnectEvent, enabled: Bool, help: String) -> HubLine {
    let l = HubWindowText.lower(label)
    return HubLine(id: "a:\(label)", kind: writes(e) ? .connectWrite(e) : .connect(e), label: l,
                   value: e == .continueSetup ? "›" : "", help: help, enabled: enabled, verb: l)
  }

  /// Pomoc wiersza: polecenie, które uruchomi Terminal, w całości (instalator Claude Code, pierwsza sesja).
  static func help(_ e: ConnectEvent, _ s: ConnectScreen) -> String {
    switch e {
    case .installClaude: return FirstSession.installLine
    case .startSession: return FirstSession.sessionLine
    case .startCodexSession: return FirstSession.codexSessionLine
    default: return ""
    }
  }
}

extension HubLines {
  /// „What's new”: opis każdej nowości stoi pod jej nazwą bez fokusu (także zdanie o raportach użycia); wiersz z gestem
  /// zostaje wierszem.
  public static func textUnder(_ parts: [HubPart]) -> [HubPart] {
    parts.flatMap { p -> [HubPart] in
      guard case var .line(l) = p, case .action = l.kind, !l.help.isEmpty else { return [p] }
      let text = l.help
      l.help = ""
      return [.line(l), .note(text)]
    }
  }
}
