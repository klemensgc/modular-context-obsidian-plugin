// Agent Gallery, pakiet 2A (projekt §4, makieta „Agents”): stan zakładki Agents — lista (Glauka pierwsza), wybrany
// agent, edycja pierwszego promptu i zdania „perspective”, raport kontekstu, limit 5 włączonych, stany ochronne.
// Czysta logika: kontroler w aplikacji woła `GalleryClient` i wkłada wyniki tutaj.
import Foundation

public struct GalleryModel: Equatable, Sendable {
  public enum Availability: Equatable, Sendable { case loading, oldService, unreachable, ready }

  public var availability: Availability = .loading
  public var list = AdvisorList(advisors: [])
  /// Wybrany w lewej kolumnie (nie mylić z aktywną perspektywą bębna).
  public var selected: String = Advisor.hostId
  public var edit: AdvisorEdit?
  public var editProblem: String?
  public var saving = false
  public var reports: [String: ContextReport] = [:]
  public var notice: String?
  /// Brak Claude Code: nad listą jedno zdanie, kafle doradców z dopiskiem „needs Claude”; pliki dalej da się edytować.
  public var needsClaude = false
  /// Formularz „New agent” (nil = zamknięty).
  public var newAgent: AdvisorEdit?
  public var copiedPath: String?
  public var copiedAt: Double?

  public init() {}

  /// Glauka zawsze pierwsza, potem włączeni po `order`, potem wyłączeni po nazwie.
  public var rows: [Advisor] {
    var a = list.advisors.filter { !$0.isHost }
    a.sort { l, r in
      if l.enabled != r.enabled { return l.enabled }
      if l.enabled { return (l.order ?? 99) < (r.order ?? 99) }
      return l.name.localizedCaseInsensitiveCompare(r.name) == .orderedAscending
    }
    let host = list.advisors.first(where: \.isHost) ?? Advisor.host
    return [host] + a
  }

  public var current: Advisor? { rows.first { $0.id == selected } }
  public var enabledCount: Int { list.advisors.filter { $0.enabled && !$0.isHost }.count }

  /// Przełącznik: wyłączony i niedostępny przy limicie albo stanie ochronnym; z podpowiedzią dlaczego.
  public func toggleBlock(_ a: Advisor) -> String? {
    if a.isHost { return "Glauka is always on." }
    if a.enabled { return nil }
    if a.state != .ready { return a.state.badge.map { "Can't turn on: \($0)." } ?? "Can't turn on." }
    if enabledCount >= list.maxEnabled { return GalleryFailure.enabledLimit.sentence }
    return nil
  }

  public mutating func apply(list l: AdvisorList) {
    list = l
    availability = .ready
    if !rows.contains(where: { $0.id == selected }) { selected = Advisor.hostId }
    if let e = edit, let id = e.id, !l.advisors.contains(where: { $0.id == id }) { edit = nil }
  }

  public mutating func apply(advisor a: Advisor) {
    if let i = list.advisors.firstIndex(where: { $0.id == a.id }) { list.advisors[i] = a } else { list.advisors.append(a) }
  }

  public mutating func apply(failure f: GalleryFailure) {
    switch f {
    case .unreachable where list.advisors.isEmpty: availability = .unreachable
    case .oldService: availability = .oldService
    default: notice = f.sentence
    }
  }

  public mutating func select(_ id: String) {
    guard selected != id else { return }
    selected = id
    edit = nil
    editProblem = nil
    notice = nil
  }

  public mutating func startEdit() {
    guard let a = current, !a.isHost else { return }
    edit = AdvisorEdit(a)
    editProblem = nil
  }

  public mutating func change(_ f: (inout AdvisorEdit) -> Void) {
    guard var e = edit else { return }
    f(&e)
    edit = e
    editProblem = nil
  }

  /// Walidacja przed wysłaniem; nil = nie wysyłać (problem pokazany).
  public mutating func beginSave() -> AdvisorEdit? {
    guard let e = edit else { return nil }
    if let p = e.problem { editProblem = p; return nil }
    saving = true
    return e
  }

  public mutating func saved(_ a: Advisor) {
    saving = false
    apply(advisor: a)
    edit = nil
    // Zapis się udał: dawny błąd zapisu nie zostaje na ekranie.
    editProblem = nil
    notice = "Saved. The previous text is in Versions."
  }

  public mutating func saveFailed(_ f: GalleryFailure) { saving = false; editProblem = f.sentence }

  public mutating func openNew() { newAgent = AdvisorEdit() }
  public mutating func createdNew(_ a: Advisor) { apply(advisor: a); newAgent = nil; selected = a.id }

  public mutating func copied(_ path: String, at now: Double) { copiedPath = path; copiedAt = now }
  public func copyLabel(_ path: String, now: Double) -> String {
    copiedPath == path ? GlaukaCopyPath.label(copiedAt: copiedAt, now: now) : GlaukaCopyPath.label
  }

  /// Linia pod nazwą w liście: „perspective” albo plakietka stanu ochronnego.
  public static func subtitle(_ a: Advisor) -> String { a.state.badge ?? a.perspective }

  /// Ostrzeżenie o obcięciu kontekstu, gdy raport mówi, że coś nie weszło.
  public func clipWarning(_ id: String) -> String? {
    guard let r = reports[id], r.clipped else { return nil }
    return "Some context is cut off at \(GlaukaDeskText.grouped(r.max)) characters. Remove a folder or pick smaller files."
  }

  /// Ścieżki czekające na potwierdzenie (dopisane poza oknem).
  public static func waiting(_ a: Advisor) -> [AdvisorPath] { a.paths.filter { !$0.confirmed } }
}

/// Runda 3 (K6, specyfikacja §7): siatka 6 kolumn w zakładce Agents — sekcje i podpis przełącznika kafla.
public enum GalleryGrid {
  public static let columns = 6
  /// Postać w kaflu (klatka spoczynku).
  public static let figure = (width: 96.0, height: 104.0)

  public struct Section: Equatable, Sendable {
    public var title: String
    public var ids: [String]
  }

  /// `HOST`, `ADVISORS · N OF 5 IN THE MENU` (własni), `BUILT IN` (wbudowani); pusta sekcja wypada.
  public static func sections(_ m: GalleryModel) -> [Section] {
    let rows = m.rows
    let host = rows.filter(\.isHost).map(\.id)
    let own = rows.filter { !$0.isHost && $0.kind != "builtin" }.map(\.id)
    let builtin = rows.filter { !$0.isHost && $0.kind == "builtin" }.map(\.id)
    var out = [Section(title: "HOST", ids: host),
               Section(title: "ADVISORS · \(m.enabledCount) OF \(m.list.maxEnabled) IN THE MENU", ids: own)]
    if !builtin.isEmpty { out.append(Section(title: "BUILT IN", ids: builtin)) }
    return out
  }

  /// Podpis przełącznika w kaflu: Glauka `always on`, reszta `in menu` albo `off`; bez Claude Code
  /// włączony doradca ma dopisek „in menu · needs Claude”.
  public static func toggleLabel(_ a: Advisor, needsClaude: Bool = false) -> String {
    let l = a.isHost ? "always on" : (a.enabled ? "in menu" : "off")
    return needsClaude && !a.isHost ? NeedsClaude.tileState(l) : l
  }
}
