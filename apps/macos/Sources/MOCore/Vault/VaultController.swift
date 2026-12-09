// Sejf: maszyna stanów aplikacji (kontrakt §2–§5, projekt §b, §d). Jedyne źródło zgód. Wejścia:
//   · `childStarted()` — nowa usługa: nowy klucz HMAC, `vault.hello`, spis i dzierżawy;
//   · `poll(_:)` — długie odpytywanie `GET /api/secrets/sync` (koperta → MAC → nonce, `VaultSync`);
//   · `allow` / `deny` — WYŁĄCZNIE z widoku, z dowodem kliknięcia `VaultHumanClick` (sprzętowe, po uzbrojeniu);
//   · `tick()` — co sekundę z aplikacji: wygasanie, zapis dziennika, wygasłe prośby;
//   · `setScreenLocked`, `endSession` — blokada ekranu i wylogowanie / wyłączenie.
// Kontroler nie ma wejścia sieciowego poza odpowiedzią `sync`, a ta nie potrafi dodać dzierżawy (tylko poprosić,
// zażądać pieczęci albo przekazać odwołanie). Wartość żyje w pamięci od odczytu z pęku do zapieczętowania.
// Log wyłącznie klasami — bez nazw, pidów, ścieżek i wartości.
import Foundation

/// Dowód kliknięcia człowieka: zdarzenie myszy ze źródła sprzętowego (pid źródła = 0), po uzbrojeniu 450 ms.
/// Tworzy go wyłącznie widok z prawdziwego `NSEvent`; bez niego `allow` / `deny` nic nie robią.
public struct VaultHumanClick: Sendable {
  public static let armMs: Int64 = 450
  let ok: Bool
  /// `sourcePid` = `CGEvent.getIntegerValueField(.eventSourceUnixProcessID)`; `isMouseUp` = `leftMouseUp`;
  /// `shownMs` / `nowMs` = chwila pokazania (albo zmiany treści) karty i chwila kliknięcia.
  public static func from(sourcePid: Int64, isMouseUp: Bool, shownMs: Int64, nowMs: Int64) -> VaultHumanClick? {
    guard sourcePid == 0, isMouseUp, nowMs - shownMs >= armMs else { return nil }
    return VaultHumanClick(ok: true)
  }
}

public struct VaultAllowed: Equatable, Sendable {
  public var requestId: String
  public var leaseId: String
  public var ttl: Int
  public var until: Int64
  public var once: Bool
}

public enum VaultConnection: String, Sendable { case notRunning = "not-running", connecting, ready }

public final class VaultController {
  public static let syncWaitSec = 25

  public let store: VaultStore
  public let grants = VaultGrants()
  public let journal = VaultJournal()
  public private(set) var settings: VaultSettings
  public private(set) var pending: [VaultRequest] = []
  public private(set) var connection: VaultConnection = .notRunning
  public private(set) var locked = false
  public private(set) var lastAllowed: VaultAllowed?

  public var onChange: (() -> Void)?
  public var onNewRequest: ((VaultRequest) -> Void)?
  /// Glauka / menu: otwórz okno Secrets z arkuszem dodawania (nazwa wypełniona, kursor w polu wartości).
  public var onOpenAdd: ((String?) -> Void)?

  private let secrets: SecretStore
  private let sink: RemoteFrameSink
  private let http: RemoteHTTPClient
  private let proc: VaultProcReader
  private let now: () -> Int64
  private let log: (String) -> Void

  private var key: Data?
  private var catalogN: Int64 = 0
  private var grantsN: Int64 = 0
  private var seq: Int64 = 0
  private var cursor: Int64 = 0
  private var inFlight = false
  private var answered: [String: Int64] = [:]
  private var decided: [String: (granted: Bool, grantId: String?, at: Int64, unverified: Bool)] = [:]
  private var grantsDirty = false
  private var indexDirty = false

