// Formularz „report a problem” w formie jednej kolumny 360 pt: model stanów, wiersze do narysowania, linia klawiszy
// i akcje klawiszy. Czyste funkcje bez AppKit; widok (`ReportFormView`) tylko rysuje model, a rozmowę z usługą prowadzi
// `TelemetryReportClient`.
//
// Zasady:
//   · jedno pole tekstu (jedyne obowiązkowe, do 4000 znaków), rodzaj `problem · idea`, `attach diagnostics` z linią
//     streszczenia i `show`, które rozwija dokładnie to, co wyjdzie (właściwości złożone przez usługę); bez e-maila;
//   · wysyła wyłącznie świadomy gest: `⌘↵` albo klik w `send`; sam Enter, powtórzenie przytrzymanego klawisza i drugi
//     gest (`⌘↵` albo klik) szybciej niż `confirmGapMs` po pokazaniu tekstu do akceptacji niczego nie wysyłają;
//   · gdy czyściciel coś zamaskował albo treść podglądu zmieniła się od pokazania, formularz staje w stanie akceptacji
//     i wysyła dopiero drugim gestem dokładnie to, co pokazał;
//   · budowa, która niczego nie wysyła (usługa odpowiada `active:false`), nie ma `send`: jest `copy`, nic nie trafia
//     do kolejki;
//   · numer zgłoszenia (`MO-` i sześć znaków) powstaje w aplikacji i jest pokazywany po zapisie.
import Foundation

public enum ReportKind: String, CaseIterable, Equatable, Sendable { case problem, idea }

/// Skąd otwarto formularz (`feedback_submitted.entry`).
public enum ReportEntry: String, Equatable, Sendable {
  case widgetMenu = "widget_menu"
  case settings
}

/// Teksty formularza (jedno źródło w aplikacji).
public enum ReportCopy {
  public static let title = "report a problem"
  public static let menuItem = "Report a problem…"
  public static let aboutRow = "report a problem…"
  public static let aboutHelp = "Sends only what its preview shows, and only when you press send."
  public static let kind = "kind"
  public static let placeholderProblem = "What happened? What did you expect?"
  public static let placeholderIdea = "What would make modularOS better?"
  public static let attach = "attach diagnostics"
  public static func summary(errors: Int?) -> String {
    "versions · service state · app state · recent agent changes · " + (errors.map { "\($0) recent error code" + ($0 == 1 ? "" : "s") } ?? "recent error codes") + " · 200 log lines"
  }
  public static let fixedSentence = "Sent because you press send, also when reports are turned off."
  public static func masked(_ n: Int) -> String {
    n == 1 ? "1 thing that looked like a secret was hidden. Check the text." : "\(n) things that looked like secrets were hidden. Check the text."
  }
  public static let changed = "The preview changed since you opened it. Check it before you send."
  public static let link = "link to your installation ID"
  public static let linkOn = "This report will be tied to the usage and error reports from this Mac."
  public static let offLead = "Reports are off: one-time ID, times to the day, no commit."
  public static func sent(_ code: String) -> String { "Sent. Report \(code)." }
  public static func sentNote(_ code: String) -> String { "If an update fixes it, modularOS shows “fixed: your report \(code)”." }
  public static func savedOffline(_ code: String) -> String { "Saved. It will be sent when this Mac is online. Report \(code)." }
  public static func savedServiceDown(_ code: String) -> String { "Saved. It will be sent when the agents service runs again. Report \(code)." }
  public static let noToken = "This build sends nothing. Copy puts your text and the diagnostics on the clipboard."
  public static let serviceDown = "The agents service is not running. Your text is saved and sent when it runs again; diagnostics are not attached."
  public static let serviceDownNoSend = "The agents service is not running, so nothing can be sent now. Copy puts your text on the clipboard."
  public static func limit(until: String) -> String { "5 reports an hour is the limit. Try again after \(until), or copy this one." }
  public static let duplicate = "This report number was already sent."
  public static let notReady = "The agents service is not ready yet. Try again in a moment."
  public static let notSaved = "Not saved. Try again."
  public static let failed = "Not sent. Try again, or copy this one."
  public static func fixed(_ code: String) -> String { "fixed: your report \(code)" }
  public static func fixedMany(_ n: Int) -> String { "fixed: \(n) of your reports" }
  public static let sending = "sending…"
}

