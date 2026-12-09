// Sejf: ramki aplikacja → usługa na stdin (kontrakt §2, wzór `RemoteFrames`). NDJSON, jedna linia, ≤ 256 KB, `v:1`.
// Żadna ramka nie niesie jawnej wartości: spis bez wartości, dzierżawy bez wartości, `sealed` = szyfrogram.
import Foundation

public enum VaultFrames {
  /// `{t:"vault.hello", v:1, key}` — klucz HMAC odpowiedzi `sync`, nowy na każde uruchomienie usługi.
  public static func hello(key: Data) throws -> Data {
    struct F: Encodable { let t = "vault.hello"; let v = 1; let key: String }
    return try RemoteFrames.line(F(key: B64URL.encode(key)))
  }

  struct Item: Encodable {
    let id: String; let name: String; let kind: String; let fields: [String]; let labels: [String]
    let reveal: String; let maxTtl: Int; let opRefs: [String]
  }

  public static func catalog(n: Int64, items: [VaultRecord], truncated: Bool) throws -> Data {
    struct F: Encodable { let t = "vault.catalog"; let v = 1; let n: Int64; let items: [Item]; let truncated: Bool }
    let its = items.map { Item(id: $0.id, name: $0.name, kind: $0.kind.rawValue, fields: $0.fields, labels: $0.labels,
                               reveal: $0.reveal.rawValue, maxTtl: min($0.maxTtl, VaultLimits.maxGrantSec), opRefs: $0.opRefs) }
    return try RemoteFrames.line(F(n: n, items: its, truncated: truncated))
  }

  struct WireSubject: Encodable {
    let kind: String; let agent: String?; let pid: Int32; let startedAt: Int64; let label: String?
    func encode(to enc: Encoder) throws {
      enum K: String, CodingKey { case kind, agent, pid, startedAt, label }
      var c = enc.container(keyedBy: K.self)
      try c.encode(kind, forKey: .kind); try c.encode(agent, forKey: .agent); try c.encode(pid, forKey: .pid)
      try c.encode(startedAt, forKey: .startedAt); try c.encode(label, forKey: .label)
    }
  }

  struct WireGrant: Encodable {
    let id: String; let records: [String]; let scope: String; let reveal: Bool; let subject: WireSubject
    let project: String?; let createdAt: Int64; let expiresAt: Int64; let maxUses: Int?; let uses: Int
    func encode(to enc: Encoder) throws {
      enum K: String, CodingKey { case id, records, scope, reveal, subject, project, createdAt, expiresAt, maxUses, uses }
      var c = enc.container(keyedBy: K.self)
      try c.encode(id, forKey: .id); try c.encode(records, forKey: .records); try c.encode(scope, forKey: .scope)
      try c.encode(reveal, forKey: .reveal); try c.encode(subject, forKey: .subject); try c.encode(project, forKey: .project)
      try c.encode(createdAt, forKey: .createdAt); try c.encode(expiresAt, forKey: .expiresAt)
      try c.encode(maxUses, forKey: .maxUses); try c.encode(uses, forKey: .uses)
    }
  }

  /// `{t:"vault.grants", v:1, n, state, grants[]}` — pełna podmiana lustra. Dzierżawa dłuższa niż sufit nie wychodzi.
  public static func grants(n: Int64, paused: Bool, grants: [VaultGrant]) throws -> Data {
    struct F: Encodable { let t = "vault.grants"; let v = 1; let n: Int64; let state: String; let grants: [WireGrant] }
    let gs = grants.filter { $0.ttl > 0 && $0.ttl <= Int64(VaultLimits.maxGrantSec) }.map {
      WireGrant(id: $0.id, records: $0.records, scope: $0.scope.rawValue, reveal: $0.reveal,
                subject: WireSubject(kind: $0.subject.kind.rawValue, agent: $0.subject.agent, pid: $0.subject.pid,
                                     startedAt: $0.subject.startedAt, label: $0.subject.label),
                project: $0.project, createdAt: $0.createdAt, expiresAt: $0.expiresAt, maxUses: $0.maxUses, uses: $0.uses)
    }
    return try RemoteFrames.line(F(n: n, state: paused ? "paused" : "ready", grants: gs))
  }

  public static func decision(requestId: String, granted: Bool, grantId: String?, unverified: Bool = false) throws -> Data {
    struct F: Encodable {
      let requestId: String; let decision: String; let grantId: String?
      func encode(to enc: Encoder) throws {
        enum K: String, CodingKey { case t, v, requestId, decision, grantId }
        var c = enc.container(keyedBy: K.self)
        try c.encode("vault.decision", forKey: .t); try c.encode(1, forKey: .v)
        try c.encode(requestId, forKey: .requestId); try c.encode(decision, forKey: .decision)
        if let grantId { try c.encode(grantId, forKey: .grantId) }
      }
    }
    return try RemoteFrames.line(F(requestId: requestId, decision: granted ? "granted" : (unverified ? "unverified" : "denied"), grantId: grantId))
  }

  public static func sealed(useId: String, _ s: VaultSealed, usesLeft: [String: Int?]) throws -> Data {
    struct F: Encodable {
      let useId: String; let s: VaultSealed; let usesLeft: [String: Int?]
      func encode(to enc: Encoder) throws {
        enum K: String, CodingKey { case t, v, useId, ok, epk, nonce, box, usesLeft }
        struct Dyn: CodingKey { var stringValue: String; var intValue: Int? { nil }; init(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { nil } }
        var c = enc.container(keyedBy: K.self)
        try c.encode("vault.sealed", forKey: .t); try c.encode(1, forKey: .v); try c.encode(useId, forKey: .useId)
        try c.encode(true, forKey: .ok); try c.encode(s.epk, forKey: .epk); try c.encode(s.nonce, forKey: .nonce)
        try c.encode(s.box, forKey: .box)
        var u = c.nestedContainer(keyedBy: Dyn.self, forKey: .usesLeft)
        for (k, v) in usesLeft { try u.encode(v, forKey: Dyn(stringValue: k)) }
      }
    }
    return try RemoteFrames.line(F(useId: useId, s: s, usesLeft: usesLeft))
  }

  public static func sealedError(useId: String, _ e: VaultSealRefusal) throws -> Data {
    struct F: Encodable { let t = "vault.sealed"; let v = 1; let useId: String; let ok = false; let error: String }
    return try RemoteFrames.line(F(useId: useId, error: e.rawValue))
  }
}
