// Sejf zdalnego dostępu (WP-REMOTE, PLAN §5.1, §6 „Hasło” i „Odwołanie”): odczyt i zapis `RemoteRecord` przez
// `SecretStore` (w aplikacji pęk kluczy, w testach atrapa). Zasady jak w `KeyVault`:
//   · autorytet (włączenie, weryfikator hasła, urządzenia, klucze) leży WYŁĄCZNIE w pęku kluczy — nie w pliku ani
//     `UserDefaults`, które może zmienić każdy proces tego użytkownika (agent nie może sam sobie dać dostępu);
//   · zapis = `replace` (usuń + dodaj), więc ACL wpisu = tylko ta aplikacja; `rev` rośnie przy każdym zapisie;
//   · brak wpisu = zdalny dostęp wyłączony; wpis nieczytelny (bez monitu, uszkodzony albo z przyszłą wersją `v`) =
//     stan „unreadable”: dostęp wyłączony, jedyna akcja to `reset()` (rekordu z przyszłą wersją nie nadpisujemy);
//   · `enable()` ZAWSZE losuje nowy `sessionKey` — wyłączenie i ponowne włączenie unieważnia wszystkie sesje;
//   · czyste hasło przechodzi tylko przez `setPassword` do `RemotePassword.makeVerifier`; nigdzie nie jest zapisywane
//     ani logowane. Log tylko klasami.
import Foundation

public enum RemoteVaultState: Equatable, Sendable {
  /// Brak wpisu — wyłączone.
  case none
  case record(RemoteRecord)
  /// Wpis jest, ale nie da się go przeczytać / zdekodować albo ma przyszłą wersję — wyłączone, tylko Reset.
  case unreadable

  public var record: RemoteRecord? { if case let .record(r) = self { return r }; return nil }
  /// Furtka może istnieć tylko przy czytelnym rekordzie z `enabled`.
  public var enabled: Bool { record?.enabled ?? false }
}

public enum RemoteVaultError: String, Error, Equatable, Sendable {
  case unreadable
  case writeFailed = "write-failed"
  case badOrigin = "bad-origin"
  case weakPassword = "weak-password"
  case kdfFailed = "kdf-failed"
  case expired
  case tooManyDevices = "too-many-devices"
  case conflict
  case unknownDevice = "unknown-device"
  /// Brak rekordu (operacja wymaga istniejącego).
  case noRecord = "no-record"
  /// Klucz urządzenia spoza krzywej P-256.
  case badKey = "bad-key"
}

public final class RemoteVault {
  public static let service = "com.receptionos.moduleone.remote"
  public static let account = "authority-v1"
  public static let label = "modularOS — remote access"

  private let store: SecretStore
  private let now: () -> Int64
  private let macName: () -> String
  private let log: (String) -> Void

  /// `now` = zegar aplikacji w ms od epoki (ważność oczekujących liczona nim, nie zegarem usługi).
  public init(store: SecretStore, macName: @escaping () -> String,
              now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
              log: @escaping (String) -> Void = { _ in }) {
    self.store = store
    self.now = now
    self.macName = macName
    self.log = log
  }

  // MARK: odczyt

  public func load() -> RemoteVaultState {
    switch store.read(account: Self.account) {
    case .missing: return .none
    case let .unavailable(st):
      log("remote.vault unreadable os=\(st)")
      return .unreadable
    case let .found(d):
      switch RemoteRecord.decode(d) {
      case let .ok(r): return .record(r)
      case let .futureVersion(v):
        log("remote.vault future-version v=\(v)")
        return .unreadable
      case .bad:
        log("remote.vault bad-record")
        return .unreadable
      }
    }
  }

  // MARK: operacje

  /// Włącza dostęp: tworzy brakujący rekord (mac.id, account.id, para ECDH) i ZAWSZE losuje nowy `sessionKey`.
  @discardableResult public func enable() -> Result<RemoteRecord, RemoteVaultError> {
    mutate(create: true) { r in
      r.enabled = true
      r.sessionKey = B64URL.encode(remoteRandomBytes(32))
      return nil
    }
  }

  /// Wyłącza dostęp. Brak rekordu = już wyłączone: `.noRecord`, nic nie jest tworzone.
  @discardableResult public func disable() -> Result<RemoteRecord, RemoteVaultError> {
    mutate(create: false) { r in r.enabled = false; return nil }
  }

  /// Ustawia hasło (≥ 10 znaków). Czyste hasło nie wychodzi z tej funkcji.
  @discardableResult public func setPassword(_ password: String) -> Result<RemoteRecord, RemoteVaultError> {
    let t = now()
    let v: RemotePasswordVerifier
    switch RemotePassword.makeVerifier(password, now: t) {
    case let .success(x): v = x
    case .failure(.tooShort): return .failure(.weakPassword)
    case .failure(.kdfFailed): return .failure(.kdfFailed)
    }
    return mutate(create: true) { r in r.account.password = v; return nil }
  }

  /// Adres strony: `https://host[:port]` albo `http://localhost[:port]`, bez ścieżki, zapytania, fragmentu i
  /// danych logowania. Jeden końcowy `/` jest zdejmowany (normalizacja), host zapisywany małymi literami.
  /// nil = wyczyść adres.
  @discardableResult public func setOrigin(_ origin: String?) -> Result<RemoteRecord, RemoteVaultError> {
    var norm: String?
    if let o = origin {
      guard let n = RemoteVault.normalizeOrigin(o) else { return .failure(.badOrigin) }
      norm = n
    }
    return mutate(create: true) { r in r.origin = norm; return nil }
  }

