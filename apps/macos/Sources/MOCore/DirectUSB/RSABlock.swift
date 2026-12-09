// DirectUSB · RSA bez zależności (D3 v2 §8.4 pkt 4, K0-35a; WP2-18). Lustro `research/protocol/rsa_block.py`:
// - `RSAPublicKey.publicOperation`: s^e mod n big-endian **ze sprawdzeniem s < n** (K0-35a nadpisuje „bez warunku”
//   z K0-35 i D3 §8.4: urządzenie spełnia warunek, wcześniejszy FAIL E05 był błędem skryptu — nadpisane `n`);
// - `RSABlock.parseType1`: pełna weryfikacja bloku PKCS#1 v1.5 typu 1 z fazy 2 (kolejność sprawdzeń = kontrakt);
// - `RSAPublicKey.encryptPKCS1v15`: typ 2 na własnej potędze modularnej, z wstrzykiwanym RNG — ten sam algorytm co
//   `pkcs1v15_encrypt`, więc przy tych samych bajtach RNG szyfrogram jest bajt w bajt jak w badaniach;
// - klucz producenta: PEM dosłownie z `research/scripts/e05_e06_ctypes.py` (= `constants.py`, upstream em3499).
// Potęga modularna: Montgomery (CIOS) na limbach UInt32; tylko klucze z nieparzystym modułem (każdy RSA).
// Komunikaty błędów niosą najwyżej 4 pierwsze bajty bloku (hex) i długości, nigdy ładunek.
import CryptoKit
import Foundation

public struct RSABlockError: Error, Equatable, Sendable, CustomStringConvertible {
  /// Wartości jak `reason` w `research/protocol/rsa_block.py`.
  public enum Reason: String, Sendable {
    case blockLength = "BLOCK_LENGTH", badHeader = "BAD_HEADER", noSeparator = "NO_SEPARATOR"
    case psNotFF = "PS_NOT_FF", psTooShort = "PS_TOO_SHORT", emptyPayload = "EMPTY_PAYLOAD"
    case sigLength = "SIG_LENGTH", sigRange = "SIG_RANGE"
  }

  public let reason: Reason
  public let detail: String

  public init(_ reason: Reason, _ detail: String = "") {
    self.reason = reason
    self.detail = detail
  }

  public static func == (a: RSABlockError, b: RSABlockError) -> Bool { a.reason == b.reason }
  public var description: String { detail.isEmpty ? reason.rawValue : "\(reason.rawValue): \(detail)" }
}

public enum RSABlock {
  static let minimumPS = 8

  static func headHex(_ b: [UInt8]) -> String { b.prefix(4).map { String(format: "%02x", $0) }.joined() }

  /// Blok typu 1 → ładunek. Kolejność: BLOCK_LENGTH, BAD_HEADER, NO_SEPARATOR, PS_NOT_FF, PS_TOO_SHORT, EMPTY_PAYLOAD.
  public static func parseType1(_ block: Data, size: Int = DirectUSBWire.rsaSize, allowEmptyPayload: Bool = false) throws
    -> Data
  {
    let b = [UInt8](block)
    guard b.count == size else { throw RSABlockError(.blockLength, "\(b.count) B zamiast \(size) B") }
    guard b[0] == 0x00, b[1] == 0x01 else { throw RSABlockError(.badHeader, "początek \(headHex(b))") }
    guard let sep = b[2...].firstIndex(of: 0x00) else { throw RSABlockError(.noSeparator, "początek \(headHex(b))") }
    guard b[2..<sep].allSatisfy({ $0 == 0xFF }) else {
      throw RSABlockError(.psNotFF, "początek \(headHex(b)), separator na \(sep)")
    }
    guard sep - 2 >= minimumPS else { throw RSABlockError(.psTooShort, "PS=\(sep - 2) B < \(minimumPS)") }
    guard sep != size - 1 || allowEmptyPayload else { throw RSABlockError(.emptyPayload, "separator na ostatnim bajcie") }
    return Data(b[(sep + 1)...])
  }

