// Spięcie aplikacji z furtką usługi agentów (WP-REMOTE PLAN §5.2, §5.3, §11) — logika bez AppKit, testowana na
// atrapach (`RemoteControllerTests`). Aplikacja (`moduleONE/Remote/RemoteWiring.swift`) podaje: rurę stdin dziecka
// (`RemoteFrameSink` → `DaemonSupervisor.sendToChild`), klienta HTTP na pętli zwrotnej, sejf w pęku kluczy i zegar.
//
//   · Po KAŻDYM starcie usługi: nowy `supKey`, sprawdzenie `remote` w `/api/capabilities` (z ponowieniem, bo dziecko
//     dopiero wstaje), potem dokładnie `remote.hello`, `remote.state` (także przy wyłączonym dostępie: `enabled:false`;
//     brak rekordu = `state:null`). Usługa bez `remote` = „Needs a newer agents service”, nic nie wysyłamy.
//   · Po każdej zmianie rekordu: `remote.state` z rosnącym `n`.
//   · `tick()` co 3 s: `GET /api/remote/sync` tylko, gdy dostęp włączony albo panel otwarty. Nagłówki `X-MC-Dock: 1`
//     i `X-MO-Sync-Nonce` (nowy losowy). Odpowiedź: MAC i nonce (`RemoteSync.verify`), zła = odrzucona, licznik,
//     log klasy, rekord nietknięty. `ops` → `RemoteVault.applyOps` → `remote.state` z nowym `ack`.
//   · Oczekujące: do panelu; nowe → `onNewPending` (baner i linia menu robi aplikacja). Allow → urządzenie
//     `approvedVia:"mac"` w rekordzie i `remote.state`; Deny → ramka `remote.deny`.
// Czyste hasło przechodzi tylko przez `setPassword` do `RemoteVault`; log tylko klasami. Wątek: jeden (główny w
// aplikacji); adaptery same przenoszą odpowiedzi na ten wątek.
import CryptoKit
import Foundation

public protocol RemoteFrameSink: AnyObject {
  /// Jedna linia NDJSON (z `\n`) do stdin bieżącego dziecka.
  func send(_ line: Data)
  /// To samo z wynikiem zapisu: `false` = linia nie dotarła do stdin dziecka. Może przyjść później i na innym wątku
  /// niż wywołanie (adapter aplikacji przenosi je na wątek główny).
  func send(_ line: Data, completion: @escaping (Bool) -> Void)
}

public extension RemoteFrameSink {
  /// Domyślnie zapis uznany za udany od razu (atrapy i rury bez potwierdzenia).
  func send(_ line: Data, completion: @escaping (Bool) -> Void) {
    send(line)
    completion(true)
  }
}

public protocol RemoteHTTPClient: AnyObject {
  /// `GET http://127.0.0.1:<port><path>`; `status` nil = brak odpowiedzi.
  func get(path: String, headers: [String: String], completion: @escaping (_ status: Int?, _ body: Data) -> Void)
}

/// Co panel i menu wiedzą o zdalnym dostępie.
public struct RemoteSnapshot: Equatable, Sendable {
  public var vault: RemoteVaultState = .none
  public var status: RemoteSyncStatus?
  public var pending: [RemotePending] = []
  public var serviceSupportsRemote: Bool?
  /// Odrzucone odpowiedzi sync (zły MAC, cudzy nonce, zła koperta).
  public var rejectedSyncs = 0
  /// Klasa ostatniego błędu sync (`http-403`, `http-503`, `no-response`, `bad-mac`, `bad-nonce`, …); nil po udanym sync.
  public var syncError: String?
  /// Ile kolejnych prób sync skończyło się błędem (zerowane po udanym).
  public var syncErrorStreak = 0
  public init() {}
}

public enum RemoteActionError: String, Error, Equatable, Sendable {
  case unknownPending = "unknown-pending"
  case badKey = "bad-key"
  case vault
  case notReady = "not-ready"
}

public final class RemoteController {
  public static let pollInterval: TimeInterval = 3
  public static let capsRetries = 20
  public static let capsRetryDelay: TimeInterval = 0.5

  public let vault: RemoteVault
  private let sink: RemoteFrameSink
  private let http: RemoteHTTPClient
  private let now: () -> Int64
  private let schedule: (TimeInterval, @escaping () -> Void) -> Void
  private let log: (String) -> Void

  public private(set) var snapshot = RemoteSnapshot()
  public private(set) var supKey: Data?
  /// Ostatnie `n` wysłanej ramki `remote.state`.
  public private(set) var lastN: Int64 = 0
  /// Panel Ustawień otwarty na tej sekcji (odpytywanie także przy wyłączonym dostępie).
  public var panelOpen = false
  public var onChange: ((RemoteSnapshot) -> Void)?
  /// Nowe oczekujące urządzenie (pierwszy raz widziane).
  public var onNewPending: ((RemotePending) -> Void)?
  /// Zaraz po wysłaniu `remote.hello` nowemu dziecku (Multiplayer dosyła wtedy swoje ramki tą samą rurą).
  public var onHello: (() -> Void)?
  /// Też po `remote.hello`, po `onHello`: ramka `agent.state` (osobne pole, bo `onHello` składają Multiplayer
  /// i telemetria).
  public var onHelloAgent: (() -> Void)?