/// Numer zgłoszenia: `MO-` i sześć znaków z alfabetu bez mylących liter (32 znaki, więc bajt & 31 bez skrzywienia).
public enum ReportCode {
  public static let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
  private static let pattern = try! NSRegularExpression(pattern: "^MO-[2-9A-HJ-NP-Z]{6}$")

  /// Numer z bezpiecznego źródła losowości systemu.
  public static func make() -> String? { make(random: { remoteRandomBytes($0) }) }

  public static func make(random: (Int) -> Data) -> String? {
    let bytes = random(6)
    guard bytes.count == 6 else { return nil }
    return "MO-" + String(bytes.map { alphabet[Int($0 & 31)] })
  }

  public static func valid(_ s: String) -> Bool {
    s.utf16.count == 9 && pattern.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
  }
}

// MARK: podgląd od usługi

/// Odpowiedź `POST /api/feedback/preview`. Skrót sprawdzany po stronie aplikacji: to, co aplikacja pokazuje i pieczętuje,
/// jest dokładnie tym, czego skrót usługa przyjmie (`verified`).
public struct ReportPreview: Equatable, Sendable {
  public var active: Bool
  public var gateOpen: Bool
  public var properties: [String: TelemetryJSON]
  public var digest: String
  public var message: String
  public var masked: Int

  public init(active: Bool, gateOpen: Bool, properties: [String: TelemetryJSON], digest: String, message: String, masked: Int) {
    self.active = active; self.gateOpen = gateOpen; self.properties = properties; self.digest = digest
    self.message = message; self.masked = masked
  }

  /// Z ciała odpowiedzi; zły kształt = nil.
  public init?(json: Data) {
    guard let o = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
          let props = o["properties"].flatMap({ TelemetryJSON(any: $0) }), case let .object(p) = props,
          let digest = o["digest"] as? String, let message = o["message"] as? String,
          let active = TelemetryFiles.strictBool(o["active"]), let open = TelemetryFiles.strictBool(o["gateOpen"]),
          let masked = (o["masked"] as? NSNumber)?.intValue else { return nil }
    self.init(active: active, gateOpen: open, properties: p, digest: digest, message: message, masked: max(0, masked))
  }

  /// Skrót policzony przez aplikację z pokazanych właściwości równa się skrótowi usługi.
  public var verified: Bool { TelemetrySealer.propsDigest(properties) == digest }

  public var code: String? { if case let .string(s)? = properties["feedback_code"] { return s }; return nil }
  public var linked: Bool { properties["linked_install"] == .bool(true) }
  public var attach: Bool { properties["has_diagnostics"] == .bool(true) }
  public var diagnostics: [String: TelemetryJSON]? { if case let .object(d)? = properties["diagnostics"] { return d }; return nil }

  /// Liczba błędów w paczce (do linii streszczenia).
  public var errorCount: Int? { if case let .array(a)? = diagnostics?["errors"] { return a.count }; return nil }
}

/// Wiersz podglądu: etykieta w kolumnie 72 pt i wartość; linie błędów i dziennika wcięte pod swoją etykietą.
public struct ReportPreviewLine: Equatable, Sendable {
  public var label: String
  public var value: String
  public var indent: Bool
  public var tone: MPTone
  public init(_ label: String, _ value: String, indent: Bool = false, tone: MPTone = .tx) {
    self.label = label; self.value = value; self.indent = indent; self.tone = tone
  }
}

public enum ReportPreviewLines {
  private static func str(_ j: TelemetryJSON?) -> String? {
    switch j {
    case let .string(s)?: return s
    case let .number(d)?: return TelemetryJSON.jsNumber(d)
    case let .bool(b)?: return b ? "true" : "false"
    case .null?: return "-"
    default: return nil
    }
  }

