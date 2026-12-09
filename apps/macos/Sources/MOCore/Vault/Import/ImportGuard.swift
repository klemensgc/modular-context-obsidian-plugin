// Twarde granice importu (szlif A4): co wolno wczytać, ile wpisów może mieć archiwum, jak wygląda tekst z eksportu
// w podglądzie. Wszystko w pamięci, bez zapisu na dysk i bez logowania treści.
import Foundation

public enum ImportGuard {
  /// Najwięcej wpisów w archiwum `.1pux` (katalog centralny ZIP). Prawdziwy eksport ma export.data i po jednym
  /// pliku na załącznik; archiwum z dziesiątkami tysięcy wpisów to próba zajęcia `unzip`.
  public static let maxZipEntries = 50_000
  /// Najdłużej trwające `unzip -p` (sekundy) — potem proces jest zabijany.
  public static let unzipTimeoutSec: Double = 30
  /// Najdłuższy tytuł / folder / nazwa pola w podglądzie (znaki).
  public static let maxLabelChars = 200
  /// Najdłuższy adres w podglądzie (znaki).
  public static let maxURLChars = 2048

  /// Wczytuje plik eksportu: tylko zwykły plik (nie FIFO, nie urządzenie, nie katalog) i najwyżej `ImportLimits.maxBytes`.
  /// Rozmiar jest sprawdzany PRZED czytaniem, więc ogromny plik ani `/dev/zero` nie zajmą pamięci ani wątku.
  public static func load(url: URL) throws -> Data {
    let attrs: [FileAttributeKey: Any]
    do { attrs = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path) }
    catch { throw ImportError.unreadable }
    guard (attrs[.type] as? FileAttributeType) == .typeRegular else { throw ImportError.unreadable }
    guard let size = (attrs[.size] as? NSNumber)?.int64Value, size <= Int64(ImportLimits.maxBytes) else {
      throw ImportError.tooLarge
    }
    let data: Data
    do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw ImportError.unreadable }
    guard data.count <= ImportLimits.maxBytes else { throw ImportError.tooLarge }
    return data
  }

  /// Liczba wpisów z rekordu końca katalogu centralnego ZIP (EOCD) albo nil, gdy go nie ma. ZIP64 (0xFFFF) zwraca
  /// `Int.max` — to zawsze ponad limit.
  public static func zipEntryCount(_ data: Data) -> Int? {
    let bytes = [UInt8](data.suffix(65_557))
    guard bytes.count >= 22 else { return nil }
    var i = bytes.count - 22
    while i >= 0 {
      if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
        let total = Int(bytes[i + 10]) | Int(bytes[i + 11]) << 8
        return total == 0xFFFF ? Int.max : total
      }
      i -= 1
    }
    return nil
  }

  /// Tekst z eksportu do podglądu: znaki sterujące, formatujące (w tym odwracanie kierunku U+202E) i separatory linii
  /// → spacja, wielokrotne spacje → jedna, przycięcie do `max` znaków. Wartości sekretów NIE przechodzą tędy.
  public static func clean(_ s: String, max: Int = maxLabelChars) -> String {
    var out = String.UnicodeScalarView()
    var space = false
    var n = 0
    var cut = false
    for u in s.unicodeScalars {
      if n >= max { cut = true; break }
      let blank: Bool
      switch u.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .surrogate, .unassigned, .privateUse:
        blank = true
      default: blank = false
      }
      if blank {
        if !out.isEmpty && !space { out.append(" "); space = true; n += 1 }
      } else {
        out.append(u); space = false; n += 1
      }
    }
    var t = String(out)
    while t.hasSuffix(" ") { t.removeLast() }
    return cut ? t + "…" : t
  }

  /// Nazwa użytkownika: bez znaków sterujących i formatujących (nie przycinana — trafia do rekordu).
  public static func cleanUsername(_ s: String) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.filter {
      let c = $0.properties.generalCategory
      return c != .control && c != .format && c != .lineSeparator && c != .paragraphSeparator
    })).trimmingCharacters(in: .whitespaces)
  }
}
