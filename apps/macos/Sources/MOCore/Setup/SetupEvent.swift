// Zdarzenia NDJSON v1 silnika `modularos-setup` (WP-ENABLER §2.4): jeden obiekt JSON na wiersz, każdy z `"v":1`
// i `"ev"`. Dekoder tolerancyjny: nieznane pola są pomijane, nieznane `ev` dają `.unknown(ev)`, nieznane wartości
// słowników — wartości zastępcze z `SetupContract`. Wiersz z innym `v` albo bez wymaganego pola to błąd tego
// jednego wiersza (`SetupDecodeError`), nie całego strumienia.
//
// `NDJSONLineSplitter` tnie bajty z rury albo z pliku na wiersze z limitami: wiersz do 64 KiB (dłuższy jest
// pomijany w całości i liczony), cały strumień do 8 MiB (po przekroczeniu `overflow` — wołający zabija proces).
// `SetupTranscript` składa całe wyjście jednego wywołania i pilnuje reguły „kod procesu = `end.exit`”.
import Foundation

// MARK: - zdarzenia

public struct SetupStartEvent: Equatable, Sendable {
  public var cmd: String
  public var engine: String
  public var dry: Bool
  public var ts: String
}

public struct SetupCmdEvent: Equatable, Sendable {
  public var id: String
  public var n: Int
  /// Polecenie dokładnie tak, jak wpisałby je człowiek (podgląd „What I'm running”).
  public var sh: String
  public var sudo: Bool
  public var why: String
  public var dry: Bool
}

public enum SetupStream: String, Equatable, Sendable {
  case stdout
  case stderr
}

public struct SetupOutEvent: Equatable, Sendable {
  public var id: String
  public var stream: SetupStream
  public var line: String
  /// Silnik przyciął wiersz dłuższy niż 8 KiB.
  public var cut: Bool
}

public struct SetupWaitEvent: Equatable, Sendable {
  public var id: String
  public var waitFor: SetupWaitFor
  public var hint: String
}

public struct SetupDoneEvent: Equatable, Sendable {
  public var id: String
  public var ok: Bool
  public var state: SetupState
  public var code: Int
  public var ms: Int
  public var ledger: Bool
  public var dry: Bool
  public var reason: SetupDoneReason?
}

public struct SetupEndEvent: Equatable, Sendable {
  public var cmd: String
  public var exit: Int32
  public var ok: Int
  public var warn: Int
  public var fail: Int
  public var info: Int
  public var ts: String
}

/// Zdarzenie `consent` (`consent catalog|list --json`).
public struct SetupConsentEvent: Equatable, Sendable {
  public var id: String
  public var group: SetupConsentGroup
  public var title: String
  public var body: String
  public var unlocks: [String]
  public var on: Bool
  public var defaultOn: Bool
  public var available: Bool
  /// Kiedy ustawiono (pusty = nigdy).
  public var at: String
  /// `bootstrap`, `app` albo pusty.
  public var source: String
  /// Foldery (tylko `d.files`).
  public var scope: [String]
}

/// Zdarzenie `ledger` („What was installed”).
public struct SetupLedgerEvent: Equatable, Sendable {
  public var ts: String
  public var id: String
  public var what: String
  public var undo: String
}

/// Jedna rozmowa WhatsApp z `scan whatsapp --list --json` (WP-ENABLER etap 2, K-2):
/// `{"v":1,"ev":"chat","name":"…","last":"2026-11-14","count":412}`. Nazwa nie trafia do logu aplikacji.
public struct SetupChatEvent: Equatable, Sendable {
  public var name: String
  /// Data ostatniej wiadomości (RRRR-MM-DD, pusta = nieznana).
  public var last: String
  public var count: Int
}

public enum SetupEvent: Equatable, Sendable {
  case start(SetupStartEvent)
  case step(SetupStepRow)
  case cmd(SetupCmdEvent)
  case out(SetupOutEvent)
  case wait(SetupWaitEvent)
  case done(SetupDoneEvent)
  case consent(SetupConsentEvent)
  case ledger(SetupLedgerEvent)
  case end(SetupEndEvent)
  /// Rozmowa z `scan whatsapp --list` (K-2).
  case chat(SetupChatEvent)
  /// Nieznane `ev` (nowszy silnik) albo `step` z identyfikatorem spoza 20 — czytelnik pomija.
  case unknown(String)
}

/// Dlaczego jeden wiersz nie jest zdarzeniem kontraktu.
public enum SetupDecodeError: Error, Equatable, Sendable {
  case notJSON
  case notObject
  /// `v` inne niż 1 (nil = brak pola).
  case version(Int?)
  case missingEv
  /// Znane `ev` bez wymaganego pola albo z polem złego typu.
  case badField(ev: String, field: String)
}