  public init(secrets: SecretStore, sink: RemoteFrameSink, http: RemoteHTTPClient, proc: VaultProcReader,
              now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }, log: @escaping (String) -> Void = { _ in }) {
    self.secrets = secrets; self.sink = sink; self.http = http; self.proc = proc; self.now = now; self.log = log
    store = VaultStore(store: secrets, now: now, log: log)
    settings = VaultSettings.load(secrets)
    grants.load(secrets)
    journal.load(secrets)
    // Restart aplikacji: dzierżawy wracają z pęku; nieważne (restart Maca, koniec procesu, czas) znikają od razu.
    expire(note: "app-start")
  }

  // MARK: stan dla interfejsu

  public var activeGrants: [VaultGrant] { grants.active(now: now()) }
  public var activeCount: Int { activeGrants.count }

  /// Dla Glauki i menu: liczba oczekujących i nagłówek pierwszej („Docs wants GITHUB_TOKEN”). Nagłówek jest dla
  /// INTERFEJSU; do modelu idzie wyłącznie `VaultCopy.modelLine` (bez nazw sekretów i agentów).
  public var pendingSummary: (count: Int, headline: String?) {
    (pending.count, pending.first.map(VaultCopy.askTitle))
  }

  public func openAddSecret(name: String?) {
    let n = name.flatMap { VaultNames.validName($0) ? $0 : nil }
    onOpenAdd?(n)
  }

  public func now_() -> Int64 { now() }

  // MARK: usługa

  /// Nowe dziecko nadzorcy: nowy klucz, wszystko od nowa. Lustro wraca z pęku (dzierżawy przeżywają restart usługi).
  public func childStarted() {
    childRunning = true
    // Funkcja wyłączona w ustawieniach: usługa nie dostaje klucza ani lustra; `mo` kończy kodem 123.
    guard settings.enabled else { key = nil; connection = .notRunning; pending = []; changed(); return }
    key = remoteRandomBytes(32)
    seq = 0; cursor = 0; answered = [:]; decided = [:]
    pending = []
    connection = .connecting
    sendHello()
    changed()
  }

  /// Czy dziecko nadzorcy działa (do włączenia funkcji bez restartu usługi).
  private var childRunning = false

  public func childStopped() {
    childRunning = false
    key = nil
    connection = .notRunning
    pending = []
    changed()
  }

  private func sendHello() {
    guard let key else { return }
    do { sink.send(try VaultFrames.hello(key: key)) } catch { log("secrets.frame encode-failed") }
    sendCatalog()
    sendGrants()
  }

  func sendCatalog() {
    guard key != nil else { return }
    catalogN += 1
    // Funkcja wyłączona przy żywym kluczu: pusty spis — `mo` od razu kończy się kodem, `mo list` nie widzi nazw.
    let c = settings.enabled ? store.catalog() : (items: [], truncated: false)
    do { sink.send(try VaultFrames.catalog(n: catalogN, items: c.items, truncated: c.truncated)) }
    catch { log("secrets.frame catalog-failed") }
  }

  func sendGrants() {
    guard key != nil else { return }
    grantsN += 1
    let paused = locked && settings.onLock == .pause
    do { sink.send(try VaultFrames.grants(n: grantsN, paused: paused, grants: grants.active(now: now()))) }
    catch { log("secrets.frame grants-failed") }
  }

  public var wantsPoll: Bool { key != nil && settings.enabled && !inFlight }

  /// Jedno długie odpytywanie. `done(ok)`: wołający planuje następne (od razu po ok, z przerwą po błędzie).
  public func poll(_ done: @escaping (Bool) -> Void) {
    guard let key, !inFlight else { done(false); return }
    inFlight = true
    let nonce = RemoteSync.newNonce()
    let path = "/api/secrets/sync?wait=\(Self.syncWaitSec)&since=\(seq)&ack=\(cursor)"
    http.get(path: path, headers: ["X-MC-Dock": "1", "X-MO-Sync-Nonce": nonce]) { [weak self] status, body in
      guard let self else { return }
      self.inFlight = false
      guard self.key == key else { done(false); return }   // usługa zmieniła się w trakcie
      switch status {
      case 200:
        switch VaultSync.verify(body, key: key, nonce: nonce) {
        case let .success(p):
          if self.connection != .ready { self.connection = .ready; self.changed() }
          self.handle(p)
          done(true)
        case let .failure(e):
          self.log(e.rawValue)
          done(false)
        }
      case 409:
        self.log("secrets.sync no-hello")
        self.sendHello()
        done(false)
      default:
        if self.connection == .ready { self.connection = .connecting; self.changed() }
        done(false)
      }
    }
  }

  func handle(_ p: VaultSyncPayload) {
    guard settings.enabled else { return }   // odpowiedź, która wróciła już po wyłączeniu funkcji
    var grantsChanged = false
    if p.skipped > 0 { log("secrets.sync skipped=\(p.skipped)") }
    if p.need.contains("catalog") { sendCatalog() }
    if p.need.contains("grants") { grantsChanged = true }
    let t = now()
    for id in p.revokes {
      if let g = grants.revoke(id) {
        journal.add(VaultJournalEntry(at: t, event: .revoked, records: g.records, grant: g.id, subject: g.subject, note: "owner-terminal"))
        grantsChanged = true
      }
    }
    for r in p.refusals { journal.add(VaultJournalEntry(at: t, event: .refused, note: r)) }
    let cancelled = Set(p.cancels)
    let live = Set(p.requests.map(\.id))
    pending.removeAll { cancelled.contains($0.id) || !live.contains($0.id) }
    for w in p.requests where !cancelled.contains(w.id) {
      if let d = decided[w.id] {
        // Ramka decyzji mogła przepaść (usługa jeszcze nie słuchała) — po 2 s wysyłamy ją ponownie.
        if t - d.at >= 2 {
          if d.granted { grantsChanged = true }
          send { try VaultFrames.decision(requestId: w.id, granted: d.granted, grantId: d.grantId, unverified: d.unverified) }
          decided[w.id] = (d.granted, d.grantId, t, d.unverified)
        }
        continue
      }
      guard !pending.contains(where: { $0.id == w.id }) else { continue }
      admit(w, at: t)
    }
    for u in p.uses where answered[u.useId] == nil {
      answered[u.useId] = t
      seal(u, at: t)
    }
    answered = answered.filter { t - $0.value < 120 }
    decided = decided.filter { t - $0.value.at < 1900 }
    seq = p.seq; cursor = p.cursor
    if grantsChanged { grantsDirty = true; sendGrants() }
    changed()
  }

  /// Powody odmowy automatycznej, w których aplikacja nie zdołała potwierdzić wołającego ani sekretu (nie decyzja właściciela).
  static let unverifiedReasons: Set<String> = ["subject-gone", "start-mismatch", "record-gone"]

  /// Prośba z usługi → weryfikacja podmiotu w jądrze → karta albo odmowa (`refused`).
  func admit(_ w: VaultWireRequest, at t: Int64) {
    let recs = w.records.compactMap { store.record($0) }
    var why: String?
    let st = proc.startTime(pid: w.pid)
    if st == nil { why = "subject-gone" }
    else if let s = st, abs(s - w.startedAtEst) > VaultLimits.startSkewSec { why = "start-mismatch" }
    else if recs.count != w.records.count || recs.contains(where: { !$0.agents }) { why = "record-gone" }
    else if w.reveal && recs.contains(where: { $0.reveal == .never }) { why = "reveal-never" }
    else if t >= w.expiresAt { why = "expired" }
    let subject = VaultSubject(kind: w.kind, agent: w.agent, pid: w.pid, startedAt: st ?? w.startedAtEst, label: w.label,
                               cwd: st == nil ? nil : proc.cwd(pid: w.pid))
    if let why {
      log("secrets.request refused why=\(why)")
      journal.add(VaultJournalEntry(at: t, event: .refused, records: w.records, subject: subject, cmd: w.cmd, note: why))
      // Szlif 6: odmowa automatyczna (właściciel karty nie widział) — osobny stan, bez 10 min ciszy, kod 126.
      let unverified = Self.unverifiedReasons.contains(why)
      decided[w.id] = (false, nil, t, unverified)
      send { try VaultFrames.decision(requestId: w.id, granted: false, grantId: nil, unverified: unverified) }
      return
    }
    let r = VaultRequest(id: w.id, createdAt: w.createdAt, expiresAt: w.expiresAt, subject: subject, records: w.records,
                         names: recs.map(\.name), reveal: w.reveal, uses: w.uses, reason: w.reason, cmd: w.cmd, burst: w.burst)
    pending.append(r)
    pending.sort { $0.createdAt < $1.createdAt }
    journal.add(VaultJournalEntry(at: t, event: .asked, records: r.records, subject: subject,
                                  mode: r.reveal ? "print" : nil, cmd: r.cmd))
    onNewRequest?(r)
  }

  /// Czasy dozwolone dla prośby (przyciski karty): sufit rekordów chowa dłuższe.
  public func durations(for r: VaultRequest) -> [Int] {
    if r.reveal { return [VaultLimits.revealTtl] }
    let cap = r.records.compactMap { store.record($0)?.maxTtl }.min() ?? VaultLimits.maxGrantSec
    return VaultLimits.durations.filter { $0 <= min(cap, VaultLimits.maxGrantSec) }
  }

  // MARK: decyzje (tylko z widoku)

  @discardableResult
  public func allow(_ requestId: String, ttl: Int, scope: VaultScope, click: VaultHumanClick) -> Result<VaultGrant, VaultGrantError>? {
    guard settings.enabled, click.ok, let i = pending.firstIndex(where: { $0.id == requestId }) else { return nil }
    let r = pending[i]
    let t = now()
    let res = grants.create(for: r, ttl: ttl, scope: r.reveal ? .agent : scope, records: store.records, now: t, boot: proc.bootTime())
    guard case let .success(g) = res else {
      if case let .failure(e) = res { log("secrets.allow failed why=\(e.rawValue)") }
      return res
    }
    pending.remove(at: i)
    saveGrants()
    journal.add(VaultJournalEntry(at: t, event: .allowed, records: g.records, grant: g.id, subject: g.subject,
                                  mode: g.reveal ? "print" : nil, cmd: r.cmd, ttl: Int(g.ttl), scope: g.scope.rawValue))
    sendGrants()
    decided[r.id] = (true, g.id, t, false)
    send { try VaultFrames.decision(requestId: r.id, granted: true, grantId: g.id) }
    lastAllowed = VaultAllowed(requestId: r.id, leaseId: g.id, ttl: Int(g.ttl), until: g.expiresAt, once: g.reveal)
    changed()
    return res
  }

  public func deny(_ requestId: String, click: VaultHumanClick) {
    guard click.ok, let i = pending.firstIndex(where: { $0.id == requestId }) else { return }
    let r = pending.remove(at: i)
    let t = now()
    journal.add(VaultJournalEntry(at: t, event: .denied, records: r.records, subject: r.subject, cmd: r.cmd))
    decided[r.id] = (false, nil, t, false)
    send { try VaultFrames.decision(requestId: r.id, granted: false, grantId: nil) }
    changed()
  }

  // MARK: użycie

  func seal(_ u: VaultUse, at t: Int64) {
    let paused = locked && settings.onLock == .pause
    let check = grants.check(u, now: t, boot: proc.bootTime(), paused: paused, proc: proc)
    let used: [VaultGrant]
    switch check {
    case let .failure(e): refuseUse(u, e, at: t); return
    case let .success(g): used = g
    }
    var values: [String] = []
    for item in u.items {
      guard store.record(item.record) != nil else { refuseUse(u, .recordGone, at: t); return }
      guard let v = store.values(of: item.record)?[item.field] else { refuseUse(u, .readFailed, at: t); return }
      values.append(v)
    }
    let sealed: VaultSealed
    do { sealed = try VaultSeal.seal(values: values, pub: u.pub, useId: u.useId) }
    catch { values = []; refuseUse(u, .readFailed, at: t); return }
    values = []
    let left = grants.count(used.map(\.id))
    send { try VaultFrames.sealed(useId: u.useId, sealed, usesLeft: left) }
    log("secrets.use ok mode=\(u.mode)")
    let recs = Array(Set(u.items.map(\.record))).sorted()
    store.markUsed(recs, printed: u.mode == "print", at: t)
    indexDirty = true
    grantsDirty = true
    journal.add(VaultJournalEntry(at: t, event: .use, records: recs, grant: used.first?.id, subject: used.first?.subject,
                                  mode: u.mode == "print" ? "printed" : u.mode, cmd: u.cmd, scope: used.first?.scope.rawValue))
    if left.values.contains(where: { $0 == 0 }) { expire(note: nil) }
  }

  private func refuseUse(_ u: VaultUse, _ e: VaultSealRefusal, at t: Int64) {
    log("secrets.use refused why=\(e.rawValue)")
    send { try VaultFrames.sealedError(useId: u.useId, e) }
    journal.add(VaultJournalEntry(at: t, event: .refused, records: u.items.map(\.record), mode: u.mode, cmd: u.cmd, note: e.rawValue))
  }

  // MARK: czas, blokada, sesja

  /// Co sekundę: wygasanie, wygasłe prośby, zapisy opóźnione.
  public func tick() {
    let t = now()
    let before = pending.count
    pending.removeAll { t >= $0.expiresAt }
    if expire(note: nil) || pending.count != before { changed() }
    flush(force: false)
  }

  @discardableResult
  private func expire(note: String?) -> Bool {
    let t = now()
    let gone = grants.prune(now: t, boot: proc.bootTime()) { [proc] s in
      guard let st = proc.startTime(pid: s.pid) else { return false }
      return abs(st - s.startedAt) <= VaultLimits.startSkewSec
    }
    guard !gone.isEmpty else { return false }
    for (g, why) in gone {
      journal.add(VaultJournalEntry(at: t, event: .expired, records: g.records, grant: g.id, subject: g.subject,
                                    scope: g.scope.rawValue, note: note ?? why.rawValue))
    }
    saveGrants()
    sendGrants()
    return true
  }

  public func flush(force: Bool) {
    let t = now()
    if grantsDirty { if grants.save(secrets) { grantsDirty = false } }
    if indexDirty { if store.flush() { indexDirty = false } }
    journal.flushIfDue(secrets, now: t, force: force)
  }

  public func setScreenLocked(_ on: Bool) {
    guard on != locked else { return }
    locked = on
    let t = now()
    switch settings.onLock {
    case .keep: break
    case .pause:
      journal.add(VaultJournalEntry(at: t, event: on ? .paused : .resumed))
      sendGrants()
    case .revokeAll:
      if on { revokeAll(note: "screen-locked") }
    }
    changed()
  }

  /// Wylogowanie / wyłączenie: wszystko wygasa.
  public func endSession() {
    revokeAll(note: "session-end")
    flush(force: true)
  }

  public func revoke(_ id: String) {
    guard let g = grants.revoke(id) else { return }
    journal.add(VaultJournalEntry(at: now(), event: .revoked, records: g.records, grant: g.id, subject: g.subject, scope: g.scope.rawValue))
    saveGrants()
    sendGrants()
    changed()
  }

  public func revokeAll(note: String? = nil) {
    let all = grants.revokeAll()
    guard !all.isEmpty else { return }
    let t = now()
    for g in all {
      journal.add(VaultJournalEntry(at: t, event: .revoked, records: g.records, grant: g.id, subject: g.subject,
                                    scope: g.scope.rawValue, note: note))
    }
    saveGrants()
    sendGrants()
    changed()
  }

  // MARK: rekordy

  public func add(_ r: VaultNewRecord) -> Result<VaultRecord, VaultError> {
    let res = store.add(r)
    if case let .success(rec) = res {
      journal.add(VaultJournalEntry(at: now(), event: .added, records: [rec.id], note: rec.source.rawValue))
      if rec.agents { sendCatalog() }
      changed()
    }
    return res
  }

  public func edit(_ id: String, _ r: VaultNewRecord, values: [String: String]?) -> Result<VaultRecord, VaultError> {
    let res = store.edit(id, r, values: values)
    if case .success = res {
      journal.add(VaultJournalEntry(at: now(), event: .edited, records: [id]))
      sendCatalog()
      changed()
    }
    return res
  }

  @discardableResult
  public func delete(_ id: String) -> Bool {
    guard store.delete(id) else { return false }
    let t = now()
    journal.add(VaultJournalEntry(at: t, event: .deleted, records: [id]))
    for g in grants.removeRecord(id) {
      journal.add(VaultJournalEntry(at: t, event: .expired, records: g.records, grant: g.id, subject: g.subject, note: "record-gone"))
    }
    saveGrants()
    sendCatalog()
    sendGrants()
    changed()
    return true
  }

  /// Import (pakiet 2B): nazwa już zajęta = pominięta. Jeden wpis dziennika z liczbą i źródłem, bez nazw i ścieżek.
  public func addImported(_ items: [VaultNewRecord]) -> VaultImportResult {
    var res = VaultImportResult()
    for it in items {
      if store.record(named: it.name) != nil { res.skippedExisting += 1; continue }
      switch store.add(it) {
      case .success: res.imported += 1
      case .failure: res.failed += 1
      }
    }
    if res.imported > 0 {
      journal.add(VaultJournalEntry(at: now(), event: .imported, note: "\(res.imported) \(items.first?.source.rawValue ?? "file")"))
      sendCatalog()
    }
    changed()
    return res
  }

  /// Wartości do „Show” / „Copy” — wołający MUSI najpierw sprawdzić Touch ID albo hasło konta.
  public func valuesForOwner(_ id: String) -> [String: String]? { store.values(of: id) }

  /// Zwraca, czy zapis w pęku się udał (false: ustawienie działa do końca procesu, interfejs pokazuje błąd zapisu).
  @discardableResult
  public func setSettings(_ s: VaultSettings) -> Bool {
    var s = s
    if !VaultLimits.durations.contains(s.defaultTtl) { s.defaultTtl = 3600 }
    let wasPaused = locked && settings.onLock == .pause
    let wasEnabled = settings.enabled
    if wasEnabled && !s.enabled { revokeAll(note: "disabled") }  // wyłączenie gasi wszystkie dzierżawy (pusta ramka grants)
    settings = s
    let saved = s.save(secrets)
    if !saved { log("secrets.settings save-failed") }
    if wasPaused != (locked && settings.onLock == .pause) { sendGrants() }
    if !wasEnabled && s.enabled && childRunning {
      // Usługa przyjmuje tylko PIERWSZE `hello` danego dziecka — klucz zostaje; nowy tylko, gdy jeszcze go nie było.
      if key == nil { childStarted(); return saved }
      connection = .connecting
      sendCatalog(); sendGrants()
    }
    if wasEnabled && !s.enabled {
      // Klucz zostaje (ponowne włączenie bez restartu usługi); usługa dostaje pusty spis i puste dzierżawy.
      sendCatalog(); sendGrants()
      connection = .notRunning; pending = []
    }
    changed()
    return saved
  }

  // MARK: pomocnicze

  /// Zapis dzierżaw w pęku. Nieudany zapis nie przepada: `tick` (co sekundę) ponawia go przez `flush`, więc cofnięta
  /// dzierżawa nie wraca z pęku po restarcie aplikacji, a nowa nie znika (o ile pęk zacznie przyjmować zapisy).
  private func saveGrants() {
    if !grants.save(secrets) { grantsDirty = true; log("secrets.grants save-failed") }
  }

  private func send(_ make: () throws -> Data) {
    guard key != nil else { return }
    do { sink.send(try make()) } catch { log("secrets.frame encode-failed") }
  }

  private func changed() { onChange?() }
}