  /// head + PS + 00 + ładunek (`make_type1_block`); `psLength` domyślnie dopełnia do `size`. Dla testów i atrapy.
  public static func makeType1(
    payload: Data, psLength: Int? = nil, psByte: UInt8 = 0xFF, head: [UInt8] = [0x00, 0x01],
    size: Int = DirectUSBWire.rsaSize
  ) -> Data {
    let ps = psLength ?? (size - head.count - 1 - payload.count)
    return Data(head + [UInt8](repeating: psByte, count: max(0, ps)) + [0x00] + [UInt8](payload))
  }

  /// Rozpakowanie typu 2 (strona urządzenia w atrapie); nil przy złym formacie.
  public static func parseType2(_ block: Data) -> Data? {
    let b = [UInt8](block)
    guard b.count >= 11, b[0] == 0x00, b[1] == 0x02, let sep = b[2...].firstIndex(of: 0x00), sep - 2 >= minimumPS
    else { return nil }
    return Data(b[(sep + 1)...])
  }

  /// base^exponent mod modulus, wynik big-endian o długości modułu w bajtach. Nil: moduł parzysty albo zero.
  /// `base` musi być < 2^(32·limby modułu); poprawność dla base ≥ n zachowana (redukcja Montgomery'ego).
  public static func modPow(base: Data, exponent: Data, modulus: Data) -> Data? {
    guard let m = Montgomery(modulus: [UInt8](modulus)) else { return nil }
    return m.pow([UInt8](base), exponent: [UInt8](exponent))
  }
}

/// Mnożenie Montgomery'ego (CIOS) dla stałego, nieparzystego modułu. Niezmienne → bezpieczne do współdzielenia.
final class Montgomery: @unchecked Sendable {
  let n: [UInt32]  // little-endian limby
  let k: Int
  let n0inv: UInt32  // −n⁻¹ mod 2³²
  let r2: [UInt32]  // R² mod n, R = 2^(32k)
  let sizeBytes: Int

  init?(modulus be: [UInt8]) {
    let trimmed = Array(be.drop(while: { $0 == 0 }))
    guard let last = trimmed.last, last & 1 == 1 else { return nil }
    sizeBytes = trimmed.count
    k = (trimmed.count + 3) / 4
    n = Montgomery.limbs(trimmed, count: k)
    var x = n[0]  // n0·x ≡ 1 (mod 8) dla nieparzystego n0; Newton podwaja liczbę poprawnych bitów
    for _ in 0..<4 { x = x &* (2 &- n[0] &* x) }
    n0inv = 0 &- x
    var r = [UInt32](repeating: 0, count: k)  // 1 → 2^(64k) mod n przez podwajanie
    r[0] = 1
    if k == 1 && n[0] == 1 { r[0] = 0 }
    for _ in 0..<(64 * k) {
      var carry: UInt32 = 0
      for i in 0..<k {
        let v = r[i]
        r[i] = v << 1 | carry
        carry = v >> 31
      }
      if carry != 0 || Montgomery.compare(r, n) >= 0 { Montgomery.subtract(&r, n) }
    }
    r2 = r
  }