// MARK: - dekoder

public enum SetupEventDecoder {
  /// Jeden wiersz (bez LF; końcowe CR jest pomijane).
  public static func decode(line: Data) -> Result<SetupEvent, SetupDecodeError> {
    var bytes = line
    if bytes.last == 0x0D { bytes.removeLast() }
    guard let any = try? JSONSerialization.jsonObject(with: bytes, options: []) else { return .failure(.notJSON) }
    guard let o = any as? [String: Any] else { return .failure(.notObject) }
    guard let v = intValue(o["v"]) else { return .failure(.version(nil)) }
    guard v == 1 else { return .failure(.version(v)) }
    guard let ev = o["ev"] as? String else { return .failure(.missingEv) }
    let f = Fields(ev: ev, o: o)
    do {
      switch ev {
      case "start":
        return .success(.start(SetupStartEvent(cmd: try f.string("cmd"), engine: try f.string("engine"),
                                               dry: try f.bool("dry"), ts: try f.string("ts"))))
      case "step":
        guard let id = SetupStepID(rawValue: try f.string("id")) else { return .success(.unknown("step")) }
        let state = SetupState(wire: try f.string("state"))
        let level = (o["level"] as? String).flatMap(StatusLevel.init(rawValue:))
        let consentsRaw = f.strings("consent")
        let minutes = f.ints("minutes")
        let lo = max(0, minutes.first ?? 0)
        let hi = max(lo, minutes.count > 1 ? minutes[1] : lo)
        let row = SetupStepRow(
          id: id,
          phase: SetupPhase(rawValue: f.optString("phase")) ?? id.spec.phase,
          order: intValue(o["order"]) ?? id.spec.order,
          title: try f.string("title"),
          state: state,
          level: level,
          detail: f.optString("detail"),
          fixer: o["fixer"] is String ? SetupFixer(wire: f.optString("fixer")) : id.spec.fixer,
          run: o["run"] is String ? SetupRun(wire: f.optString("run")) : id.spec.run,
          needs: f.strings("needs").compactMap(SetupNeed.init(rawValue:)),
          consent: consentsRaw.compactMap(SetupConsentID.init(rawValue:)),
          unknownConsents: consentsRaw.filter { SetupConsentID(rawValue: $0) == nil },
          deps: f.strings("deps").compactMap(SetupStepID.init(rawValue:)),
          minutes: lo...hi,
          undo: f.optString("undo"),
          items: items(o["items"]))
        return .success(.step(row))
      case "cmd":
        return .success(.cmd(SetupCmdEvent(id: try f.string("id"), n: intValue(o["n"]) ?? 0, sh: try f.string("sh"),
                                           sudo: f.optBool("sudo"), why: f.optString("why"), dry: f.optBool("dry"))))
      case "out":
        let stream: SetupStream = f.optString("stream") == "stderr" ? .stderr : .stdout
        return .success(.out(SetupOutEvent(id: try f.string("id"), stream: stream, line: try f.string("line"),
                                           cut: f.optBool("cut"))))
      case "wait":
        return .success(.wait(SetupWaitEvent(id: try f.string("id"), waitFor: SetupWaitFor(wire: f.optString("for")),
                                             hint: f.optString("hint"))))
      case "done":
        let reason = (o["reason"] as? String).flatMap(SetupDoneReason.init(rawValue:))
        return .success(.done(SetupDoneEvent(id: try f.string("id"), ok: try f.bool("ok"),
                                             state: SetupState(wire: f.optString("state")),
                                             code: intValue(o["code"]) ?? 0, ms: intValue(o["ms"]) ?? 0,
                                             ledger: f.optBool("ledger"), dry: f.optBool("dry"), reason: reason)))
      case "consent":
        let cid = try f.string("id")
        let group = SetupConsentGroup(rawValue: f.optString("group")) ?? (cid.hasPrefix("t.") ? .tech : .data)
        var scope = f.strings("scope")
        if scope.isEmpty, let one = o["scope"] as? String, !one.isEmpty { scope = [one] }
        return .success(.consent(SetupConsentEvent(id: cid, group: group, title: f.optString("title"),
                                                   body: f.optString("body"), unlocks: f.strings("unlocks"),
                                                   on: f.optBool("on"), defaultOn: f.optBool("default"),
                                                   available: (o["available"] as? Bool) ?? true,
                                                   at: f.optString("at"), source: f.optString("source"), scope: scope)))
      case "ledger":
        return .success(.ledger(SetupLedgerEvent(ts: f.optString("ts"), id: try f.string("id"),
                                                 what: try f.string("what"), undo: f.optString("undo"))))
      case "chat":
        let name = try f.string("name")
        guard !name.isEmpty, !SetupFolderRule.hasBadCharacters(name) else { return .failure(.badField(ev: ev, field: "name")) }
        return .success(.chat(SetupChatEvent(name: name, last: f.optString("last"), count: max(0, intValue(o["count"]) ?? 0))))
      case "end":
        guard let exit = intValue(o["exit"]), let e32 = Int32(exactly: exit) else {
          return .failure(.badField(ev: ev, field: "exit"))
        }
        let c = o["counts"] as? [String: Any] ?? [:]
        return .success(.end(SetupEndEvent(cmd: try f.string("cmd"), exit: e32, ok: intValue(c["ok"]) ?? 0,
                                           warn: intValue(c["warn"]) ?? 0, fail: intValue(c["fail"]) ?? 0,
                                           info: intValue(c["info"]) ?? 0, ts: f.optString("ts"))))
      default:
        return .success(.unknown(ev))
      }
    } catch let e as SetupDecodeError {
      return .failure(e)
    } catch {
      return .failure(.badField(ev: ev, field: "?"))
    }
  }

