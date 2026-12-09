// Sejf 2A: magazyn, dzierżawy (tabela wygasania z projekt §b), dziennik, nazwy — na `FakeSecretStore` i atrapie
// jądra. Wyłącznie zmyślone nazwy i wartości.
import CryptoKit
import Foundation
import Testing
@testable import MOCore

final class VaultFakeProc: VaultProcReader {
  var starts: [Int32: Int64] = [:]
  var cwds: [Int32: String] = [:]
  var parents: [Int32: Int32] = [:]
  var boot: Int64 = 1_700_000_000
  func startTime(pid: Int32) -> Int64? { starts[pid] }
  func cwd(pid: Int32) -> String? { cwds[pid] }
  func bootTime() -> Int64 { boot }
  func chain(pid: Int32) -> [Int32] {
    var out: [Int32] = []; var p: Int32? = pid
    while let x = p, out.count < 64 { out.append(x); p = parents[x] }
    return out
  }
}

enum VaultFix {
  static let t0: Int64 = 1_795_000_000
  static func subject(pid: Int32 = 4312, start: Int64 = t0 - 100, cwd: String? = "/tmp/proj") -> VaultSubject {
    VaultSubject(kind: .agent, agent: "claude", pid: pid, startedAt: start, label: "Docs", cwd: cwd)
  }
  static func request(_ recs: [String], reveal: Bool = false, uses: Int? = nil, subject: VaultSubject = subject()) -> VaultRequest {
    VaultRequest(id: VaultID.new("req"), createdAt: t0, expiresAt: t0 + 1800, subject: subject, records: recs,
                 names: recs.map { _ in "FAKE" }, reveal: reveal, uses: uses, reason: nil, cmd: "gh", burst: 0)
  }
  static func record(_ id: String = VaultID.new("rec"), maxTtl: Int = 86_400) -> VaultRecord {
    VaultRecord(id: id, name: "FAKE_" + id.suffix(4), kind: .token, fields: ["value"], maxTtl: maxTtl, createdAt: t0, updatedAt: t0)
  }
}

@Suite struct VaultStoreTests {
  @Test func addEditDeleteNoValuesInIndex() throws {
    let s = FakeSecretStore()
    let st = VaultStore(store: s, now: { VaultFix.t0 })
    let r = try st.add(VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: ["value": "fake-abc-123456"])).get()
    #expect(VaultID.valid(r.id, prefix: "rec"))
    let idx = String(decoding: s.items["index-v1"]!, as: UTF8.self)
    #expect(idx.contains("GITHUB_TOKEN") && !idx.contains("fake-abc-123456"))
    #expect(st.values(of: r.id)?["value"] == "fake-abc-123456")
    // Unikalność bez wielkości liter.
    #expect(st.add(VaultNewRecord(name: "github_token", kind: .token, values: ["value": "x"])) == .failure(.nameTaken))
    // Edycja z pustym polem zostawia wartość.
    _ = try st.edit(r.id, VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: [:], labels: ["deploy"]), values: ["value": ""]).get()
    #expect(st.values(of: r.id)?["value"] == "fake-abc-123456")
    #expect(st.record(r.id)?.labels == ["deploy"])
    #expect(st.delete(r.id))
    #expect(s.items[r.id] == nil && st.records.isEmpty)
  }

  @Test func validation() {
    let st = VaultStore(store: FakeSecretStore())
    #expect(st.add(VaultNewRecord(name: "1BAD", kind: .token, values: ["value": "x"])) == .failure(.badName))
    #expect(st.add(VaultNewRecord(name: "OK", kind: .token, values: [:])) == .failure(.missingField))
    #expect(st.add(VaultNewRecord(name: "OK", kind: .token, values: ["value": "x"], maxTtl: 100_000)) == .failure(.badTtl))
    #expect(st.add(VaultNewRecord(name: "OK", kind: .token, values: ["value": String(repeating: "a", count: 70_000)])) == .failure(.tooLarge))
    #expect(st.add(VaultNewRecord(name: "OK", kind: .login, values: ["username": "u"])) == .failure(.missingField))
  }

  @Test func catalogSkipsAgentsOff() throws {
    let st = VaultStore(store: FakeSecretStore())
    _ = try st.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "x"])).get()
    _ = try st.add(VaultNewRecord(name: "B", kind: .token, values: ["value": "y"], agents: false)).get()
    #expect(st.catalog().items.map(\.name) == ["A"])
  }

  @Test func unreadableIndexBlocksWrites() {
    let s = FakeSecretStore(); s.locked = ["index-v1"]
    let st = VaultStore(store: s)
    #expect(st.unreadable)
    #expect(st.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "x"])) == .failure(.unreadable))
  }

  @Test func newRecordDescriptionHasNoValues() {
    let r = VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-should-not-print"])
    #expect(!"\(r)".contains("fake-should-not-print") && !String(reflecting: r).contains("fake-should-not-print"))
  }
}

@Suite struct VaultGrantsTests {
  let t0 = VaultFix.t0
  let boot: Int64 = 1_700_000_000

