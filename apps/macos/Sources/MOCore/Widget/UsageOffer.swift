// Propozycja dźwięku i banerów po okresie używania: aplikacja sama pyta kartą „modularOS asks” przy wcięciu, gdy
// człowiek od kilku dni korzysta z aplikacji i dziś kilka razy wrócił do skończonych albo czekających agentów, a dźwięk
// albo banery są wyłączone. Czysta reguła z zegarem i kalendarzem wołającego; licznik żyje lokalnie w `FlagStorage`
// (w aplikacji UserDefaults) i nic z niego nie wychodzi z Maca.
//
// Zasady:
// - data pierwszego uruchomienia zapisana raz (`launched`); u istniejących instalacji przy pierwszym starcie wersji
//   z tym licznikiem;
// - dzienna suma skończonych i czekających z linii powrotu „While away” (`counted`); nowy dzień liczy od zera;
// - karta staje, gdy: minęło `minDays` od pierwszego uruchomienia, dzisiejsza suma ≥ `minCount`, dźwięk ALBO banery
//   są wyłączone, człowiek jest obecny, nic innego nie stoi przy wcięciu (karta, pytanie aplikacji, alarm, linia
//   powrotu), żaden agent nie czeka z kartą Allow, pytaniem albo błędem (także w szufladzie „Others”), dziś karty
//   jeszcze nie było, od „Not now” minęło `notNowDays`, nie trwa cisza po zniknięciach;
// - linia powrotu ma pierwszeństwo: dopóki stoi, decyzja to `wait` (karta dopiero po jej zniknięciu);
// - karta ustępuje: gdy w czasie jej stania agent zaczyna czekać na człowieka albo przychodzi prośba agenta, schodzi
//   bez kliknięcia (`withdrawn`) i wraca przy następnej okazji, bez liczenia jako „Not now” ani zniknięcie;
// - „Turn on” albo oba sygnały włączone ręcznie: propozycja nie wraca nigdy (`done`); „Turn on” zamyka ją dopiero po
//   potwierdzonym zapisie, a zapis nieudany (`failed`) zostawia ją na następny dzień;
// - „Set up with Claude” i „Not now”: `notNowDays` ciszy;
// - zniknięcie bez odpowiedzi po terminie karty: najwcześniej następnego dnia; `timeoutsForQuiet` takich zniknięć
//   z rzędu = `quietDays` ciszy.
import Foundation

/// Zapisany stan propozycji.
public struct UsageOfferState: Equatable, Sendable {
  /// Pierwsze uruchomienie (s od 1970).
  public var firstLaunchAt: Double?
  /// Dzień licznika (`UsageOffer.day`) i suma z linii powrotu tego dnia.
  public var day: String?
  public var count: Int = 0
  /// Ostatnie „Not now” albo „Set up with Claude” (s od 1970).
  public var notNowAt: Double?
  /// Dzień, w którym karta ostatnio stanęła.
  public var offerDay: String?
  /// Zniknięcia bez odpowiedzi z rzędu.
  public var timeouts: Int = 0
  /// Cisza po zniknięciach do tej chwili (s od 1970).
  public var quietUntil: Double?
  /// Propozycja zamknięta na stałe („Turn on” albo oba sygnały włączone).
  public var done = false

  public init() {}
}

/// Co człowiek zrobił z kartą.
public enum UsageOfferAnswer: Equatable, Sendable {
  case turnOn
  case setUp
  case notNow
  /// Karta zniknęła sama po terminie (albo nie miała gdzie stać).
  case timeout
  /// „Turn on” albo „Set up with Claude” kliknięte, ale zapis ustawienia albo pole przewodnika się nie udały.
  case failed
}

/// Stan aplikacji w chwili sprawdzenia.
public struct UsageOfferInputs: Equatable, Sendable {
  public var sound: Bool
  public var banners: Bool
  /// Człowiek jest przy Macu (nie trwa nieobecność).
  public var present: Bool
  /// Przy wcięciu stoi coś innego: karta, pytanie aplikacji, alarm, pole „+”, agent czekający na człowieka.
  public var busy: Bool
  /// Linia powrotu jeszcze stoi albo czeka w kolejce.
  public var returnLineUp: Bool