  /// Wygoda dla testów i plików: jeden wiersz jako napis.
  public static func decode(_ line: String) -> Result<SetupEvent, SetupDecodeError> { decode(line: Data(line.utf8)) }

  /// Liczba całkowita z JSON (NSNumber, nie Bool).
  static func intValue(_ any: Any?) -> Int? {
    guard let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let d = n.doubleValue
    guard d.rounded() == d, abs(d) < 1e15 else { return nil }
    return n.intValue
  }

  private static func items(_ any: Any?) -> [SetupStepItem] {
    guard let arr = any as? [Any] else { return [] }
    return arr.compactMap { el in
      if let s = el as? String { return SetupStepItem(name: s) }
      guard let o = el as? [String: Any] else { return nil }
      guard let name = (o["id"] as? String) ?? (o["name"] as? String) else { return nil }
      return SetupStepItem(name: name, state: (o["state"] as? String).map(SetupState.init(wire:)),
                           detail: o["detail"] as? String ?? "", version: o["version"] as? String ?? "")
    }
  }

  /// Dostęp do pól jednego obiektu z błędem `badField` dla pól wymaganych.
  private struct Fields {
    let ev: String
    let o: [String: Any]

    func string(_ k: String) throws -> String {
      guard let s = o[k] as? String else { throw SetupDecodeError.badField(ev: ev, field: k) }
      return s
    }
    func bool(_ k: String) throws -> Bool {
      guard let n = o[k] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
        throw SetupDecodeError.badField(ev: ev, field: k)
      }
      return n.boolValue
    }
    func optString(_ k: String) -> String { o[k] as? String ?? "" }
    func optBool(_ k: String) -> Bool { (try? bool(k)) ?? false }
    func strings(_ k: String) -> [String] { (o[k] as? [Any])?.compactMap { $0 as? String } ?? [] }
    func ints(_ k: String) -> [Int] { (o[k] as? [Any])?.compactMap { SetupEventDecoder.intValue($0) } ?? [] }
  }
}

// MARK: - dzielnik wierszy

/// Tnie bajty na wiersze NDJSON z limitami (§9 E2: wiersz 64 KiB, strumień 8 MiB). Nie jest bezpieczny wątkowo —
/// jeden dzielnik na jeden strumień, wołany z jednej kolejki.
public struct NDJSONLineSplitter: Sendable {
  public static let defaultMaxLine = 64 * 1024
  public static let defaultMaxTotal = 8 * 1024 * 1024

  public let maxLine: Int
  public let maxTotal: Int
  /// Ile bajtów przyjęto łącznie.
  public private(set) var total = 0
  /// Ile wierszy pominięto jako za długie.
  public private(set) var overlong = 0
  /// Strumień przekroczył `maxTotal`; dalsze bajty są odrzucane.
  public private(set) var overflow = false

  private var pending = Data()
  private var skipping = false

  public init(maxLine: Int = NDJSONLineSplitter.defaultMaxLine, maxTotal: Int = NDJSONLineSplitter.defaultMaxTotal) {
    self.maxLine = max(1, maxLine)
    self.maxTotal = max(1, maxTotal)
  }

