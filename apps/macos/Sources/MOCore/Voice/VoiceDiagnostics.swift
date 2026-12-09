// Diagnostyka dyktowania: jedna linia logu na każde zakończone nagranie (`voice.diag`), żeby serię nieudanych nagrań
// (np. silnik, który przestał ruszać aż do ponownego uruchomienia aplikacji) dało się odczytać z logu. Linia niesie
// wyłącznie klasy i liczby:
// klasę zakończenia (`text`, `nothing-heard`, `cancelled`, kod błędu `VoiceErrorCode`, przy przekroczeniu limitu
// automatu z etapem `/arm` albo `/finish`), silnik, czas nagrania, serię kolejnych błędów, liczniki sesji i czas od
// ostatniego tekstu. Nigdy tekst rozpoznania, słownik ani dźwięk (K0-32).
//
// `InFlightGate`: znacznik zadania w tle, które może nie wrócić (np. odczyt stanu zasobu mowy z `AssetInventory`).
// Znacznik starszy niż limit przestaje blokować następne zadanie — inaczej jedno zawieszone wywołanie zostawiłoby stan
// zamrożony do ponownego uruchomienia aplikacji. Wynik spóźnionego zadania nie zdejmuje znacznika nowszego (żeton).
import Foundation

public struct VoiceDiagnostics: Sendable {
  /// Kolejne nagrania zakończone błędem (seria przerywana tekstem, „nothing-heard” i anulowaniem nie przerywają jej).
  public private(set) var streak = 0
  public private(set) var takes = 0
  public private(set) var failures = 0
  private var lastTextAt: Double?

  public init() {}

  /// Nagranie właśnie się skończyło (faza automatu przeszła do `idle`). `effects` = efekty tego kroku automatu,
  /// `startedAt`/`now` = ms zegara automatu. Zwraca linię logu.
  public mutating func ended(engine: VoiceEngineKind, effects: [VoiceEffect], startedAt: Double, now: Double) -> String {
    takes += 1
    var end = "cancelled"
    var stage: String?
    for e in effects {
      switch e {
      case let .send(_, ev):
        switch ev.event {
        case .text: end = "text"
        case let .error(code): end = code.rawValue
        default: break
        }
      case let .log(line):
        if line.hasSuffix(" arm") { stage = "arm" } else if line.hasSuffix(" finish") { stage = "finish" }
      case .engine:
        break
      }
    }
    switch end {
    case "text":
      streak = 0
      lastTextAt = now
    case "cancelled", VoiceErrorCode.nothingHeard.rawValue, VoiceErrorCode.disconnected.rawValue:
      break
    default:
      streak += 1
      failures += 1
    }
    let ms = now - startedAt
    let since = lastTextAt.map { now - $0 }.flatMap { $0.isFinite ? String(Int(($0 / 1000).rounded())) : nil } ?? "none"
    return "voice.diag end=\(end)\(stage.map { "/\($0)" } ?? "") engine=\(engine.rawValue) "
      + "ms=\(ms.isFinite ? max(0, Int(ms.rounded())) : 0) streak=\(streak) takes=\(takes) failures=\(failures) "
      + "text-ago-s=\(since)"
  }
}

public struct InFlightGate: Sendable {
  public let limitMs: Double
  private var started: [String: (at: Double, token: Int)] = [:]
  private var next = 0

  public init(limitMs: Double) {
    self.limitMs = limitMs
  }

  public enum Begin: Equatable, Sendable {
    /// Wolno zacząć; `stale` = poprzednie zadanie nie wróciło w limicie i przestało blokować.
    case go(token: Int, stale: Bool)
    /// Zadanie już trwa (w limicie).
    case busy
  }

  public mutating func begin(_ key: String, now: Double) -> Begin {
    var stale = false
    if let s = started[key] {
      guard now - s.at >= limitMs else { return .busy }
      stale = true
    }
    next += 1
    started[key] = (now, next)
    return .go(token: next, stale: stale)
  }

  /// Koniec zadania z żetonem `token` (spóźnione zadanie ze starym żetonem niczego nie zdejmuje).
  public mutating func end(_ key: String, token: Int) {
    if started[key]?.token == token { started[key] = nil }
  }
}