  public init(sound: Bool, banners: Bool, present: Bool, busy: Bool, returnLineUp: Bool) {
    self.sound = sound
    self.banners = banners
    self.present = present
    self.busy = busy
    self.returnLineUp = returnLineUp
  }
}

public enum UsageOfferDecision: Equatable, Sendable {
  /// Karta teraz, z dzisiejszą sumą.
  case offer(count: Int)
  /// Warunki spełnione, ale coś stoi przy wcięciu: sprawdzić później.
  case wait
  /// Nie dziś.
  case none
}

/// Treść karty: dzisiejsza suma, które sygnały są wyłączone, czy jakiś agent jest przypięty, czy przewodnik jest
/// dostępny. Teksty składa `AgentCopy` (tu tylko dane).
public struct UsageOfferCard: Equatable, Sendable {
  public var count: Int
  public var soundOff: Bool
  public var bannersOff: Bool
  public var pinned: Bool
  /// „Set up with Claude” na karcie (przełącznik sterowania przez agenta i Claude Code na dysku).
  public var guide: Bool

  public init(count: Int, soundOff: Bool, bannersOff: Bool, pinned: Bool, guide: Bool) {
    self.count = count
    self.soundOff = soundOff
    self.bannersOff = bannersOff
    self.pinned = pinned
    self.guide = guide
  }

  public var sentence: String { AgentCopy.usageOfferSentence(count) }
  public var card: String { AgentCopy.usageOfferCard(sound: soundOff, banners: bannersOff, pinned: pinned) }
  public var button: String { AgentCopy.usageOfferTurnOn }
  public var second: String? { guide ? AgentCopy.setUpWithClaude : nil }
}

public enum UsageOffer {
  public static let minDays = 3
  public static let minCount = 3
  public static let notNowDays = 7
  public static let timeoutsForQuiet = 3
  public static let quietDays = 7
  /// Id karty w kolejce pytań aplikacji i jej „sesja” (krótsza niż `sid8`, więc nigdy wiersz agenta).
  public static let askId = "usage-offer"
  public static let askSession = "app"

  static let daySeconds = 86_400.0

  /// Dzień kalendarzowy chwili `t` w kalendarzu wołającego (`RRRR-MM-DD`).
  public static func day(_ t: Double, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t))
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  /// Start aplikacji: data pierwszego uruchomienia, jeśli jeszcze jej nie ma.
  public static func launched(_ s: inout UsageOfferState, now: Double) {
    if s.firstLaunchAt == nil { s.firstLaunchAt = now }
  }

  /// Linia powrotu pokazała `finished` skończonych i `waiting` czekających.
  public static func counted(_ s: inout UsageOfferState, finished: Int, waiting: Int, now: Double, calendar: Calendar) {
    launched(&s, now: now)
    let today = day(now, calendar: calendar)
    if s.day != today {
      s.day = today
      s.count = 0
    }
    s.count += max(0, finished) + max(0, waiting)
  }

  /// Oba sygnały włączone (ręcznie albo przez „Turn on”): propozycja nie wraca.
  public static func settle(_ s: inout UsageOfferState, sound: Bool, banners: Bool) {
    if sound && banners { s.done = true }
  }

  /// Czy pokazać kartę teraz.
  public static func decide(_ s: UsageOfferState, now: Double, calendar: Calendar, _ i: UsageOfferInputs) -> UsageOfferDecision {
    guard !s.done, !(i.sound && i.banners), let first = s.firstLaunchAt else { return .none }
    guard now - first >= Double(minDays) * daySeconds else { return .none }
    let today = day(now, calendar: calendar)
    guard s.day == today, s.count >= minCount else { return .none }
    if let n = s.notNowAt, now - n < Double(notNowDays) * daySeconds { return .none }
    if let q = s.quietUntil, now < q { return .none }
    guard s.offerDay != today else { return .none }
    guard i.present else { return .none }
    if i.returnLineUp || i.busy { return .wait }
    return .offer(count: s.count)
  }

  /// Agent czeka na człowieka kartą Allow, pytaniem albo błędem (każdy wiersz, także z szuflady „Others”): karta
  /// propozycji wtedy nie staje, a stojąca ustępuje.
  public static func agentWaits(_ agents: [WidgetAgent]) -> Bool {
    agents.contains { WidgetList.state($0).waits }
  }

  /// Karta zeszła bez kliknięcia, bo ustąpiła agentowi: dzień jej nie liczy się jako pokazany.
  public static func withdrawn(_ s: inout UsageOfferState, now: Double, calendar: Calendar) {
    if s.offerDay == day(now, calendar: calendar) { s.offerDay = nil }
  }

  /// Karta stanęła.
  public static func shown(_ s: inout UsageOfferState, now: Double, calendar: Calendar) {
    s.offerDay = day(now, calendar: calendar)
  }

  /// Odpowiedź na kartę.
  public static func answered(_ s: inout UsageOfferState, _ a: UsageOfferAnswer, now: Double) {
    switch a {
    case .turnOn:
      s.done = true
      s.timeouts = 0
    case .setUp, .notNow:
      s.notNowAt = now
      s.timeouts = 0
    case .failed:
      s.timeouts = 0
    case .timeout:
      s.timeouts += 1
      if s.timeouts >= timeoutsForQuiet {
        s.quietUntil = now + Double(quietDays) * daySeconds
        s.timeouts = 0
      }
    }
  }
}

