// Zdanie Glauki w widgecie (WP-DESKTOP DT-13; K0-79): jedno zdanie obok medalionu w rozwiniętym widgecie. Źródła,
// w kolejności:
// 1. komentarz demona `alarms[].remark` (DT-12, ton ok/fail/urgent, ≤ 120 znaków, język profilu demona) — przy kilku
//    alarmach wygrywa najpilniejszy: urgent > fail > ok, potem najnowszy (urgent zawsze nad ok);
// 2. bez komentarza (stary demon, alarm sprzed DT-12) — szablon lokalny z tonu alarmu (te same zdania EN co
//    szablony demona, `glauka-remarks.ts`);
// 3. bez alarmów — szablon z bieżącego stanu (makiety `Notch-najechanie`: „Tests are running, 3 of 5.”,
//    `Notch-bez-obserwowanego`: „3 agents working. Nothing watched.”).
// Wyłącznik: `settings.glauka == false` (Ustawienia, DT-19; `POST /api/settings {glauka}`) chowa wiersz w całości —
// bez medalionu i bez pustego miejsca. `nil` (stary demon bez pola) = Glauka widoczna z szablonem lokalnym.
// Zero wywołań modelu i zero sieci: to czysta funkcja migawki.
//
// Krótko i sprytnie (WIDGET2): wiersz asystenta ma być wąski i zwięzły, więc
// wiersz Glauki NIGDY nie pokazuje surowej treści wiadomości agenta. Komentarz demona przechodzi tylko, gdy jest
// krótkim zdaniem (≤ `maxWords` słów, jedna linia, bez znaków kodu i ścieżek: `RemarkModel.acceptable`); inaczej
// (np. scalone słowa sędziego z ogonem wiadomości agenta, w tym polecenie powłoki ze ścieżką tymczasową) — szablon lokalny
// z tonu i nazwy. Każde zdanie ma najwyżej 7 słów (`clamp`), nazwa agenta/tabu najwyżej 3 słowa (`shortName`).
import Foundation

/// Mina medalionu: spokój albo porażka.
public enum RemarkFace: String, Equatable, Sendable { case calm, failure }

/// Skąd zdanie (diagnostyka, testy; bez treści w logu).
public enum RemarkSource: String, Equatable, Sendable {
  case daemon, alarmTemplate, stateTemplate
  /// Informacja aplikacji po kliknięciu (UX1 P1: „No terminal for this agent.”), nie komentarz Glauki.
  case notice
}

public struct GlaukaRemarkLine: Equatable, Sendable {
  public var text: String
  public var tone: WidgetTone?
  public var face: RemarkFace
  public var source: RemarkSource

  public init(text: String, tone: WidgetTone?, face: RemarkFace, source: RemarkSource) {
    self.text = text
    self.tone = tone
    self.face = face
    self.source = source
  }
}

public enum RemarkModel {
  /// Najwięcej słów w zdaniu Glauki.
  public static let maxWords = 7
  /// Najwięcej znaków komentarza demona, który widget pokaże bez zmian.
  public static let maxRemarkChars = 48
  /// Najwięcej słów nazwy agenta albo tabu w zdaniu.
  public static let maxNameWords = 3
  public static let maxNameChars = 20

  /// Szablony (EN, interfejs po angielsku); każdy ≤ 7 słów.
  public enum Template {
    public static let done = "Finished — take a look."
    public static let answer = "Answer to keep it going."
    public static let failed = "Stopped on an error — check the log."
    public static let working = "Working on it."
    public static let idle = "All quiet."
    public static let down = "Can't reach the daemon."
    public static let connecting = "Looking for agents…"
    public static let quiet = "All quiet."

    /// „Tests running, 3 of 5.” (z nazwą) albo „Working, 3 of 5 done.”.
    public static func progress(done: Int, total: Int, name: String = "") -> String {
      name.isEmpty ? "Working, \(done) of \(total) done." : "\(name) running, \(done) of \(total)."
    }

    public static func working(_ name: String) -> String { name.isEmpty ? working : "\(name) is working." }
    public static func needs(_ name: String) -> String { name.isEmpty ? answer : "\(name) needs you." }
    public static func failed(_ name: String) -> String { name.isEmpty ? failed : "\(name) hit an error." }
    public static func stuck(_ name: String) -> String { name.isEmpty ? "Something is stuck." : "\(name) is stuck." }
    public static func done(_ name: String) -> String { name.isEmpty ? done : "\(name) finished — take a look." }

    public static func unwatched(working: Int, waiting: Int) -> String {
      if waiting > 0 { return "\(waiting) waiting for you." }
      if working > 0 { return "\(working) agent\(working == 1 ? "" : "s") working." }
      return quiet
    }

    public static func tabsWorking(_ n: Int) -> String { "\(n) tabs working." }
  }

  /// Czy wiersz Glauki jest widoczny (`settings.glauka`; brak pola = tak).
  public static func visible(_ setting: Bool?) -> Bool { setting != false }

  /// Słowa zdania (ciągi z literą albo cyfrą; „—” i „·” nie są słowami).
  public static func words(_ s: String) -> [Substring] {
    s.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
  }

