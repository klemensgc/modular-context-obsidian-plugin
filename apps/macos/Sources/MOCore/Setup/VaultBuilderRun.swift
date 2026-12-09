// Przebieg budowniczego vaulta ze strony „Your vault” (WP-ENABLER §5.2, etap 2 zlecenie pkt 8) jako czysty automat:
//
//   Start → `builder prepare --json` (K-2) → `POST /api/projects/add {cwd: vault}` → dla kolejnych etapów z `plan.json`
//   (tylko te z decyzją `.run`) `POST /api/spawn {project, prompt-wskaźnik, provider: claude, name, target: auto,
//   confirm: true}` → dzwonek (`POST /api/watch {id, on: true}`), jeśli demon podał identyfikator wiersza → czekanie na
//   znacznik `.done` tego etapu → następny etap → koniec (liczby szkiców ze znaczników).
//   Stop = `builder stop` (plik STOP w vaulcie) i `POST /api/interrupt {id}` bieżącego agenta; Start wznawia (etapy
//   z istniejącym znacznikiem są pomijane, `builder prepare` usuwa stary STOP).
//
// Jeden agent naraz. Wynik o nieaktualnym `token` jest pomijany. Bez procesów, sieci i zegara: okno wykonuje efekty
// (silnik przez `SetupEngineClient`, HTTP przez `VaultBuilderClient`) i podaje wyniki z powrotem. Odczyt znaczników
// robi okno (co kilka sekund) i podaje zbiór gotowych etapów.
import Foundation

public enum VaultBuilderPhase: Equatable, Sendable {
  case idle
  case preparing
  case addingProject
  /// Żądanie spawn w drodze.
  case spawning(String)
  /// Agent etapu pracuje; czekamy na jego znacznik `.done`.
  case running(String)
  case stopped
  case finished
  case failed(VaultBuilderFailure)
}

public enum VaultBuilderFailure: Equatable, Sendable {
  /// `builder prepare` skończył się kodem ≠ 0 (12 = vault nie jest gotowy).
  case prepare(exit: Int32)
  /// `POST /api/projects/add` odrzucony albo demon niedostępny.
  case project(String)
  /// `POST /api/spawn` odrzucony (np. `rate-limit`, `no-host`).
  case spawn(String)
  /// Plan nie dał się zbudować w ciało żądania (zły `plan.json`).
  case plan(String)
}

public enum VaultBuilderInput: Equatable, Sendable {
  case start
  case prepareFinished(token: Int, exit: Int32)
  case projectAdded(token: Int, Result<String, VaultBuilderHTTPFailure>)
  case spawned(token: Int, Result<VaultBuilderSpawned, VaultBuilderHTTPFailure>)
  /// Etapy, których znacznik `.done` już jest (odczyt okna).
  case markers(Set<String>)
  case stop
}

/// Odpowiedź spawn w zakresie potrzebnym budowniczemu.
public struct VaultBuilderSpawned: Equatable, Sendable {
  /// Wiersz tablicy (`p:<view>:<n>`); nil, gdy agent wystartował w Terminal.app.
  public var rowID: String?

  public init(rowID: String?) { self.rowID = rowID }
}

/// Błąd HTTP w postaci do pokazania (kod `error` demona albo klasa transportu).
public struct VaultBuilderHTTPFailure: Error, Equatable, Sendable {
  public var code: String

  public init(_ code: String) { self.code = code }
}

public enum VaultBuilderEffect: Equatable, Sendable {
  case invokePrepare(token: Int)
  case invokeStop
  case projectsAdd(token: Int, body: Data)
  case spawn(token: Int, stage: String, body: Data)
  /// Dzwonek dla agenta budowniczego (widget otworzy się sam, gdy agent czeka).
  case watch(rowID: String)
  case interrupt(rowID: String)
}

public struct VaultBuilderRun: Equatable, Sendable {
  public let vault: String
  public let plan: VaultBuilderPlan
  public private(set) var consents: Set<SetupConsentID>
  public private(set) var fullDiskAccessOK: Bool
  public private(set) var phase: VaultBuilderPhase = .idle
  public private(set) var done: Set<String> = []
  public private(set) var project: String?
  /// Wiersz bieżącego agenta (do `interrupt`).
  public private(set) var rowID: String?
  /// Etapy wystartowane w tym przebiegu (kolejność = kolejność spawn).
  public private(set) var started: [String] = []
  private var token = 0

