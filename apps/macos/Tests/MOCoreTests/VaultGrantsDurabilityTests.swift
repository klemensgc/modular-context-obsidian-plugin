// Sejf: cofnięcie dzierżawy przeżywa restart aplikacji także wtedy, gdy pierwszy zapis w pęku się nie udał
// (zapis ponawia `tick`). Restart = nowy `VaultController` na tym samym magazynie. Zmyślone dane.
import Foundation
import Testing
@testable import MOCore

@Suite struct VaultGrantsDurabilityTests {
  @Test func revokeSurvivesRestartAfterFailedWrite() throws {
    let r = VaultControllerTests.Rig()
    let rec = try r.c.add(VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: ["value": "fake-value-000222"])).get()
    r.c.childStarted()
    r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    let g = try #require(try r.c.allow(r.c.pending[0].id, ttl: 3600, scope: .agent, click: r.click())?.get())

    // Pęk chwilowo odrzuca zapisy: cofnięcie działa od razu w pamięci, ale zapis się nie udał.
    r.secrets.failWrites = true
    r.c.revoke(g.id)
    #expect(r.c.activeGrants.isEmpty)
    let restartedEarly = VaultController(secrets: r.secrets, sink: VaultFakeSink(), http: VaultFakeHTTP(), proc: r.proc,
                                         now: { VaultFix.t0 + 10 })
    #expect(restartedEarly.activeGrants.count == 1, "bez ponowienia dzierżawa wróciłaby z pęku")

    // Pęk znów przyjmuje zapisy: najbliższy `tick` ponawia zapis, restart nie przywraca dzierżawy.
    r.secrets.failWrites = false
    r.c.tick()
    let restarted = VaultController(secrets: r.secrets, sink: VaultFakeSink(), http: VaultFakeHTTP(), proc: r.proc,
                                    now: { VaultFix.t0 + 10 })
    #expect(restarted.activeGrants.isEmpty)
  }
}
