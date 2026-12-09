// Pytanie aplikacji przy wcięciu: kolejka kart, odliczanie, uzbrojenie przycisku i twarz karty (`AppAskFace`, wszystkie
// teksty, które karta rysuje). Czysta logika z zegarem wołającego (ms); rysuje `Widget/OpenLineView.swift`, a kartę
// wstawia `Widget/WidgetController.swift` (implementacja `AppAskPresenting`).
//
// Zasady karty:
// - jedna karta na ekranie, najwyżej `AppAskLimits.queued` czekających i `perSession` na sesję; ponad to `busy` od razu;
// - karta czeka najwyżej `AgentCopy.askSeconds` od przyjęcia prośby (także w kolejce, bo usługa czeka na ramkę
//   ograniczony czas); po terminie `timeout`. Brak kliknięcia nigdy nie jest zgodą;
// - przycisk zgody jest czynny dopiero `AgentCopy.buttonDelayMs` po pokazaniu karty i po każdej zmianie jej treści
//   (inna nazwa wiersza, inna karta); kliknięcie wcześniej nic nie robi. „Not now” jest czynne od razu (odmowa nie
//   szkodzi);
// - po „Not now” sesja dostaje `coolingDown` przez `AppAskLimits.coolDownSeconds` (nikt wtedy nie kliknął);
// - widget wyłączony albo niedozwolony: `noNotch` od razu. Ekran bez wcięcia ma pas zastępczy, więc karta tam stoi;
// - treść karty pochodzi wyłącznie z aplikacji: zdanie o wołającym z `AgentCopy` (po `caller`), `card` i `button`
//   z listy operacji (karta spoza listy nie staje), nazwa folderu po oczyszczeniu w osobnym szarym wierszu ze stałą
//   etykietą `AgentCopy.folderLabel`, ciche zdanie o czekających agentach (sama liczba, bez nazw). Ani
//   `sid8`, ani surowy folder nie trafiają na kartę;
// - karta aplikacji (`AppAsk.offer`, propozycja po okresie używania): teksty wyłącznie z `AgentCopy`, opcjonalny drugi
//   przycisk (`.second`) z tą samą przerwą co pierwszy; odpowiedź z wybranym przyciskiem (`AppAskResolved.choice`).
//   Prośba agenta, która przyjdzie przy stojącej karcie aplikacji, zdejmuje ją bez kliknięcia (`withdraw`, `busy`);
// - karta przed oknem wyboru folderu (`AppAsk.folderPick`): teksty wyłącznie z `AgentCopy`, bez treści i folderu.
import CoreGraphics
import Foundation

/// Co kliknięto na karcie.
public enum AppAskChoice: Equatable, Sendable {
  case button
  /// Drugi przycisk karty aplikacji (np. „Set up with Claude”).
  case second
  case notNow
}

/// Prośba w kolejce.
public struct AppAskEntry: Equatable, Sendable {
  public var ask: AppAsk
  /// Chwila przyjęcia prośby i termin (`offeredMs + askSeconds`).
  public var offeredMs: Int
  public var deadlineMs: Int
  /// Od kiedy przycisk jest czynny (nil = karta jeszcze nie stoi na ekranie).
  public var armedFromMs: Int?
}

/// Rozstrzygnięta prośba: id i odpowiedź dla wołającego.
public struct AppAskResolved: Equatable, Sendable {
  public var id: String
  public var answer: AppAskAnswer
  /// Kliknięty element (dokłada `AppAskDesk.tap`; nil = bez kliknięcia: termin, kolejka, widget zgasł).
  public var choice: AppAskChoice?
  public init(id: String, answer: AppAskAnswer, choice: AppAskChoice? = nil) {
    self.id = id
    self.answer = answer
    self.choice = choice
  }
}

/// Kolejka kart (wartość; zegar podaje wołający).
public struct AppAskQueue: Equatable, Sendable {
  /// Karta na ekranie.
  public private(set) var current: AppAskEntry?
  /// Czekające (najstarsza pierwsza).
  public private(set) var waiting: [AppAskEntry] = []
  /// Sesja (`sid8`) → do kiedy odmowa po „Not now”.
  public private(set) var coolDown: [String: Int] = [:]
  /// Klucz treści karty na ekranie (zmiana uzbraja przycisk od nowa).
  public private(set) var contentKey: String?

  public init() {}

