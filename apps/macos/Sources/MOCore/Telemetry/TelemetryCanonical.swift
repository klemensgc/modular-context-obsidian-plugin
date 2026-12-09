// Kanoniczny JSON i pieczęć wierszy klasy K, bajt w bajt jak w usłudze (`core/packages/daemon/src/telemetry/seal.ts`):
//   · klucze obiektów posortowane rekurencyjnie po jednostkach UTF-16 (tak sortuje `Array.prototype.sort`);
//   · napisy jak `JSON.stringify`: ucieczka tylko dla `"`, `\` i znaków sterujących poniżej U+0020 (`\b \f \n \r \t`,
//     reszta `\u00xx` małymi literami); `/` i znaki spoza ASCII bez zmian;
//   · liczby jak `Number.prototype.toString`: najkrótszy zapis, notacja wykładnicza od 1e21 i poniżej 1e-6.
// Pieczęć: HMAC-SHA256 kluczem aplikacji nad `{d:"tel.k-row.v1", event, id, props}`, gdzie `props` to SHA-256 (hex)
// kanonicznych właściwości; wynik base64url bez dopełnienia. Zgodność obu stron pilnuje wspólny wektor testowy
// (`core/packages/shared/telemetry/seal-vector.json`).
import CryptoKit
import Foundation

/// Wartość JSON do kanonizacji (bez `undefined`: w Swifcie pole albo jest, albo go nie ma).
public indirect enum TelemetryJSON: Equatable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([TelemetryJSON])
  case object([String: TelemetryJSON])

  /// Z wyniku `JSONSerialization` (NSNumber z CFBoolean = wartość logiczna). nil przy typie spoza JSON.
  public init?(any v: Any) {
    switch v {
    case is NSNull: self = .null
    case let n as NSNumber:
      if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) } else { self = .number(n.doubleValue) }
    case let s as String: self = .string(s)
    case let a as [Any]:
      var out: [TelemetryJSON] = []
      for x in a { guard let j = TelemetryJSON(any: x) else { return nil }; out.append(j) }
      self = .array(out)
    case let o as [String: Any]:
      var out: [String: TelemetryJSON] = [:]
      for (k, x) in o { guard let j = TelemetryJSON(any: x) else { return nil }; out[k] = j }
      self = .object(out)
    default: return nil
    }
  }

  /// Obiekt do `JSONSerialization` (zapis wiersza kolejki, ciało żądania).
  public var foundation: Any {
    switch self {
    case .null: return NSNull()
    case let .bool(b): return b
    case let .number(d): return d == d.rounded() && abs(d) < 9_007_199_254_740_992 ? NSNumber(value: Int64(d)) : NSNumber(value: d)
    case let .string(s): return s
    case let .array(a): return a.map(\.foundation)
    case let .object(o): return o.mapValues(\.foundation)
    }
  }

  public var canonical: String {
    var out = ""
    write(&out)
    return out
  }

  private func write(_ out: inout String) {
    switch self {
    case .null: out += "null"
    case let .bool(b): out += b ? "true" : "false"
    case let .number(d): out += TelemetryJSON.jsNumber(d)
    case let .string(s): TelemetryJSON.jsString(s, &out)
    case let .array(a):
      out += "["
      for (i, x) in a.enumerated() { if i > 0 { out += "," }; x.write(&out) }
      out += "]"
    case let .object(o):
      out += "{"
      for (i, k) in o.keys.sorted(by: TelemetryJSON.utf16Less).enumerated() {
        if i > 0 { out += "," }
        TelemetryJSON.jsString(k, &out)
        out += ":"
        o[k]!.write(&out)
      }
      out += "}"
    }
  }

  /// Porządek `Array.prototype.sort` dla napisów: leksykograficznie po jednostkach UTF-16.
  static func utf16Less(_ a: String, _ b: String) -> Bool {
    a.utf16.lexicographicallyPrecedes(b.utf16)
  }

  static func jsString(_ s: String, _ out: inout String) {
    out += "\""
    for u in s.unicodeScalars {
      switch u {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\u{08}": out += "\\b"
      case "\u{0C}": out += "\\f"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default:
        if u.value < 0x20 {
          let hex = String(u.value, radix: 16)
          out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
        } else {
          out.unicodeScalars.append(u)
        }
      }
    }
    out += "\""
  }

  /// `Number.prototype.toString(10)` (ECMA-262 Number::toString) z najkrótszych cyfr Swifta.
  static func jsNumber(_ d: Double) -> String {
    guard d.isFinite else { return "null" }
    if d == 0 { return "0" }
    let neg = d < 0
    let text = "\(abs(d))"
    let parts = text.split(separator: "e", maxSplits: 1)
    let mantissa = String(parts[0])
    let exp = parts.count > 1 ? Int(parts[1].replacingOccurrences(of: "+", with: "")) ?? 0 : 0
    let mp = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    let intPart = String(mp[0])
    let fracPart = mp.count > 1 ? String(mp[1]) : ""
    var digits = Array(intPart + fracPart)
    var n = intPart.count + exp
    while let f = digits.first, f == "0" { digits.removeFirst(); n -= 1 }
    while let l = digits.last, l == "0" { digits.removeLast() }
    if digits.isEmpty { return "0" }
    let k = digits.count
    let ds = String(digits)
    var r: String
    if k <= n && n <= 21 {
      r = ds + String(repeating: "0", count: n - k)
    } else if 0 < n && n <= 21 {
      r = String(digits[0..<n]) + "." + String(digits[n...])
    } else if -6 < n && n <= 0 {
      r = "0." + String(repeating: "0", count: -n) + ds
    } else {
      let e = n - 1
      let es = (e < 0 ? "-" : "+") + String(abs(e))
      r = k == 1 ? ds + "e" + es : String(digits[0]) + "." + String(digits[1...]) + "e" + es
    }
    return neg ? "-" + r : r
  }
}

/// Pieczęć wierszy klasy K (`feedback_submitted`, `survey sent`).
public enum TelemetrySealer {
  public static let domain = "tel.k-row.v1"

  public static func propsDigest(_ props: [String: TelemetryJSON]) -> String {
    SHA256.hash(data: Data(TelemetryJSON.object(props).canonical.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  public static func message(event: String, id: String, props: [String: TelemetryJSON]) -> String {
    TelemetryJSON.object(["d": .string(domain), "event": .string(event), "id": .string(id), "props": .string(propsDigest(props))]).canonical
  }

  /// Pieczęć (base64url bez dopełnienia). Klucz musi mieć 32 bajty, inaczej nil.
  public static func seal(key: Data, event: String, id: String, props: [String: TelemetryJSON]) -> String? {
    guard key.count == 32 else { return nil }
    let mac = HMAC<SHA256>.authenticationCode(for: Data(message(event: event, id: id, props: props).utf8), using: SymmetricKey(data: key))
    return B64URL.encode(Data(mac))
  }
}