  /// Komentarz demona nadaje się do wiersza: jedna linia, ≤ `maxWords` słów, ≤ `maxRemarkChars` znaków, bez znaków
  /// kodu, ścieżek i adresów (to znak, że w komentarz wpadła surowa wiadomość agenta).
  public static func acceptable(_ text: String) -> Bool {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, t.count <= maxRemarkChars, !t.contains(where: \.isNewline) else { return false }
    let code: Set<Character> = ["`", "/", "\\", "<", ">", "{", "}", "[", "]", "$", "|", "=", "_", "~", "*", "#"]
    guard !t.contains(where: { code.contains($0) }), !t.contains("://"), !t.hasPrefix("!") else { return false }
    return words(t).count <= maxWords
  }

  /// Nazwa do zdania: najwyżej `maxNameWords` słów i `maxNameChars` znaków (dalej „…”), bez znaków kodu.
  public static func shortName(_ name: String) -> String {
    let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, !t.contains("/"), !t.contains("`") else { return "" }
    var parts = t.split(whereSeparator: { $0.isWhitespace }).prefix(maxNameWords).joined(separator: " ")
    if parts.count > maxNameChars { parts = String(parts.prefix(maxNameChars - 1)) + "…" }
    return parts
  }

  /// Zdanie przycięte do `maxWords` słów (dalej „…”); jedna linia.
  public static func clamp(_ s: String) -> String {
    let flat = s.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
    let tokens = flat.split(separator: " ", omittingEmptySubsequences: true)
    var out: [Substring] = []
    var n = 0
    for tok in tokens {
      let isWord = tok.contains(where: { $0.isLetter || $0.isNumber })
      if isWord {
        if n == maxWords { return out.joined(separator: " ") + "…" }
        n += 1
      }
      out.append(tok)
    }
    return out.joined(separator: " ")
  }

  /// Alarm, którego komentarz mówi Glauka: urgent > fail > ok, potem najnowszy.
  public static func pick(_ alarms: [WidgetAlarmItem]) -> WidgetAlarmItem? {
    alarms.sorted(by: AlarmFlow.order).first
  }

  /// Zdanie do alarmu: krótki komentarz demona albo szablon z tonu i nazwy agenta.
  public static func line(alarm a: WidgetAlarmItem) -> GlaukaRemarkLine {
    let face: RemarkFace = a.tone == .fail ? .failure : .calm
    if let r = a.remark?.trimmingCharacters(in: .whitespacesAndNewlines), acceptable(r) {
      return GlaukaRemarkLine(text: r, tone: a.tone, face: face, source: .daemon)
    }
    return GlaukaRemarkLine(text: clamp(template(a.tone, name: shortName(a.name))), tone: a.tone, face: face,
                            source: .alarmTemplate)
  }

  public static func template(_ tone: WidgetTone, name: String = "") -> String {
    switch tone {
    case .ok: return Template.done(name)
    case .urgent: return Template.needs(name)
    case .fail: return Template.failed(name)
    }
  }

  /// Zdanie bez alarmów: ze stanu tarczy, tabów i kropek.
  public static func line(state m: WidgetModel, link: AgentsLink) -> GlaukaRemarkLine {
    func t(_ s: String, _ tone: WidgetTone? = nil, _ face: RemarkFace = .calm) -> GlaukaRemarkLine {
      GlaukaRemarkLine(text: clamp(s), tone: tone, face: face, source: .stateTemplate)
    }
    switch link {
    case .down: return t(Template.down, .fail, .failure)
    case .connecting: return t(Template.connecting)
    case .up: break
    }
    if let f = m.focus {
      let name = shortName(f.name)
      switch f.group {
      case "working":
        if case let .measured(done, total) = f.ring { return t(Template.progress(done: done, total: total, name: name)) }
        return t(Template.working(name))
      case "needs":
        return f.failed ? t(Template.failed(name), .fail, .failure) : t(Template.needs(name), .urgent)
      case "done":
        return t(Template.done(name), .ok)
      default:
        break
      }
    }
    if let w = m.waiting {
      // Ktoś czeka (poza tarczą): „Quarterly deck needs you.”
      let name = shortName(w.name)
      return w.tone == .fail ? t(Template.failed(name), .fail, .failure) : t(Template.needs(name), .urgent)
    }
    if let tabs = m.tabs {
      if let n = tabs.first(where: { $0.state == .needs }) { return t(Template.needs(shortName(n.name)), .urgent) }
      if let s = tabs.first(where: { $0.state == .stuck }) { return t(Template.stuck(shortName(s.name)), .fail, .failure) }
      let working = tabs.filter { $0.state == .working }
      if working.count == 1 { return t(Template.working(shortName(working[0].name))) }
      if working.count > 1 { return t(Template.tabsWorking(working.count)) }
      if let d = tabs.first(where: { $0.state == .done }) { return t(Template.done(shortName(d.name)), .ok) }
      return t(Template.quiet)
    }
    if m.focus == nil {
      let working = m.openDots.filter { $0.kind == .working }.count
      return t(Template.unwatched(working: working, waiting: 0))
    }
    return t(Template.idle)
  }

  /// Zdanie wiersza Glauki: nil = wiersz schowany (wyłącznik). Alarmy w kolejce mają pierwszeństwo przed stanem.
  public static func line(model m: WidgetModel, queue: [WidgetAlarmItem], link: AgentsLink) -> GlaukaRemarkLine? {
    guard visible(m.glauka) else { return nil }
    if case .up = link, let a = pick(queue) { return line(alarm: a) }
    return line(state: m, link: link)
  }
}