  public static var armMs: Int { AgentCopy.buttonDelayMs }
  public static var lifeMs: Int { AgentCopy.askSeconds * 1000 }
  public static var coolDownMs: Int { AppAskLimits.coolDownSeconds * 1000 }

  public enum Offer: Equatable, Sendable {
    /// Karta stoi na ekranie.
    case shown
    /// Karta czeka w kolejce.
    case queued
    /// Odpowiedź od razu (karta nie stanie).
    case answered(AppAskAnswer)
  }

  public var isEmpty: Bool { current == nil && waiting.isEmpty }
  public var all: [AppAskEntry] { (current.map { [$0] } ?? []) + waiting }

  /// Przyjęcie prośby. `canShow` = widget włączony, dozwolony i ma ekran (wcięcie albo pas zastępczy).
  public mutating func offer(_ a: AppAsk, nowMs: Int, canShow: Bool) -> Offer {
    guard canShow else { return .answered(.noNotch) }
    if let until = coolDown[a.sid8] {
      if nowMs < until { return .answered(.coolingDown) }
      coolDown[a.sid8] = nil
    }
    guard AppAskFace.fromList(a) else { return .answered(.busy) }
    let open = all
    if open.contains(where: { $0.ask.id == a.id || $0.ask.sid8 == a.sid8 }) { return .answered(.busy) }
    if current != nil, waiting.count >= AppAskLimits.queued { return .answered(.busy) }
    let life = a.seconds.map { max(0, min($0 * 1000, Self.lifeMs)) } ?? Self.lifeMs
    let e = AppAskEntry(ask: a, offeredMs: nowMs, deadlineMs: nowMs + life, armedFromMs: nil)
    if current == nil {
      current = e
      show(nowMs: nowMs)
      return .shown
    }
    waiting.append(e)
    return .queued
  }

  /// Przycisk karty na ekranie czynny (minęła przerwa od pokazania albo od zmiany treści).
  public func armed(nowMs: Int) -> Bool {
    guard let f = current?.armedFromMs else { return false }
    return nowMs >= f
  }

  /// Milisekundy do terminu karty na ekranie.
  public func remainingMs(nowMs: Int) -> Int { max(0, (current?.deadlineMs ?? nowMs) - nowMs) }

  /// Kliknięcie na karcie `id`. Przycisk przed uzbrojeniem, kliknięcie po terminie albo na innej karcie: nic (pusta
  /// lista). „Not now” działa od pokazania karty.
  public mutating func tap(_ id: String, _ c: AppAskChoice, nowMs: Int) -> [AppAskResolved] {
    guard let cur = current, cur.ask.id == id, nowMs < cur.deadlineMs else { return [] }
    if c == .second, cur.ask.second == nil { return [] }
    if c != .notNow, !armed(nowMs: nowMs) { return [] }
    let answer: AppAskAnswer = c == .notNow ? .notNow : .clicked
    if c == .notNow { coolDown[cur.ask.sid8] = nowMs + Self.coolDownMs }
    current = nil
    var out = [AppAskResolved(id: id, answer: answer)]
    if answer == .notNow {
      // Ta sama sesja nie ma drugiej prośby w kolejce (`perSession`), ale gdyby miała: odmowa bez kliknięcia.
      let same = waiting.filter { $0.ask.sid8 == cur.ask.sid8 }
      waiting.removeAll { $0.ask.sid8 == cur.ask.sid8 }
      out += same.map { AppAskResolved(id: $0.ask.id, answer: .coolingDown) }
    }
    out += advance(nowMs: nowMs)
    return out
  }

  /// Termin: karta na ekranie i czekające po czasie dostają `timeout`.
  public mutating func tick(nowMs: Int) -> [AppAskResolved] {
    var out: [AppAskResolved] = []
    let late = waiting.filter { nowMs >= $0.deadlineMs }
    waiting.removeAll { nowMs >= $0.deadlineMs }
    out += late.map { AppAskResolved(id: $0.ask.id, answer: .timeout) }
    if let cur = current, nowMs >= cur.deadlineMs {
      current = nil
      out.append(AppAskResolved(id: cur.ask.id, answer: .timeout))
      out += advance(nowMs: nowMs)
    }
    return out
  }

