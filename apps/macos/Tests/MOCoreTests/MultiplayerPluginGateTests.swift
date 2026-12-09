// Dodatek Multiplayer wyłączony = naprawdę nieaktywny: po starcie usługi żadna ramka `multiplayer.*` nie idzie rurą,
// sejf w pęku kluczy nie jest czytany ani zmieniany. Po ponownym włączeniu ten sam klucz (a więc i pary w usłudze)
// wraca bez nowego gestu.
import Foundation
import Testing
@testable import MOCore

/// Pęk kluczy liczący odczyty (każdy mógłby pokazać monit).
private final class CountingStore: SecretStore {
  let inner = SpySecretStore()
  var reads = 0
  func read(account: String) -> SecretRead { reads += 1; return inner.read(account: account) }
  func replace(account: String, label: String, data: Data) -> Bool { inner.replace(account: account, label: label, data: data) }
  func update(account: String, data: Data) -> Bool { inner.update(account: account, data: data) }
  func delete(account: String) -> Bool { inner.delete(account: account) }
}

@Suite struct MultiplayerPluginGateTests {
  @Test func bezDodatkuZadnejRamkiPoWlaczeniuTenSamKlucz() throws {
    let store = CountingStore()
    var on = true
    let sink = LinesSink()
    let vault = MultiplayerVault(store: store, now: { 1_700_000_000_000 }, generate: { MultiplayerPrivateJWK.generate() })
    let c = MultiplayerController(vault: vault, sink: sink, flag: { on }, displayName: { "Studio Mac" },
                                  checkBundle: { $0(.allow) }, panelShipped: true)
    #expect(c.enableFromPanel() == nil)                                // włączony gestem, klucz zapisany
    guard case let .ready(identity, _) = vault.load() else { Issue.record("nie ready"); return }
    let saved = store.inner.items

    // dodatek wyłączony (np. jednorazowo po aktualizacji), aplikacja startuje od nowa
    on = false
    store.reads = 0
    let sink2 = LinesSink()
    let off = MultiplayerController(vault: vault, sink: sink2, flag: { on }, displayName: { "Studio Mac" },
                                    checkBundle: { $0(.allow) }, panelShipped: true)
    off.helloSent()
    off.setSelf(address: "100.64.0.7", login: "nora@example.com")
    off.refresh()
    off.tryAgain()
    #expect(sink2.lines.isEmpty)
    #expect(store.reads == 0 && store.inner.items == saved)

    // ponowne włączenie: ten sam klucz idzie do usługi, sejf bez zmian
    on = true
    off.refresh()
    let types = sink2.types
    #expect(types == ["multiplayer.key", "multiplayer.state"])
    let jwk = try #require(sink2.lines[0]["jwk"] as? [String: String])
    #expect(jwk["x"] == identity.jwk.x && jwk["y"] == identity.jwk.y)
    #expect(sink2.lines[1]["enabled"] as? Bool == true)
    #expect(store.inner.items == saved)
    _ = sink
  }
}