  private var generation = 0
  private var ready = false
  private var syncInFlight = false
  private var seenPending = Set<String>()

  public init(vault: RemoteVault, sink: RemoteFrameSink, http: RemoteHTTPClient,
              now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
              after: @escaping (TimeInterval, @escaping () -> Void) -> Void = { d, f in
                DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: f) },
              log: @escaping (String) -> Void = { _ in }) {
    self.vault = vault
    self.sink = sink
    self.http = http
    self.now = now
    self.schedule = after
    self.log = log
    // Bez odczytu pęku kluczy przy tworzeniu: rekord czyta dopiero pierwszy `sendState` (po starcie usługi) albo
    // `reload()` (otwarcie panelu). Start aplikacji nie może czekać na monit pęku na wątku głównym.
  }

  /// Ponowny odczyt rekordu bez wysyłania ramki (otwarcie panelu Remote access).
  public func reload() {
    snapshot.vault = vault.load()
    changed()
  }

  // MARK: start usługi

  /// `DaemonSupervisor.onChildStarted` (przeniesione na wątek kontrolera).
  public func childStarted() {
    generation += 1
    let gen = generation
    supKey = RemoteFrames.newSupKey()
    ready = false
    syncInFlight = false
    snapshot.status = nil
    snapshot.pending = []
    checkCaps(gen: gen, left: Self.capsRetries)
  }

  private func checkCaps(gen: Int, left: Int) {
    http.get(path: "/api/capabilities", headers: [:]) { [weak self] status, body in
      guard let self, gen == self.generation else { return }
      guard status == 200, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
        if left > 1 { self.schedule(Self.capsRetryDelay) { [weak self] in self?.checkCaps(gen: gen, left: left - 1) } }
        else { self.log("remote.caps unreachable") }
        return
      }
      let remote = (o["remote"] as? [String: Any])?["available"] as? Bool == true
      self.snapshot.serviceSupportsRemote = remote
      guard remote, let key = self.supKey else {
        self.log("remote.caps missing")
        self.changed()
        return
      }
      self.ready = true
      do {
        self.sink.send(try RemoteFrames.hello(supKey: key))
        self.onHello?()
        self.onHelloAgent?()
      } catch { self.log("remote.frame hello-failed") }
      self.sendState()
      self.changed()
    }
  }

  // MARK: ramki

  /// `remote.state` z bieżącym rekordem (bez `macKeys`); brak rekordu albo nieczytelny = `null`.
  public func sendState() {
    let st = vault.load()
    snapshot.vault = st
    guard ready else { return }
    lastN += 1
    do { sink.send(try RemoteFrames.state(n: lastN, state: st.record?.state)) }
    catch { log("remote.frame state-failed") }
  }

  private func changed() { onChange?(snapshot) }

  private func after(_ r: Result<RemoteRecord, RemoteVaultError>, what: String) -> RemoteActionError? {
    switch r {
    case .success:
      log("remote.action \(what) ok")
      sendState()
      changed()
      return nil
    case let .failure(e):
      log("remote.action \(what) failed=\(e.rawValue)")
      snapshot.vault = vault.load()
      changed()
      return .vault
    }
  }

  // MARK: akcje panelu

  @discardableResult public func setEnabled(_ on: Bool) -> RemoteActionError? {
    if on { return after(vault.enable(), what: "enable") }
    if case .none = vault.load() { return nil }
    return after(vault.disable(), what: "disable")
  }

  @discardableResult public func setPassword(_ pw: String) -> RemoteActionError? {
    after(vault.setPassword(pw), what: "password")
  }

  @discardableResult public func setOrigin(_ o: String?) -> RemoteActionError? {
    after(vault.setOrigin(o), what: "origin")
  }

  @discardableResult public func setPush(_ on: Bool) -> RemoteActionError? {
    after(vault.setPush(enabled: on), what: "push")
  }

  @discardableResult public func setTailnetOnly(_ on: Bool) -> RemoteActionError? {
    after(vault.setTailnetOnly(on), what: "tailnet")
  }

  @discardableResult public func unlock() -> RemoteActionError? { after(vault.unlock(), what: "unlock") }

  @discardableResult public func revoke(_ deviceId: String) -> RemoteActionError? {
    after(vault.revoke(deviceId: deviceId), what: "revoke")
  }

  /// Zgoda na Macu. Klucz spoza krzywej P-256 odrzucony tu (inaczej usługa dostałaby zły stan i zamknęła furtkę).
  @discardableResult public func allow(_ pendingId: String) -> RemoteActionError? {
    guard let p = snapshot.pending.first(where: { $0.id == pendingId }) else { return .unknownPending }
    guard Self.onCurve(p.device.signPub), Self.onCurve(p.device.ecdhPub) else {
      log("remote.action allow failed=bad-key")
      return .badKey
    }
    let r = after(vault.allow(p), what: "allow")
    if r == nil { snapshot.pending.removeAll { $0.id == pendingId }; changed() }
    return r
  }

  /// Odmowa: ramka `remote.deny`, oczekujące znika z panelu.
  @discardableResult public func deny(_ pendingId: String) -> RemoteActionError? {
    guard snapshot.pending.contains(where: { $0.id == pendingId }) else { return .unknownPending }
    guard ready else { return .notReady }
    do { sink.send(try RemoteFrames.deny(pendingId: pendingId)) } catch { log("remote.frame deny-failed") }
    snapshot.pending.removeAll { $0.id == pendingId }
    log("remote.action deny ok")
    changed()
    return nil
  }

  /// Kasuje rekord (urządzenia, hasło, klucze); usługa dostaje `state:null`.
  @discardableResult public func reset() -> Bool {
    let ok = vault.reset()
    snapshot.pending = []
    snapshot.status = nil
    sendState()
    changed()
    return ok
  }

  /// Punkt na krzywej P-256 (32 B `x`, 32 B `y`).
  public static func onCurve(_ k: RemoteJWK) -> Bool {
    guard k.kty == "EC", k.crv == "P-256", let x = B64URL.decode(k.x), let y = B64URL.decode(k.y), x.count == 32, y.count == 32
    else { return false }
    return (try? P256.Signing.PublicKey(x963Representation: Data([4]) + x + y)) != nil
  }

  // MARK: odpytywanie

  /// Czy `tick()` odpyta usługę.
  public var shouldPoll: Bool { ready && supKey != nil && (snapshot.vault.enabled || panelOpen) }

  /// Co 3 s (zegar aplikacji).
  public func tick() {
    guard shouldPoll, !syncInFlight, let key = supKey else { return }
    let gen = generation
    let nonce = RemoteSync.newNonce()
    syncInFlight = true
    http.get(path: "/api/remote/sync", headers: ["X-MC-Dock": "1", "X-MO-Sync-Nonce": nonce]) { [weak self] status, body in
      guard let self, gen == self.generation else { return }
      self.syncInFlight = false
      guard status == 200 else {
        self.log("remote.sync http=\(status.map(String.init) ?? "-")")
        self.syncFailed(status.map { "http-\($0)" } ?? "no-response")
        return
      }
      self.receive(body, supKey: key, nonce: nonce)
    }
  }

  /// Błąd sync nie jest cichy (szlif 5): klasa i licznik kolejnych prób trafiają do panelu; rekord się nie zmienia.
  func syncFailed(_ cls: String) {
    snapshot.syncError = cls
    snapshot.syncErrorStreak += 1
    changed()
  }

  func receive(_ body: Data, supKey: Data, nonce: String) {
    switch RemoteSync.verify(body, supKey: supKey, nonce: nonce) {
    case let .failure(e):
      snapshot.rejectedSyncs += 1
      log(e.rawValue)
      syncFailed(e.rawValue.replacingOccurrences(of: "remote.sync.", with: ""))
    case let .success(p):
      snapshot.syncError = nil
      snapshot.syncErrorStreak = 0
      if p.skipped > 0 { log("remote.sync skipped=\(p.skipped)") }
      snapshot.status = p.status
      let t = now()
      snapshot.pending = p.pending.filter { t < $0.expiresAt }
      for x in snapshot.pending where !seenPending.contains(x.id) {
        seenPending.insert(x.id)
        onNewPending?(x)
      }
      if !p.ops.isEmpty {
        switch vault.applyOps(p.ops) {
        case let .success((rec, _)):
          if rec != snapshot.vault.record { sendState() }
        case let .failure(e):
          log("remote.ops failed=\(e.rawValue)")
        }
      }
      snapshot.vault = vault.load()
      changed()
    }
  }
}

/// Magazyn rekordu zdalnego dostępu za przełącznikiem dodatku. Wyłączony: odczyt zwraca `.missing`, a zapis
/// i usunięcie nie dotykają pęku kluczy (false). Rekord w pęku zostaje nietknięty i wraca po ponownym włączeniu.
public final class GatedSecretStore: SecretStore {
  private let inner: SecretStore
  private let isOn: () -> Bool

  public init(_ inner: SecretStore, isOn: @escaping () -> Bool) {
    self.inner = inner
    self.isOn = isOn
  }

  public func read(account: String) -> SecretRead {
    guard isOn() else { return .missing }
    return inner.read(account: account)
  }

  public func replace(account: String, label: String, data: Data) -> Bool {
    guard isOn() else { return false }
    return inner.replace(account: account, label: label, data: data)
  }

  public func update(account: String, data: Data) -> Bool {
    guard isOn() else { return false }
    return inner.update(account: account, data: data)
  }

  public func delete(account: String) -> Bool {
    guard isOn() else { return false }
    return inner.delete(account: account)
  }
}
