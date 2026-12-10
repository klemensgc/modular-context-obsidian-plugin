// Znaki Twoich Maków w pasie: skąd się biorą. Czysta logika i sterownik bez AppKit.
//
// Odczyty (bez nowych tras): `GET own` (Maki w kolejności z Ustawień), `own/{peerId}/agents` (kto czeka na zgodę,
// czy jest kontakt) i `GET outbox` (Twoje prompty `own-prompt`: w drodze, odpowiedź, odmowa), co 30 s w spoczynku
// i co 10 s, gdy prawa powierzchnia stoi. Linie w rozmowie po lewej (`OwnDesk`) są świeższe (co 3 s) i znają sesję
// adresata, więc ich stan ma pierwszeństwo przed listą `outbox`.
//
// Zasady, których pilnuje (testy w `MacBandTests`):
//   · każdy prompt `own-prompt` z tego Maca zapala kropkę przy znaku adresata, niezależnie od tego, kto go wysłał;
//   · zielona i czerwona kropka dotyczą tylko odpowiedzi i odmów nieotwartych: znacznik „otwarte” trzyma aplikacja
//     (w pamięci procesu); to, co skończyło się przed pierwszym odczytem, liczy się jako otwarte, więc start aplikacji
//     nie zapala starych kropek;
//   · brak kontaktu (502 `unreachable` albo brak odpowiedzi) gasi kropkę pracy i `?`, nie zieleń i czerwień;
//   · znak dostaje tylko para w stanie `active` (zaproszenie, kod do porównania i pauza są bez znaku);
//   · bez włączonego Multiplayera (`isOn`) albo dodatku Other Macs (`macsOn`) nic nie jest czytane i znaków nie ma;
//   · Mac ukryty przy wcięciu (`NotchVisibility`) zostaje na liście (etykiety, ślad „From <Mac>”), ale jego agenci nie
//     są odpytywani, a wpis ukrycia pary, której nie ma już w `GET own`, znika.
import Foundation

public enum OwnBandEffect: Equatable, Sendable {
  case readOwn
  case readOutbox
  case readAgents(String)
}

public struct OwnBand: Equatable, Sendable {
  /// Odczyty co 30 s w spoczynku, co 10 s przy otwartej prawej powierzchni.
  public static let restMs: Double = 30_000
  public static let openMs: Double = 10_000

  public struct Mac: Equatable, Sendable {
    public var peerId: String
    public var name: String
  }

  public private(set) var macs: [Mac] = []
  /// Kontakt z Makiem z ostatniego odczytu listy agentów (brak wpisu = jeszcze nie czytano: znak zwykły).
  public private(set) var reach: [String: Bool] = [:]
  /// Sesje, które czekają na zgodę, per Mac.
  public private(set) var pending: [String: Set<String>] = [:]
  /// Twoje prompty do Twoich Maków z ostatniego odczytu `outbox`.
  public private(set) var rows: [MultiplayerOutboxRow] = []
  /// Zadania, których odpowiedź albo odmowę już otwarto.
  public private(set) var opened: Set<String> = []
  var baselined = false
  var lastRead: Double = -.infinity

  public init() {}

  /// Takt: para odczytów `own` i `outbox`, gdy minęło 30 s (10 s przy otwartej powierzchni).
  public mutating func tick(now: Double, open: Bool) -> [OwnBandEffect] {
    guard now - lastRead >= (open ? Self.openMs : Self.restMs) else { return [] }
    lastRead = now
    return [.readOwn, .readOutbox]
  }

  /// `GET own`: aktywne Maki w kolejności z Ustawień; potem lista agentów każdego, poza Makami ukrytymi przy wcięciu
  /// (`hidden`). Para w innym stanie (zaproszenie, kod do porównania, pauza, zmieniony klucz) nie ma znaku. Brak
  /// odpowiedzi zostawia poprzednie.
  public mutating func own(_ r: Result<[MultiplayerOwnMac], MultiplayerCallError>,
                           hidden: Set<String> = []) -> [OwnBandEffect] {
    guard case let .success(list) = r else { return [] }
    macs = list.filter { $0.state == "active" }.map { Mac(peerId: $0.peerId, name: OwnText.clean($0.displayName, 40)) }
    let ids = Set(macs.map(\.peerId))
    reach = reach.filter { ids.contains($0.key) }
    pending = pending.filter { ids.contains($0.key) }
    return macs.compactMap { MultiplayerClient.safeId($0.peerId) && !hidden.contains($0.peerId) ? .readAgents($0.peerId) : nil }
  }

