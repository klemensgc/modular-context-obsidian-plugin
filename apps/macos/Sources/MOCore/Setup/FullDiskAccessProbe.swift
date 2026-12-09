// Sonda pełnego dostępu do dysku dla wiersza `fda` (WP-ENABLER §2.2: „próba otwarcia docelowego pliku (WhatsApp);
// EPERM = brak”). Odwzorowanie wyniku próby na stan wiersza; samo otwarcie jest wstrzykiwane (w testach atrapa).
// Próba to wyłącznie `open(O_RDONLY)` i natychmiastowe `close` — nic nie jest czytane.
//
// Kolejność celów: baza WhatsApp Desktop (cel skanu), potem `TCC.db` użytkownika (istnieje na każdym Macu i jest
// chroniony tą samą zgodą), żeby brak WhatsAppa nie wyglądał jak brak zgody. Wiersz widoczny tylko przy `d.whatsapp`.
import Darwin
import Foundation

/// Wynik jednej próby otwarcia.
public enum FileOpenOutcome: Equatable, Sendable {
  case opened
  case failed(errno: Int32)
}

public struct FullDiskAccessResult: Equatable, Sendable {
  public var probe: SetupAppProbe
  /// Baza WhatsApp Desktop jest na tym Macu (nil = nie wiadomo, bo nie było zgody systemowej, żeby sprawdzić).
  public var whatsAppPresent: Bool?
}

public enum FullDiskAccessProbe {
  /// Baza WhatsApp Desktop (względem `~`).
  public static let whatsAppDatabase = "Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite"
  /// Baza zgód użytkownika (względem `~`) — chroniona pełnym dostępem do dysku.
  public static let tccDatabase = "Library/Application Support/com.apple.TCC/TCC.db"

  /// Domyślne otwarcie: tylko do odczytu, bez czytania treści.
  public static let systemOpen: @Sendable (String) -> FileOpenOutcome = { path in
    let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK)
    if fd < 0 { return .failed(errno: errno) }
    Darwin.close(fd)
    return .opened
  }

  public static func probe(home: String, consents: Set<SetupConsentID>,
                           open: (String) -> FileOpenOutcome = systemOpen) -> FullDiskAccessResult {
    guard consents.contains(.whatsapp) else {
      return FullDiskAccessResult(probe: SetupAppProbe(state: .off, detail: "Only needed for WhatsApp."),
                                  whatsAppPresent: nil)
    }
    let base = home.hasSuffix("/") ? String(home.dropLast()) : home
    let wa = open(base + "/" + whatsAppDatabase)
    switch wa {
    case .opened:
      return FullDiskAccessResult(probe: SetupAppProbe(state: .ok, detail: "modularOS can read WhatsApp on this Mac."),
                                  whatsAppPresent: true)
    case let .failed(e) where e == EPERM || e == EACCES:
      return FullDiskAccessResult(probe: denied, whatsAppPresent: nil)
    case .failed:
      // Brak bazy WhatsAppa (ENOENT i inne): o zgodzie mówi TCC.db.
      switch open(base + "/" + tccDatabase) {
      case .opened:
        return FullDiskAccessResult(
          probe: SetupAppProbe(state: .ok, detail: "Full Disk Access is on. WhatsApp for Mac is not set up yet."),
          whatsAppPresent: false)
      case let .failed(e) where e == EPERM || e == EACCES:
        return FullDiskAccessResult(probe: denied, whatsAppPresent: false)
      case .failed:
        return FullDiskAccessResult(probe: SetupAppProbe(state: .unknown, detail: "Could not check Full Disk Access."),
                                    whatsAppPresent: false)
      }
    }
  }

  private static let denied = SetupAppProbe(
    state: .missing, detail: "Turn on Full Disk Access for modularOS in System Settings, then reopen the app.")

  /// Głębokie łącze do panelu „Full Disk Access” w Ustawieniach systemowych.
  public static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
}