  /// Dokłada bajty i zwraca pełne wiersze (bez LF; puste wiersze pomijane).
  public mutating func feed(_ data: Data) -> [Data] {
    guard !overflow, !data.isEmpty else { return [] }
    var chunk = data
    if total + chunk.count > maxTotal {
      chunk = chunk.prefix(maxTotal - total)
      overflow = true
    }
    total += chunk.count
    var lines: [Data] = []
    var start = chunk.startIndex
    while let nl = chunk[start...].firstIndex(of: 0x0A) {
      let piece = chunk[start..<nl]
      if skipping {
        skipping = false
      } else if pending.count + piece.count > maxLine {
        overlong += 1
      } else {
        pending.append(piece)
        if !pending.isEmpty { lines.append(pending) }
      }
      pending = Data()
      start = chunk.index(after: nl)
    }
    let rest = chunk[start...]
    if !skipping {
      if pending.count + rest.count > maxLine {
        overlong += 1
        pending = Data()
        skipping = true
      } else {
        pending.append(rest)
      }
    }
    return lines
  }

  /// Koniec strumienia: ostatni wiersz bez LF (gdy jest).
  public mutating func finish() -> [Data] {
    defer { pending = Data(); skipping = false }
    guard !skipping, !pending.isEmpty, !overflow else { return [] }
    return [pending]
  }

  /// Bajty niepełnego wiersza czekające na LF (czytnik pliku zdarzeń przesuwa się tylko o pełne wiersze).
  public var pendingCount: Int { pending.count }
}

// MARK: - całe wywołanie

/// Wynik jednego wywołania silnika złożony ze zdarzeń; reguła kontraktu: kod procesu = `end.exit` (§2.4).
public struct SetupTranscript: Equatable, Sendable {
  public var events: [SetupEvent] = []
  /// Wiersze, które nie są zdarzeniami kontraktu (numer wiersza od 1 i klasa błędu).
  public var errors: [SetupTranscriptLineError] = []
  public var overlongLines = 0
  public var overflow = false
  /// Ostatnie do 4 KiB stderr silnika (nie jest kontraktem; okno pokazuje je tylko przy kodzie 2, np. komunikat
  /// bezpiecznika albo złych argumentów). Silnik redaguje sekrety przed wypisaniem.
  public var stderrTail = ""

  public init() {}

  public struct SetupTranscriptLineError: Equatable, Sendable {
    public var line: Int
    public var error: SetupDecodeError
  }

  /// Całe wyjście naraz (testy, plik zdarzeń po zakończeniu).
  public init(output: Data, maxLine: Int = NDJSONLineSplitter.defaultMaxLine,
              maxTotal: Int = NDJSONLineSplitter.defaultMaxTotal) {
    var s = NDJSONLineSplitter(maxLine: maxLine, maxTotal: maxTotal)
    var n = 0
    for line in s.feed(output) + s.finish() {
      n += 1
      append(line: line, number: n)
    }
    overlongLines = s.overlong
    overflow = s.overflow
  }

  public init(output: String) { self.init(output: Data(output.utf8)) }

  public mutating func append(line: Data, number: Int) {
    switch SetupEventDecoder.decode(line: line) {
    case let .success(e): events.append(e)
    case let .failure(err): errors.append(SetupTranscriptLineError(line: number, error: err))
    }
  }

  /// Ostatni wiersz `end` (nil = strumień urwany).
  public var end: SetupEndEvent? {
    for e in events.reversed() { if case let .end(x) = e { return x } }
    return nil
  }

  public var start: SetupStartEvent? {
    for e in events { if case let .start(x) = e { return x } }
    return nil
  }

  /// Rozmowy z `scan whatsapp --list` w kolejności silnika.
  public var chats: [SetupChatEvent] { events.compactMap { if case let .chat(c) = $0 { return c } else { return nil } } }

  /// Strumień bez żadnego zdarzenia (bezpiecznik piaskownicy kończy silnik kodem 2 przed pierwszym wierszem).
  public var isEmpty: Bool { events.isEmpty && errors.isEmpty }

  /// Wiersze kroków w kolejności wystąpienia.
  public var steps: [SetupStepRow] { events.compactMap { if case let .step(r) = $0 { return r } else { return nil } } }

  /// Sprawdzenie reguły „kod procesu = `end.exit`” i obecności `start` oraz `end`.
  public func verify(processExit: Int32) -> Result<SetupEndEvent, SetupContractError> {
    if overflow { return .failure(.tooBig) }
    guard start != nil else { return .failure(.missingStart) }
    guard let e = end else { return .failure(.missingEnd) }
    guard e.exit == processExit else { return .failure(.exitMismatch(json: e.exit, process: processExit)) }
    return .success(e)
  }
}

/// Rozjazd z kontraktem NDJSON v1 (dla okna: „Update modularOS” zamiast udawania wyniku).
public enum SetupContractError: Error, Equatable, Sendable {
  case missingStart
  case missingEnd
  case exitMismatch(json: Int32, process: Int32)
  case tooBig
}
