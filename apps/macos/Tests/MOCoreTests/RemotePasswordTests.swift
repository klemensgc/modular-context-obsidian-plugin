// RemotePassword (WP-REMOTE, PLAN §5.4, §6 „Hasło”): wektory wspólne z usługą (Node `crypto.pbkdf2`), NFC, bez
// przycinania, minimum 10 znaków, generator „cztery słowa + dwie cyfry”.
import Foundation
import Testing
@testable import MOCore

@Suite struct RemotePasswordTests {
  let salt = Data((0..<16).map { UInt8($0) })

  @Test func solWektoraToAAECAw() { #expect(B64URL.encode(salt) == "AAECAwQFBgcICQoLDA0ODw") }

  @Test func wektorAscii() throws {
    let h = try #require(RemotePassword.derive("correct horse battery staple 42", salt: salt))
    #expect(B64URL.encode(h) == "Jy1a2PyoDMql9KGLrwuAdAvK6l5zh-qw9CabdpAtYD4")
  }

  @Test func wektorPolskieZnaki() throws {
    let pw = "zażółć gęślą jaźń 7"
    #expect(Array(pw.utf8).count == 28)
    let h = try #require(RemotePassword.derive(pw, salt: salt))
    #expect(B64URL.encode(h) == "S6PWS2MZkLJyOP3Jh1dp3-0gLGbzPTUOARa5XsEZNoE")
  }

  @Test func postacRozlozonaDajeTenSamWynik() throws {
    let nfd = "zażółć gęślą jaźń 7".decomposedStringWithCanonicalMapping
    #expect(Array(nfd.utf8).count > 28)
    let h = try #require(RemotePassword.derive(nfd, salt: salt))
    #expect(B64URL.encode(h) == "S6PWS2MZkLJyOP3Jh1dp3-0gLGbzPTUOARa5XsEZNoE")
  }

  @Test func bezPrzycinaniaIEmoji() throws {
    let a = try #require(RemotePassword.derive("correct horse battery staple 42 ", salt: salt, iterations: 1000))
    let b = try #require(RemotePassword.derive("correct horse battery staple 42", salt: salt, iterations: 1000))
    #expect(a != b)
    let v = try RemotePassword.makeVerifier("gęś 🦆 lake river", now: 7).get()
    #expect(v.alg == "pbkdf2-sha256" && v.iter == 600_000 && v.setAt == 7)
    #expect(B64URL.decode(v.salt)?.count == 16 && B64URL.decode(v.hash)?.count == 32)
    #expect(RemotePassword.verify("gęś 🦆 lake river", v))
    #expect(!RemotePassword.verify("gęś 🦆 lake river ", v))
    #expect(!RemotePassword.verify("ges 🦆 lake river", v))
  }

  @Test func minimumDziesiecZnakow() {
    #expect(RemotePassword.validate("123456789") == .tooShort)
    #expect(RemotePassword.validate("1234567890") == nil)
    #expect(RemotePassword.validate(String(repeating: "🦆", count: 9)) == .tooShort)
    if case .failure(.tooShort) = RemotePassword.makeVerifier("short", now: 0) {} else { Issue.record("krótkie hasło przyjęte") }
  }

  @Test func dwieSoleRozneWeryfikatory() throws {
    let a = try RemotePassword.makeVerifier("correct horse battery staple 42", now: 1).get()
    let b = try RemotePassword.makeVerifier("correct horse battery staple 42", now: 1).get()
    #expect(a.salt != b.salt && a.hash != b.hash)
  }

  @Test func generatorFormatILosowosc() {
    let a = RemotePassword.generate(), b = RemotePassword.generate()
    for g in [a, b] {
      let parts = g.split(separator: " ").map(String.init)
      #expect(parts.count == 5)
      #expect(parts.prefix(4).allSatisfy { RemotePassword.words.contains($0) })
      #expect(parts[4].count == 2 && parts[4].allSatisfy(\.isNumber))
      #expect(RemotePassword.validate(g) == nil)
    }
    #expect(a != b)
    #expect(Set(RemotePassword.words).count == RemotePassword.words.count)
    #expect(RemotePassword.words.count == 64)
  }
}