  private static func obj(_ j: TelemetryJSON?) -> [String: TelemetryJSON] { if case let .object(o)? = j { return o }; return [:] }
  private static func arr(_ j: TelemetryJSON?) -> [TelemetryJSON] { if case let .array(a)? = j { return a }; return [] }

  /// `Nov 19 13h` (bramka otwarta) albo `Nov 19` (zamknięta: czas co do doby).
  static func when(_ iso: String) -> String {
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    let p = Array(iso)
    guard p.count >= 13, let m = Int(String(p[5...6])), (1...12).contains(m), let d = Int(String(p[8...9])) else { return iso }
    let hour = String(p[11...12])
    let day = "\(months[m - 1]) \(d)"
    return iso.hasSuffix("T00:00:00.000Z") ? day : "\(day) \(hour)h"
  }

  /// Wszystko, co wyjdzie, w kolejności z kadru: `app`, `service`, `cli`, `system`, `updates`, `state`, `status`, `features`,
  /// `errors`, `log`. Nic nie jest skracane wielokropkiem.
  public static func make(_ p: ReportPreview) -> [ReportPreviewLine] {
    var out: [ReportPreviewLine] = []
    if !p.gateOpen { out.append(ReportPreviewLine("", ReportCopy.offLead, tone: .tx2)) }
    guard let d = p.diagnostics else { return out }
    let v = obj(d["versions"])
    let app = [str(v["app_version"]), str(v["build"]).map { "build \($0)" }].compactMap { $0 }
    if !app.isEmpty { out.append(ReportPreviewLine("app", app.joined(separator: " · "))) }
    let svc = [str(v["service_version"]), str(v["commit"]).map { "commit \($0)" }].compactMap { $0 }
    if !svc.isEmpty { out.append(ReportPreviewLine("service", svc.joined(separator: " · "))) }
    let cli = [str(v["claude_cli_version"]).map { "claude \($0)" }, str(v["codex_cli_version"]).map { "codex \($0)" }].compactMap { $0 }
    if !cli.isEmpty { out.append(ReportPreviewLine("cli", cli.joined(separator: " · "))) }
    let sys = [str(v["os_version"]).map { "macOS \($0)" }, str(v["arch"]), str(v["channel"])].compactMap { $0 }
    if !sys.isEmpty { out.append(ReportPreviewLine("system", sys.joined(separator: " · "))) }
    // Aktualizacje: źródło, wynik ostatniego sprawdzenia i klasa błędu (słowa z list schematu).
    let up = obj(d["update"])
    if !up.isEmpty {
      let parts = [str(up["source"]), str(up["last_check"]).map { "last check \($0)" }, str(up["error_class"])].compactMap { $0 }
      out.append(ReportPreviewLine("updates", parts.joined(separator: " · ")))
    }
    let s = obj(d["service"])
    if !s.isEmpty {
      let running = s["running"] == .bool(true) ? "running" : "not running"
      out.append(ReportPreviewLine("state", [running, str(s["uptime"]).map { "up \($0)" }].compactMap { $0 }.joined(separator: " · ")))
    }
    let status = arr(d["status"]).compactMap { r -> String? in
      let o = obj(r)
      guard let id = str(o["id"]), let level = str(o["level"]) else { return nil }
      return "\(id) \(level)"
    }
    if !status.isEmpty { out.append(ReportPreviewLine("status", status.joined(separator: " · "))) }
    let features = arr(d["features"]).compactMap { str($0) }
    out.append(ReportPreviewLine("features", features.isEmpty ? "none on" : features.map { "\($0) on" }.joined(separator: " · ")))
    // Migawka stanu: przełącznik agentów, zgoda Automatyzacji, Tailscale, Multiplayer i liczby par (bez nazw).
    let st = obj(d["app_state"])
    if !st.isEmpty {
      let agents = [st["agents_switch"].map { $0 == .bool(true) ? "agents may change" : "agents may not change" },
                    str(st["terminal_control"]).map { "terminal \($0)" }].compactMap { $0 }
      if !agents.isEmpty { out.append(ReportPreviewLine("agents", agents.joined(separator: " · "))) }
      let net = [str(st["tailscale"]).map { "tailscale \($0)" }, str(st["multiplayer"]).map { "multiplayer \($0)" },
                 str(st["listening"]).map { "listening \($0)" }].compactMap { $0 }
      if !net.isEmpty { out.append(ReportPreviewLine("network", net.joined(separator: " · "))) }
    }
    let mp = obj(d["multiplayer"])
    if !mp.isEmpty {
      let parts = [str(mp["gate"]).map { "gate \($0)" }, str(mp["own_macs"]).map { "\($0) own Macs" }, str(mp["people"]).map { "\($0) people" },
                   str(mp["waiting"]).map { "\($0) waiting" }, str(mp["paused"]).map { "\($0) paused" }].compactMap { $0 }
      out.append(ReportPreviewLine("pairs", parts.joined(separator: " · ")))
    }
    if d["agent_changes"] != nil {
      let changes = arr(d["agent_changes"])
      out.append(ReportPreviewLine("changes", changes.isEmpty ? "none" : "\(changes.count) by agents"))
      for c in changes {
        let o = obj(c)
        let cause = str(o["cause"]).flatMap { $0 == "none" ? nil : $0 }
        let parts = [str(o["key"]), str(o["result"]), cause, str(o["at"]).map(when)].compactMap { $0 }
        out.append(ReportPreviewLine("", parts.joined(separator: " · "), indent: true))
      }
    }
    if let fp = str(d["fingerprint"]) { out.append(ReportPreviewLine("about", fp)) }
    let errors = arr(d["errors"])
    out.append(ReportPreviewLine("errors", errors.isEmpty ? "none" : "\(errors.count) of the last 20"))
    for e in errors {
      let o = obj(e)
      let parts = [str(o["error_class"]), str(o["origin"]), str(o["version"]), str(o["at"]).map(when)].compactMap { $0 }
      out.append(ReportPreviewLine("", ([str(o["fingerprint"]) ?? ""] + [parts.joined(separator: " · ")]).joined(separator: " "), indent: true))
    }
    let log = arr(d["log"])
    let bytes = (try? JSONSerialization.data(withJSONObject: TelemetryJSON.array(log).foundation))?.count ?? 0
    out.append(ReportPreviewLine("log", "\(log.count) lines · \(String(format: "%.1f", Double(bytes) / 1024)) KB"))
    for l in log {
      let o = obj(l)
      let fields = obj(o["fields"]).keys.sorted().map { k in "\(k)=\(str(obj(o["fields"])[k]) ?? "")" }
      out.append(ReportPreviewLine("", ([str(o["at"]) ?? "", str(o["name"]) ?? ""] + fields).joined(separator: " "), indent: true))
    }
    return out
  }

