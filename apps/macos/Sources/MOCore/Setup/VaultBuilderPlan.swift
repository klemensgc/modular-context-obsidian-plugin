// Budowniczy vaulta (WP-ENABLER §5.2, §5.3, §7 pkt 7): `_claude/budowniczy/plan.json` → etapy przy danych zgodach
// → ciała `POST /api/spawn` zgodne z walidacją demona (`core/packages/shared/src/dock/projects-contract.ts`:
// prompt ≤ 2000 punktów kodowych, bez znaków sterujących i znaków kierunku, nie od „-”; nazwa ≤ 48; `confirm: true`)
// oraz odczyt znaczników `.done` (trzy liczby: ile powstało, ile pominięto, ile czeka na człowieka).
//
// Ostrzej niż demon: prompt musi być jednym wierszem już w pliku (demon zamienia `\n` na spację; tu wielowierszowy
// prompt jest błędem planu, bo `plan.json` obiecuje jeden wiersz), a prompt etapu w `plan.json` ma ≤ 300 znaków.
// `consents` etapu to lista „którakolwiek z”: pusta = etap zawsze (Interview), [d.gmail, d.calendar] = poczta albo
// kalendarz. Etap WhatsApp startuje dopiero przy zielonym `fda`; Weave tylko, gdy biegł choć jeden etap ze źródłem.
import Foundation

public struct VaultBuilderStage: Equatable, Sendable {
  public var id: String
  /// Nazwa agenta w widgecie (≤ 48).
  public var agent: String
  /// Wystarczy jedna z nich (pusta lista = zawsze).
  public var consents: [SetupConsentID]
  /// Prompt-wskaźnik („Read _claude/budowniczy/02-files.md and follow it exactly.”).
  public var prompt: String
  /// Ścieżka znacznika końca względem vaulta.
  public var done: String
}

public enum VaultBuilderPlanError: Error, Equatable, Sendable {
  case notJSON
  case noStages
  case badStage(index: Int, field: String)
  case duplicateID(String)
}

/// Decyzja dla jednego etapu.
public enum VaultBuilderDecision: Equatable, Sendable {
  case run
  case alreadyDone
  case skipNoConsent
  /// WhatsApp bez pełnego dostępu do dysku.
  case skipNeedsFullDiskAccess
  /// Weave bez żadnego etapu ze źródłem.
  case skipNothingToWeave
}

public struct VaultBuilderMarker: Equatable, Sendable {
  public var created: Int
  public var skipped: Int
  public var pending: Int

  public init(created: Int, skipped: Int, pending: Int) {
    self.created = created
    self.skipped = skipped
    self.pending = pending
  }

  /// Pierwsze trzy liczby całkowite w pliku (separatory dowolne). Mniej niż trzy = nil.
  public static func parse(_ s: String) -> VaultBuilderMarker? {
    var nums: [Int] = []
    var cur = ""
    for ch in s + " " {
      if ch.isASCII && ch.isNumber { cur.append(ch) } else if !cur.isEmpty {
        if let n = Int(cur.prefix(9)) { nums.append(n) }
        cur = ""
        if nums.count == 3 { break }
      }
    }
    guard nums.count == 3 else { return nil }
    return VaultBuilderMarker(created: nums[0], skipped: nums[1], pending: nums[2])
  }
}

/// Błąd budowania ciała `POST /api/spawn` (pole jak `field` w odpowiedzi demona 400 `bad-request`).
public enum VaultSpawnError: Error, Equatable, Sendable {
  case badField(String)
}

public struct VaultBuilderPlan: Equatable, Sendable {
  public static let stagePromptMax = 300
  public static let spawnPromptMax = 2000
  public static let agentNameMax = 48
  /// Plik zatrzymania (§5.2), względem vaulta.
  public static let stopFile = "_claude/budowniczy/stan/STOP"
  public static let planFile = "_claude/budowniczy/plan.json"

  public private(set) var stages: [VaultBuilderStage]

  public init(stages: [VaultBuilderStage]) { self.stages = stages }

