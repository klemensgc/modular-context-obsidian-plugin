// RSA (WP2-18, D3 v2 §8.4 pkt 4, K0-35a, H-D3-18): blok typu 1 (T-R01…T-R11 z `research/tests/test_rsa_block.py`),
// operacja publiczna big-endian ze sprawdzeniem s < n (T-R12…T-R16), klucz producenta przypięty do własnego skrótu,
// podpis fazy 2 kluczem zastępczym (syntetyczny) → ładunek, szyfrowanie typu 2 bajt w bajt jak `pkcs1v15_encrypt`,
// krzyżowo z SecKey. H-D3-18: czy SecKey `.rsaEncryptionRaw` odrzuca s ≥ n.
import Foundation
import Security
import Testing
@testable import MOCore

@Suite struct RSABlockTests {
  func reason(_ body: () throws -> Data) -> RSABlockError.Reason? {
    do { _ = try body() } catch let e as RSABlockError { return e.reason } catch { return nil }
    return nil
  }

  let key = Fx.testKey.publicKey

  func sign(_ block: Data) -> Data { Fx.testKey.privateOperation(block)! }

  // MARK: blok typu 1

  @Test func R01_podstawowy() throws {
    #expect(try RSABlock.parseType1(RSABlock.makeType1(payload: Data("ABC".utf8))) == Data("ABC".utf8))
  }

  @Test func R02_psDokladnie8() throws {
    let payload = Data((0..<245).map { UInt8($0) })
    let block = RSABlock.makeType1(payload: payload)
    #expect(Array(block[2..<10]) == [UInt8](repeating: 0xFF, count: 8))
    #expect(try RSABlock.parseType1(block) == payload)
  }

  @Test func R03_R04_psZaKrotkie() {
    #expect(reason { try RSABlock.parseType1(RSABlock.makeType1(payload: Data(count: 246))) } == .psTooShort)
    #expect(reason { try RSABlock.parseType1(Data([0, 1, 0] + [UInt8](repeating: 0x11, count: 253))) } == .psTooShort)
  }

  @Test func R05_R06_zlyNaglowek() {
    #expect(reason { try RSABlock.parseType1(RSABlock.makeType1(payload: Data("A".utf8), head: [0, 2])) } == .badHeader)
    #expect(reason { try RSABlock.parseType1(RSABlock.makeType1(payload: Data("A".utf8), head: [1, 1])) } == .badHeader)
  }

  @Test func R07_brakSeparatora() {
    #expect(reason { try RSABlock.parseType1(Data([0, 1] + [UInt8](repeating: 0xFF, count: 254))) } == .noSeparator)
  }

  @Test func R08_psNieFF() {
    var b = [UInt8](RSABlock.makeType1(payload: Data("ABC".utf8)))
    b[10] = 0xFE
    #expect(reason { try RSABlock.parseType1(Data(b)) } == .psNotFF)
  }

  @Test func R09_pustyLadunekTylkoZFlaga() throws {
    let block = Data([0, 1] + [UInt8](repeating: 0xFF, count: 253) + [0])
    #expect(reason { try RSABlock.parseType1(block) } == .emptyPayload)
    #expect(try RSABlock.parseType1(block, allowEmptyPayload: true).isEmpty)
  }

  @Test func R10_ladunekZZeremIFF() throws {
    #expect(try RSABlock.parseType1(RSABlock.makeType1(payload: Data([0, 0xFF, 0]))) == Data([0, 0xFF, 0]))
  }

  @Test func R11_dlugoscBloku() {
    for n in [255, 257] {
      let block = RSABlock.makeType1(payload: Data("A".utf8), psLength: n - 4)
      #expect(block.count == n)
      #expect(reason { try RSABlock.parseType1(block) } == .blockLength)
    }
  }

  @Test func kolejnoscSprawdzenToKontrakt() {
    #expect(reason { try RSABlock.parseType1(Data([0, 2, 0] + [UInt8](repeating: 0x11, count: 253))) } == .badHeader)
    #expect(reason { try RSABlock.parseType1(Data([0, 1] + [UInt8](repeating: 0xFE, count: 254))) } == .noSeparator)
  }

  @Test func komunikatNiesieNajwyzej4BajtyHex() {
    do {
      _ = try RSABlock.parseType1(RSABlock.makeType1(payload: Data("SECRETPAYLOAD".utf8), head: [0, 2]))
      Issue.record("brak błędu")
    } catch let e as RSABlockError {
      #expect(!e.description.contains(Fx.toHex(Data("SECRETPAYLOAD".utf8))))
      #expect(e.description.contains("0002ffff"))
      #expect(e.reason.rawValue == "BAD_HEADER")
    } catch { Issue.record("zły typ błędu") }
  }