  /// `own/{peerId}/agents`: kto czeka na zgodę i czy jest kontakt. Odmowa z odpowiedzią (403 `own-off`) to kontakt.
  public mutating func agents(_ r: Result<[OwnAgent], MultiplayerCallError>, peerId: String) {
    guard macs.contains(where: { $0.peerId == peerId }) else { return }
    switch r {
    case let .success(list):
      reach[peerId] = true
      pending[peerId] = Set(list.filter(\.pending).map(\.sid))
    case let .failure(.refused(status, code)):
      let away = status == 502 || code == "unreachable"
      reach[peerId] = !away
      pending[peerId] = []
    case .failure(.unreachable):
      reach[peerId] = false
      pending[peerId] = []
    case .failure(.badShape):
      break
    }
  }

  /// `GET outbox`: tylko `own-prompt`. Pierwszy udany odczyt oznacza wszystko, co już się skończyło, jako otwarte.
  public mutating func outbox(_ r: Result<[MultiplayerOutboxRow], MultiplayerCallError>) {
    guard case let .success(list) = r else { return }
    rows = list.filter { $0.kind == "own-prompt" }
    let ids = Set(rows.map(\.id))
    if !baselined {
      baselined = true
      opened.formUnion(rows.filter { Self.kind($0).map { $0 != .working } ?? false }.map(\.id))
    }
    // Znacznik żyje tak długo jak zadanie w kolejce usługi.
    opened = opened.filter { ids.contains($0) }
  }

  /// Odpowiedź albo odmowa otwarta (klik w znak albo w linię w rozmowie): zielona i czerwona gasną.
  public mutating func markOpened(_ taskId: String) { opened.insert(taskId) }

  /// Rodzaj promptu ze stanu zadania; nil = nic do pokazania (wycofany, zatrzymany tam).
  public static func kind(_ t: MultiplayerOutboxRow) -> MacPrompt.Kind? {
    if MultiplayerOutboxRow.openStates.contains(t.state) || t.state == "canceling" { return .working }
    switch t.state {
    case "answered": return .answer
    case "declined": return t.side?.reason?.hasPrefix("Stopped by") == true ? nil : .refused
    case "expired", "failed": return .refused
    default: return nil
    }
  }

  /// Fakty jednego Maca: prompty z `outbox` i z linii w rozmowie (linia ma pierwszeństwo, dopóki jej stan jest
  /// świeższy), bez otwartych odpowiedzi i odmów.
  public func facts(peerId: String, desk: OwnDesk?, control: [OwnControlMark] = []) -> MacFacts {
    var tasks: [String: MultiplayerOutboxRow] = [:]
    for r in rows where r.to.peerId == peerId { tasks[r.id] = r }
    var lineOf: [String: OwnLine] = [:]
    var prompts: [MacPrompt] = []
    for l in desk?.lines ?? [] where l.addressee.peerId == peerId {
      guard let t = l.taskId else {
        // Wysyłka bez numeru zadania jeszcze trwa (linia skończona po 15 min albo z wynikiem).
        if !l.final { prompts.append(MacPrompt(taskId: nil, line: l.id, sid: l.addressee.sid, kind: .working,
                                               since: desk?.lineStarted[l.id] ?? 0)) }
        continue
      }
      lineOf[t] = l
      if let lt = l.lastTask {
        // Lista `outbox` z końcem wygrywa z linią, która przestała czytać zadanie wcześniej.
        if let r = tasks[t], Self.kind(r) != .working, Self.kind(lt) == .working { continue }
        tasks[t] = lt
      }
    }
    for (id, t) in tasks {
      guard let k = Self.kind(t) else { continue }
      if k != .working, opened.contains(id) { continue }
      let l = lineOf[id]
      prompts.append(MacPrompt(taskId: id, line: l?.id, sid: l?.addressee.sid, kind: k, since: t.createdAt))
    }
    // Mac docelowy: tamten Mac steruje agentem tutaj (pomarańczowa kropka do końca tury).
    for c in control where c.peerId == peerId {
      prompts.append(MacPrompt(taskId: c.taskId, kind: .working, since: c.since, control: true))
    }
    return MacFacts(prompts: prompts, pendingSids: pending[peerId] ?? [], reachable: reach[peerId] ?? true)
  }