  /// Ile wierszy 17 pt zajmą wiersze podglądu w kolumnie (zawijanie po znakach kroju mono 12 pt): etykieta 72 pt
  /// zostawia 34 znaki na wartość, wiersz wcięty 42, wiersz bez etykiety 44.
  public static func rows(_ lines: [ReportPreviewLine]) -> Int {
    lines.reduce(0) { n, l in
      let room = l.indent ? 42 : (l.label.isEmpty ? 44 : 34)
      return n + max(1, Int(ceil(Double(l.value.count) / Double(room))))
    }
  }

  /// Tekst do schowka (`copy`): treść i paczka w tej samej postaci co podgląd.
  public static func clipboard(text: String, preview: ReportPreview?) -> String {
    var lines = [text]
    if let p = preview {
      lines.append("")
      for l in make(p) { lines.append(l.label.isEmpty ? (l.indent ? "  " : "") + l.value : "\(l.label)  \(l.value)") }
    }
    return lines.joined(separator: "\n")
  }
}

// MARK: stan formularza

public enum ReportField: Equatable, Sendable { case text, kind, attach, show, preview, link }

public enum ReportPhase: Equatable, Sendable {
  /// Pisanie; `nil` = jeszcze nie wiadomo, czy usługa odpowiada.
  case editing
  /// Czekanie na podgląd przed wysyłką.
  case preparing
  /// Tekst albo podgląd do akceptacji (zamaskowano coś albo treść podglądu się zmieniła). Drugi gest wysyła.
  case confirm(masked: Int, armedAtMs: Int)
  case sending
  case sent(code: String)
  case savedOffline(code: String)
  case savedServiceDown(code: String)
  case limited(until: String)
  case failed(String)
}

