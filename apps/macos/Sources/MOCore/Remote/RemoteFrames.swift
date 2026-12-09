// Ramki aplikacja → usługa agentów na stdin (WP-REMOTE, PLAN §5.2): NDJSON, UTF-8, JEDNA linia na ramkę zakończona
// `\n`, bez nowej linii w środku (JSONEncoder ucieka `\n` w napisach), linia ≤ 256 KB — większa ramka to błąd, nigdy
// obcięcie (obcięty JSON usługa i tak by odrzuciła, a stan furtki zostałby stary). Koniec zapisu rury ma tylko
// aplikacja (`ProcessLauncher`, `DaemonSupervisor.sendToChild`), więc ramka = autorytet.
import Foundation

public enum RemoteFrameError: Error, Equatable, Sendable {
  /// Linia (bez `\n`) dłuższa niż `RemoteFrames.maxLineBytes`.
  case tooLarge(Int)
  case encodeFailed
}

public enum RemoteFrames {
  public static let maxLineBytes = 256 * 1024

  /// Nowy `supKey` na każde uruchomienie usługi (32 losowe bajty).
  public static func newSupKey() -> Data { remoteRandomBytes(32) }

  /// `{t:"remote.hello", v:1, supKey}` — pierwsza ramka po starcie usługi.
  public static func hello(supKey: Data) throws -> Data {
    struct F: Encodable { let t = "remote.hello"; let v = 1; let supKey: String }
    return try line(F(supKey: B64URL.encode(supKey)))
  }

  /// `{t:"remote.state", v:1, n, state}` — pełna podmiana stanu; `state` nil = `null` (brak rekordu / wyłączone).
  public static func state(n: Int64, state: RemoteState?) throws -> Data {
    struct F: Encodable {
      let n: Int64; let state: RemoteState?
      enum CodingKeys: String, CodingKey { case t, v, n, state }
      func encode(to enc: Encoder) throws {
        var c = enc.container(keyedBy: CodingKeys.self)
        try c.encode("remote.state", forKey: .t); try c.encode(1, forKey: .v)
        try c.encode(n, forKey: .n); try c.encode(state, forKey: .state)
      }
    }
    return try line(F(n: n, state: state))
  }

  /// `{t:"remote.deny", v:1, pendingId}`.
  public static func deny(pendingId: String) throws -> Data {
    struct F: Encodable { let t = "remote.deny"; let v = 1; let pendingId: String }
    return try line(F(pendingId: pendingId))
  }

  static func line<T: Encodable>(_ v: T) throws -> Data {
    guard var d = try? RemoteJSON.encoder.encode(v) else { throw RemoteFrameError.encodeFailed }
    // JSONEncoder nie wstawia surowych nowych linii; strażnik na wypadek zmiany formatowania.
    guard !d.contains(0x0A), !d.contains(0x0D) else { throw RemoteFrameError.encodeFailed }
    guard d.count <= maxLineBytes else { throw RemoteFrameError.tooLarge(d.count) }
    d.append(0x0A)
    return d
  }
}
