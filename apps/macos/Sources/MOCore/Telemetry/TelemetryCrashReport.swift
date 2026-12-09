// Raport awarii aplikacji (`~/Library/Logs/DiagnosticReports/<nazwa>-….ips`, format JSON systemu: pierwsza linia
// nagłówek, reszta treść). Z raportu wychodzą wyłącznie: typ wyjątku Mach, sygnał, kod zakończenia i nazwy funkcji
// z ramek wątku, który padł, należących do binarki aplikacji — każda z tych wartości przez zamkniętą listę albo
// zakres. Wszystko inne (ścieżki, nazwa maszyny, użytkownik, klucz urządzenia, adresy, opisy, inne wątki i obrazy)
// nie jest kopiowane nigdzie: parser czyta tylko te klucze, a wynik składa się wyłącznie z enumów i liczb.
import Foundation

public struct TelemetryCrashSummary: Equatable, Sendable {
  /// Typ wyjątku (`EXC_…`) z listy albo `other`.
  public let exceptionType: TelemetryErrorClass
  /// Sygnał (`SIG…`) z listy albo `other`, z kodem zakończenia w zakresie schematu.
  public let signal: TelemetryErrorClass
  /// Ramki wątku, który padł, wyłącznie z binarki aplikacji (do 30).
  public let frames: [TelemetryFrame]

  /// Właściwości `$exception` (`origin = app_crash`).
  public var properties: [String: TelemetryJSON]? {
    TelemetryException.properties(origin: "app_crash", type: exceptionType, errorClass: signal, site: nil, handled: false, frames: frames)
  }
}

public enum TelemetryCrashReport {
  /// Największy raport, jaki parser w ogóle wczytuje.
  public static let maxBytes = 8 * 1024 * 1024

  /// Treść raportu `.ips` → podsumowanie albo nil (inny format, inna aplikacja, nie awaria).
  public static func parse(_ data: Data, binaryName: String) -> TelemetryCrashSummary? {
    guard let nl = data.firstIndex(of: 0x0A),
          let header = (try? JSONSerialization.jsonObject(with: data[data.startIndex..<nl])) as? [String: Any],
          let body = (try? JSONSerialization.jsonObject(with: data[data.index(after: nl)...])) as? [String: Any] else { return nil }
    let appName = (header["app_name"] as? String) ?? (header["name"] as? String)
    guard appName == binaryName else { return nil }
    let exc = body["exception"] as? [String: Any]
    let term = body["termination"] as? [String: Any]
    let type = TelemetryErrorClass.named((exc?["type"] as? String) ?? "")
    let code = (term?["code"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : Int(exactly: $0.doubleValue) }
    let signal = TelemetryErrorClass.named((exc?["signal"] as? String) ?? "", code: code)
    guard exc != nil || term != nil else { return nil }

    var appImages = Set<Int>()
    if let images = body["usedImages"] as? [[String: Any]] {
      for (i, img) in images.enumerated() where (img["name"] as? String) == binaryName { appImages.insert(i) }
    }
    var frames: [TelemetryFrame] = []
    if let threads = body["threads"] as? [[String: Any]] {
      let faulting = (body["faultingThread"] as? NSNumber)?.intValue
      let thread: [String: Any]? = threads.first { ($0["triggered"] as? Bool) == true }
        ?? faulting.flatMap { $0 >= 0 && $0 < threads.count ? threads[$0] : nil }
      for f in (thread?["frames"] as? [[String: Any]]) ?? [] {
        guard let idx = (f["imageIndex"] as? NSNumber)?.intValue, appImages.contains(idx) else { continue }
        frames.append(TelemetryFrame(symbol: (f["symbol"] as? String) ?? "", inApp: true))
        if frames.count >= 30 { break }
      }
    }
    return TelemetryCrashSummary(exceptionType: type, signal: signal, frames: frames)
  }

  /// Najnowszy raport tej aplikacji w `dir`, zmieniony po `since`; nil, gdy go nie ma. Pliki: `<binaryName>-….ips`,
  /// zwykłe pliki (bez dowiązań), do `maxBytes`.
  public static func newest(in dir: String, binaryName: String, since: Date) -> (name: String, summary: TelemetryCrashSummary)? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
    var best: (name: String, at: Date)?
    for n in names where n.hasPrefix(binaryName + "-") && n.hasSuffix(".ips") {
      let path = (dir as NSString).appendingPathComponent(n)
      guard let a = try? FileManager.default.attributesOfItem(atPath: path), (a[.type] as? FileAttributeType) == .typeRegular,
            let at = a[.modificationDate] as? Date, at > since else { continue }
      if best == nil || at > best!.at { best = (n, at) }
    }
    guard let best, let data = TelemetryFiles.readRegular((dir as NSString).appendingPathComponent(best.name), max: maxBytes),
          let s = parse(data, binaryName: binaryName) else { return nil }
    return (best.name, s)
  }
}
