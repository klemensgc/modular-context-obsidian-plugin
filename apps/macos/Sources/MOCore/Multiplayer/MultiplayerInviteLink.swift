// Link z zaproszeniem Multiplayera: `modularos://join#v1.<base64url>` (kodek po stronie aplikacji).
// W środku obiekt JSON z dokładnie sześcioma polami: `v` (1), `a` (adres `*.ts.net` Maca, który zrobił link), `n` (jego
// nazwa), `k` (odcisk jego klucza, 43 znaki), `t` (jednorazowy sekret, 43 znaki) i `e` (chwila wygaśnięcia, ms). Bez
// klucza prywatnego i bez loginu. Dekoder odrzuca to samo co `parseInviteLink` usługi (`multiplayer/schema.ts`):
// inny schemat albo wersję, adres spoza `*.ts.net`, złą długość pola, pole nadmiarowe lub brakujące, znaki sterujące
// i kierunkowe w nazwie, link wygasły albo sięgający za daleko w przyszłość. Sekret służy wyłącznie do `peers/join`:
// nie trafia do opisu, dziennika ani widoku.
import Foundation

public struct MultiplayerInviteLink: Equatable, Sendable {
  public static let prefix = "modularos://join#v1."
  /// Najdłuższy link (`LINK_MAX` usługi).
  public static let maxLength = 1024
  /// Link działa dobę (`LINK_TTL_MS`); dalsze wygaśnięcie dopuszcza najwyżej godzinę różnicy zegarów.
  public static let ttlMs: Int64 = 24 * 60 * 60 * 1000
  static let skewMs: Int64 = 60 * 60 * 1000

  /// Adres wejścia Maca, który zrobił link (`https://<host>.ts.net[:port]`).
  public var address: String
  public var displayName: String
  /// Odcisk klucza, którym tamten Mac musi odpowiedzieć, żeby para stała się aktywna bez porównania kodu.
  public var keyId: String
  /// Jednorazowy sekret (tylko dla `peers/join`).
  public var secret: String
  /// Chwila wygaśnięcia w ms od 1970.
  public var expiresAtMs: Int64

  /// Host bez schematu i bez domyślnego portu wejścia.
  public var host: String {
    var h = String(address.dropFirst("https://".count))
    if h.hasSuffix(":\(MultiplayerAddress.servePort)") { h.removeLast(":\(MultiplayerAddress.servePort)".count) }
    return h
  }

  /// „<nazwa> · <host>”: kogo link dotyczy, do pokazania przed dołączeniem.
  public var summary: String { "\(displayName) · \(host)" }

  /// Odczyt wklejonego linku; nil = link, którego usługa by nie przyjęła.
  public static func decode(_ text: String, now: Date = Date()) -> MultiplayerInviteLink? {
    decode(text, nowMs: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)))
  }

  public static func decode(_ text: String, nowMs: Int64) -> MultiplayerInviteLink? {
    guard text.utf16.count <= maxLength, text.hasPrefix(prefix) else { return nil }
    let enc = String(text.dropFirst(prefix.count))
    guard enc.range(of: #"^[A-Za-z0-9_-]{1,1000}$"#, options: .regularExpression) != nil,
          let raw = base64url(enc), let json = String(data: raw, encoding: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          Set(obj.keys) == ["v", "a", "n", "k", "t", "e"], obj.count == 6 else { return nil }
    guard integer(obj["v"]) == 1,
          let a = obj["a"] as? String, a.range(of: addressPattern, options: .regularExpression) != nil,
          MultiplayerFields.address(a) == a,
          let n = obj["n"] as? String, nameOK(n),
          let k = obj["k"] as? String, k.range(of: idPattern, options: .regularExpression) != nil,
          let t = obj["t"] as? String, t.range(of: idPattern, options: .regularExpression) != nil,
          let e = integer(obj["e"]), e > 0, e > nowMs, e <= nowMs + ttlMs + skewMs else { return nil }
    return MultiplayerInviteLink(address: a, displayName: n, keyId: k, secret: t, expiresAtMs: e)
  }

  /// Link poprawny we wszystkim poza czasem: już wygasł (zdanie „expired” zamiast „not valid”).
  public static func isExpired(_ text: String, nowMs: Int64) -> Bool {
    guard text.utf16.count <= maxLength, text.hasPrefix(prefix),
          let raw = base64url(String(text.dropFirst(prefix.count))),
          let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let e = integer(obj["e"]), e > 0, e <= nowMs else { return false }
    return decode(text, nowMs: e - 1) != nil
  }

  /// Numer wersji z początku linku `modularos://join#v<N>.`; nil = to nie link z zaproszeniem. Inna wersja niż 1 to
  /// zdanie o aktualizacji (tego Maca albo tamtego), nie „not valid”.
  public static func version(_ text: String) -> Int? {
    let head = "modularos://join#v"
    guard text.hasPrefix(head) else { return nil }
    let digits = text.dropFirst(head.count).prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 6, text.dropFirst(head.count + digits.count).first == "." else { return nil }
    return Int(digits)
  }

  static let addressPattern = #"^https://[a-z0-9-]{1,63}(\.[a-z0-9-]{1,63})*\.ts\.net(:[1-9][0-9]{0,4})?$"#
  static let idPattern = #"^[A-Za-z0-9_-]{43}$"#

  /// Liczba całkowita JSON (nie wartość logiczna, nie ułamek), w zakresie bezpiecznym dla JavaScriptu.
  static func integer(_ v: Any?) -> Int64? {
    guard let num = v as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
    let d = num.doubleValue
    guard d.isFinite, d == d.rounded(), abs(d) <= 9_007_199_254_740_991 else { return nil }
    return Int64(d)
  }

  /// Nazwa jak `sanitizeDisplayName` usługi przyjmuje ją bez zmian: 1–60 jednostek UTF-16, NFC, bez znaków z listy
  /// `UNSAFE_CHARS` (ani \n i \t), bez spacji na brzegach.
  static func nameOK(_ n: String) -> Bool {
    let scalars = Array(n.unicodeScalars)
    guard !scalars.isEmpty, n.utf16.count <= MultiplayerFields.displayNameMax,
          scalars == Array(n.precomposedStringWithCanonicalMapping.unicodeScalars),
          !scalars.contains(where: unsafe),
          let first = scalars.first, let last = scalars.last,
          !CharacterSet.whitespacesAndNewlines.contains(first), !CharacterSet.whitespacesAndNewlines.contains(last) else { return false }
    return true
  }

  /// `UNSAFE_CHARS` z `schema.ts` oraz \n i \t (pole jednowierszowe).
  static func unsafe(_ u: Unicode.Scalar) -> Bool {
    let v = u.value
    return v <= 0x1F || (0x7F...0x9F).contains(v) || v == 0x061C || (0x200B...0x200F).contains(v) || (0x2028...0x202E).contains(v)
      || (0x2060...0x2069).contains(v) || v == 0xFEFF || (0xE0000...0xE007F).contains(v)
  }

  static func base64url(_ s: String) -> Data? {
    var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    if b.count % 4 == 1 { return nil }
    while b.count % 4 != 0 { b += "=" }
    return Data(base64Encoded: b)
  }
}

/// Odpowiedź `peers/link`: tekst linku (pokazany raz do skopiowania) i chwila wygaśnięcia w ms.
public struct MultiplayerLinkMade: Decodable, Equatable, Sendable {
  public var link: String
  public var expiresAt: Int64

  public static func decode(_ d: Data) -> MultiplayerLinkMade? { try? JSONDecoder().decode(Self.self, from: d) }
}