/// Co wiadomo o usłudze przy tym formularzu.
public enum ReportService: Equatable, Sendable {
  case unknown
  /// Usługa odpowiada; `active` = ta budowa w ogóle wysyła.
  case answering(active: Bool)
  /// Usługa nie odpowiada; `saveAllowed` = budowa wysyłała przy ostatniej odpowiedzi usługi i jest klucz pieczęci.
  case down(saveAllowed: Bool)
}

public struct ReportFormState: Equatable, Sendable {
  public var kind: ReportKind = .problem
  public var text = ""
  public var attach = true
  public var showPreview = false
  public var linked = false
  public var focus: ReportField = .text
  public var phase: ReportPhase = .editing
  public var service: ReportService = .unknown
  /// Ostatni podgląd od usługi i treść formularza, dla której powstał.
  public var preview: ReportPreview?
  public var previewText: String?
  /// Tekst po masce aplikacji (usługa nie odpowiada).
  public var localMasked: String?
  public var code: String

  public init(code: String) { self.code = code }

  /// Podgląd pasuje do bieżącej treści formularza (tekst, rodzaj, załącznik, powiązanie).
  public var previewCurrent: Bool {
    guard let p = preview, previewText == text else { return false }
    return p.attach == attach && p.linked == (linked && p.gateOpen) && p.properties["kind"] == .string(kind.rawValue)
  }

  public var canType: Bool {
    switch phase {
    case .editing, .limited, .failed: return true
    default: return false
    }
  }
}

public enum ReportAction: Equatable, Sendable {
  case none
  case send
  case close
  case setKind(ReportKind)
  case toggleAttach
  case togglePreview
  case toggleLink
  case next
  case edit
  case copy
  case copyNumber
  case whatWeCollect
}

public struct ReportKey: Equatable, Sendable {
  public var stroke: MPStroke?
  public var label: String
  public var word: String
  public var action: ReportAction
  public var side: Bool
  /// Pozycja przygaszona (stoi w linii, ale nic nie robi).
  public var dim: Bool

  public init(_ stroke: MPStroke?, _ label: String, _ word: String, _ action: ReportAction, side: Bool = false, dim: Bool = false) {
    self.stroke = stroke; self.label = label; self.word = word; self.action = action; self.side = side; self.dim = dim
  }
}

/// Wiersz formularza do narysowania (kolejność z kadru).
public enum ReportRow: Equatable, Sendable {
  case kind(ReportKind, focused: Bool)
  /// Pole tekstu: `readOnly` = tekst po czyszczeniu do akceptacji.
  case field(text: String, placeholder: String, focused: Bool, readOnly: Bool)
  case attach(on: Bool, focused: Bool)
  case summary(String, link: String?)
  case preview([ReportPreviewLine])
  case link(on: Bool, focused: Bool)
  /// Zdanie ze znakiem w kolumnie 14 pt (`?`, `·`, `✓`) albo bez znaku.
  case note(sign: String?, text: String, tone: MPTone)
}

public struct ReportFormModel: Equatable, Sendable {
  public var title = ReportCopy.title
  public var titleRight: String
  public var titleRightTone: MPTone
  public var rows: [ReportRow]
  public var keys: [ReportKey]
}

