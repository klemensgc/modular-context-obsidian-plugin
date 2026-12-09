// Odczyt stanu Multiplayera dla polecenia `modularos` (`multiplayer.tailscale`, `multiplayer.listening`, liczby par
// `multiplayer.macs.*` i `multiplayer.people.*`): same stany z zamkniętej listy i liczby, bez adresu, loginu, kodu
// i nazwy Maca albo osoby. Sprawdzenie Tailscale (`TailscaleProbe`, `status --json`) trwa
// do 3 s, a odczyt polecenia ma krótszy limit, więc `TailscaleStatusCache` pamięta ostatni wynik: świeży oddaje od razu,
// starszy odświeża w tle i czeka najwyżej `waitMs`, potem oddaje to, co pamięta (albo nic). Jedno sprawdzenie naraz.
import Foundation

public enum MultiplayerRead {
  /// Etykieta klucza `multiplayer.listening`.
  public static let listeningLabel = "Listening"

  /// Stan Tailscale jako wartość `multiplayer.tailscale`; nil = nie wiadomo.
  public static func tailscale(_ s: TailscaleState?) -> String? {
    switch s {
    case .none?: return "not installed"
    case .installed?: return "installed"
    case .needsLogin?: return "needs sign-in"
    case .connected?: return "connected"
    case nil: return nil
    }
  }

  /// Stan nasłuchu jako wartość `multiplayer.listening`: wyłączony dodatek albo Multiplayer na tym Macu = `off` bez
  /// pytania usługi; bramka `listening` = `listening`, `no-address` = `no address`, reszta (start, zajęty port) = `off`.
  /// nil = Multiplayer włączony, a usługa nie odpowiedziała.
  public static func listening(pluginOn: Bool?, onThisMac: Bool?, status: MultiplayerStatus?) -> String? {
    if pluginOn == false || onThisMac == false { return "off" }
    guard let st = status else { return nil }
    guard st.enabled else { return "off" }
    if st.gate == "listening" && st.listening { return "listening" }
    if st.gate == "no-address" { return "no address" }
    return "off"
  }

  /// Etykiety kluczy liczb par (`multiplayer.macs.*`, `multiplayer.people.*`): nazwy części strony Multiplayera.
  public static let macsLabel = "Your other Macs"
  public static let peopleLabel = "People"

  /// Stan pary dla polecenia: zamknięta lista, bez nazwy, loginu, adresu i kodu.
  public enum PairState: String, CaseIterable, Sendable {
    case paired
    case waitingForYou = "waiting-for-you"
    case compareCode = "compare-code"
    case waitingForThem = "waiting-for-them"
    case paused

    /// Stan pary z `GET peers`; nil = stan spoza listy (nie liczony).
    public init?(peerState: String) {
      switch peerState {
      case "active": self = .paired
      case "invited-in": self = .waitingForYou
      case "unconfirmed", "key-changed": self = .compareCode
      case "invited-out": self = .waitingForThem
      case "paused": self = .paused
      default: return nil
      }
    }

    /// Para czeka na decyzję człowieka na tym Macu (prośba o parę, porównanie kodu, nowy klucz).
    public var waitsForPerson: Bool { self == .waitingForYou || self == .compareCode }
  }

  /// Liczby par według listy (własne Maki i osoby, ten sam podział co strona Multiplayera) i stanu. Same liczby.
  public struct Pairs: Equatable, Sendable {
    public var macs: [PairState: Int] = [:]
    public var people: [PairState: Int] = [:]
    public init(macs: [PairState: Int] = [:], people: [PairState: Int] = [:]) {
      self.macs = macs
      self.people = people
    }

    /// Coś czeka na decyzję człowieka (`multiplayer.confirm`).
    public var waitsForPerson: Bool {
      PairState.allCases.filter(\.waitsForPerson).contains { (macs[$0] ?? 0) + (people[$0] ?? 0) > 0 }
    }
    /// Zaproszenie z tego Maca czeka na drugą stronę (`multiplayer.pair`).
    public var waitsForThem: Bool { (macs[.waitingForThem] ?? 0) + (people[.waitingForThem] ?? 0) > 0 }
  }

  /// Bramki nasłuchu, przy których strona Multiplayera nie pokazuje par (brak adresu, zajęty albo brak portu): odczyt
  /// par mówi wtedy, że nic nie czeka (`none`), a liczby są nieznane, żeby krok polecenia nie prowadził na tę stronę.
  public static let gatesWithoutPairs: Set<String> = ["no-address", "port-busy", "no-port"]

