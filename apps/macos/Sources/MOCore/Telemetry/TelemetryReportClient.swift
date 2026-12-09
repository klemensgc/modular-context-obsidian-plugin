// Rozmowa formularza „report a problem” z usługą (bez AppKit, testowana na atrapach w `TelemetryReportTests`).
// Aplikacja sama nie łączy się z niczym poza pętlą zwrotną:
//   · `POST /api/feedback/preview`: usługa składa właściwości dokładnie takie, jakie wyjdą, i ich skrót. Aplikacja liczy
//     skrót sama z tego, co dostała i pokazuje (`ReportPreview.verified`); niezgodny = podgląd odrzucony;
//   · `POST /api/feedback` `{digest, seal}`: pieczęć aplikacji (klucz z pęku, HMAC nad kanonicznym JSON-em) stawiana
//     wyłącznie tutaj, w geście wysyłki, nad właściwościami pokazanymi w podglądzie;
//   · usługa nie odpowiada: aplikacja dopisuje do kolejki na dysku sam tekst po czyścicielu aplikacji
//     (`TelemetryScrub`, te same kroki co usługa: sekrety, dane osobowe, ścieżki, nazwa użytkownika i komputera,
//     adresy sieci), bez paczki, której nie ma kto złożyć, z pieczęcią i nadawcą `app`, ale tylko gdy budowa wysyłała
//     przy ostatniej odpowiedzi usługi i klucz pieczęci już istnieje. Do kolejki idzie wyłącznie tekst, który
//     formularz pokazał. Budowa, która nic nie wysyła, nie zapisuje niczego;
//   · numer trafia do pamięci własnych numerów dopiero po potwierdzonym zapisie (usługa odpowiedziała 202 albo wiersz
//     jest w kolejce).
// Log tylko klasami. Wątek: wołający (w aplikacji główny).
import Foundation

public enum ReportPreviewOutcome: Equatable, Sendable {
  case ok(ReportPreview)
  /// Usługa nie odpowiada.
  case serviceDown
  /// Usługa odrzuciła wejście albo skrót się nie zgadza.
  case rejected
}

public enum ReportSendOutcome: Equatable, Sendable {
  case sent(String)
  case queued(String)
  case inactive
  case limited(retryAt: Date)
  case duplicate
  case notReady
  case notSaved
  case previewExpired
  case serviceDown
  case failed
}

public final class TelemetryReportClient {
  public let ledger: ReportLedger
  private let transport: TelemetryTransport
  private let vault: TelemetryVault
  private let files: TelemetryFiles
  private let lastKnownActive: () -> Bool
  private let app: () -> [String: Any]
  private let status: () -> [[String: String]]
  /// Stan aktualizatora (`TelemetryUpdateState.body`): tylko słowa z zamkniętych list; nil = bez pola.
  private let update: () -> [String: String]?
  private let now: () -> Date
  private let log: (String) -> Void
  /// Słownik czyściciela (katalog domowy, login, nazwa komputera); w testach atrapa.
  private let scrub: TelemetryScrubContext

  public init(transport: TelemetryTransport, vault: TelemetryVault, files: TelemetryFiles, ledger: ReportLedger,
              lastKnownActive: @escaping () -> Bool, app: @escaping () -> [String: Any] = { [:] },
              status: @escaping () -> [[String: String]] = { [] }, update: @escaping () -> [String: String]? = { nil },
              now: @escaping () -> Date = Date.init,
              scrub: TelemetryScrubContext = .system, log: @escaping (String) -> Void = { _ in }) {
    self.transport = transport; self.vault = vault; self.files = files; self.ledger = ledger
    self.lastKnownActive = lastKnownActive; self.app = app; self.status = status; self.update = update; self.now = now
    self.log = log
    var ctx = scrub
    ctx.maxLength = ReportForm.maxChars
    self.scrub = ctx
  }

  /// Ciało podglądu z formularza.
  public func previewBody(_ s: ReportFormState, entry: ReportEntry, fingerprint: String? = nil) -> Data? {
    var o: [String: Any] = [
      "kind": s.kind.rawValue, "message": String(s.text.prefix(ReportForm.maxChars)), "code": s.code, "entry": entry.rawValue,
      "attach": s.attach, "linked": s.linked,
    ]
    let a = app()
    if !a.isEmpty { o["app"] = a }
    let st = status()
    if !st.isEmpty { o["status"] = st }
    if let u = update(), !u.isEmpty { o["update"] = u }
    if let fingerprint { o["fingerprint"] = fingerprint }
    return try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
  }

  public func preview(_ s: ReportFormState, entry: ReportEntry, completion: @escaping (ReportPreviewOutcome) -> Void) {
    guard ReportCode.valid(s.code), let body = previewBody(s, entry: entry) else { completion(.rejected); return }
    transport.postJSONBody(path: "/api/feedback/preview", body: body) { [weak self] status, data in
      guard let self else { return }
      guard let status else { self.log("tel.report preview unreachable"); completion(.serviceDown); return }
      guard status == 200, let p = ReportPreview(json: data), p.verified, p.code == s.code else {
        self.log("tel.report preview rejected status=\(status)")
        completion(.rejected)
        return
      }
      completion(.ok(p))
    }
  }

