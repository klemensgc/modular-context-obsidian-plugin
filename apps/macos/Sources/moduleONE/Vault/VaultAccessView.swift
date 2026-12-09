// Sejf: ekran „access” okna „secrets” — aktywne dzierżawy jako wiersze (nazwy sekretów, po prawej czas do końca;
// w pomocy wiersza z fokusem w całości: kto, zakres, użycia, katalog), Enter cofa (zmniejszenie dostępu bez
// potwierdzenia), „revoke all” pod spodem. Niżej oczekujące prośby: tylko podgląd, zgoda wyłącznie pod wcięciem.
import MOCore
import SwiftUI

extension VaultScreens {
  static func access(_ m: VaultWindowModel) -> VaultLayout {
    let c = m.controller
    let now = c.now_()
    let grants = c.activeGrants.sorted { $0.expiresAt < $1.expiresAt }
    var items: [VaultItem] = []
    if grants.isEmpty { items.append(.part(.note(VaultCopy.noAccess, .value))) }
    for g in grants {
      let names = g.records.compactMap { c.store.record($0)?.name }.joined(separator: " ")
      let who = [VaultCopy.actor(g.subject), VaultCopy.scope(g.scope).lowercased(), g.reveal ? VaultCopy.allowOnce.lowercased() : nil,
                 VaultCopy.uses(g.uses, max: g.maxUses)].compactMap { $0 }.joined(separator: " · ")
      // Pomoc: kto i zakres w całości, katalog pełną ścieżką; nazwy powtórzone tylko, gdy wiersz mógł je uciąć.
      let place = [g.subject.label.map { "“\($0)”" }, g.subject.cwd.map { ($0 as NSString).abbreviatingWithTildeInPath }]
        .compactMap { $0 }.joined(separator: " · ")
      let help = [names.count > 30 ? names : nil, who, place.isEmpty ? nil : place].compactMap { $0 }.joined(separator: "\n")
      items.append(.row(VaultRow("grant:" + g.id, names, value: VaultCopy.left(g.expiresAt - now), name: true, help: help,
                                 verb: "revoke")))
    }
    if grants.count > 1 {
      items.append(.row(VaultRow("revokeAll", VaultCopy.revokeAll.lowercased(), value: "\(grants.count) active", verb: "revoke all")))
    }
    if !c.pending.isEmpty {
      items += [.part(.gap), .part(.title(VaultCopy.waiting.lowercased()))]
      for r in c.pending {
        items.append(.part(.sign("?", r.names.joined(separator: " "), .waiting)))
        items.append(.part(.note(VaultCopy.askSource(r.subject) + " · answer under the notch", .value)))
      }
    }
    let value = grants.isEmpty ? (c.pending.isEmpty ? "none" : "\(c.pending.count) waiting") : "\(grants.count) active"
    return VaultLayout(header: WindowHeader(path: [windowName, "access"], value: value), items: items,
                       fallback: grants.first.map { "grant:" + $0.id })
  }
}
