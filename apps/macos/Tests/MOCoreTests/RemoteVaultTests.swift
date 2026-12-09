// RemoteVault (WP-REMOTE, PLAN §5.1, §6): atrapa SecretStore w pamięci (FakeSecretStore z KeyVaultTests).
import CryptoKit
import Foundation
import Testing
@testable import MOCore

final class RemoteVaultHarness {
  let store = FakeSecretStore()
  var now: Int64 = 1_800_000_000_000
  var logs: [String] = []
  lazy var vault = RemoteVault(store: store, macName: { "Studio Mac" }, now: { [unowned self] in now }, log: { [unowned self] in logs.append($0) })
}

func pending(_ id: String = "dev_0123456789abcdef", key: UInt8 = 1, expiresAt: Int64) -> RemotePending {
  RemotePending(id: "pend_1", device: RemotePendingDevice(id: id, name: "Test tablet", kind: "ipad", signPub: curveJWK(key), ecdhPub: curveJWK(key &+ 50)),
                words: "amber · fox · 42", via: "passkey", createdAt: 0, expiresAt: expiresAt)
}

/// Deterministyczny klucz NA krzywej P-256 (sejf odrzuca klucze spoza krzywej).
func curveJWK(_ b: UInt8) -> RemoteJWK {
  RemoteJWK(publicKey: try! P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0, count: 30) + [1, b]).publicKey)
}

@Suite struct RemoteVaultTests {
  @Test func zgodaOdrzucaKluczSpozaKrzywej() {
    let h = RemoteVaultHarness()
    _ = h.vault.setOrigin("https://studio-mac.example.ts.net")
    var p = pending(expiresAt: h.now + 100)
    p = RemotePending(id: p.id, device: RemotePendingDevice(id: p.device.id, name: p.device.name, kind: p.device.kind,
                      signPub: remoteJWK(1), ecdhPub: p.device.ecdhPub), words: p.words, via: p.via, createdAt: 0, expiresAt: p.expiresAt)
    #expect(h.vault.allow(p) == .failure(.badKey))
  }

  @Test func brakWpisuToWylaczone() {
    let h = RemoteVaultHarness()
    #expect(h.vault.load() == .none)
    #expect(!h.vault.load().enabled)
    #expect(h.vault.disable() == .failure(.noRecord))
    #expect(h.vault.unlock() == .failure(.noRecord))
    #expect(h.store.items.isEmpty)
  }

  @Test func enableTworzyIdIZawszeNowySessionKey() throws {
    let h = RemoteVaultHarness()
    let a = try h.vault.enable().get()
    #expect(a.enabled && a.mac.id.hasPrefix("mac_") && a.account.id.hasPrefix("acct_") && a.mac.name == "Studio Mac")
    #expect(h.store.replaced == [RemoteVault.account])
    let b = try h.vault.enable().get()
    #expect(b.sessionKey != a.sessionKey)
    #expect(b.mac == a.mac && b.account.id == a.account.id && b.macKeys == a.macKeys)
    #expect(b.rev == a.rev + 1)
    let c = try h.vault.disable().get()
    #expect(!c.enabled && c.rev == b.rev + 1)
    #expect(h.vault.load().record == c)
  }

  @Test func hasloTylkoWeryfikator() throws {
    let h = RemoteVaultHarness()
    #expect(h.vault.setPassword("short") == .failure(.weakPassword))
    let r = try h.vault.setPassword("maple otter quartz river 42").get()
    #expect(r.account.password?.setAt == h.now)
    let raw = String(decoding: h.store.items[RemoteVault.account]!, as: UTF8.self)
    #expect(!raw.contains("maple otter"))
    #expect(!h.logs.joined().contains("maple"))
    #expect(RemotePassword.verify("maple otter quartz river 42", r.account.password!))
  }

  @Test func setOrigin() throws {
    let h = RemoteVaultHarness()
    for bad in ["http://example.com", "https://mac.ts.net/r", "https://mac.ts.net?x=1", "https://mac.ts.net#f",
                "ftp://mac.ts.net", "https://u:p@mac.ts.net", "https://", "mac.ts.net", "https://mac.ts.net//", " https://a.b"] {
      #expect(h.vault.setOrigin(bad) == .failure(.badOrigin), "\(bad)")
    }
    #expect(try h.vault.setOrigin("http://localhost:47965").get().origin == "http://localhost:47965")
    #expect(try h.vault.setOrigin("https://Studio.Example.ts.net").get().origin == "https://studio.example.ts.net")
    // Końcowy ukośnik: normalizacja (zdejmowany), nie odrzucenie.
    #expect(try h.vault.setOrigin("https://studio.example.ts.net:8443/").get().origin == "https://studio.example.ts.net:8443")
    #expect(try h.vault.setOrigin(nil).get().origin == nil)
  }

