// Logika okna „report a problem” bez AppKit: stan formularza, klawisze i kolejność kroków wysyłki. Widok rysuje
// `model` i oddaje tu klawisze i kliknięcia; schowek, zamknięcie okna i odnośnik podaje aplikacja.
//
// Okno w prostym stylu ustawia `sendByKey = false`: wysyła wtedy wyłącznie klik w „Send” (`perform(.send)`), a `⌘↵`
// jest pochłaniane bez skutku; Enter i spacja w polu piszą jak zawsze.
//
// Kolejność wysyłki (`⌘↵` albo klik w `send`):
//   1. podgląd pasuje do bieżącej treści (tekst, rodzaj, załącznik, powiązanie) i niczego nie zamaskowano → wysyłka
//      dokładnie tego podglądu;
//   2. inaczej świeży podgląd od usługi; jeśli coś zamaskowano albo rozwinięty podgląd się zmienił, formularz pokazuje
//      to do akceptacji i wysyła dopiero drugim gestem (nie szybciej niż `ReportForm.confirmGapMs`; kontrola jest tu,
//      w `send()`, wspólna dla klawisza i kliknięcia);
//   3. usługa nie odpowiada: sam tekst po czyścicielu aplikacji, do akceptacji, gdy czyściciel coś zmienił, potem
//      kolejka na dysku dokładnie z pokazanym tekstem (tylko gdy budowa wysyłała, `TelemetryReportClient.saveAllowed`);
//   4. budowa, która nic nie wysyła: `send` nie istnieje, jest `copy`.
import Foundation

public final class ReportFormController {
  public private(set) var state: ReportFormState
  public let entry: ReportEntry
  private let client: TelemetryReportClient
  private let nowMs: () -> Int
  private let formatTime: (Date) -> String
  private var retriedExpired = false

  public var onChange: (() -> Void)?
  public var copyText: (String) -> Void = { _ in }
  public var close: () -> Void = {}
  public var openURL: (String) -> Void = { _ in }
  /// false = wysyłka (i zapis do kolejki) tylko kliknięciem; klawisz wysyłki niczego nie robi.
  public var sendByKey = true

  public init(entry: ReportEntry, client: TelemetryReportClient, code: String, nowMs: @escaping () -> Int,
              formatTime: @escaping (Date) -> String = ReportFormController.hourMinute) {
    self.entry = entry; self.client = client; self.nowMs = nowMs; self.formatTime = formatTime
    state = ReportFormState(code: code)
  }

  public static func hourMinute(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm"
    return f.string(from: d)
  }

  public var model: ReportFormModel { ReportForm.make(state) }

  private func changed() { onChange?() }

  /// Pierwszy podgląd (pusty tekst): czy usługa odpowiada, czy budowa wysyła i ile błędów ma paczka. Nic nie zapisuje.
  public func start() { refreshPreview() }

  /// Tekst z pola (tylko w stanach, w których wolno pisać), najwyżej 4000 znaków.
  public func setText(_ t: String) {
    guard state.canType else { return }
    state.text = String(t.prefix(ReportForm.maxChars))
    if case .failed = state.phase { state.phase = .editing }
    changed()
  }

  public func setFocus(_ f: ReportField) {
    state.focus = f
    changed()
  }

  /// Klawisz: true = wzięty przez formularz; false = idzie do pola tekstu.
  @discardableResult public func key(_ e: MPKeyEvent) -> Bool {
    guard let a = ReportForm.action(e, state, model, nowMs: nowMs()) else { return false }
    if a == .send && !sendByKey { return true }
    perform(a)
    return true
  }

  public func perform(_ a: ReportAction) {
    switch a {
    case .none: return
    case .send: send()
    case .close: close()
    case let .setKind(k):
      guard state.canType else { return }
      state.kind = k
      if state.showPreview { refreshPreview() }
    case .toggleAttach:
      guard state.canType else { return }
      state.attach.toggle()
      if !state.attach { state.showPreview = false }
    case .togglePreview:
      guard state.canType, state.attach else { return }
      state.showPreview.toggle()
      if state.showPreview, !state.previewCurrent { refreshPreview() }
    case .toggleLink:
      guard state.canType else { return }
      state.linked.toggle()
      if state.showPreview { refreshPreview() }
    case .next: state.focus = ReportForm.nextFocus(state)
    case .edit:
      state.phase = .editing
      state.localMasked = nil
      state.focus = .text
    case .copy: copyText(ReportPreviewLines.clipboard(text: state.text, preview: state.preview))
    case .copyNumber: copyText(state.code)
    case .whatWeCollect: openURL(TelemetryCopy.whatWeCollectURL)
    }
    changed()
  }