  /// Karta `id` schodzi bez kliknięcia (`busy`: ustępuje miejsca czemuś pilniejszemu); następna z kolejki staje.
  public mutating func withdraw(_ id: String, nowMs: Int) -> [AppAskResolved] {
    if waiting.contains(where: { $0.ask.id == id }) {
      waiting.removeAll { $0.ask.id == id }
      return [AppAskResolved(id: id, answer: .busy)]
    }
    guard current?.ask.id == id else { return [] }
    current = nil
    return [AppAskResolved(id: id, answer: .busy)] + advance(nowMs: nowMs)
  }

  /// Widget gaśnie: każda prośba dostaje `answer` (karta nie ma już gdzie stać).
  public mutating func drop(_ answer: AppAskAnswer) -> [AppAskResolved] {
    let out = all.map { AppAskResolved(id: $0.ask.id, answer: answer) }
    current = nil
    waiting = []
    contentKey = nil
    return out
  }

  /// Treść karty na ekranie (np. nazwa wiersza, w którym stoi). Inna niż dotąd = przerwa przed przyciskiem od nowa.
  public mutating func observe(contentKey key: String?, nowMs: Int) {
    guard key != contentKey else { return }
    contentKey = key
    if current != nil { current?.armedFromMs = nowMs + Self.armMs }
  }

  private mutating func show(nowMs: Int) {
    current?.armedFromMs = nowMs + Self.armMs
    contentKey = nil
  }

  /// Następna karta z kolejki (już po terminie: `timeout`).
  private mutating func advance(nowMs: Int) -> [AppAskResolved] {
    var out: [AppAskResolved] = []
    while current == nil, !waiting.isEmpty {
      let next = waiting.removeFirst()
      if nowMs >= next.deadlineMs {
        out.append(AppAskResolved(id: next.ask.id, answer: .timeout))
        continue
      }
      current = next
      show(nowMs: nowMs)
    }
    if current == nil { contentKey = nil }
    return out
  }
}

/// Gdzie karta może stanąć: widget włączony i dozwolony (`WidgetSettingsApplier`: włączony w ustawieniach, onboarding
/// zakończony) oraz jakiś ekran. Ekran bez wcięcia (`virtualBand`) ma pas zastępczy u góry, więc karta tam stoi.
public enum AppAskPlace {
  public static func canShow(widgetRunning: Bool, screen: Screen) -> Bool {
    guard widgetRunning else { return false }
    return screen != .none
  }

  public enum Screen: Equatable, Sendable {
    case notch
    case virtualBand
    case none
  }
}

/// Wszystko, co karta rysuje. Każdy tekst pochodzi z aplikacji; od wołającego tylko oczyszczona nazwa folderu.
public struct AppAskFace: Equatable, Sendable {
  public static let stateWord = "modularOS asks"
  /// Nazwa linii, gdy wołający nie ma wiersza na liście.
  public static let standaloneName = "modularOS"

  public var id: String
  public var name: String
  public var hue: WidgetHue
  /// Wiersz agenta, w którym stoi karta (nil = samodzielna).
  public var agentId: String?
  public var sentence: String
  public var card: String
  public var button: String
  /// Drugi przycisk (tylko karta aplikacji; nil = jeden przycisk).
  public var second: String? = nil
  public var notNow: String
  /// Nazwa folderu po oczyszczeniu (nil = bez wiersza); na karcie zawsze za etykietą `folderLabel`.
  public var folder: String?
  public var folderLabel: String = AgentCopy.folderLabel
  /// `expires 1:52`.
  public var expires: String
  /// Ostatnie `AppAskLimits.amberSeconds`: bursztyn; wcześniej szaro.
  public var expiresAmber: Bool
  /// Przycisk zgody czynny (minęła przerwa). „Not now” jest czynne zawsze.
  public var armed: Bool
  /// Ciche zdanie o prośbach agentów zasłoniętych kartą (`AgentCopy.agentsWaiting`; nil = nikt nie czeka).
  public var waiting: String? = nil
  /// Wiersze treści `card` zmierzone krojem (nil = szacunek).
  public var cardLines: Int?
  public var sentenceLines: Int?

  /// Wiersz folderu tak, jak go czyta człowiek: etykieta i nazwa.
  public var folderRow: String? { folder.map { "\(folderLabel) \($0)" } }

  /// Teksty karty w kolejności rysowania.
  public var texts: [String] {
    [name, Self.stateWord, sentence, card] + (folderRow.map { [$0] } ?? []) + (waiting.map { [$0] } ?? [])
      + [notNow] + (second.map { [$0] } ?? []) + [button, expires]
  }