  @Test func ceilingAndDurations() {
    let g = VaultGrants()
    let rec = VaultFix.record()
    for bad in [86_401, 100_000, 7200, 0, -1] {
      #expect(g.create(for: VaultFix.request([rec.id]), ttl: bad, scope: .agent, records: [rec], now: t0, boot: boot) == .failure(.badTtl))
    }
    let short = VaultFix.record(maxTtl: 3600)
    #expect(g.create(for: VaultFix.request([short.id]), ttl: 28_800, scope: .agent, records: [short], now: t0, boot: boot) == .failure(.overRecordLimit))
    let ok = try? g.create(for: VaultFix.request([rec.id]), ttl: 86_400, scope: .agent, records: [rec], now: t0, boot: boot).get()
    #expect(ok?.ttl == 86_400)
    #expect(g.grants.allSatisfy { $0.ttl <= 86_400 })
  }

  @Test func revealIsOnceAndShort() throws {
    let g = VaultGrants(); let rec = VaultFix.record()
    let x = try g.create(for: VaultFix.request([rec.id], reveal: true), ttl: 86_400, scope: .agent, records: [rec], now: t0, boot: boot).get()
    #expect(x.ttl == 300 && x.maxUses == 1 && x.reveal)
    #expect(g.create(for: VaultFix.request([rec.id], reveal: true), ttl: 900, scope: .project, records: [rec], now: t0, boot: boot) == .failure(.revealScope))
  }

  @Test func limitsRecordsAndActive() {
    let g = VaultGrants()
    let recs = (0..<9).map { _ in VaultFix.record() }
    #expect(g.create(for: VaultFix.request(recs.map(\.id)), ttl: 900, scope: .agent, records: recs, now: t0, boot: boot) == .failure(.badRecords))
    #expect(g.create(for: VaultFix.request(["rec_0000000000000000"]), ttl: 900, scope: .agent, records: recs, now: t0, boot: boot) == .failure(.badRecords))
    for i in 0..<32 {
      _ = g.create(for: VaultFix.request([recs[0].id], subject: VaultFix.subject(pid: Int32(100 + i))), ttl: 900, scope: .agent, records: recs, now: t0, boot: boot)
    }
    #expect(g.grants.count == 32)
    #expect(g.create(for: VaultFix.request([recs[0].id], subject: VaultFix.subject(pid: 999)), ttl: 900, scope: .agent, records: recs, now: t0, boot: boot) == .failure(.tooMany))
  }

  @Test func samePairReplacesNotExtends() throws {
    let g = VaultGrants(); let rec = VaultFix.record()
    _ = try g.create(for: VaultFix.request([rec.id]), ttl: 86_400, scope: .agent, records: [rec], now: t0, boot: boot).get()
    let b = try g.create(for: VaultFix.request([rec.id]), ttl: 900, scope: .agent, records: [rec], now: t0 + 10, boot: boot).get()
    #expect(g.grants.count == 1 && g.grants[0].id == b.id && b.expiresAt == t0 + 910)
  }

  /// Tabela wygasania (projekt §b).
  @Test func expiryTable() throws {
    let rec = VaultFix.record()
    let alive: (VaultSubject) -> Bool = { _ in true }
    func fresh() -> (VaultGrants, VaultGrant) {
      let g = VaultGrants()
      let x = try! g.create(for: VaultFix.request([rec.id]), ttl: 3600, scope: .agent, records: [rec], now: t0, boot: boot).get()
      return (g, x)
    }
    // Upłynął czas (także po uśpieniu — zegar ścienny).
    var (g, _) = fresh()
    #expect(g.prune(now: t0 + 3599, boot: boot, alive: alive).isEmpty)
    #expect(g.prune(now: t0 + 3600, boot: boot, alive: alive).map(\.1) == [.expired])
    // Proces agenta się zakończył.
    (g, _) = fresh()
    #expect(g.prune(now: t0 + 1, boot: boot, alive: { _ in false }).map(\.1) == [.subjectGone])
    // Restart Maca.
    (g, _) = fresh()
    #expect(g.prune(now: t0 + 1, boot: boot + 500, alive: alive).map(\.1) == [.reboot])
    // Zegar cofnięty.
    (g, _) = fresh()
    #expect(g.prune(now: t0 - 3600, boot: boot, alive: alive).map(\.1) == [.clock])
    // Revoke.
    var x: VaultGrant
    (g, x) = fresh()
    #expect(g.revoke(x.id)?.id == x.id && g.grants.isEmpty)
    // Rekord usunięty.
    (g, _) = fresh()
    #expect(g.removeRecord(rec.id).count == 1 && g.grants.isEmpty)
    // Restart aplikacji: zapis i odczyt z pęku.
    (g, x) = fresh()
    let s = FakeSecretStore()
    #expect(g.save(s))
    let g2 = VaultGrants(); g2.load(s)
    #expect(g2.grants == [x])
  }

