// Sejf: lista sekretów i ekran sekretu w oknie „secrets” (jedna kolumna). Lista bez wartości: nazwa (krój nazwy),
// po prawej znacznik albo rodzaj i „last used”; szukanie pisaniem po nazwie i etykiecie; pod listą „add a secret”
// i sekcje (access, activity, import, settings). Sekret: fakty (rodzaj, etykiety, ostatnie użycie, agenci, wypisanie,
// najdłuższy dostęp), „show value” i „copy value” po Touch ID albo haśle konta (show: 30 s; copy: schowek czyszczony po
// 60 s, jeśli wciąż ta wartość), „edit”, „delete” rozważnie (⌘↵ albo drugi klik; pełna nazwa w pomocy wiersza).
import AppKit
import LocalAuthentication
import MOCore
import SwiftUI

enum VaultOwnerCheck {
  /// Touch ID albo hasło konta. W uprzęży nie wołane.
  static func confirm(_ done: @escaping (Bool) -> Void) {
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { done(false); return }
    ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: VaultCopy.touchIDReason) { ok, _ in
      DispatchQueue.main.async { done(ok) }
    }
  }

  /// Schowek: wartość znika po 60 s, jeśli nikt w międzyczasie niczego nie skopiował.
  static func copy(_ value: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(value, forType: .string)
    let count = pb.changeCount
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
      if pb.changeCount == count { pb.clearContents() }
    }
  }
}

/// Treść ekranów okna i akcje wierszy.
enum VaultScreens {
  static let windowName = "secrets"

  static func layout(_ m: VaultWindowModel) -> VaultLayout {
    switch m.screen {
    case .list: return list(m)
    case let .record(id): return record(m, id)
    case .add, .edit: return VaultEditForm.layout(m)
    case .access: return access(m)
    case .activity: return activity(m)
    case .importing: return VaultImportScreen.layout(m)
    case .settings: return settings(m)
    }
  }

  static func perform(_ id: String, _ m: VaultWindowModel) {
    if id.hasPrefix("rec:") { m.screen = .record(String(id.dropFirst(4))); return }
    if id.hasPrefix("grant:") { m.controller.revoke(String(id.dropFirst(6))); return }
    if id.hasPrefix("set:") { setting(id, m); return }
    if id.hasPrefix("imp:") { VaultImportScreen.perform(id, m); return }
    if id.hasPrefix("f:") { VaultEditForm.perform(id, m); return }
    switch id {
    case "add": m.form = VaultFormState(); m.screen = .add
    case "sec:access": m.screen = .access
    case "sec:activity": m.screen = .activity
    case "sec:import": m.screen = .importing
    case "sec:settings": m.screen = .settings
    case "revokeAll": m.controller.revokeAll()
    case "show", "copy", "edit", "delete": recordAction(id, m)
    default: break
    }
  }

  /// Stan funkcji w nagłówku i zdanie nad listą (wyłączona to nie awaria usługi).
  static func banner(_ c: VaultController) -> String? {
    if !c.settings.enabled { return VaultCopy.turnedOff }
    if c.connection != .ready { return VaultCopy.notRunning }
    return nil
  }

  // MARK: lista

  static func list(_ m: VaultWindowModel) -> VaultLayout {
    let c = m.controller
    let rows = c.store.records.filter { VaultFind.matches(name: $0.name, labels: $0.labels, query: m.find) }
      .sorted { $0.name.lowercased() < $1.name.lowercased() }
    let count = c.store.records.count
    var value = count == 1 ? "1 secret" : "\(count) secrets"
    if !c.settings.enabled { value = "off" }
    if !m.find.isEmpty { value = "find " + m.find }
    var items: [VaultItem] = []
    if let b = banner(c) { items += [.part(.sign("!", b, .waiting)), .part(.gap)] }
    if count == 0 { items.append(.part(.note(VaultCopy.emptyList, .value))) }
    if count > 0, rows.isEmpty { items.append(.part(.note("Nothing matches “\(m.find)”.", .value))) }
    let now = c.now_()
    for r in rows {
      items.append(.row(VaultRow("rec:" + r.id, r.name, value: tag(r, now: now).0, tone: tag(r, now: now).1, name: true,
                                 verb: "open")))
    }
    if m.find.isEmpty {
      items.append(.row(VaultRow("add", VaultCopy.addSecret.lowercased(), verb: "add", mark: "›")))
      items.append(.part(.gap))
      let active = c.activeCount, waiting = c.pending.count
      var acc = active == 0 ? "none" : "\(active) active"
      if waiting > 0 { acc += " · \(waiting) waiting" }
      items.append(.row(VaultRow("sec:access", "access", value: acc, tone: waiting > 0 ? .waiting : .value, verb: "open")))
      items.append(.row(VaultRow("sec:activity", "activity", value: c.journal.entries.last.map { ago($0.at, now: now) } ?? "",
                                 verb: "open")))
      items.append(.row(VaultRow("sec:import", "import", value: "1Password, Bitwarden", verb: "open")))
      items.append(.row(VaultRow("sec:settings", "settings", value: c.settings.enabled ? "on" : "off", verb: "open")))
    }
    return VaultLayout(header: WindowHeader(path: [windowName], value: value), items: items,
                       fallback: rows.first.map { "rec:" + $0.id } ?? "add")
  }

