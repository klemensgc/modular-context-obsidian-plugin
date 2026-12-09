// Sejf: tabela dzierżaw (projekt §b, kontrakt §5, §7). Sufit 86 400 s i `maxTtl` rekordu są sprawdzane tutaj, przy
// JEDYNYM sposobie tworzenia dzierżawy (`create`) — innej publicznej drogi nie ma. Czas ścienny (`expiresAt`)
// sprawdzany przy każdym użyciu i przy każdym `prune`; zegar cofnięty przed `createdAt` unieważnia dzierżawę
// (cofnięcie zegara nie może jej przedłużyć). Restart Maca (`kern.boottime` inny niż przy tworzeniu) też.
import Foundation

public enum VaultGrantError: String, Error, Equatable, Sendable {
  case badTtl = "bad-ttl"
  case overRecordLimit = "over-record-limit"
  case badRecords = "bad-records"
  case tooMany = "too-many"
  case noProject = "no-project"
  case revealScope = "reveal-scope"
}

/// Dlaczego dzierżawa znikła (dziennik: `expired` albo `revoked`).
public enum VaultGrantEnd: String, Equatable, Sendable {
  case expired, exhausted, revoked, reboot, subjectGone = "subject-gone", recordGone = "record-gone", clock
}

/// Wynik sprawdzenia przy pieczętowaniu → `vault.sealed {ok:false, error}`.
public enum VaultSealRefusal: String, Error, Equatable, Sendable {
  case grantGone = "grant-gone"
  case subjectGone = "subject-gone"
  case paused
  case recordGone = "record-gone"
  case readFailed = "read-failed"
}

public final class VaultGrants {
  static let account = "grants-v1"
  public private(set) var grants: [VaultGrant] = []

  public init() {}

  struct File: Codable { var v = 1; var grants: [VaultGrant] }

  public func load(_ store: SecretStore) {
    guard case let .found(d) = store.read(account: Self.account), let f = try? JSONDecoder().decode(File.self, from: d)
    else { grants = []; return }
    // Odczyt też pilnuje sufitu: wpis zmieniony poza aplikacją nie da dłuższej dzierżawy.
    grants = f.grants.filter { $0.expiresAt > $0.createdAt && $0.ttl <= Int64(VaultLimits.maxGrantSec) }
  }

  @discardableResult
  public func save(_ store: SecretStore) -> Bool {
    guard let d = try? JSONEncoder().encode(File(grants: grants)) else { return false }
    return store.update(account: Self.account, data: d)
      || store.replace(account: Self.account, label: VaultStore.entryLabel, data: d)
  }

  /// Jedyne tworzenie dzierżawy. `ttl` z `VaultLimits.durations` (zwykła) — przy `request.reveal` ignorowany:
  /// zawsze 300 s i 1 użycie, zakres „This agent”.
  public func create(for request: VaultRequest, ttl requested: Int, scope: VaultScope, records: [VaultRecord],
                     now: Int64, boot: Int64) -> Result<VaultGrant, VaultGrantError> {
    let ids = Array(Set(request.records))
    guard !ids.isEmpty, ids.count <= VaultLimits.maxRecordsPerGrant,
          ids.allSatisfy({ id in records.contains { $0.id == id } }) else { return .failure(.badRecords) }
    let ttl: Int
    var maxUses = request.uses.flatMap { $0 > 0 ? $0 : nil }
    if request.reveal {
      guard scope == .agent else { return .failure(.revealScope) }
      ttl = VaultLimits.revealTtl
      maxUses = 1
    } else {
      guard VaultLimits.durations.contains(requested) else { return .failure(.badTtl) }
      ttl = requested
    }
    guard ttl > 0, ttl <= VaultLimits.maxGrantSec else { return .failure(.badTtl) }
    let ceiling = records.filter { ids.contains($0.id) }.map { min($0.maxTtl, VaultLimits.maxGrantSec) }.min() ?? 0
    guard ttl <= ceiling else { return .failure(.overRecordLimit) }
    var project: String?
    if scope == .project {
      // B-2: zakres projektu wyłączony do czasu zmiany zakresu wyłącznie kliknięciem sprzętowym.
      guard VaultLimits.projectScopeEnabled else { return .failure(.noProject) }
      guard request.subject.kind == .agent, let c = request.subject.cwd, c.hasPrefix("/") else { return .failure(.noProject) }
      project = c
    }
    // Ta sama para podmiot + zestaw rekordów: stara dzierżawa zastąpiona (nie przedłużona — nowa ma własny czas).
    let same: (VaultGrant) -> Bool = {
      $0.subject.pid == request.subject.pid && $0.subject.startedAt == request.subject.startedAt
        && Set($0.records) == Set(ids) && $0.reveal == request.reveal
    }
    let rest = grants.filter { !same($0) }
    guard rest.count < VaultLimits.maxActiveGrants else { return .failure(.tooMany) }
    let g = VaultGrant(id: VaultID.new("gr"), records: ids.sorted(), scope: scope, reveal: request.reveal,
                       subject: request.subject, project: project, createdAt: now, expiresAt: now + Int64(ttl),
                       maxUses: maxUses, uses: 0, bootTime: boot)
    grants = rest + [g]
    return .success(g)
  }