  /// Komórki znaków w kolejności z Ustawień; `openPeer` = Mac, którego powierzchnia stoi po prawej.
  public func cells(desk: OwnDesk?, openPeer: String?, control: [OwnControlMark] = []) -> [MacSignCell] {
    macs.enumerated().map { i, m in
      let f = facts(peerId: m.peerId, desk: desk, control: control)
      let c = control.filter { $0.peerId == m.peerId }.min { $0.since < $1.since }
      return MacSignCell(peerId: m.peerId, label: "\(i + 1)", name: m.name, kind: MachineKind.guess(m.name),
                         mark: MacBandMark.pick(f), reachable: f.reachable, open: m.peerId == openPeer, control: c?.taskId)
    }
  }
}

// MARK: - sterownik

/// Odczyty znaków na prawdziwym kliencie. Bez włączonego Multiplayera albo dodatku Other Macs nic nie czyta i nie ma
/// znaków. Wątek główny.
public final class OwnBandDriver {
  public private(set) var band = OwnBand()
  private let client: MultiplayerClient
  private let multiplayerOn: () -> Bool
  private let macsOn: () -> Bool
  private let clock: () -> Double
  private let visibility: NotchVisibilityStore
  /// Wołane po każdej zmianie (pas).
  public var changed: () -> Void = {}

  /// Dodatek Other Macs w rejestrze aplikacji (sam przełącznik z `UserDefaults`, bez pliku widgetu i pęku kluczy).
  public static let otherMacsPlugin: () -> Bool = { Plugins(storage: UserDefaults.standard).isOn(.otherMacs) }

  /// - Parameter visibility: Maki ukryte przy wcięciu (bez odczytu ich agentów); odczyt `GET own` czyści wpisy par,
  ///   których już nie ma.
  /// - Parameter holding: ponowny odczyt pęku kluczy przy włączonym Multiplayerze (`MultiplayerController.inboxHolds`):
  ///   takt nic nie czyta i niczego nie czyści, a znaki Maków zostają w pasie.
  public init(client: MultiplayerClient, isOn: @escaping () -> Bool, holding: @escaping () -> Bool = { false },
              macsOn: @escaping () -> Bool = OwnBandDriver.otherMacsPlugin, clock: @escaping () -> Double,
              visibility: NotchVisibilityStore = .shared) {
    self.client = client
    self.multiplayerOn = isOn
    self.holding = holding
    self.macsOn = macsOn
    self.clock = clock
    self.visibility = visibility
  }

  /// Dodatek Other Macs włączony (pozycje Maków w podmenu „Visible in the notch” są wtedy aktywne).
  public var macsPlugin: Bool { macsOn() }

  private func isOn() -> Bool { multiplayerOn() && macsOn() }
  private let holding: () -> Bool

  /// Takt (co sekundę wystarczy): odczyt, gdy minął jego czas. Wyłączony Multiplayer albo dodatek czyści znaki.
  public func tick(open: Bool) {
    if holding() { return }
    guard isOn() else {
      if band != OwnBand() { band = OwnBand(); changed() }
      return
    }
    run(band.tick(now: clock(), open: open))
  }

  /// Odpowiedź albo odmowa otwarta.
  public func opened(_ taskId: String) {
    guard !band.opened.contains(taskId) else { return }
    band.markOpened(taskId)
    changed()
  }

  /// Znaki dla pasa; bez Multiplayera albo dodatku żadnych.
  public func cells(desk: OwnDesk?, openPeer: String?, control: [OwnControlMark] = []) -> [MacSignCell] {
    isOn() || (holding() && macsOn()) ? band.cells(desk: desk, openPeer: openPeer, control: control) : []
  }

  private func run(_ fx: [OwnBandEffect]) {
    for e in fx {
      switch e {
      case .readOwn:
        client.ownMacs { [weak self] r in
          guard let self, self.isOn() else { return }
          if case let .success(list) = r { self.visibility.forget(keeping: Set(list.map(\.peerId))) }
          let more = self.band.own(r, hidden: self.visibility.value.hiddenMacs)
          self.changed()
          self.run(more)
        }
      case .readOutbox:
        client.outbox { [weak self] r in
          guard let self, self.isOn() else { return }
          let before = self.band
          self.band.outbox(r)
          if self.band != before { self.changed() }
        }
      case let .readAgents(peerId):
        client.ownAgents(peerId: peerId) { [weak self] r in
          guard let self, self.isOn() else { return }
          let before = self.band
          self.band.agents(r, peerId: peerId)
          if self.band != before { self.changed() }
        }
      }
    }
  }
}