  public init(vault: String, plan: VaultBuilderPlan, consents: Set<SetupConsentID>, fullDiskAccessOK: Bool,
              done: Set<String> = []) {
    self.vault = vault
    self.plan = plan
    self.consents = consents
    self.fullDiskAccessOK = fullDiskAccessOK
    self.done = done
  }

  /// Decyzje dla listy etapów na stronie (z kropkami).
  public var decisions: [(VaultBuilderStage, VaultBuilderDecision)] {
    plan.decisions(consents: consents, fullDiskAccessOK: fullDiskAccessOK, isDone: { done.contains($0.id) })
  }

  public var isRunning: Bool {
    switch phase {
    case .preparing, .addingProject, .spawning, .running: return true
    default: return false
    }
  }

  /// Zmiana zgód albo dostępu przed startem (cofnięcie zgody działa od razu: kolejny etap tego źródła nie startuje).
  public mutating func update(consents: Set<SetupConsentID>, fullDiskAccessOK: Bool) {
    self.consents = consents
    self.fullDiskAccessOK = fullDiskAccessOK
  }

  public mutating func handle(_ input: VaultBuilderInput) -> [VaultBuilderEffect] {
    switch input {
    case .start:
      guard !isRunning else { return [] }
      token += 1
      started = []
      rowID = nil
      phase = .preparing
      return [.invokePrepare(token: token)]
    case let .prepareFinished(t, exit):
      guard t == token, phase == .preparing else { return [] }
      guard exit == 0 else { phase = .failed(.prepare(exit: exit)); return [] }
      if let p = project { return nextStage(project: p) }
      do {
        let body = try VaultBuilderPlan.projectsAddBody(vault: vault)
        phase = .addingProject
        return [.projectsAdd(token: t, body: body)]
      } catch {
        phase = .failed(.project("cwd"))
        return []
      }
    case let .projectAdded(t, r):
      guard t == token, phase == .addingProject else { return [] }
      switch r {
      case let .failure(f): phase = .failed(.project(f.code)); return []
      case let .success(id):
        guard VaultBuilderPlan.isProjectID(id) else { phase = .failed(.project("bad-project")); return [] }
        project = id
        return nextStage(project: id)
      }
    case let .spawned(t, r):
      guard t == token, case let .spawning(stage) = phase else { return [] }
      switch r {
      case let .failure(f):
        phase = .failed(.spawn(f.code))
        return []
      case let .success(s):
        rowID = s.rowID
        phase = .running(stage)
        return s.rowID.map { [.watch(rowID: $0)] } ?? []
      }
    case let .markers(ids):
      done = ids
      guard case let .running(stage) = phase, ids.contains(stage), let p = project else { return [] }
      rowID = nil
      return nextStage(project: p)
    case .stop:
      guard isRunning else { return [] }
      token += 1
      var fx: [VaultBuilderEffect] = [.invokeStop]
      if let r = rowID { fx.append(.interrupt(rowID: r)) }
      rowID = nil
      phase = .stopped
      return fx
    }
  }

  private mutating func nextStage(project: String) -> [VaultBuilderEffect] {
    guard let st = plan.nextStage(consents: consents, fullDiskAccessOK: fullDiskAccessOK,
                                  isDone: { done.contains($0.id) || started.contains($0.id) }) else {
      phase = .finished
      return []
    }
    do {
      let body = try VaultBuilderPlan.spawnBody(stage: st, project: project)
      started.append(st.id)
      phase = .spawning(st.id)
      return [.spawn(token: token, stage: st.id, body: body)]
    } catch {
      phase = .failed(.plan(st.id))
      return []
    }
  }

  // MARK: - liczby szkiców

  /// Suma liczb ze znaczników (ile powstało, ile pominięto, ile czeka na człowieka).
  public static func totals(_ markers: [VaultBuilderMarker]) -> VaultBuilderMarker {
    markers.reduce(VaultBuilderMarker(created: 0, skipped: 0, pending: 0)) {
      VaultBuilderMarker(created: $0.created + $1.created, skipped: $0.skipped + $1.skipped, pending: $0.pending + $1.pending)
    }
  }

  /// Zdanie pod etapem: „4 notes, 1 question for you” (te same słowa co liczniki „Review the drafts”).
  public static func line(_ m: VaultBuilderMarker) -> String {
    var s = m.created == 1 ? "1 note" : "\(m.created) notes"
    if m.skipped > 0 { s += ", \(m.skipped) skipped" }
    if m.pending > 0 { s += m.pending == 1 ? ", 1 question for you" : ", \(m.pending) questions for you" }
    return s
  }
}

