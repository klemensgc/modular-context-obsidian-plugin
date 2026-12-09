// Lista kontrolna „Your Mac” (WP-ENABLER §6, S2): czysty reduktor zdarzeń silnika na wiersze, werdykt
// („Everything is ready” / „3 things left”), następny krok do naprawy przy danych zgodach i zależnościach oraz
// nakładka stanów z aplikacji dla czterech wierszy `fixer: app` (`daemon`, `hooks`, `plugin-on`, `fda`), dla
// których źródłem prawdy jest aplikacja (§2.2). Bez procesów i zegara.
//
// Reguły:
//   - wiersz z silnika zastępuje poprzedni w całości (`step` przed i po `fix`); `done` uaktualnia tylko `state`;
//   - nakładka aplikacji przeżywa kolejne `check` (silnik nie zna stanu demona ani Obsidiana lepiej niż aplikacja);
//   - wiersze `fda`, `gmail`, `calendar` są widoczne tylko przy swojej zgodzie na dane (§2.2);
//   - werdykt liczy widoczne wiersze, które nie są `ok` ani `off`; `unknown` też jest „do zrobienia” (nie udajemy
//     gotowości, której nie sprawdziliśmy);
//   - przejście dalej (S5 → przewodnik) wymaga tylko `claude` i `claude-login` (§6).
import Foundation

/// Stan wiersza ustalony przez aplikację (sonda demona, wiersz `health.obsidian`, sonda pełnego dostępu do dysku).
public struct SetupAppProbe: Equatable, Sendable {
  public var state: SetupState
  public var detail: String

  public init(state: SetupState, detail: String) {
    self.state = state
    self.detail = detail
  }
}

/// Werdykt nad listą (§6, S2).
public enum SetupVerdict: Equatable, Sendable {
  /// Jeszcze nie było `check`.
  case checking
  case ready
  case left(Int)
}

/// Co zrobić z następnym wierszem.
public enum SetupNextAction: Equatable, Sendable {
  /// Silnik naprawia w procesie potomnym aplikacji (`run: direct`).
  case engine(SetupStepID)
  /// Silnik naprawia, ale w Terminalu (`run: terminal`) — „Your turn”: kolejka staje.
  case terminal(SetupStepID)
  /// Naprawia aplikacja (`fixer: app`).
  case app(SetupStepID)
  /// Ruch człowieka (`fixer: human` albo `state: waiting`).
  case human(SetupStepID)
}

/// Dlaczego wiersza nie można teraz naprawić.
public enum SetupBlockReason: Error, Equatable, Sendable {
  case consent([String])
  case deps([SetupStepID])
  case nothingToDo
  case notFixable
}

public struct SetupChecklist: Equatable, Sendable {
  /// Ostatni wiersz silnika per krok.
  public private(set) var engineRows: [SetupStepID: SetupStepRow] = [:]
  /// Nakładki aplikacji (tylko dla `SetupStepID.appOwned`).
  public private(set) var overlays: [SetupStepID: SetupAppProbe] = [:]
  /// Ostatnie `end` (licznik i kod).
  public private(set) var lastEnd: SetupEndEvent?
  /// Wiersze kroków, które silnik zgłosił z `level` niezgodnym z `state` (rozjazd kontraktu, do raportu).
  public private(set) var levelMismatches: Set<SetupStepID> = []

  public init() {}

  // MARK: reduktor

  public mutating func apply(_ e: SetupEvent) {
    switch e {
    case let .step(r):
      engineRows[r.id] = r
      if r.levelMatchesState { levelMismatches.remove(r.id) } else { levelMismatches.insert(r.id) }
    case let .done(d):
      guard let id = SetupStepID(rawValue: d.id), var r = engineRows[id], !d.dry else { return }
      r.state = d.state
      r.level = d.state.level
      engineRows[id] = r
    case let .end(x):
      lastEnd = x
    case .start, .cmd, .out, .wait, .consent, .ledger, .chat, .unknown:
      return
    }
  }

  public mutating func apply(_ events: [SetupEvent]) { for e in events { apply(e) } }

  /// Nakładka aplikacji; dla wierszy spoza `appOwned` ignorowana (tam prawdę mówi silnik).
  public mutating func overlay(_ id: SetupStepID, _ probe: SetupAppProbe?) {
    guard SetupStepID.appOwned.contains(id) else { return }
    overlays[id] = probe
  }

  // MARK: odczyt

  /// Wiersz po nakładce (nil = silnik jeszcze go nie zgłosił).
  public func row(_ id: SetupStepID) -> SetupStepRow? {
    guard var r = engineRows[id] else { return nil }
    if let o = overlays[id] {
      r.state = o.state
      r.level = o.state.level
      if !o.detail.isEmpty { r.detail = o.detail }
    }
    return r
  }