public enum ReportForm {
  /// Najkrótszy odstęp między pokazaniem treści do akceptacji a gestem, który ją wysyła.
  public static let confirmGapMs = 1_000
  public static let maxChars = 4000
  /// Od tylu znaków tytuł pokazuje licznik.
  public static let counterFrom = 3600
  /// Pole rośnie do 9 wierszy, potem się przewija; tyle znaków 12 pt mieści wiersz kolumny (332 − 14 pt).
  public static let fieldMaxLines = 9
  public static let charsPerLine = 44
  /// Widoczne wiersze podglądu paczki; reszta się przewija.
  public static let previewRows = 12

  /// Wysokość pola w wierszach (zawijanie po `charsPerLine` znakach, nowe wiersze z tekstu).
  public static func fieldLines(_ text: String) -> Int {
    let parts = text.split(separator: "\n", omittingEmptySubsequences: false)
    let n = parts.reduce(0) { $0 + max(1, Int(ceil(Double($1.count) / Double(charsPerLine)))) }
    return max(1, min(fieldMaxLines, n))
  }

  /// `3,812 of 4,000`.
  static func counter(_ n: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.locale = Locale(identifier: "en_US")
    return "\(f.string(from: NSNumber(value: n)) ?? "\(n)") of \(f.string(from: NSNumber(value: maxChars)) ?? "\(maxChars)")"
  }

  public static func make(_ s: ReportFormState) -> ReportFormModel {
    var rows: [ReportRow] = []
    var keys: [ReportKey] = []
    let side = ReportKey(nil, "", TelemetryCopy.whatWeCollect, .whatWeCollect, side: true)
    let esc = ReportKey(.esc, "esc", "close", .close)
    let chars = s.text.count
    var right = chars >= counterFrom ? counter(chars) : ""
    var rightTone: MPTone = .tx2

    func done(_ sign: String, _ text: String, note: String? = nil) {
      rows = [.note(sign: sign, text: text, tone: .tx)]
      if let note { rows.append(.note(sign: nil, text: note, tone: .tx2)) }
      keys = [ReportKey(.cmdC, "⌘C", "copy number", .copyNumber), esc]
    }

    switch s.phase {
    case let .sent(code):
      done("✓", ReportCopy.sent(code), note: ReportCopy.sentNote(code))
      return ReportFormModel(titleRight: "", titleRightTone: .tx2, rows: rows, keys: keys)
    case let .savedOffline(code):
      done("·", ReportCopy.savedOffline(code))
      return ReportFormModel(titleRight: "", titleRightTone: .tx2, rows: rows, keys: keys)
    case let .savedServiceDown(code):
      done("·", ReportCopy.savedServiceDown(code))
      return ReportFormModel(titleRight: "", titleRightTone: .tx2, rows: rows, keys: keys)
    default: break
    }

    let confirm: Int? = { if case let .confirm(m, _) = s.phase { return m }; return nil }()
    let busy = s.phase == .sending || s.phase == .preparing
    if busy { right = ReportCopy.sending; rightTone = .copper }

    rows.append(.kind(s.kind, focused: s.focus == .kind))
    let shownText: String
    if confirm != nil, let m = s.localMasked { shownText = m }
    else if confirm != nil, let p = s.preview { shownText = p.message }
    else { shownText = s.text }
    rows.append(.field(text: shownText, placeholder: s.kind == .idea ? ReportCopy.placeholderIdea : ReportCopy.placeholderProblem,
                       focused: s.focus == .text && s.canType, readOnly: !s.canType))
    if let m = confirm {
      rows.append(.note(sign: "?", text: m > 0 ? ReportCopy.masked(m) : ReportCopy.changed, tone: .tx))
    }
    switch s.phase {
    case let .limited(until): rows.append(.note(sign: "·", text: ReportCopy.limit(until: until), tone: .tx))
    case let .failed(t): rows.append(.note(sign: "·", text: t, tone: .tx))
    default: break
    }

    let down: Bool = { if case .down = s.service { return true }; return false }()
    if !down {
      rows.append(.attach(on: s.attach, focused: s.focus == .attach))
      if s.attach {
        rows.append(.summary(ReportCopy.summary(errors: s.preview?.errorCount), link: s.showPreview ? "hide" : "show"))
        if s.showPreview, let p = s.preview {
          rows.append(.preview(ReportPreviewLines.make(p)))
          if p.gateOpen { rows.append(.link(on: s.linked, focused: s.focus == .link)) }
          if p.gateOpen && s.linked { rows.append(.note(sign: nil, text: ReportCopy.linkOn, tone: .tx2)) }
        }
      }
    }

    let inactive = s.service == .answering(active: false)
    let downNoSend = s.service == .down(saveAllowed: false)
    let downSave = s.service == .down(saveAllowed: true)
    if inactive { rows.append(.note(sign: nil, text: ReportCopy.noToken, tone: .tx2)) }
    else if downNoSend { rows.append(.note(sign: nil, text: ReportCopy.serviceDownNoSend, tone: .tx2)) }
    else if downSave { rows.append(.note(sign: nil, text: ReportCopy.serviceDown, tone: .tx2)) }
    else { rows.append(.note(sign: nil, text: ReportCopy.fixedSentence, tone: .tx2)) }

    let empty = s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if inactive || downNoSend {
      keys = [ReportKey(.cmdC, "⌘C", "copy", .copy), esc, side]
    } else if case .limited = s.phase {
      keys = [ReportKey(.cmdC, "⌘C", "copy", .copy), esc, side]
    } else if busy {
      keys = [ReportKey(.esc, "esc", "close", .close, dim: true)]
    } else if confirm != nil {
      keys = [ReportKey(.cmdEnter, "⌘↵", downSave ? "save as shown" : "send as shown", .send), ReportKey(.enter, "↵", "edit", .edit), esc]
    } else {
      var k = [ReportKey(.cmdEnter, "⌘↵", downSave ? "save" : "send", .send, dim: empty || s.service == .unknown)]
      if s.focus == .link {
        // Przy trzech klawiszach `esc` ustępuje słowem (działa dalej), żeby linia zmieściła się bez ucinania.
        k.append(ReportKey(.space, "space", s.linked ? "unlink" : "link", .toggleLink))
        keys = k + [ReportKey(.esc, "esc", "", .close), side]
      } else {
        keys = k + [esc, side]
      }
    }
    return ReportFormModel(titleRight: right, titleRightTone: rightTone, rows: rows, keys: keys)
  }

