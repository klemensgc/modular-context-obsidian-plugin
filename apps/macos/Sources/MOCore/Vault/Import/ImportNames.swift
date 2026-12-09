// Nazwy rekordów z importu (projekt.md §f pkt 3, 5): „GitHub — personal” → GITHUB_PERSONAL, pole z pozycji →
// POZYCJA_POLE, kolizje → _2, _3…, odwołania op://Sejf/Pozycja/pole. Reguła nazwy i propozycja z tytułu pochodzą
// z `VaultNames` (pakiet 2A): litera na początku, najwyżej 64 znaki.
import Foundation

public enum ImportNames {
  /// Nazwa bazowa z tytułu (i opcjonalnie nazwy pola). Ł/ł, których Foundation nie składa, zamieniane na L.
  public static func base(title: String, field: String? = nil) -> String {
    let joined = (field.map { "\(title) \($0)" } ?? title).replacingOccurrences(of: "Ł", with: "L")
      .replacingOccurrences(of: "ł", with: "l")
    return VaultNames.suggest(from: joined)
  }

  public static func isValid(_ name: String) -> Bool { VaultNames.validName(name) }

  /// Pierwsza wolna: base, base_2, base_3… względem `taken` (bez wielkości liter); z sufiksem nadal ≤ 64 znaki.
  public static func unique(_ base: String, taken: Set<String>) -> String {
    var namer = Namer(taken: taken)
    return namer.next(base)
  }

  /// Nadawanie nazw całej liście w czasie liniowym (szlif A4): zbiór zajętych liczony raz, a dla każdej bazy
  /// pamiętany następny sufiks — 20 000 pozycji o tym samym tytule nie robi już setek milionów porównań.
  public struct Namer {
    private var lower: Set<String>
    private var nextSuffix: [String: Int] = [:]
    public init(taken: Set<String>) { lower = Set(taken.map { $0.lowercased() }) }
    public mutating func next(_ base: String) -> String {
      let key = base.lowercased()
      if !lower.contains(key) { lower.insert(key); return base }
      var n = nextSuffix[key] ?? 2
      while true {
        let suffix = "_\(n)"
        var head = String(base.prefix(64 - suffix.count))
        while head.hasSuffix("_") { head.removeLast() }
        let name = head + suffix
        n += 1
        if !lower.contains(name.lowercased()) {
          nextSuffix[key] = n
          lower.insert(name.lowercased())
          return name
        }
      }
    }
  }

  /// `op://Sejf/Pozycja/pole` albo nil, gdy któraś część ma ukośnik lub znak sterujący (odwołanie byłoby niejednoznaczne).
  public static func opRef(vault: String?, item: String, field: String) -> String? {
    guard let vault, !vault.isEmpty, !item.isEmpty, !field.isEmpty else { return nil }
    // Ukośnik → niejednoznaczne. Znak sterujący, formatujący albo biały inny niż zwykła spacja → `mo` takiego
    // odwołania nie przyjmie (refs.ts), więc zapis byłby martwy. Zwykła spacja w środku jest dozwolona po obu stronach.
    for p in [vault, item, field] where p.contains("/") || p != p.trimmingCharacters(in: .whitespaces)
      || p.unicodeScalars.contains(where: {
        $0.value < 0x20 || $0.value == 0x7F || ($0.properties.isWhitespace && $0 != " ")
          || $0.properties.generalCategory == .format
      }) { return nil }
    let ref = "op://\(vault)/\(item)/\(field)"
    return ref.utf8.count <= 512 ? ref : nil
  }
}