  /// Wynik odczytu par dla polecenia: liczby (nil = nieznane), `multiplayer.confirm` i `multiplayer.pair` (nil = nie
  /// wiadomo).
  public struct PairsReading: Equatable, Sendable {
    public var pairs: Pairs?
    public var confirmWaiting: Bool?
    public var pairWaiting: Bool?
    public init(pairs: Pairs? = nil, confirmWaiting: Bool? = nil, pairWaiting: Bool? = nil) {
      self.pairs = pairs
      self.confirmWaiting = confirmWaiting
      self.pairWaiting = pairWaiting
    }
  }

  /// Odczyt par z `GET status` i `GET peers`: przy bramce z `gatesWithoutPairs` nic nie czeka, a liczby są nieznane;
  /// bez par (usługa nie oddała) wszystko nieznane; inaczej liczby i to, czy coś czeka.
  public static func reading(_ peers: [MultiplayerPeer]?, status: MultiplayerStatus?, intents: [String: String]) -> PairsReading {
    if let g = status?.gate, gatesWithoutPairs.contains(g) { return PairsReading(confirmWaiting: false, pairWaiting: false) }
    guard let peers else { return PairsReading() }
    let p = pairs(peers, status: status, intents: intents)
    return PairsReading(pairs: p, confirmWaiting: p.waitsForPerson, pairWaiting: p.waitsForThem)
  }

  /// Pary z `GET peers` policzone jak lista na stronie Multiplayera: podział na Maki i osoby `isPerson` (login albo
  /// zapamiętany zamiar), zaproszenie od osoby przy wyłączonych pytaniach od ludzi pomijane jak na stronie (nie da się
  /// go przyjąć). Z pary bierze wyłącznie stan, login i zamiar do podziału; nic z nich nie trafia do wyniku.
  public static func pairs(_ peers: [MultiplayerPeer], status: MultiplayerStatus?, intents: [String: String]) -> Pairs {
    var out = Pairs()
    for p in peers {
      guard let st = PairState(peerState: p.state) else { continue }
      let person = MultiplayerPane.isPerson(p, intents: intents)
      if person, p.state == "invited-in", status?.acceptRequests == false { continue }
      if person { out.people[st, default: 0] += 1 } else { out.macs[st, default: 0] += 1 }
    }
    return out
  }
}

/// Pamięć ostatniego stanu Tailscale. Wszystkie wywołania i wyniki na wątku głównym (`main`), sprawdzenie w tle (`background`).
public final class TailscaleStatusCache {
  /// Tyle sekund wynik jest świeży (bez nowego sprawdzenia).
  public let freshFor: TimeInterval
  private let probe: () -> TailscaleState?
  private let background: (@escaping () -> Void) -> Void
  private let main: (@escaping () -> Void) -> Void
  private let after: (Int, @escaping () -> Void) -> Void
  private let now: () -> Date

  public private(set) var last: (state: TailscaleState, at: Date)?
  public private(set) var probes = 0
  private var probing = false
  private var waiters: [Int: (TailscaleState?) -> Void] = [:]
  private var nextWaiter = 0

  public init(freshFor: TimeInterval = 20, probe: @escaping () -> TailscaleState?,
              background: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .utility).async(execute: $0) },
              main: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
              after: @escaping (Int, @escaping () -> Void) -> Void = { ms, f in DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: f) },
              now: @escaping () -> Date = Date.init) {
    self.freshFor = freshFor
    self.probe = probe
    self.background = background
    self.main = main
    self.after = after
    self.now = now
  }

  /// Stan do odczytu: świeży od razu; inaczej sprawdzenie w tle i najwyżej `waitMs` czekania, potem ostatni znany.
  public func read(waitMs: Int, done: @escaping (TailscaleState?) -> Void) {
    if let l = last, now().timeIntervalSince(l.at) < freshFor { return done(l.state) }
    let id = nextWaiter
    nextWaiter += 1
    waiters[id] = done
    after(waitMs) { [weak self] in
      guard let self, let w = self.waiters.removeValue(forKey: id) else { return }
      w(self.last?.state)
    }
    refresh()
  }

  /// Sprawdzenie w tle (jedno naraz); wynik zapamiętany i oddany czekającym.
  public func refresh() {
    guard !probing else { return }
    probing = true
    probes += 1
    let probe = self.probe
    background { [weak self] in
      let st = probe()
      self?.main {
        guard let self else { return }
        self.probing = false
        if let st { self.last = (st, self.now()) }
        let ws = self.waiters
        self.waiters = [:]
        for (_, w) in ws.sorted(by: { $0.key < $1.key }) { w(st ?? self.last?.state) }
      }
    }
  }
}