  /// Klawisz jako akcja. Tylko klawisze z linii klawiszy (i stałe skróty formularza: `⌘1`, `⌘2`, `⇥`, spacja i `↵`
  /// na wierszach), nigdy powtórzenie przytrzymanego klawisza. Przerwę `confirmGapMs` przed drugim gestem pilnuje
  /// `ReportFormController.send()`, wspólnie dla klawisza i kliknięcia. nil = klawisz idzie do pola tekstu (pisanie).
  public static func action(_ e: MPKeyEvent, _ s: ReportFormState, _ m: ReportFormModel, nowMs: Int) -> ReportAction? {
    let stroke: MPStroke?
    switch e.key {
    case .escape: stroke = .esc
    case .enter: stroke = e.command ? .cmdEnter : (e.shift ? .shiftEnter : .enter)
    case .space: stroke = e.command ? nil : .space
    case .tab: stroke = .tab
    case .character:
      let c = e.characters.lowercased()
      if e.command, c == "c" { stroke = .cmdC }
      else if e.command, c == "1" || c == "2" {
        guard !e.isRepeat, s.canType else { return ReportAction.none }
        return .setKind(c == "1" ? .problem : .idea)
      } else { stroke = nil }
    default: stroke = nil
    }
    guard let stroke else { return nil }
    if e.isRepeat {
      // Przytrzymany Enter albo spacja w polu piszą dalej; każde inne powtórzenie nic nie robi (także `⌘↵`).
      let typing = s.focus == .text && s.canType && (stroke == .enter || stroke == .space || stroke == .shiftEnter)
      return typing ? nil : ReportAction.none
    }
    if stroke == .esc { return .close }
    if stroke == .tab { return s.canType ? .next : ReportAction.none }
    if let k = m.keys.first(where: { $0.stroke == stroke && !$0.dim }) {
      return k.action
    }
    // `⌘C` z zaznaczeniem w polu kopiuje zaznaczenie (pole samo), bez akcji formularza.
    if stroke == .cmdC { return nil }
    if stroke == .cmdEnter { return ReportAction.none }
    // Spacja i Enter na wierszach (poza polem tekstu).
    if s.focus != .text || !s.canType {
      switch (s.focus, stroke) {
      case (.kind, .space), (.kind, .enter): return .setKind(s.kind == .problem ? .idea : .problem)
      case (.attach, .space): return .toggleAttach
      case (.attach, .enter), (.show, .enter), (.show, .space): return .togglePreview
      case (.link, .space): return .toggleLink
      default: return ReportAction.none
      }
    }
    // W polu tekstu: Enter i spacja piszą (nowy wiersz, odstęp), nigdy nie wysyłają.
    return nil
  }

