// Schowek przy wstawianiu dyktowanego tekstu przez ⌘V (specyfikacja trybu Pulpit §2.3 pkt 6): pełna kopia
// wszystkich elementów i typów, wpisanie tekstu ze znacznikami dla menedżerów schowka, przywrócenie tylko wtedy,
// gdy w międzyczasie nikt inny nie zmienił schowka (changeCount). Działa na dowolnym NSPasteboard — testy
// (Tests/DyktowanieTests.swift) używają prywatnego NSPasteboard(name:), nigdy ogólnego.
// Nic stąd nie trafia do logu: ani treść, ani typy.
import AppKit

/// Kopia schowka: elementy w kolejności, w każdym typy z danymi (bajt w bajt).
struct KopiaSchowka: Equatable {
  struct Element: Equatable { var typy: [NSPasteboard.PasteboardType]; var dane: [Data] }
  var elementy: [Element]
  /// Łączny rozmiar danych (do logu: tylko liczba).
  var bajty: Int { elementy.reduce(0) { $0 + $1.dane.reduce(0) { $0 + $1.count } } }
}

enum Schowek {
  /// http://nspasteboard.org: menedżery schowka nie zapisują wpisów z tymi znacznikami.
  static let ULOTNY = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
  static let UKRYTY = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  /// Pełna kopia: każdy element, każdy typ, który da się odczytać. nil = po drodze minął `termin` albo dane
  /// przekroczyły `limitBajtow` — wtedy kopii nie ma i ⌘V się nie robi (schowka nie dałoby się przywrócić).
  /// Odczyt danych obiecanych przez inną aplikację (obraz z Podglądu, pliki z Findera) czeka, aż ona je wygeneruje:
  /// wołać tylko poza wątkiem głównym (Dyktowanie.wklej). Termin sprawdzany między typami — pojedynczego
  /// odczytu nie da się przerwać.
  static func kopia(_ pb: NSPasteboard, termin: Date = .distantFuture, limitBajtow: Int = .max) -> KopiaSchowka? {
    var out: [KopiaSchowka.Element] = []
    var bajty = 0
    for it in pb.pasteboardItems ?? [] {
      var e = KopiaSchowka.Element(typy: [], dane: [])
      for t in it.types {
        guard Date() < termin else { return nil }
        guard let d = it.data(forType: t) else { continue }
        bajty += d.count
        guard bajty <= limitBajtow else { return nil }
        e.typy.append(t); e.dane.append(d)
      }
      if !e.typy.isEmpty { out.append(e) }
    }
    guard Date() < termin else { return nil }
    return KopiaSchowka(elementy: out)
  }

  /// Wpisuje sam tekst. `ulotny` = ze znacznikami Transient i Concealed (wstawienie przez ⌘V, za chwilę wraca
  /// poprzedni schowek); bez nich, gdy tekst ma w schowku zostać (fokus się zmienił). Zwraca changeCount po wpisaniu.
  @discardableResult
  static func wpisz(_ tekst: String, do pb: NSPasteboard, ulotny: Bool) -> Int {
    pb.clearContents()
    let it = NSPasteboardItem()
    it.setString(tekst, forType: .string)
    if ulotny {
      it.setData(Data(), forType: ULOTNY)
      it.setData(Data(), forType: UKRYTY)
    }
    pb.writeObjects([it])
    return pb.changeCount
  }

  /// Przywraca kopię, ale tylko gdy schowek jest nadal nasz (`nasz` = changeCount zwrócony przez `wpisz`).
  /// true = przywrócony; false = ktoś (właściciel, inna aplikacja) zdążył go zmienić — jego wpis zostaje.
  @discardableResult
  static func przywroc(_ k: KopiaSchowka, do pb: NSPasteboard, nasz: Int) -> Bool {
    guard pb.changeCount == nasz else { return false }
    pb.clearContents()
    let items: [NSPasteboardItem] = k.elementy.map { e in
      let it = NSPasteboardItem()
      for (t, d) in zip(e.typy, e.dane) { it.setData(d, forType: t) }
      return it
    }
    if !items.isEmpty { pb.writeObjects(items) }
    return true
  }
}