  /// Big-endian bajty → `count` limbów little-endian (nadmiar powyżej obcinany — wołający pilnuje rozmiaru).
  static func limbs(_ be: [UInt8], count: Int) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: count)
    for (i, byte) in be.reversed().enumerated() where i / 4 < count {
      out[i / 4] |= UInt32(byte) << UInt32(8 * (i % 4))
    }
    return out
  }

  static func bigEndian(_ l: [UInt32], size: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: size)
    for i in 0..<size {
      let limb = i / 4
      guard limb < l.count else { break }
      out[size - 1 - i] = UInt8(truncatingIfNeeded: l[limb] >> UInt32(8 * (i % 4)))
    }
    return out
  }

  static func compare(_ a: [UInt32], _ b: [UInt32]) -> Int {
    for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
    return 0
  }

  /// a −= b modulo 2^(32k) (ostatnia pożyczka pominięta celowo: wołający wie, że wynik mieści się w k limbach).
  static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
    var borrow: UInt64 = 0
    for i in 0..<a.count {
      let d = UInt64(a[i]) &- UInt64(b[i]) &- borrow
      a[i] = UInt32(truncatingIfNeeded: d)
      borrow = (d >> 32) & 1
    }
  }

  func mul(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
    var t = [UInt32](repeating: 0, count: k + 2)
    for i in 0..<k {
      var c: UInt64 = 0
      let bi = UInt64(b[i])
      for j in 0..<k {
        let s = UInt64(t[j]) &+ UInt64(a[j]) &* bi &+ c
        t[j] = UInt32(truncatingIfNeeded: s)
        c = s >> 32
      }
      var s = UInt64(t[k]) &+ c
      t[k] = UInt32(truncatingIfNeeded: s)
      t[k + 1] = UInt32(truncatingIfNeeded: s >> 32)
      let m = UInt64(t[0] &* n0inv)
      s = UInt64(t[0]) &+ m &* UInt64(n[0])
      c = s >> 32
      for j in 1..<k {
        s = UInt64(t[j]) &+ m &* UInt64(n[j]) &+ c
        t[j - 1] = UInt32(truncatingIfNeeded: s)
        c = s >> 32
      }
      s = UInt64(t[k]) &+ c
      t[k - 1] = UInt32(truncatingIfNeeded: s)
      t[k] = t[k + 1] &+ UInt32(truncatingIfNeeded: s >> 32)
    }
    var r = Array(t[0..<k])
    if t[k] != 0 || Montgomery.compare(r, n) >= 0 { Montgomery.subtract(&r, n) }
    return r
  }

  /// base^exp mod n; base big-endian (długość ≤ 4k B), wynik big-endian `sizeBytes`.
  func pow(_ base: [UInt8], exponent: [UInt8]) -> Data {
    var one = [UInt32](repeating: 0, count: k)
    one[0] = 1
    let bm = mul(Montgomery.limbs(base, count: k), r2)
    var x = mul(one, r2)  // R mod n = 1 w postaci Montgomery'ego
    for byte in exponent.drop(while: { $0 == 0 }) {
      for bit in stride(from: 7, through: 0, by: -1) {
        x = mul(x, x)
        if (byte >> UInt8(bit)) & 1 == 1 { x = mul(x, bm) }
      }
    }
    return Data(Montgomery.bigEndian(mul(x, one), size: sizeBytes))
  }
}

/// Klucz publiczny RSA (moduł i wykładnik big-endian).
public struct RSAPublicKey: Equatable, Sendable {
  public let modulus: Data
  public let exponent: Data
  let montgomery: Montgomery?

  public init(modulus: Data, exponent: Data) {
    self.modulus = Data(modulus.drop(while: { $0 == 0 }))
    self.exponent = Data(exponent.drop(while: { $0 == 0 }))
    self.montgomery = Montgomery(modulus: [UInt8](modulus))
  }

  public static func == (a: RSAPublicKey, b: RSAPublicKey) -> Bool { a.modulus == b.modulus && a.exponent == b.exponent }

  /// Rozmiar modułu w bajtach (2048 bit → 256).
  public var sizeBytes: Int { modulus.count }

  /// Wykładnik jako liczba (spodziewane 65537), nil gdy > 64 bit.
  public var exponentValue: UInt64? {
    guard exponent.count <= 8 else { return nil }
    return exponent.reduce(0) { $0 << 8 | UInt64($1) }
  }

  // MARK: klucz producenta

  /// Dosłownie z `research/scripts/e05_e06_ctypes.py:16–24` (ten sam w `research/protocol/constants.py`,
  /// upstream em3499 dp:47–56 i w binarce UsbDisplay 1.2.0). Klucz publiczny — nie jest sekretem.
  public static let vendorPEM = """
    -----BEGIN PUBLIC KEY-----
    MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAybdtvB1uNA4XICh+xJi1
    KJWO0GYal4lNiW69zSMIJFGzb2wkiFBX2txFaH5ZYh0TYdwmjzBqinzTsWhIasW3
    rl9QN5cv73zFalO3J4hADXz1g7hlHVB0BKDD280NUKUGAbwDv+KMHTprs+B/T4QU
    a0s4RBNnN4fMPk2H0UAWU1jKAvMYjh/YR+MLYbl04ZCLlOfX9zQjRBVan7aLARQg
    v5QRahAlAoBsYK864VrBKq91lRCXt4XP5d/sDtZM7kGcpLi2i4xHtRct37M+bkZv
    Lf/3aVpAVsqZy5P2NXEe6HMv4Q+YP6QKz2wuk3xWYHWFn+88ydjv394tN28rjl56
    hwIDAQAB
    -----END PUBLIC KEY-----

    """
  /// SHA-256 DER SubjectPublicKeyInfo (`PUBKEY_SHA256_DER`) — przypięcie przeciw przypadkowej edycji.
  public static let vendorSPKISHA256 = "2b59938724aa9af63706c9cf089d8e84248466bcf8ae70329121e13f6c22a580"
  // try!: stała PEM wyżej, przypięta testem RSABlockTests.kluczProducentaPrzypiety.
  public static let vendor: RSAPublicKey = try! RSAPublicKey(pem: vendorPEM)