  /// Kolejność `⇥`: pole → rodzaj → załącznik → `show` → powiązanie (gdy jest).
  public static func nextFocus(_ s: ReportFormState) -> ReportField {
    var order: [ReportField] = [.text, .kind, .attach]
    if s.attach { order.append(.show) }
    if s.showPreview, s.preview?.gateOpen == true { order.append(.link) }
    let i = order.firstIndex(of: s.focus) ?? 0
    return order[(i + 1) % order.count]
  }
}

// MARK: własne numery i „fixed”

/// Pamięć własnych numerów zgłoszeń (aplikacja, `UserDefaults`): numery zapisane w kolejce albo wysłane i numery,
/// o których naprawie aplikacja już powiedziała. Bez treści zgłoszeń.
public protocol ReportLedgerStore: AnyObject {
  func strings(_ key: String) -> [String]
  func set(_ value: [String], _ key: String)
}

public final class ReportLedger {
  public static let ownKey = "telemetry.reports.own"
  public static let shownKey = "telemetry.reports.fixedShown"
  public static let maxOwn = 200
  private let store: ReportLedgerStore

  public init(store: ReportLedgerStore) { self.store = store }

  public var own: [String] { store.strings(Self.ownKey).filter(ReportCode.valid) }

  /// Numer zapisany w kolejce albo wysłany (wołane dopiero po potwierdzeniu trwałego zapisu).
  public func add(_ code: String) {
    guard ReportCode.valid(code) else { return }
    var o = own.filter { $0 != code }
    o.append(code)
    store.set(Array(o.suffix(Self.maxOwn)), Self.ownKey)
  }

  /// Własne numery naprawione w wydaniach, o których aplikacja jeszcze nie mówiła.
  public func fixedToShow(resolved: [String: String]) -> [String] {
    let shown = Set(store.strings(Self.shownKey))
    return own.filter { resolved[$0] != nil && !shown.contains($0) }
  }

  /// Zapis „powiedziane” przed pokazaniem linii (linia nie wraca po restarcie).
  public func markShown(_ codes: [String]) {
    let s = Array(Set(store.strings(Self.shownKey)).union(codes).filter(ReportCode.valid)).sorted()
    store.set(Array(s.suffix(Self.maxOwn)), Self.shownKey)
  }

  /// Linia samoczynna: jeden numer albo liczba.
  public static func line(_ codes: [String]) -> String? {
    guard let first = codes.first else { return nil }
    return codes.count == 1 ? ReportCopy.fixed(first) : ReportCopy.fixedMany(codes.count)
  }

  /// `GET /api/feedback/resolved` → numer → wersja; wpis spoza wzorca = pusta mapa.
  public static func parseResolved(_ data: Data) -> [String: String] {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let r = o["reports"] as? [String: Any] else { return [:] }
    var out: [String: String] = [:]
    for (k, v) in r {
      guard ReportCode.valid(k), let s = v as? String, s.count <= 24 else { return [:] }
      out[k] = s
    }
    return out
  }
}