  // MARK: operacja publiczna (K0-35a: s < n)

  @Test func R12_dlugoscPodpisu() {
    #expect(reason { try key.recoverType1(Data(repeating: 1, count: 255)) } == .sigLength)
  }

  @Test func R13_sRowneNIWiekszeOdrzucone() {
    let n = key.modulus
    var n1 = [UInt8](n)
    n1[n1.count - 1] &+= 1  // n nieparzyste → n + 1 bez przeniesienia
    #expect(reason { try key.recoverType1(n) } == .sigRange)
    #expect(reason { try key.recoverType1(Data(n1)) } == .sigRange)
    #expect(reason { try key.recoverType1(Data(repeating: 0xFF, count: 256)) } == .sigRange)
  }

  @Test func R14_wTeIZPowrotem() throws {
    let payload = Data(String(repeating: "payload-134-B-like-E05", count: 3).utf8)
    #expect(try key.recoverType1(sign(RSABlock.makeType1(payload: payload))) == payload)
  }

  @Test func R15_nMinus1WZakresie() {
    var m = [UInt8](key.modulus)
    m[m.count - 1] &-= 1
    let r = reason { try key.recoverType1(Data(m)) }
    #expect(r != .sigRange)
    #expect(r != nil)
  }

  @Test func R16_zerowyPodpis() {
    #expect(reason { try key.recoverType1(Data(count: 256)) } == .badHeader)
  }

  /// Wektor kluczem testowym z generatora: podpis bloku ze zmyślonym ładunkiem → ten sam ładunek.
  @Test func podpisTestowyZGeneratora() throws {
    #expect(Fx.toHex(key.modulus) == Fx.toHex(Fx.hex(Fx.testN)))
    #expect(try key.recoverType1(Fx.hex(Fx.testPhase2Signature)) == Fx.hex(Fx.phase2Payload))
  }

  // MARK: klucz producenta (przypięcie) i klucz zastępczy (wektory)

  @Test func kluczProducentaPrzypiety() throws {
    #expect(try RSAPublicKey.spkiFingerprint(pem: RSAPublicKey.vendorPEM) == RSAPublicKey.vendorSPKISHA256)
    let v = RSAPublicKey.vendor
    #expect(v.exponentValue == 65537)
    #expect(v.sizeBytes == 256)
    #expect(v != Fx.standIn)
  }

  @Test func kluczZastepczyZFixture() throws {
    #expect(try RSAPublicKey.spkiFingerprint(pem: Fx.standInSPKIPEM) == Fx.standInSPKISHA256)
    #expect(Fx.toHex(Fx.standIn.modulus) == Fx.toHex(Fx.hex(Fx.standInN)))
    #expect(Fx.standIn.exponentValue == 65537 && Fx.standIn.sizeBytes == 256)
  }

  /// Podpis fazy 2 kluczem zastępczym (s < n): blok `0001ffff…` i zmyślony ładunek 134 B.
  @Test func podpisFazy2KluczemZastepczym() throws {
    let sig = Fx.hex(Fx.standInPhase2Signature)
    #expect(RSAPublicKey.lessThan([UInt8](sig), [UInt8](Fx.standIn.modulus)))
    #expect(Fx.toHex(try Fx.standIn.publicOperation(sig).prefix(4)) == Fx.phase2BlockHead)
    let payload = try Fx.standIn.recoverType1(sig)
    #expect(payload == Fx.hex(Fx.phase2Payload))
    #expect(payload.count == 134)
  }

  @Test func zlyPEM() {
    let bad = [
      "", "-----BEGIN PUBLIC KEY-----\n-----END PUBLIC KEY-----\n",
      "-----BEGIN PUBLIC KEY-----\n!!!!\n-----END PUBLIC KEY-----\n",
      RSAPublicKey.vendorPEM.replacingOccurrences(of: "MIIBIjAN", with: "MIIBIjAO"),
    ]
    for pem in bad {
      #expect(throws: DirectUSBError.self) { try RSAPublicKey(pem: pem) }
    }
  }

  @Test func pemTestowyZgodnyZSecKey() throws {
    #expect(try RSAPublicKey(pem: Fx.testSPKIPEM) == Fx.testKey.publicKey)
  }

  // MARK: szyfrowanie typu 2