/// Zapis stanu propozycji w `FlagStorage` (w aplikacji UserDefaults; wartości wpisane ręcznie złego typu = brak).
public final class UsageOfferStore {
  public enum Key: String, CaseIterable, Sendable {
    case firstLaunchAt = "usageOffer.firstLaunchAt"
    case day = "usageOffer.day"
    case count = "usageOffer.count"
    case notNowAt = "usageOffer.notNowAt"
    case offerDay = "usageOffer.offerDay"
    case timeouts = "usageOffer.timeouts"
    case quietUntil = "usageOffer.quietUntil"
    case done = "usageOffer.done"
  }

  public let storage: FlagStorage

  public init(storage: FlagStorage) { self.storage = storage }

  public func load() -> UsageOfferState {
    var s = UsageOfferState()
    func num(_ k: Key) -> Double? { (storage.object(forKey: k.rawValue) as? NSNumber)?.doubleValue }
    s.firstLaunchAt = num(.firstLaunchAt)
    s.day = storage.object(forKey: Key.day.rawValue) as? String
    s.count = num(.count).map { Int($0) } ?? 0
    s.notNowAt = num(.notNowAt)
    s.offerDay = storage.object(forKey: Key.offerDay.rawValue) as? String
    s.timeouts = num(.timeouts).map { Int($0) } ?? 0
    s.quietUntil = num(.quietUntil)
    s.done = storage.object(forKey: Key.done.rawValue) as? Bool ?? false
    return s
  }

  public func save(_ s: UsageOfferState) {
    func put(_ k: Key, _ v: Any?) {
      if let v { storage.set(v, forKey: k.rawValue) } else { storage.removeObject(forKey: k.rawValue) }
    }
    put(.firstLaunchAt, s.firstLaunchAt)
    put(.day, s.day)
    put(.count, s.count)
    put(.notNowAt, s.notNowAt)
    put(.offerDay, s.offerDay)
    put(.timeouts, s.timeouts)
    put(.quietUntil, s.quietUntil)
    put(.done, s.done)
  }

  /// Zmiana stanu z zapisem.
  public func update(_ f: (inout UsageOfferState) -> Void) {
    var s = load()
    f(&s)
    save(s)
  }
}

/// Magazyn flag w pamięci (przebieg testów: nic do ~/Library/Preferences).
public final class MemoryFlagStorage: FlagStorage {
  private var values: [String: Any] = [:]
  public init() {}
  public func object(forKey k: String) -> Any? { values[k] }
  public func set(_ v: Any?, forKey k: String) { values[k] = v }
  public func removeObject(forKey k: String) { values[k] = nil }
}