  public static func normalizeOrigin(_ raw: String) -> String? {
    var s = raw
    if s.hasSuffix("/") { s.removeLast() }
    guard !s.isEmpty, !s.contains(where: { $0.isWhitespace }), !s.hasSuffix("/"),
          let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(),
          !host.isEmpty, c.user == nil, c.password == nil, c.path.isEmpty, c.query == nil, c.fragment == nil
    else { return nil }
    if let p = c.port, !(1...65535).contains(p) { return nil }
    switch scheme {
    case "https": break
    case "http": guard host == "localhost" else { return nil }
    default: return nil
    }
    return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
  }

  @discardableResult public func setTailnetOnly(_ on: Bool) -> Result<RemoteRecord, RemoteVaultError> {
    mutate(create: true) { r in r.tailnetOnly = on; return nil }
  }

  /// Odwołanie: `revokedAt = teraz`, subskrypcja push urządzenia usunięta.
  @discardableResult public func revoke(deviceId: String) -> Result<RemoteRecord, RemoteVaultError> {
    let t = now()
    return mutate(create: false) { r in
      guard let i = r.devices.firstIndex(where: { $0.id == deviceId }) else { return .unknownDevice }
      if r.devices[i].revokedAt == nil { r.devices[i].revokedAt = t }
      r.push.subs.removeAll { $0.deviceId == deviceId }
      return nil
    }
  }

  /// Zgoda na Macu dla oczekującego urządzenia (`approvedVia:"mac"`, `validAfter = teraz`). Odmowa po `expiresAt`
  /// (zegar aplikacji), przy limicie 8 urządzeń i gdy `id` istnieje z innym kluczem.
  @discardableResult public func allow(_ p: RemotePending) -> Result<RemoteRecord, RemoteVaultError> {
    let t = now()
    guard t < p.expiresAt else { return .failure(.expired) }
    // Obrona w głębi (znalezisko 1A): sejf sam odrzuca klucz spoza krzywej P-256, niezależnie od kontrolera.
    guard RemoteController.onCurve(p.device.signPub), RemoteController.onCurve(p.device.ecdhPub) else { return .failure(.badKey) }
    return mutate(create: false) { r in
      let d = RemoteDevice(id: p.device.id, name: p.device.name, kind: p.device.kind, signPub: p.device.signPub,
                           ecdhPub: p.device.ecdhPub, createdAt: t, approvedVia: "mac", lastSeenAt: t, seq: 0,
                           validAfter: t, revokedAt: nil)
      if let i = r.devices.firstIndex(where: { $0.id == d.id }) {
        let old = r.devices[i]
        guard old.signPub.samePublic(d.signPub) else { return .conflict }
        if old.active { r.devices[i].validAfter = max(old.validAfter, t); return nil }
        guard r.activeDevices.count < RemoteRecord.maxDevices else { return .tooManyDevices }
        // Właściciel świadomie dopuszcza znów odwołany klucz — nowa pozycja w miejscu starej.
        r.devices[i] = d
        return nil
      }
      guard r.activeDevices.count < RemoteRecord.maxDevices else { return .tooManyDevices }
      r.devices.append(d)
      return nil
    }
  }

  /// Zdjęcie blokady logowania hasłem (po 20 porażkach).
  @discardableResult public func unlock() -> Result<RemoteRecord, RemoteVaultError> {
    mutate(create: false) { r in r.account.lock = nil; return nil }
  }

  @discardableResult public func setPush(enabled: Bool) -> Result<RemoteRecord, RemoteVaultError> {
    mutate(create: true) { r in r.push.enabled = enabled; return nil }
  }

  /// Nałożenie operacji z `GET /api/remote/sync` (po sprawdzeniu MAC i nonce). Zapis tylko, gdy coś się zmieniło.
  public func applyOps(_ ops: [RemoteOp]) -> Result<(RemoteRecord, RemoteOpsReport), RemoteVaultError> {
    let st = load()
    guard case let .record(cur) = st else { return .failure(st == .unreadable ? .unreadable : .noRecord) }
    let (next, rep) = RemoteOps.apply(ops, to: cur)
    for x in rep.rejected { log("remote.ops rejected op=\(x.op) n=\(x.n) reason=\(x.reason)") }
    guard next != cur else { return .success((cur, rep)) }
    switch write(next) {
    case let .success(r): return .success((r, rep))
    case let .failure(e): return .failure(e)
    }
  }

  /// Usuwa wpis (urządzenia, hasło, klucze). Jedyna akcja w stanie „unreadable”.
  @discardableResult public func reset() -> Bool {
    let ok = store.delete(account: Self.account)
    log("remote.vault reset ok=\(ok)")
    return ok
  }

  // MARK: zapis

  private func mutate(create: Bool, _ f: (inout RemoteRecord) -> RemoteVaultError?) -> Result<RemoteRecord, RemoteVaultError> {
    var r: RemoteRecord
    switch load() {
    case .unreadable: return .failure(.unreadable)
    case .none:
      guard create else { return .failure(.noRecord) }
      r = RemoteRecord.fresh(macName: macName())
    case let .record(x): r = x
    }
    if let e = f(&r) { return .failure(e) }
    return write(r)
  }

  private func write(_ rec: RemoteRecord) -> Result<RemoteRecord, RemoteVaultError> {
    var r = rec
    r.rev += 1
    guard store.replace(account: Self.account, label: Self.label, data: r.encoded()) else {
      log("remote.vault write-failed")
      return .failure(.writeFailed)
    }
    return .success(r)
  }
}