  @Test func loadDropsOverCeiling() throws {
    let s = FakeSecretStore()
    let bad = VaultGrant(id: VaultID.new("gr"), records: [VaultID.new("rec")], scope: .agent, reveal: false, subject: VaultFix.subject(),
                         project: nil, createdAt: t0, expiresAt: t0 + 90_000, maxUses: nil, uses: 0, bootTime: boot)
    struct F: Encodable { var v = 1; var grants: [VaultGrant] }
    s.items["grants-v1"] = try JSONEncoder().encode(F(grants: [bad]))
    let g = VaultGrants(); g.load(s)
    #expect(g.grants.isEmpty)
  }

  @Test func checkScopes() throws {
    let rec = VaultFix.record()
    let proc = VaultFakeProc(); proc.boot = boot
    proc.starts[4312] = t0 - 100; proc.parents[5000] = 4312
    let g = VaultGrants()
    let a = try g.create(for: VaultFix.request([rec.id]), ttl: 3600, scope: .agent, records: [rec], now: t0, boot: boot).get()
    func use(_ caller: Int32, _ gid: String, mode: String = "env") -> VaultUse {
      VaultUse(useId: VaultID.new("use"), at: t0, grantIds: [gid], items: [.init(record: rec.id, field: "value")], pub: "", mode: mode,
               cmd: nil, subjectPid: 4312, callerPid: caller)
    }
    #expect((try? g.check(use(5000, a.id), now: t0 + 5, boot: boot, paused: false, proc: proc).get())?.map(\.id) == [a.id])
    #expect(g.check(use(7777, a.id), now: t0 + 5, boot: boot, paused: false, proc: proc) == .failure(.subjectGone))
    #expect(g.check(use(5000, a.id), now: t0 + 5, boot: boot, paused: true, proc: proc) == .failure(.paused))
    #expect(g.check(use(5000, a.id, mode: "print"), now: t0 + 5, boot: boot, paused: false, proc: proc) == .failure(.grantGone))
    #expect(g.check(use(5000, a.id), now: t0 + 3600, boot: boot, paused: false, proc: proc) == .failure(.grantGone))
    proc.starts[4312] = t0 - 50   // pid użyty ponownie przez inny proces
    #expect(g.check(use(5000, a.id), now: t0 + 5, boot: boot, paused: false, proc: proc) == .failure(.subjectGone))
  }

  @Test func projectScopeBoundary() {
    let id: (String) -> String = { $0 }
    #expect(VaultPaths.within("/a/proj/sub", root: "/a/proj", resolve: id))
    #expect(VaultPaths.within("/a/proj", root: "/a/proj", resolve: id))
    #expect(!VaultPaths.within("/a/project2", root: "/a/proj", resolve: id))
  }
}

@Suite struct VaultJournalTests {
  @Test func ringAndFlush() {
    let j = VaultJournal(); let s = FakeSecretStore()
    for i in 0..<1005 { j.add(VaultJournalEntry(at: VaultFix.t0 + Int64(i % 2), event: .use)) }
    #expect(j.entries.count == 1000)
    #expect(!j.flushIfDue(s, now: VaultFix.t0 + 1))
    #expect(j.flushIfDue(s, now: VaultFix.t0 + 2))
    #expect(!j.dirty)
    let j2 = VaultJournal(); j2.load(s)
    #expect(j2.entries.count == 1000)
  }

  @Test func onlyFirstWordOfCommand() {
    let e = VaultJournalEntry(at: 0, event: .use, cmd: "/usr/local/bin/gh pr create --token fake-should-not-log")
    #expect(e.cmd == "gh")
    let json = String(decoding: try! JSONEncoder().encode(e), as: UTF8.self)
    #expect(!json.contains("fake-should-not-log"))
  }
}

@Suite struct VaultNamesTests {
  @Test func names() {
    #expect(VaultNames.validName("GITHUB_TOKEN") && VaultNames.validName("a.b-c"))
    #expect(!VaultNames.validName("_X") && !VaultNames.validName("") && !VaultNames.validName("Zażółć"))
    #expect(VaultNames.envName("gh.token") == "GH_TOKEN")
    #expect(VaultNames.envName("DB", field: "password") == "DB_PASSWORD")
    #expect(VaultNames.suggest(from: "GitHub — personal") == "GITHUB_PERSONAL")
    #expect(VaultNames.suggest(from: "!!!") == "SECRET")
  }

  @Test func shortPathKeepsLastFolder() {
    let p = VaultNames.shortPath("/Users/x/Desktop/moduleONE/very-long-folder-name/docs", home: "/Users/x", max: 30)
    #expect(p.hasSuffix("/docs") && p.hasPrefix("…") && p.count <= 30)
    #expect(VaultNames.shortPath("/Users/x/a", home: "/Users/x") == "~/a")
  }

  @Test func untrustedText() {
    #expect(VaultNames.untrusted("push\u{202E}the\nbranch\u{0007}") == "push the branch")
    #expect(VaultNames.untrusted(String(repeating: "a", count: 300))?.count == 120)
    #expect(VaultNames.untrusted("   ") == nil)
  }
}