  /// `plan.json`: tablica etapów albo obiekt z polem `stages` (albo `etapy`).
  public static func decode(_ data: Data) throws -> VaultBuilderPlan {
    guard let any = try? JSONSerialization.jsonObject(with: data, options: []) else { throw VaultBuilderPlanError.notJSON }
    let list: [Any]
    if let a = any as? [Any] { list = a }
    else if let o = any as? [String: Any], let a = (o["stages"] ?? o["etapy"]) as? [Any] { list = a }
    else { throw VaultBuilderPlanError.noStages }
    guard !list.isEmpty else { throw VaultBuilderPlanError.noStages }
    var out: [VaultBuilderStage] = []
    var ids = Set<String>()
    for (i, el) in list.enumerated() {
      guard let o = el as? [String: Any] else { throw VaultBuilderPlanError.badStage(index: i, field: "stage") }
      func s(_ k: String) throws -> String {
        guard let v = o[k] as? String else { throw VaultBuilderPlanError.badStage(index: i, field: k) }
        return v
      }
      let id = try s("id"), agent = try s("agent"), prompt = try s("prompt"), done = try s("done")
      guard !id.isEmpty, !SetupFolderRule.hasBadCharacters(id) else { throw VaultBuilderPlanError.badStage(index: i, field: "id") }
      guard ids.insert(id).inserted else { throw VaultBuilderPlanError.duplicateID(id) }
      guard (try? normalizeName(agent)) != nil else { throw VaultBuilderPlanError.badStage(index: i, field: "agent") }
      guard prompt.unicodeScalars.count <= stagePromptMax, (try? normalizePrompt(prompt)) != nil else {
        throw VaultBuilderPlanError.badStage(index: i, field: "prompt")
      }
      guard isSafeRelative(done) else { throw VaultBuilderPlanError.badStage(index: i, field: "done") }
      let raw = (o["consents"] as? [Any]) ?? []
      var cs: [SetupConsentID] = []
      for c in raw {
        guard let str = c as? String, let id = SetupConsentID(rawValue: str), id.group == .data else {
          throw VaultBuilderPlanError.badStage(index: i, field: "consents")
        }
        cs.append(id)
      }
      out.append(VaultBuilderStage(id: id, agent: agent, consents: cs, prompt: prompt, done: done))
    }
    return VaultBuilderPlan(stages: out)
  }

  /// Etapy po kolei z decyzją. `isDone` mówi, czy znacznik etapu istnieje (wstrzykiwane).
  /// Etap „weave” rozpoznajemy po `id` kończącym się na „weave”.
  public func decisions(consents: Set<SetupConsentID>, fullDiskAccessOK: Bool,
                        isDone: (VaultBuilderStage) -> Bool) -> [(VaultBuilderStage, VaultBuilderDecision)] {
    var sourceRan = false
    var out: [(VaultBuilderStage, VaultBuilderDecision)] = []
    for st in stages {
      let weave = st.id.lowercased().hasSuffix("weave")
      let d: VaultBuilderDecision
      if isDone(st) {
        d = .alreadyDone
        if !st.consents.isEmpty { sourceRan = true }
      } else if weave {
        d = sourceRan ? .run : .skipNothingToWeave
      } else if !st.consents.isEmpty && !st.consents.contains(where: consents.contains) {
        d = .skipNoConsent
      } else if st.consents.contains(.whatsapp) && !st.consents.contains(where: { $0 != .whatsapp && consents.contains($0) })
                  && !fullDiskAccessOK {
        d = .skipNeedsFullDiskAccess
      } else {
        d = .run
        if !st.consents.isEmpty { sourceRan = true }
      }
      out.append((st, d))
    }
    return out
  }

  /// Następny etap do startu (etapy idą po kolei, jeden agent naraz).
  public func nextStage(consents: Set<SetupConsentID>, fullDiskAccessOK: Bool,
                        isDone: (VaultBuilderStage) -> Bool) -> VaultBuilderStage? {
    decisions(consents: consents, fullDiskAccessOK: fullDiskAccessOK, isDone: isDone).first { $0.1 == .run }?.0
  }

  // MARK: - ciała tras demona