  /// Klucz treści dla przerwy przed przyciskiem (bez odliczania i uzbrojenia).
  public var contentKey: String {
    [id, name, agentId ?? "", sentence, card, button, second ?? "", folder ?? ""].joined(separator: "\u{1F}")
  }

  /// Karta i przycisk muszą być dosłownie z listy operacji (jedna operacja `exposes` na kartę). Karta aplikacji: każdy
  /// tekst dokładnie taki, jak składa go `AgentCopy` z jej danych.
  public static func fromList(_ a: AppAsk) -> Bool {
    if let o = a.offer { return a == AppAsk(offer: o) }
    if a.folderPick {
      return a == AppAsk(addFolderId: a.id, from: AppOpsCaller(sid8: a.sid8, agent: a.caller, folder: ""))
    }
    // Dalsza karta `multiplayer.join`: teksty dokładnie takie, jak składa je aplikacja z linku i ze swoich zdań.
    if let j = a.join {
      let from = AppOpsCaller(sid8: a.sid8, agent: a.caller, folder: "")
      switch j {
      case let .connect(name, host, turnsOn):
        return a == AppAsk(joinConnectId: a.id, from: from, name: name, host: host, turnsOn: turnsOn, seconds: a.seconds)
      case let .retry(reason):
        return MultiplayerInviteModel.Copy.terminalRetryReasons.contains(reason)
          && a == AppAsk(joinRetryId: a.id, from: from, reason: reason, seconds: a.seconds)
      }
    }
    guard a.second == nil, !a.card.isEmpty, !a.button.isEmpty else { return false }
    return AgentOpKey.allCases.contains { k in
      let s = AgentOperations.spec(k)
      return s.card == a.card && s.button == a.button
    }
  }

  /// Znaki dozwolone w nazwie folderu.
  static let folderChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 ._-")

  /// Nazwa folderu na karcie: tylko A-Z a-z 0-9 spacja . _ -, najwyżej `AgentCopy.folderMax` znaków; pusta = nil.
  public static func folder(_ raw: String) -> String? {
    let kept = String(String.UnicodeScalarView(raw.unicodeScalars.filter { folderChars.contains($0) }))
    let cut = String(kept.trimmingCharacters(in: .whitespaces).prefix(AgentCopy.folderMax))
      .trimmingCharacters(in: .whitespaces)
    return cut.isEmpty ? nil : cut
  }

  /// Twarz karty `e` na ekranie. `row` = nazwa i kolor wiersza agenta wołającego (nil = samodzielna „modularOS”).
  public static func make(_ e: AppAskEntry, row: (agentId: String, name: String, hue: WidgetHue)?, nowMs: Int,
                          armed: Bool) -> AppAskFace {
    let left = max(0, e.deadlineMs - nowMs)
    return AppAskFace(id: e.ask.id, name: row?.name ?? standaloneName, hue: row?.hue ?? .amber, agentId: row?.agentId,
                      sentence: e.ask.offer != nil || e.ask.folderPick || e.ask.join != nil ? e.ask.sentence : AgentCopy.caller(e.ask.caller),
                      card: e.ask.card,
                      button: e.ask.button, second: e.ask.offer?.second, notNow: AgentCopy.notNow,
                      folder: folder(e.ask.folder),
                      expires: "expires \(MultiplayerQuestionPane.clock(Double(left)))",
                      expiresAmber: (Double(left) / 1000).rounded(.up) <= Double(AppAskLimits.amberSeconds),
                      armed: armed)
  }

  /// Ile agentów czeka na człowieka kartą Allow albo pytaniem (karta je zasłania). Wiersz, w którym stoi karta, się
  /// nie liczy.
  public static func waitingAgents(_ agents: [WidgetAgent], except agentId: String?) -> Int {
    agents.filter { a in
      guard a.id != agentId else { return false }
      let s = WidgetList.state(a)
      return s == .permission || s == .question
    }.count
  }

  /// Wiersz agenta wołającego: sesja zaczyna się od `sid8` (pusty `sid8` = brak wiersza).
  public static func row(sid8: String, agents: [WidgetAgent]) -> WidgetAgent? {
    guard sid8.count >= 4 else { return nil }
    return agents.first { a in (a.sessionId ?? "").hasPrefix(sid8) }
  }
}

