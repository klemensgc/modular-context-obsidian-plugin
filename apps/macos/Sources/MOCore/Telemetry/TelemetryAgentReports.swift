// Zgłoszenia, które lokalny agent wysłał poleceniem `modularos report` po „tak” człowieka w rozmowie. Usługa zapisuje
// je w `agent-reports.json` w katalogu telemetrii (numer, czas, rodzaj, wejście i tekst po masce, dokładnie ten, który
// wyszedł); aplikacja tylko czyta, żeby człowiek mógł zobaczyć w Settings › Agents, co wyszło. Plik jest niezaufany:
// zwykły plik do 256 KB, zły kształt = brak tekstu.
import Foundation

public enum TelemetryAgentReports {
  public static let fileName = "agent-reports.json"
  public static let maxBytes = 256 * 1024

  /// Tekst po masce zgłoszenia o tym numerze (nil = brak pliku, numeru albo zły kształt).
  public static func text(code: String, files: TelemetryFiles) -> String? {
    guard ReportCode.valid(code),
          let data = TelemetryFiles.readRegular(DockPaths.join(files.dir, fileName), max: maxBytes),
          let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          (o["version"] as? NSNumber)?.intValue == 1, let recent = o["recent"] as? [Any] else { return nil }
    for case let r as [String: Any] in recent.reversed() where (r["code"] as? String) == code {
      return r["message"] as? String
    }
    return nil
  }
}