  /// `POST /api/spawn` dla etapu. `project` = id z `POST /api/projects/add` (`p_` albo `g_` + 8 hex).
  public static func spawnBody(stage: VaultBuilderStage, project: String,
                               target: String = "auto") throws -> Data {
    try spawnBody(project: project, prompt: stage.prompt, name: stage.agent, target: target)
  }

  public static func spawnBody(project: String, prompt: String, name: String, target: String = "auto") throws -> Data {
    guard isProjectID(project) else { throw VaultSpawnError.badField("project") }
    guard ["auto", "obsidian", "terminal"].contains(target) else { throw VaultSpawnError.badField("target") }
    let p: String
    do { p = try normalizePrompt(prompt) } catch { throw VaultSpawnError.badField("prompt") }
    let n: String
    do { n = try normalizeName(name) } catch { throw VaultSpawnError.badField("name") }
    let o: [String: Any] = ["project": project, "prompt": p, "provider": "claude", "name": n, "target": target,
                            "confirm": true]
    return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])
  }

  /// `POST /api/projects/add` (vault jako projekt).
  public static func projectsAddBody(vault: String) throws -> Data {
    guard vault.hasPrefix("/"), !SetupFolderRule.hasBadCharacters(vault) else { throw VaultSpawnError.badField("cwd") }
    return try JSONSerialization.data(withJSONObject: ["cwd": vault], options: [.sortedKeys, .withoutEscapingSlashes])
  }

  /// `POST /api/interrupt` (Stop w kreatorze, po zapisie pliku STOP).
  public static func interruptBody(rowID: String) throws -> Data {
    guard !rowID.isEmpty, rowID.count <= 128, !SetupFolderRule.hasBadCharacters(rowID) else {
      throw VaultSpawnError.badField("id")
    }
    return try JSONSerialization.data(withJSONObject: ["id": rowID], options: [.sortedKeys])
  }

  public static func isProjectID(_ s: String) -> Bool {
    let u = Array(s.utf8)
    guard u.count == 10, u[0] == UInt8(ascii: "p") || u[0] == UInt8(ascii: "g"), u[1] == UInt8(ascii: "_") else { return false }
    return u[2...].allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  /// Prompt: jeden wiersz, po obcięciu spacji niepusty, ≤ 2000 punktów kodowych, bez znaków sterujących
  /// (także tabulatora) i znaków kierunku, nie od „-”.
  public static func normalizePrompt(_ raw: String) throws -> String {
    guard !raw.contains("\n"), !raw.contains("\r") else { throw VaultSpawnError.badField("prompt") }
    let v = raw.trimmingCharacters(in: .whitespaces)
    guard !v.isEmpty, !SetupFolderRule.hasBadCharacters(v), !v.hasPrefix("-"),
          v.unicodeScalars.count <= spawnPromptMax else { throw VaultSpawnError.badField("prompt") }
    return v
  }

  /// Nazwa agenta: jak `normalizeProjectName` demona (≤ 48 punktów kodowych).
  public static func normalizeName(_ raw: String) throws -> String {
    guard !SetupFolderRule.hasBadCharacters(raw) else { throw VaultSpawnError.badField("name") }
    let v = raw.trimmingCharacters(in: .whitespaces)
    guard !v.isEmpty, !v.hasPrefix("-"), v.unicodeScalars.count <= agentNameMax else {
      throw VaultSpawnError.badField("name")
    }
    return v
  }

  /// Ścieżka znacznika: względna, wewnątrz `_claude/budowniczy/`, bez `..`.
  static func isSafeRelative(_ p: String) -> Bool {
    guard !p.isEmpty, !p.hasPrefix("/"), !SetupFolderRule.hasBadCharacters(p) else { return false }
    let parts = p.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else { return false }
    return p.hasPrefix("_claude/budowniczy/")
  }

  // MARK: - znaczniki

  /// Znacznik etapu (`read` wstrzykiwane: ścieżka absolutna → treść albo nil).
  public static func marker(vault: String, stage: VaultBuilderStage,
                            read: (String) -> String?) -> VaultBuilderMarker? {
    let base = vault.hasSuffix("/") ? String(vault.dropLast()) : vault
    return read(base + "/" + stage.done).flatMap(VaultBuilderMarker.parse)
  }
}