/// Szara linia śladu: jedno zdanie aplikacji (`AppAskTrailLine.text`), w jednym wierszu, bez znaków sterujących.
public enum AppAskTrail {
  public static let maxChars = 120

  /// Linia dla zmiany `line` (wartość przechodzi przez `clean` razem z resztą zdania).
  public static func text(_ line: AppAskTrailLine) -> String? { clean(line.text) }

  static func clean(_ text: String) -> String? {
    let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { u -> Unicode.Scalar in
      CharacterSet.controlCharacters.contains(u) || CharacterSet.newlines.contains(u) ? " " : u
    })).trimmingCharacters(in: .whitespaces)
    guard !flat.isEmpty else { return nil }
    return flat.count <= maxChars ? flat : String(flat.prefix(maxChars - 1)) + "…"
  }
}

/// Wykonawca kart (implementacja `AppAskPresenting` bez widoku): kolejka, odpowiedzi dokładnie raz, termin. Widget
/// podaje zegar, `canShow` i reaguje na `onChange` (przerysowanie, trzymanie skorupy). Wątek główny.
public final class AppAskDesk: AppAskPresenting {
  public var now: () -> Int
  public var canShow: () -> Bool
  /// Kolejka się zmieniła (karta weszła, zeszła, odliczanie).
  public var onChange: () -> Void = {}
  /// Szara linia śladu (tekst już oczyszczony).
  public var onTrail: (String) -> Void = { _ in }
  public private(set) var queue = AppAskQueue()
  private var waiters: [String: (AppAskResolved) -> Void] = [:]

  public init(now: @escaping () -> Int, canShow: @escaping () -> Bool) {
    self.now = now
    self.canShow = canShow
  }

  /// Prośba agenta. Karta aplikacji (`offer`) nigdy jej nie zasłania: schodzi bez kliknięcia, a prośba staje od razu.
  public func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) {
    if ask.offer == nil, let cur = queue.current, cur.ask.offer != nil { withdraw(cur.ask.id) }
    place(ask) { done($0.answer) }
  }

  /// Karta `id` schodzi bez kliknięcia (odpowiedź `busy`, `choice` nil).
  public func withdraw(_ id: String) { finish(queue.withdraw(id, nowMs: now())) }

  /// Karta aplikacji (`AppAsk(offer:)`): staje tylko na pustej kolejce, nigdy w kolejce za inną kartą. `done` dokładnie
  /// raz: kliknięty element w `choice` (nil = bez kliknięcia; `answer` mówi dlaczego, np. `timeout`, `busy`).
  public func offer(_ ask: AppAsk, done: @escaping (AppAskResolved) -> Void) {
    guard ask.offer != nil, queue.isEmpty else { return done(AppAskResolved(id: ask.id, answer: .busy)) }
    place(ask, done: done)
  }

  private func place(_ ask: AppAsk, done: @escaping (AppAskResolved) -> Void) {
    switch queue.offer(ask, nowMs: now(), canShow: canShow()) {
    case let .answered(a):
      done(AppAskResolved(id: ask.id, answer: a))
    case .shown, .queued:
      waiters[ask.id] = done
      onChange()
    }
  }

  public func showTrail(_ line: AppAskTrailLine) {
    guard let t = AppAskTrail.text(line) else { return }
    onTrail(t)
  }

  /// Kliknięcie w kartę. false = nic się nie stało (przed przerwą, inna karta).
  @discardableResult
  public func tap(_ id: String, _ c: AppAskChoice) -> Bool {
    let r = queue.tap(id, c, nowMs: now()).map { x -> AppAskResolved in
      var x = x
      if x.id == id { x.choice = c }
      return x
    }
    finish(r)
    return !r.isEmpty
  }

  /// Zegar: termin kart.
  public func tick() { finish(queue.tick(nowMs: now())) }

  /// Widget zgasł: każda prośba dostaje `answer`.
  public func drop(_ answer: AppAskAnswer = .noNotch) { finish(queue.drop(answer)) }

  /// Treść karty na ekranie (`AppAskFace.contentKey`).
  public func observe(contentKey key: String?) { queue.observe(contentKey: key, nowMs: now()) }

  private func finish(_ r: [AppAskResolved]) {
    guard !r.isEmpty else { return }
    for x in r { waiters.removeValue(forKey: x.id)?(x) }
    onChange()
  }
}