  /// Wszystkie znane wiersze w kolejności `order`.
  public var rows: [SetupStepRow] {
    engineRows.keys.compactMap { row($0) }.sorted { ($0.order, $0.id.rawValue) < ($1.order, $1.id.rawValue) }
  }

  /// Wiersze do pokazania przy danych zgodach (`fda`, `gmail`, `calendar` tylko przy swojej zgodzie).
  public func visibleRows(consents: Set<SetupConsentID>, phase: SetupPhaseScope = .all) -> [SetupStepRow] {
    rows.filter { r in
      if let c = r.id.visibleOnlyWith, !consents.contains(c) { return false }
      switch phase {
      case .all: return true
      case .bootstrap: return r.phase == .bootstrap
      case .app: return r.phase == .app
      }
    }
  }

  /// Wiersz gotowy z instalatora (dopisek „Done in Terminal”, §6 S2).
  public func doneInTerminal(_ id: SetupStepID) -> Bool {
    guard let r = row(id) else { return false }
    return r.phase == .bootstrap && r.state == .ok
  }

  public func verdict(consents: Set<SetupConsentID>, phase: SetupPhaseScope = .all) -> SetupVerdict {
    verdict(consents: consents, include: { _ in true }, phase: phase)
  }

  /// Werdykt tylko z wierszy, które `include` przepuszcza (okno aplikacji: K-9, `SetupAppScope.inVerdict`).
  public func verdict(consents: Set<SetupConsentID>, include: (SetupStepID) -> Bool,
                      phase: SetupPhaseScope = .all) -> SetupVerdict {
    guard !engineRows.isEmpty else { return .checking }
    let left = visibleRows(consents: consents, phase: phase)
      .filter { include($0.id) && $0.state != .ok && $0.state != .off }.count
    return left == 0 ? .ready : .left(left)
  }

  /// S5 → przewodnik: wymagane tylko `claude` i `claude-login` (§6).
  public var canContinueToTour: Bool { row(.claude)?.state == .ok && row(.claudeLogin)?.state == .ok }

  /// Zgody brakujące do naprawy wiersza (z wiersza silnika; nieznane identyfikatory zawsze brakują).
  public func missingConsents(_ id: SetupStepID, consents: Set<SetupConsentID>) -> [String] {
    guard let r = row(id) else { return id.spec.consents.filter { !consents.contains($0) }.map(\.rawValue) }
    return r.consent.filter { !consents.contains($0) }.map(\.rawValue) + r.unknownConsents
  }

  /// Zależności, które nie są `ok` (zależność `off` też blokuje: nie ma na czym budować).
  public func unmetDeps(_ id: SetupStepID) -> [SetupStepID] {
    let deps = row(id)?.deps ?? id.spec.deps
    return deps.filter { row($0)?.state != .ok }
  }

  /// Czy wiersz można teraz naprawić, a jeśli nie — dlaczego.
  public func fixability(_ id: SetupStepID, consents: Set<SetupConsentID>) -> Result<SetupNextAction, SetupBlockReason> {
    guard let r = row(id) else { return .failure(.nothingToDo) }
    guard r.state != .ok, r.state != .off else { return .failure(.nothingToDo) }
    let mc = missingConsents(id, consents: consents)
    if !mc.isEmpty { return .failure(.consent(mc)) }
    let md = unmetDeps(id)
    if !md.isEmpty { return .failure(.deps(md)) }
    switch r.fixer {
    case .app: return .success(.app(id))
    case .human: return .success(.human(id))
    case .none: return .failure(.notFixable)
    case .engine:
      if r.state == .waiting || r.state == .blocked || r.state == .unknown || r.state.isFixable {
        return .success(r.run == .terminal ? .terminal(id) : .engine(id))
      }
      return .failure(.notFixable)
    }
  }

  /// Następny krok kolejki „Fix everything”: pierwszy w kolejności wiersz, który da się teraz ruszyć, z pominięciem
  /// `skipping` (już próbowane w tym przebiegu). Wiersze bez zgody albo z niespełnioną zależnością są pomijane.
  public func nextStep(consents: Set<SetupConsentID>, skipping: Set<SetupStepID> = [],
                       phase: SetupPhaseScope = .all, include: (SetupStepID) -> Bool = { _ in true }) -> SetupNextAction? {
    for r in visibleRows(consents: consents, phase: phase) where !skipping.contains(r.id) && include(r.id) {
      if case let .success(a) = fixability(r.id, consents: consents) { return a }
    }
    return nil
  }
}