  /// Ten sam wyzwanie i te same bajty RNG → szyfrogram bajt w bajt jak `pkcs1v15_encrypt` (klucz zastępczy i testowy).
  @Test(arguments: [("149", Fx.standInPhase1), ("244", Fx.standInPhase1L244), ("1", Fx.standInPhase1L1)])
  func szyfrogramZastepczyJakZGeneratora(_ v: (String, (challenge: String, rngStream: String, cipher: String))) throws {
    let rng = ReplayRNG(challenge: Fx.hex(v.1.challenge), stream: Fx.hex(v.1.rngStream))
    _ = rng.bytes(rng.challenge.count)
    let c = try Fx.standIn.encryptPKCS1v15(rng.challenge, randomBytes: rng.bytes)
    #expect(Fx.toHex(c) == Fx.toHex(Fx.hex(v.1.cipher)), "wyzwanie \(v.0) B")
  }

  @Test func szyfrogramTestowyOdszyfrowujeSecKey() throws {
    let rng = ReplayRNG(challenge: Fx.hex(Fx.testPhase1.challenge), stream: Fx.hex(Fx.testPhase1.rngStream))
    _ = rng.bytes(rng.challenge.count)
    let c = try key.encryptPKCS1v15(rng.challenge, randomBytes: rng.bytes)
    #expect(c == Fx.hex(Fx.testPhase1.cipher))
    // Standard: SecKey `.rsaEncryptionPKCS1` odszyfrowuje nasz szyfrogram do wyzwania.
    var err: Unmanaged<CFError>?
    let plain = SecKeyCreateDecryptedData(Fx.testKey.key, .rsaEncryptionPKCS1, c as CFData, &err) as Data?
    #expect(plain == rng.challenge)
    // Strona atrapy: operacja prywatna + typ 2.
    #expect(RSABlock.parseType2(try #require(Fx.testKey.privateOperation(c))) == rng.challenge)
  }

  @Test func szyfrowanieGraniceDlugosci() throws {
    let rng = SeededRNG(5)
    for n in [1, 149, 244, 245] {
      let msg = Data((0..<n).map { UInt8(($0 * 31) & 0xFF) })
      let c = try key.encryptPKCS1v15(msg, randomBytes: rng.bytes)
      #expect(c.count == 256)
      #expect(RSABlock.parseType2(try #require(Fx.testKey.privateOperation(c))) == msg)
    }
    #expect(throws: DirectUSBError.self) { try key.encryptPKCS1v15(Data(count: 246), randomBytes: rng.bytes) }
  }

  // MARK: arytmetyka i H-D3-18

  /// Własna potęga = SecKey `.rsaEncryptionRaw` (operacja publiczna) dla losowych s < n.
  @Test func potegaZgodnaZSecKeyRaw() throws {
    let pub = try #require(secPublicKey(key))
    let rng = SeededRNG(77)
    for _ in 0..<8 {
      var s = [UInt8](rng.bytes(256))
      s[0] &= 0x7F  // s < 2^2047 ≤ n
      var err: Unmanaged<CFError>?
      let ref = SecKeyCreateEncryptedData(pub, .rsaEncryptionRaw, Data(s) as CFData, &err) as Data?
      #expect(try key.publicOperation(Data(s)) == ref)
    }
    #expect(RSABlock.modPow(base: Data([3]), exponent: Data([5]), modulus: Data([7])) == Data([5]))  // 243 mod 7
    #expect(RSABlock.modPow(base: Data([2]), exponent: Data([10]), modulus: Data([0x03, 0xE9])) == Data([0x00, 0x17]))  // 1024 mod 1001 = 23
    #expect(RSABlock.modPow(base: Data([2]), exponent: Data([1]), modulus: Data([8])) == nil)  // moduł parzysty
  }

  /// H-D3-18 (D3 §15.1): SecKey `.rsaEncryptionRaw` z s ≥ n. Wynik zapisany w dzienniku WP2-18; nasz kod i tak
  /// odrzuca s ≥ n sam (K0-35a), więc test dokumentuje zachowanie SecKey, nie warunkuje ścieżki produkcyjnej.
  @Test func H_D3_18_secKeyRawPrzySWiekszymOdN() throws {
    let pub = try #require(secPublicKey(key))
    var err: Unmanaged<CFError>?
    let atN = SecKeyCreateEncryptedData(pub, .rsaEncryptionRaw, key.modulus as CFData, &err) as Data?
    let ff = SecKeyCreateEncryptedData(pub, .rsaEncryptionRaw, Data(repeating: 0xFF, count: 256) as CFData, &err) as Data?
    #expect(atN == nil, "SecKey przyjął s = n")
    #expect(ff == nil, "SecKey przyjął s = 2^2048 − 1")
  }

  func secPublicKey(_ k: RSAPublicKey) -> SecKey? {
    let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
    return SecKeyCreateWithData(k.pkcs1DER as CFData, attrs as CFDictionary, nil)
  }
}