  /// Znacznik po prawej: najpierw to, co odbiera agentom albo ostrzega, potem rodzaj i ostatnie użycie.
  static func tag(_ r: VaultRecord, now: Int64) -> (String, VaultRow.Tone) {
    if r.printedAt != nil { return (VaultCopy.tagPrinted.lowercased(), .waiting) }
    if !r.agents { return (VaultCopy.tagAgentsOff.lowercased(), .muted) }
    if r.reveal == .never { return (VaultCopy.tagNeverPrint.lowercased(), .value) }
    return (kind(r.kind) + " · " + (r.lastUsedAt.map { ago($0, now: now) } ?? "never used"), .value)
  }

  // MARK: sekret

  static func record(_ m: VaultWindowModel, _ id: String) -> VaultLayout {
    let c = m.controller
    guard let r = c.store.record(id) else {
      return VaultLayout(header: WindowHeader(path: [windowName, "deleted"]),
                         items: [.part(.note(VaultCopy.error(.notFound), .value))])
    }
    let now = c.now_()
    var items: [VaultItem] = [
      .part(.fact("kind", kind(r.kind), .value)),
    ]
    if !r.labels.isEmpty { items.append(.part(.fact("labels", r.labels.map { "@" + $0 }.joined(separator: " "), .value))) }
    items.append(.part(.fact(VaultCopy.lastUsed, r.lastUsedAt.map { ago($0, now: now) } ?? VaultCopy.never, .value)))
    items.append(.part(.fact("agents", r.agents ? "can ask" : "off", r.agents ? .value : .muted)))
    items.append(.part(.fact("printing", r.reveal == .never ? "never" : "asks first", .value)))
    items.append(.part(.fact("longest", VaultCopy.duration(r.maxTtl), .value)))
    if r.printedAt != nil { items.append(.part(.fact("printed", "yes, the value was in a conversation", .waiting))) }
    if let v = m.shown[id] { items += [.part(.gap), .part(.secret(v))] }
    items.append(.part(.gap))
    items.append(.row(VaultRow("show", m.shown[id] == nil ? "show value" : "hide value", value: m.shown[id] == nil ? "Touch ID" : "",
                               verb: m.shown[id] == nil ? "show" : "hide")))
    items.append(.row(VaultRow("copy", "copy value", value: "Touch ID", verb: "copy")))
    items.append(.row(VaultRow("edit", "edit", verb: "edit")))
    items.append(.row(VaultRow("delete", "delete", tone: .failed, deliberate: true, help: VaultCopy.deleteConfirm(r.name),
                               verb: "delete")))
    return VaultLayout(header: WindowHeader(path: [windowName, r.name]), items: items, fallback: "show")
  }

  static func recordAction(_ id: String, _ m: VaultWindowModel) {
    guard case let .record(rid) = m.screen, let r = m.controller.store.record(rid) else { return }
    let c = m.controller
    switch id {
    case "show":
      if m.shown[rid] != nil { m.shown[rid] = nil; return }
      m.ownerCheck { [weak m] ok in
        guard let m, ok, let v = c.valuesForOwner(rid).flatMap({ primary($0) }) else { return }
        m.shown[rid] = v
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak m] in m?.shown[rid] = nil }
      }
    case "copy":
      m.ownerCheck { [weak m] ok in
        guard let m, ok, let v = c.valuesForOwner(rid).flatMap({ primary($0) }) else { return }
        VaultOwnerCheck.copy(v)
        m.note = (VaultCopy.copied, .value)
      }
    case "edit":
      m.form = VaultFormState(record: r.id, name: r.name, kind: r.kind, labels: r.labels.joined(separator: " "),
                              agents: r.agents, neverPrint: r.reveal == .never, maxTtl: r.maxTtl)
      m.screen = .edit(r.id)
    case "delete":
      if c.delete(r.id) {
        m.shown[rid] = nil
        m.screen = .list
        m.note = ("Deleted " + r.name + ".", .value)
      } else {
        m.note = (VaultCopy.error(.storeFailed), .failed)
      }
    default: break
    }
  }

  /// Rodzaj małą literą (nazwa własna „API” zostaje).
  static func kind(_ k: VaultKind) -> String { k == .apiKey ? VaultCopy.kindLabel(k) : VaultCopy.kindLabel(k).lowercased() }

  /// Pierwsze pole rekordu (value / password / text).
  static func primary(_ v: [String: String]) -> String? {
    v["value"] ?? v["password"] ?? v["text"]
  }

  static func ago(_ t: Int64, now: Int64 = Int64(Date().timeIntervalSince1970)) -> String {
    let d = now - t
    if d < 60 { return "just now" }
    if d < 3600 { return "\(d / 60) min ago" }
    if d < 86_400 { return "\(d / 3600) h ago" }
    return "\(d / 86_400) d ago"
  }
}