  // MARK: PEM / DER (minimalny czytnik ASN.1, jak `parse_spki_der`)

  static let rsaOID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]  // 1.2.840.113549.1.1.1

  /// DER z PEM `PUBLIC KEY` (SubjectPublicKeyInfo).
  public static func der(fromPEM pem: String) throws -> Data {
    let lines = pem.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard let start = lines.firstIndex(of: "-----BEGIN PUBLIC KEY-----"),
      let end = lines.firstIndex(of: "-----END PUBLIC KEY-----")
    else { throw DirectUSBError.config("PEM: brak znaczników BEGIN/END PUBLIC KEY") }
    guard end > start + 1 else { throw DirectUSBError.config("PEM: pusta treść") }
    guard let der = Data(base64Encoded: lines[(start + 1)..<end].joined()) else {
      throw DirectUSBError.config("PEM: niepoprawny base64")
    }
    return der
  }

  public init(pem: String) throws { try self.init(spkiDER: RSAPublicKey.der(fromPEM: pem)) }

  /// SubjectPublicKeyInfo → (n, e); tylko rsaEncryption.
  public init(spkiDER: Data) throws {
    let d = [UInt8](spkiDER)
    let (p, end) = try RSAPublicKey.tlv(d, 0, 0x30)
    guard end == d.count else { throw DirectUSBError.config("DER: nadmiarowe bajty po SPKI") }
    let (algP, algEnd) = try RSAPublicKey.tlv(d, p, 0x30)
    let (oidP, oidEnd) = try RSAPublicKey.tlv(d, algP, 0x06)
    guard Array(d[oidP..<oidEnd]) == RSAPublicKey.rsaOID else {
      throw DirectUSBError.config("DER: algorytm inny niż rsaEncryption")
    }
    let (bsP, bsEnd) = try RSAPublicKey.tlv(d, algEnd, 0x03)
    guard bsEnd == end, bsP < bsEnd, d[bsP] == 0x00 else { throw DirectUSBError.config("DER: niepoprawny BIT STRING") }
    try self.init(pkcs1DER: Data(d[(bsP + 1)..<bsEnd]))
  }

  /// PKCS#1 RSAPublicKey (SEQUENCE { n INTEGER, e INTEGER }) — format `SecKeyCopyExternalRepresentation`.
  public init(pkcs1DER: Data) throws {
    let d = [UInt8](pkcs1DER)
    let (p, end) = try RSAPublicKey.tlv(d, 0, 0x30)
    guard end == d.count else { throw DirectUSBError.config("DER: nadmiarowe bajty po RSAPublicKey") }
    let (nP, nEnd) = try RSAPublicKey.tlv(d, p, 0x02)
    let (eP, eEnd) = try RSAPublicKey.tlv(d, nEnd, 0x02)
    guard eEnd == end else { throw DirectUSBError.config("DER: nadmiarowe pola RSAPublicKey") }
    let n = Data(d[nP..<nEnd]).drop(while: { $0 == 0 })
    let e = Data(d[eP..<eEnd]).drop(while: { $0 == 0 })
    guard !n.isEmpty, n.last! & 1 == 1, !(e.count == 1 && e.first! <= 1), !e.isEmpty else {
      throw DirectUSBError.config("DER: niepoprawne n/e")
    }
    self.init(modulus: Data(n), exponent: Data(e))
  }

  static func tlv(_ buf: [UInt8], _ start: Int, _ tag: UInt8) throws -> (Int, Int) {
    guard start + 2 <= buf.count else { throw DirectUSBError.config("DER: obcięty") }
    guard buf[start] == tag else { throw DirectUSBError.config(String(format: "DER: tag 0x%02x zamiast 0x%02x", buf[start], tag)) }
    var length = Int(buf[start + 1])
    var pos = start + 2
    if length & 0x80 != 0 {
      let nbytes = length & 0x7F
      guard nbytes >= 1, nbytes <= 4, pos + nbytes <= buf.count else { throw DirectUSBError.config("DER: niepoprawna długość") }
      length = buf[pos..<pos + nbytes].reduce(0) { $0 << 8 | Int($1) }
      pos += nbytes
    }
    guard pos + length <= buf.count else { throw DirectUSBError.config("DER: wartość poza buforem") }
    return (pos, pos + length)
  }

  /// PKCS#1 RSAPublicKey DER (dla `SecKeyCreateWithData` w testach H-D3-18).
  public var pkcs1DER: Data {
    func integer(_ v: Data) -> [UInt8] {
      let body = (v.first ?? 0) & 0x80 != 0 ? [0x00] + [UInt8](v) : [UInt8](v)
      return [0x02] + RSAPublicKey.derLength(body.count) + body
    }
    let body = integer(modulus) + integer(exponent)
    return Data([0x30] + RSAPublicKey.derLength(body.count) + body)
  }

  static func derLength(_ n: Int) -> [UInt8] {
    if n < 0x80 { return [UInt8(n)] }
    var bytes: [UInt8] = []
    var v = n
    while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
    return [0x80 | UInt8(bytes.count)] + bytes
  }

  /// SHA-256 DER SPKI (hex) z PEM — test przypięcia klucza producenta.
  public static func spkiFingerprint(pem: String) throws -> String {
    SHA256.hash(data: try der(fromPEM: pem)).map { String(format: "%02x", $0) }.joined()
  }

  // MARK: operacje

  /// Operacja publiczna s^e mod n (big-endian, `sizeBytes`). K0-35a: |s| ≠ rozmiar → SIG_LENGTH, s ≥ n → SIG_RANGE.
  public func publicOperation(_ input: Data) throws -> Data {
    guard input.count == sizeBytes else { throw RSABlockError(.sigLength, "\(input.count) B zamiast \(sizeBytes) B") }
    let s = [UInt8](input)
    guard RSAPublicKey.lessThan(s, [UInt8](modulus)) else { throw RSABlockError(.sigRange, "s >= n") }
    guard let m = montgomery else { throw DirectUSBError.config("moduł parzysty") }
    return m.pow(s, exponent: [UInt8](exponent))
  }

  /// Odzysk ładunku z „podpisu” fazy 2 (`public_recover`): s^e mod n → blok typu 1 → ładunek.
  public func recoverType1(_ signature: Data, allowEmptyPayload: Bool = false) throws -> Data {
    try RSABlock.parseType1(publicOperation(signature), size: sizeBytes, allowEmptyPayload: allowEmptyPayload)
  }

  /// PKCS#1 v1.5 typ 2: EM = 00 02 PS(niezerowe, ≥ 8) 00 M; c = EM^e mod n. PS dokładnie jak `pkcs1v15_encrypt`:
  /// prośba o (brakujące + 16) B, odrzucenie zer, najwyżej 64 rundy, pierwsze `psLen` bajtów.
  public func encryptPKCS1v15(_ message: Data, randomBytes: (Int) -> Data) throws -> Data {
    let k = sizeBytes
    guard message.count <= k - 11 else { throw DirectUSBError.config("wiadomość \(message.count) B > \(k - 11) B (PKCS#1 v1.5)") }
    let psLen = k - 3 - message.count
    var ps: [UInt8] = []
    for _ in 0..<64 {
      ps += randomBytes(psLen - ps.count + 16).filter { $0 != 0 }
      if ps.count >= psLen { break }
    }
    guard ps.count >= psLen else { throw DirectUSBError.config("RNG nie dostarczył niezerowych bajtów") }
    let em = [0x00, 0x02] + ps.prefix(psLen) + [0x00] + [UInt8](message)
    guard let m = montgomery else { throw DirectUSBError.config("moduł parzysty") }
    return m.pow(em, exponent: [UInt8](exponent))
  }

  static func lessThan(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    let x = Array(a.drop(while: { $0 == 0 }))
    let y = Array(b.drop(while: { $0 == 0 }))
    if x.count != y.count { return x.count < y.count }
    for (p, q) in zip(x, y) where p != q { return p < q }
    return false
  }
}
