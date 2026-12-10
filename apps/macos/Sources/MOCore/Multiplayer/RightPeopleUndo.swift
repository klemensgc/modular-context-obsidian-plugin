// „Remove” z „Undo” (MULTIPLAYER-OD-NOWA §2.8, §6 interpretacja 9): klik „Remove” nie otwiera okna; osoba znika
// z kolumny od razu, a przez `windowMs` stoi „Sam removed · Undo”. Usunięcie (`peers/remove`, usługa sama wysyła
// podpisane pożegnanie) wychodzi dopiero po tym czasie. Czysta logika i sterownik bez AppKit; zapis w `FlagStorage`
// (UserDefaults `multiplayer.pendingRemovals`), więc usunięcie przeżywa zamknięcie aplikacji w oknie „Undo”.
//
// Zasady, których pilnuje (testy w `Etap3RozmowaTests`):
//   · „Undo” w oknie kasuje zapis i do usługi nic nie wychodzi;
//   · po czasie wychodzi dokładnie jedno `peers/remove`; zapis znika dopiero po 200, błąd zostawia go i ponawia co
//     `retryMs` z linią „Couldn’t remove Sam yet · retrying”;
//   · zapis przeżywa restart; następny start wykonuje go przy pierwszym takcie tylko wtedy, gdy para nadal ma ten sam
//     klucz (`keyId`); inny klucz albo brak pary = zapis przepada (to już nie ta para);
//   · zamknięcie aplikacji w oknie wysyła usunięcie od razu (`flush`), bez czekania na wynik: gest człowieka już padł.
import Foundation

/// Jedno usunięcie czekające na koniec okna „Undo”.
public struct MPPendingRemoval: Codable, Equatable, Sendable {
  public var peerId: String
  public var keyId: String?
  public var name: String
  /// Chwila, od której usunięcie wychodzi (ms).
  public var dueAt: Double
  /// Ostatnia nieudana próba (ms); nil = jeszcze żadnej.
  public var failedAt: Double?

  public init(peerId: String, keyId: String?, name: String, dueAt: Double, failedAt: Double? = nil) {
    self.peerId = peerId; self.keyId = keyId; self.name = name; self.dueAt = dueAt; self.failedAt = failedAt
  }
}

/// Linia w stopce kolumny: „Sam removed · Undo” z paskiem czasu albo „Couldn’t remove Sam yet · retrying”.
public struct MPRemoveBanner: Equatable, Sendable {
  public var peerId: String
  public var text: String
  /// Pozostała część okna 0…1 (nil = linia bez „Undo”, ponawianie).
  public var left: Double?
  public static let undo = "Undo"
}

public struct MPRemoveUndo: Equatable, Sendable {
  public static let windowMs: Double = 6_000
  public static let retryMs: Double = 10_000
  public static let key = "multiplayer.pendingRemovals"

  public private(set) var pending: [MPPendingRemoval] = []

  public init(pending: [MPPendingRemoval] = []) { self.pending = pending }

  /// Klik „Remove”: zapis z końcem okna. Ta sama para drugi raz = nowy koniec okna.
  public mutating func remove(peerId: String, keyId: String?, name: String, now: Double) {
    pending.removeAll { $0.peerId == peerId }
    pending.append(MPPendingRemoval(peerId: peerId, keyId: keyId, name: name, dueAt: now + Self.windowMs))
  }

  /// „Undo”: tylko w oknie (po nim usunięcie już wyszło albo wychodzi). true = zapis skasowany.
  @discardableResult
  public mutating func undo(_ peerId: String, now: Double) -> Bool {
    guard let r = pending.first(where: { $0.peerId == peerId }), now < r.dueAt, r.failedAt == nil else { return false }
    pending.removeAll { $0.peerId == peerId }
    return true
  }

  /// Usunięcia do wysłania teraz: po końcu okna (i po `retryMs` od nieudanej próby), tylko dla pary, która nadal ma ten
  /// sam klucz. `peers` nil = pary jeszcze nieodczytane (nic nie wychodzi); zapis pary, której już nie ma albo ma inny
  /// klucz, przepada.
  public mutating func due(now: Double, peers: [MultiplayerPeer]?) -> [MPPendingRemoval] {
    guard let peers else { return [] }
    pending.removeAll { r in
      guard let p = peers.first(where: { $0.peerId == r.peerId }) else { return true }
      return r.keyId != nil && p.keyId != nil && p.keyId != r.keyId
    }
    return pending.filter { r in now >= r.dueAt && (r.failedAt.map { now - $0 >= Self.retryMs } ?? true) }
  }

  /// Wynik `peers/remove`: 200 (albo 404 — pary już nie ma) kasuje zapis, inny wynik zostawia go do ponowienia.
  public mutating func done(_ peerId: String, ok: Bool, now: Double) {
    if ok { pending.removeAll { $0.peerId == peerId }; return }
    if let i = pending.firstIndex(where: { $0.peerId == peerId }) { pending[i].failedAt = now }
  }

  /// Osoby, które kolumna już pomija.
  public var ids: Set<String> { Set(pending.map(\.peerId)) }