  private func apply(_ o: ReportPreviewOutcome, text: String) -> ReportPreview? {
    switch o {
    case let .ok(p):
      state.preview = p
      state.previewText = text
      state.service = .answering(active: p.active)
      return p
    case .serviceDown:
      state.service = .down(saveAllowed: client.saveAllowed)
      return nil
    case .rejected:
      return nil
    }
  }

  private func refreshPreview() {
    let text = state.text
    let request = state
    client.preview(request, entry: entry) { [weak self] o in
      guard let self else { return }
      _ = self.apply(o, text: text)
      self.changed()
    }
  }

  private func send() {
    let empty = state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    guard !empty else { return }
    let confirming: Bool = { if case .confirm = state.phase { return true }; return false }()
    guard state.canType || confirming else { return }
    // Drugi gest (klawisz albo klik) szybciej niż `confirmGapMs` od pokazania treści do akceptacji nic nie robi.
    if case let .confirm(_, armed) = state.phase, nowMs() - armed < ReportForm.confirmGapMs { return }
    switch state.service {
    case .answering(active: false), .down(saveAllowed: false), .unknown: return
    case .down(saveAllowed: true):
      let local = client.localText(state.text)
      if !confirming, local != state.text {
        state.localMasked = local
        state.phase = .confirm(masked: max(1, TelemetryScrub.maskedCount(before: state.text, after: local)), armedAtMs: nowMs())
        return
      }
      let shown = confirming ? (state.localMasked ?? state.text) : state.text
      state.phase = client.saveLocally(state, entry: entry, shown: shown) ? .savedServiceDown(code: state.code) : .failed(ReportCopy.notSaved)
      return
    case .answering(active: true): break
    }
    if let p = state.preview, state.previewCurrent, confirming || (p.masked == 0) {
      deliver(p)
      return
    }
    if let p = state.preview, state.previewCurrent, p.masked > 0 {
      state.phase = .confirm(masked: p.masked, armedAtMs: nowMs())
      return
    }
    let shown = state.showPreview
    let text = state.text
    state.phase = .preparing
    client.preview(state, entry: entry) { [weak self] o in
      guard let self else { return }
      guard let p = self.apply(o, text: text) else {
        self.state.phase = o == .serviceDown ? .editing : .failed(ReportCopy.failed)
        self.changed()
        return
      }
      if !p.active { self.state.phase = .editing }
      else if p.masked > 0 || shown { self.state.phase = .confirm(masked: p.masked, armedAtMs: self.nowMs()) }
      else { self.deliver(p) }
      self.changed()
    }
  }

  private func deliver(_ p: ReportPreview) {
    state.phase = .sending
    client.send(p) { [weak self] o in
      guard let self else { return }
      switch o {
      case let .sent(code): self.state.phase = .sent(code: code)
      case let .queued(code): self.state.phase = .savedOffline(code: code)
      case .inactive:
        self.state.service = .answering(active: false)
        self.state.phase = .editing
      case let .limited(at): self.state.phase = .limited(until: self.formatTime(at))
      case .duplicate: self.state.phase = .failed(ReportCopy.duplicate)
      case .notReady: self.state.phase = .failed(ReportCopy.notReady)
      case .notSaved: self.state.phase = .failed(ReportCopy.notSaved)
      case .previewExpired:
        self.state.preview = nil
        self.state.phase = .editing
        if !self.retriedExpired { self.retriedExpired = true; self.send() }
        else { self.state.phase = .failed(ReportCopy.failed) }
      case .serviceDown:
        self.state.service = .down(saveAllowed: self.client.saveAllowed)
        self.state.phase = .editing
      case .failed: self.state.phase = .failed(ReportCopy.failed)
      }
      self.changed()
    }
  }
}
