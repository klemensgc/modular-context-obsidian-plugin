// Sejf: ekran „activity” okna „secrets” — dziennik od najnowszych: kiedy (kolumna etykiet), zdanie (co, kto),
// szczegół przygaszony (katalog, tryb, pierwsze słowo polecenia). Bez wartości, bez pełnych poleceń i bez tekstu
// `reason` (dziennik ich nie ma). Szukanie pisaniem zostaje na liście sekretów; tu ostatnie wpisy.
import MOCore
import SwiftUI

extension VaultScreens {
  static let activityLimit = 60

  static func activity(_ m: VaultWindowModel) -> VaultLayout {
    let c = m.controller
    let entries = Array(c.journal.entries.reversed().prefix(activityLimit))
    var items: [VaultItem] = []
    if entries.isEmpty { items.append(.part(.note(VaultCopy.noActivity, .value))) }
    // Dzień jako nagłówek grupy, w kolumnie etykiet sama godzina.
    var day: String?
    for e in entries {
      let d = date(e.at)
      if d != day { items.append(.part(.title(d))); day = d }
      items.append(.part(.entry(time(e.at), sentence(e, c), detail(e))))
    }
    let value = c.journal.entries.count == 1 ? "1 entry" : "\(c.journal.entries.count) entries"
    return VaultLayout(header: WindowHeader(path: [windowName, "activity"], value: value), items: items)
  }

  /// Zdanie jak w makiecie: „GITHUB_TOKEN used by Claude Code · pid 4312”.
  static func sentence(_ e: VaultJournalEntry, _ c: VaultController) -> String {
    let names = e.records.map { c.store.record($0)?.name ?? "a deleted secret" }.joined(separator: ", ")
    // Nigdy sama etykieta z katalogu (katalog o nazwie „You” nie może udawać właściciela).
    let who = VaultCopy.actor(e.subject)
    var s: String
    switch e.event {
    case .imported: return "imported " + (e.note ?? "")
    case .use: s = names + " used by " + who
    case .asked: s = names + " asked by " + who
    case .allowed: s = names + " " + VaultCopy.event(e) + " for " + who
    case .denied: s = names + " denied to " + who
    case .refused: return "request refused · " + who
    default: s = names + " " + VaultCopy.event(e)
    }
    if e.mode == "print" && (e.event == .use || e.event == .allowed) { s += " · " + VaultCopy.tagPrinted.lowercased() }
    return s
  }

  static func detail(_ e: VaultJournalEntry) -> String {
    [VaultCopy.actorDetail(e.subject), e.mode, e.cmd].compactMap { $0 }.joined(separator: " · ")
  }

  static func time(_ t: Int64) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
    return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
  }

  static func date(_ t: Int64) -> String {
    let f = DateFormatter(); f.dateFormat = "d MMM yyyy"; f.locale = Locale(identifier: "en_US_POSIX")
    return f.string(from: Date(timeIntervalSince1970: TimeInterval(t))).lowercased()
  }
}