  /// Linia w stopce kolumny (najnowsze usunięcie w oknie, inaczej ponawiane).
  public func banner(now: Double) -> MPRemoveBanner? {
    if let r = pending.filter({ now < $0.dueAt && $0.failedAt == nil }).max(by: { $0.dueAt < $1.dueAt }) {
      let n = r.name.isEmpty ? "Removed" : MultiplayerPane.fit("\(r.name) removed", "Removed", max: 28)
      return MPRemoveBanner(peerId: r.peerId, text: n, left: max(0, min(1, (r.dueAt - now) / Self.windowMs)))
    }
    if let r = pending.first(where: { $0.failedAt != nil }) {
      let n = r.name.isEmpty ? "Couldn’t remove yet · retrying" : MultiplayerPane.fit("Couldn’t remove \(r.name) yet · retrying", "Couldn’t remove yet · retrying", max: 44)
      return MPRemoveBanner(peerId: r.peerId, text: n, left: nil)
    }
    return nil
  }

  // MARK: zapis

  public static func load(_ s: FlagStorage) -> MPRemoveUndo {
    guard let d = s.object(forKey: key) as? Data, let list = try? JSONDecoder().decode([MPPendingRemoval].self, from: d) else {
      return MPRemoveUndo()
    }
    return MPRemoveUndo(pending: list.filter { $0.peerId.hasPrefix("peer_") && $0.peerId.count <= 64 })
  }

  public func save(_ s: FlagStorage) {
    if pending.isEmpty { s.removeObject(forKey: Self.key); return }
    if let d = try? JSONEncoder().encode(pending) { s.set(d, forKey: Self.key) }
  }
}

/// Sterownik „Undo” na kliencie usługi: takt co sekundę (z taktu pasa), wysyłka po czasie, zapis po każdej zmianie.
/// Wątek główny.
public final class MPRemoveUndoDriver {
  public private(set) var model: MPRemoveUndo
  private let client: MultiplayerClient
  private let storage: FlagStorage
  private let clock: () -> Double
  private var inFlight: Set<String> = []
  /// Usunięte (200 albo 404) → chwila wyniku. Ostatni odczyt par może być sprzed usunięcia (albo odczyt w drodze wróci
  /// z parą), więc kolumna pomija je dalej, aż odczyt par pokaże je bez tej pary (najwyżej `goneMaxMs`). Bez tego
  /// usunięta osoba wracała do kolumny z polem do wysyłki do pary, która już dostała pożegnanie.
  public private(set) var gone: [String: Double] = [:]
  public static let goneMaxMs: Double = 60_000
  /// Wołane po każdej zmianie (kolumna, stopka, strona ustawień).
  public var changed: () -> Void = {}
  /// Wołane po udanym usunięciu: pary czytają się od razu (`RightPeopleDriver.rereadPeers`).
  public var removed: (String) -> Void = { _ in }

  /// Osoby, które kolumna pomija: w oknie „Undo”, ponawiane i już usunięte, póki odczyt par ich jeszcze pokazuje.
  public var hidden: Set<String> { model.ids.union(gone.keys) }

  public init(client: MultiplayerClient, storage: FlagStorage, clock: @escaping () -> Double) {
    self.client = client
    self.storage = storage
    self.clock = clock
    self.model = MPRemoveUndo.load(storage)
  }

  /// Klik „Remove” (People pod wcięciem albo Ustawienia): nic nie wychodzi przed końcem okna.
  public func remove(_ p: MultiplayerPeer, name: String) {
    model.remove(peerId: p.peerId, keyId: p.keyId, name: name, now: clock())
    model.save(storage)
    changed()
  }

  /// „Undo”.
  public func undo(_ peerId: String) {
    guard model.undo(peerId, now: clock()) else { return }
    model.save(storage)
    changed()
  }

  /// Takt: wysyła usunięcia po czasie (para nadal z tym samym kluczem). `peers` = ostatni odczyt par.
  public func tick(peers: [MultiplayerPeer]?) {
    let before = model, goneBefore = gone
    let now = clock()
    let due = model.due(now: now, peers: peers).filter { !inFlight.contains($0.peerId) }
    if let peers {
      gone = gone.filter { id, at in
        guard now - at < Self.goneMaxMs, let p = peers.first(where: { $0.peerId == id }) else { return false }
        return p.state == "active" || p.state == "paused" || p.state == "invited-out"
      }
    }
    if model != before { model.save(storage) }
    if model != before || gone != goneBefore { changed() }
    for r in due { send(r.peerId) }
  }

  /// Zamknięcie aplikacji: każde czekające usunięcie wychodzi od razu, bez czekania na wynik (zapis zostaje; następny
  /// start sprawdzi klucz i dokończy).
  public func flush() {
    for r in model.pending where !inFlight.contains(r.peerId) { send(r.peerId) }
  }

  private func send(_ peerId: String) {
    inFlight.insert(peerId)
    client.remove(peerId: peerId) { [weak self] r in
      guard let self else { return }
      self.inFlight.remove(peerId)
      let ok: Bool
      switch r {
      case .ok: ok = true
      case .refused(status: 404, _): ok = true
      default: ok = false
      }
      self.model.done(peerId, ok: ok, now: self.clock())
      self.model.save(self.storage)
      if ok { self.gone[peerId] = self.clock() }
      self.changed()
      if ok { self.removed(peerId) }
    }
  }
}