  @Test func tailnetOnlyIPush() throws {
    let h = RemoteVaultHarness()
    #expect(try h.vault.setTailnetOnly(false).get().tailnetOnly == false)
    #expect(try h.vault.setPush(enabled: true).get().push.enabled)
  }

  @Test func revokeUsuwaSubskrypcje() throws {
    let h = RemoteVaultHarness()
    _ = try h.vault.enable().get()
    _ = try h.vault.applyOps([.deviceAdd(n: 1, device: remoteDevice("dev_a")),
                              .pushSub(n: 2, sub: RemotePushSub(deviceId: "dev_a", endpoint: "https://push.example/1", p256dh: "k", auth: "a", createdAt: 1))]).get()
    h.now += 5
    let r = try h.vault.revoke(deviceId: "dev_a").get()
    #expect(r.devices[0].revokedAt == h.now)
    #expect(r.push.subs.isEmpty)
    #expect(h.vault.revoke(deviceId: "dev_zzz") == .failure(.unknownDevice))
  }

  @Test func allowPrzedIPoWygasnieciu() throws {
    let h = RemoteVaultHarness()
    _ = try h.vault.enable().get()
    #expect(h.vault.allow(pending(expiresAt: h.now)) == .failure(.expired))
    #expect(h.vault.allow(pending(expiresAt: h.now - 1)) == .failure(.expired))
    let r = try h.vault.allow(pending(expiresAt: h.now + 1)).get()
    #expect(r.devices.count == 1)
    #expect(r.devices[0].approvedVia == "mac" && r.devices[0].validAfter == h.now && r.devices[0].revokedAt == nil)
    // ten sam id, inny klucz → konflikt
    #expect(h.vault.allow(pending(key: 9, expiresAt: h.now + 1)) == .failure(.conflict))
  }

  @Test func allowPrzyLimicie() throws {
    let h = RemoteVaultHarness()
    _ = try h.vault.enable().get()
    for i in 0..<8 { _ = try h.vault.allow(pending("dev_\(i)", key: UInt8(i * 2), expiresAt: h.now + 100)).get() }
    #expect(h.vault.allow(pending("dev_x", key: 200, expiresAt: h.now + 100)) == .failure(.tooManyDevices))
    _ = try h.vault.revoke(deviceId: "dev_0").get()
    #expect(try h.vault.allow(pending("dev_x", key: 200, expiresAt: h.now + 100)).get().activeDevices.count == 8)
  }

  @Test func unlock() throws {
    let h = RemoteVaultHarness()
    _ = try h.vault.enable().get()
    #expect(try h.vault.applyOps([.authLock(n: 1, at: 5)]).get().0.account.lock?.reason == "too-many-failures")
    #expect(try h.vault.unlock().get().account.lock == nil)
  }

  @Test func nieczytelnyTylkoReset() throws {
    let h = RemoteVaultHarness()
    _ = try h.vault.enable().get()
    h.store.locked = [RemoteVault.account]
    #expect(h.vault.load() == .unreadable && !h.vault.load().enabled)
    #expect(h.vault.enable() == .failure(.unreadable))
    #expect(h.vault.setPassword("maple otter quartz river 42") == .failure(.unreadable))
    #expect(h.vault.setOrigin("https://a.ts.net") == .failure(.unreadable))
    #expect(h.vault.revoke(deviceId: "x") == .failure(.unreadable))
    if case .failure(.unreadable) = h.vault.applyOps([]) {} else { Issue.record("ops na nieczytelnym") }
    let writes = h.store.replaced.count
    h.store.locked = []
    #expect(h.vault.reset())
    #expect(h.vault.load() == .none)
    #expect(h.store.replaced.count == writes)
  }

  @Test func przyszlaWersjaNieJestNadpisywana() {
    let h = RemoteVaultHarness()
    let future = Data(#"{"v":2,"rev":9,"whatever":true}"#.utf8)
    h.store.items[RemoteVault.account] = future
    #expect(h.vault.load() == .unreadable)
    #expect(h.vault.enable() == .failure(.unreadable))
    #expect(h.store.items[RemoteVault.account] == future)
  }

  @Test func revRosnieIBladZapisu() throws {
    let h = RemoteVaultHarness()
    let a = try h.vault.setTailnetOnly(true).get()
    let b = try h.vault.setPush(enabled: false).get()
    #expect(a.rev == 1 && b.rev == 2)
    h.store.failWrites = true
    #expect(h.vault.enable() == .failure(.writeFailed))
    #expect(h.vault.load().record?.rev == 2)
  }
}