// MARK: - HTTP

/// Trasy demona dla budowniczego (te same nagłówki co `CommanderClient`: `X-MC-Dock: 1`, JSON, bez `Origin`; tylko
/// 127.0.0.1 przez `DaemonPoster`). Klient nie ponawia żądań.
public final class VaultBuilderClient: @unchecked Sendable {
  public static let projectsAdd = "/api/projects/add"
  public static let spawn = "/api/spawn"
  public static let watch = "/api/watch"
  public static let interrupt = "/api/interrupt"

  let poster: DaemonPoster

  public init(poster: DaemonPoster) { self.poster = poster }

  /// `POST /api/projects/add` → `project.id`.
  public func addProject(body: Data, completion: @escaping @Sendable (Result<String, VaultBuilderHTTPFailure>) -> Void) {
    poster.postJSON(path: VaultBuilderClient.projectsAdd, body: body, timeoutMs: 10_000) { r in
      completion(VaultBuilderClient.decode(r) { o in
        guard let p = o["project"] as? [String: Any], let id = p["id"] as? String else { return nil }
        return id
      })
    }
  }

  /// `POST /api/spawn` (ciało z `VaultBuilderPlan.spawnBody`, zawsze `confirm: true`).
  public func spawn(body: Data, completion: @escaping @Sendable (Result<VaultBuilderSpawned, VaultBuilderHTTPFailure>) -> Void) {
    poster.postJSON(path: VaultBuilderClient.spawn, body: body, timeoutMs: 10_000) { r in
      completion(VaultBuilderClient.decode(r) { o in VaultBuilderSpawned(rowID: o["id"] as? String) })
    }
  }

  /// Dzwonek: `POST /api/watch {id, on: true}`. Wynik tylko do logu klasy (limit 5 nie blokuje budowniczego).
  public func watch(rowID: String, completion: @escaping @Sendable (Bool) -> Void = { _ in }) {
    guard let body = try? JSONSerialization.data(withJSONObject: ["id": rowID, "on": true], options: [.sortedKeys]) else {
      completion(false); return
    }
    poster.postJSON(path: VaultBuilderClient.watch, body: body, timeoutMs: 10_000) { r in
      if case let .response(status, _) = r { completion(status == 200) } else { completion(false) }
    }
  }

  /// `POST /api/interrupt {id}` (Esc w terminalu agenta).
  public func interrupt(rowID: String, completion: @escaping @Sendable (Bool) -> Void = { _ in }) {
    guard let body = try? VaultBuilderPlan.interruptBody(rowID: rowID) else { completion(false); return }
    poster.postJSON(path: VaultBuilderClient.interrupt, body: body, timeoutMs: 10_000) { r in
      if case let .response(status, _) = r { completion(status == 200) } else { completion(false) }
    }
  }

  static func decode<T>(_ r: LocalHTTPResult, _ f: ([String: Any]) -> T?) -> Result<T, VaultBuilderHTTPFailure> {
    switch r {
    case let .failed(timeout):
      return .failure(VaultBuilderHTTPFailure(timeout ? "timeout" : "unreachable"))
    case let .response(status, body):
      let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      if status == 200, let o, (o["ok"] as? Bool) != false, let v = f(o) { return .success(v) }
      let raw = o?["error"] as? String ?? ""
      let code = raw.count <= 40 && !raw.isEmpty && raw.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || $0 == "-" })
        ? raw : "http-\(status)"
      return .failure(VaultBuilderHTTPFailure(code))
    }
  }

  /// Zdanie dla człowieka przy błędzie trasy.
  public static func sentence(_ code: String) -> String {
    switch code {
    case "unreachable", "timeout": return "The agents service did not answer. Start it from the menu bar, then press Start again."
    case "rate-limit": return "modularOS started agents too quickly. Wait a minute, then press Start again."
    case "no-host": return "Obsidian with the modular-context plugin is not open. Open your vault in Obsidian, then press Start again."
    case "provider-unavailable": return "Claude Code was not found. Check Your Mac, then press Start again."
    case "agent-caller", "peer-unknown": return "The agents service did not trust this request. Quit and reopen modularOS."
    default: return "The agents service said no (\(code)). Press Start to try again."
    }
  }
}