  /// Wysyłka pokazanego podglądu: pieczęć nad dokładnie tymi właściwościami i skrót, który usługa sama złożyła.
  public func send(_ p: ReportPreview, completion: @escaping (ReportSendOutcome) -> Void) {
    guard p.verified, p.active, let code = p.code, ReportCode.valid(code) else { completion(.failed); return }
    guard let key = vault.sealKey(create: false),
          let seal = TelemetrySealer.seal(key: key, event: "feedback_submitted", id: code, props: p.properties) else {
      log("tel.report seal-key missing")
      completion(.notReady)
      return
    }
    guard let body = try? JSONSerialization.data(withJSONObject: ["digest": p.digest, "seal": seal], options: [.sortedKeys]) else {
      completion(.failed)
      return
    }
    transport.postJSONBody(path: "/api/feedback", body: body) { [weak self] status, data in
      guard let self else { return }
      let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
      let error = o["error"] as? String
      let outcome: ReportSendOutcome
      switch (status, error) {
      case (nil, _): outcome = .serviceDown
      case (202?, _):
        let queued = (o["outcome"] as? String) == "queued"
        self.ledger.add(code)
        outcome = queued ? .queued(code) : .sent(code)
      case (429?, _):
        let at = (o["retryAt"] as? NSNumber)?.doubleValue ?? (self.now().timeIntervalSince1970 + 3600) * 1000
        outcome = .limited(retryAt: Date(timeIntervalSince1970: at / 1000))
      case (_, "inactive"?): outcome = .inactive
      case (_, "duplicate"?): outcome = .duplicate
      case (_, "seal-key-missing"?): outcome = .notReady
      case (_, "not-saved"?): outcome = .notSaved
      case (_, "preview-unknown"?): outcome = .previewExpired
      default: outcome = .failed
      }
      self.log("tel.report send \(Self.outcomeClass(outcome))")
      completion(outcome)
    }
  }

  static func outcomeClass(_ o: ReportSendOutcome) -> String {
    switch o {
    case .sent: return "sent"
    case .queued: return "queued"
    case .limited: return "limited"
    default: return String(describing: o)
    }
  }

  /// Czy przy martwej usłudze wolno zapisać zgłoszenie w kolejce: budowa wysyłała przy ostatniej odpowiedzi usługi
  /// i klucz pieczęci już jest (nie powstaje tutaj).
  public var saveAllowed: Bool { lastKnownActive() && vault.sealKey(create: false) != nil }

  /// Tekst po czyścicielu aplikacji i limicie długości: to pokazuje formularz i to idzie do kolejki.
  public func localText(_ text: String) -> String {
    TelemetryScrub.scrub(String(text.prefix(ReportForm.maxChars)), scrub)
  }

  /// Usługa nie odpowiada: wiersz zgłoszenia (sam tekst, bez paczki) do kolejki na dysku z pieczęcią aplikacji.
  /// `shown` to tekst, który formularz pokazał człowiekowi; wiersz powstaje tylko, gdy jest dokładnie tym, co czyściciel
  /// daje z bieżącej treści (inaczej do kolejki szłoby coś innego niż pokazane albo tekst nieoczyszczony).
  @discardableResult public func saveLocally(_ s: ReportFormState, entry: ReportEntry, shown: String) -> Bool {
    guard saveAllowed, ReportCode.valid(s.code), let key = vault.sealKey(create: false) else { return false }
    let message = localText(s.text)
    guard message == shown else {
      log("tel.report outbox shown-mismatch")
      return false
    }
    let props: [String: TelemetryJSON] = [
      "kind": .string(s.kind.rawValue), "message": .string(message), "has_diagnostics": .bool(false),
      "feedback_code": .string(s.code), "entry": .string(entry.rawValue), "linked_install": .bool(false),
    ]
    guard let seal = TelemetrySealer.seal(key: key, event: "feedback_submitted", id: s.code, props: props) else { return false }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(identifier: "UTC")
    let row: [String: Any] = ["v": 1, "src": "app", "event": "feedback_submitted", "timestamp": f.string(from: now()),
                              "properties": TelemetryJSON.object(props).foundation, "seal": seal]
    guard let line = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), files.appendOutbox(line) else {
      log("tel.report outbox write-failed")
      return false
    }
    ledger.add(s.code)
    log("tel.report outbox appended")
    return true
  }

  /// Numery naprawione w wydaniach (`GET /api/feedback/resolved`) → własne numery, o których jeszcze nie było mowy.
  /// Zapis „powiedziane” idzie przed pokazaniem linii.
  public func checkResolved(completion: @escaping ([String]) -> Void) {
    guard !ledger.own.isEmpty else { completion([]); return }
    transport.get(path: "/api/feedback/resolved") { [weak self] status, body in
      guard let self, status == 200 else { completion([]); return }
      let codes = self.ledger.fixedToShow(resolved: ReportLedger.parseResolved(body))
      if !codes.isEmpty { self.ledger.markShown(codes) }
      completion(codes)
    }
  }
}