  /// Usuwa nieważne. `alive(subject)` = proces żyje i ma ten sam czas startu (±3 s).
  @discardableResult
  public func prune(now: Int64, boot: Int64, alive: (VaultSubject) -> Bool) -> [(VaultGrant, VaultGrantEnd)] {
    var out: [(VaultGrant, VaultGrantEnd)] = []
    grants.removeAll { g in
      let why: VaultGrantEnd?
      if abs(g.bootTime - boot) > 2 { why = .reboot }
      else if now < g.createdAt - 60 { why = .clock }
      else if now >= g.expiresAt { why = .expired }
      else if let m = g.maxUses, g.uses >= m { why = .exhausted }
      else if g.scope == .agent && !alive(g.subject) { why = .subjectGone }
      else { why = nil }
      if let why { out.append((g, why)) }
      return why != nil
    }
    return out
  }

  public func revoke(_ id: String) -> VaultGrant? {
    guard let i = grants.firstIndex(where: { $0.id == id }) else { return nil }
    return grants.remove(at: i)
  }

  public func revokeAll() -> [VaultGrant] { defer { grants = [] }; return grants }

  /// Rekord usunięty: znika z dzierżaw; dzierżawa bez rekordów znika.
  @discardableResult
  public func removeRecord(_ id: String) -> [VaultGrant] {
    var gone: [VaultGrant] = []
    for i in grants.indices { grants[i].records.removeAll { $0 == id } }
    grants.removeAll { g in if g.records.isEmpty { gone.append(g); return true }; return false }
    return gone
  }

  /// Sprawdzenie przy pieczętowaniu (kontrakt §5, powtórzone po stronie aplikacji). Zwraca dzierżawy, które
  /// pokrywają użycie; nie liczy użyć (to `count`).
  public func check(_ use: VaultUse, now: Int64, boot: Int64, paused: Bool, proc: VaultProcReader) -> Result<[VaultGrant], VaultSealRefusal> {
    if paused { return .failure(.paused) }
    let print = use.mode == "print"
    let callerChain = proc.chain(pid: use.callerPid)
    var used: [VaultGrant] = []
    for item in use.items {
      let ok = grants.first { g in
        use.grantIds.contains(g.id) && g.records.contains(item.record) && g.reveal == print
          && now < g.expiresAt && now >= g.createdAt - 60 && abs(g.bootTime - boot) <= 2
          && (g.maxUses.map { g.uses < $0 } ?? true)
      }
      guard let g = ok else { return .failure(.grantGone) }
      switch g.scope {
      case .agent:
        guard callerChain.contains(g.subject.pid), let st = proc.startTime(pid: g.subject.pid),
              abs(st - g.subject.startedAt) <= VaultLimits.startSkewSec else { return .failure(.subjectGone) }
      case .project:
        guard let root = g.project, let c = proc.cwd(pid: use.subjectPid), VaultPaths.within(c, root: root)
        else { return .failure(.subjectGone) }
      }
      if !used.contains(where: { $0.id == g.id }) { used.append(g) }
    }
    return used.isEmpty ? .failure(.grantGone) : .success(used)
  }

  /// Policzone użycie; zwraca `usesLeft` per dzierżawa.
  public func count(_ ids: [String]) -> [String: Int?] {
    var out: [String: Int?] = [:]
    for i in grants.indices where ids.contains(grants[i].id) {
      grants[i].uses += 1
      out[grants[i].id] = grants[i].usesLeft
    }
    return out
  }

  public func active(now: Int64) -> [VaultGrant] { grants.filter { now < $0.expiresAt } }
}
