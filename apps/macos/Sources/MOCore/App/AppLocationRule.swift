// Miejsce aplikacji (K0-02, D3 v2 §3.1 pkt 3, D20; WP2-07): moduleONE działa wyłącznie z `/Applications` albo
// `~/Applications`, bo launcher hooków `SessionStart` ma wpisaną absolutną ścieżkę `Contents/Helpers/node` (K0-01),
// a Sparkle podmienia bundel w stałym miejscu. Start z obrazu dysku (`/Volumes/…`), z translokacji Gatekeepera
// (`…/AppTranslocation/…`) albo z każdego innego folderu (Pobrane, Biurko) → wyłącznie ekran „Przenieś moduleONE do
// Aplikacji”: bez kreatora, bez zapisu hooków, bez demona i bez modułu.
//
// Reguła jest lustrem `appLocationProblem` z `core/packages/daemon/src/node-path.ts` (CLI `dockd hooks install`
// w trybie bundla): dozwolony jest każdy bundel, którego ścieżka zaczyna się od `/Applications/` albo
// `<HOME>/Applications/` (także po `realpath` katalogu domowego) i nie zawiera `/AppTranslocation/`. Dzięki temu
// aplikacja nigdy nie przepuści miejsca, w którym CLI potem odmówi zapisu hooków — i odwrotnie (podfolder
// `/Applications/Narzędzia/` i zmieniona nazwa bundla są dozwolone po obu stronach). K0-02 wymienia foldery, nie nazwę
// pliku, więc nazwa `moduleONE.app` jest tylko nazwą celu przy przenoszeniu.
//
// Binarka spoza bundla `.app` (`.build/…/moduleONE`) = tryb deweloperski bez tej kontroli (D3 §3.1 pkt 3);
// `MC_DOCK_DEV=1` zwalnia z niej także bundel (np. `dist/moduleONE.app` przy testach), jak w CLI (K0-15a, K0-15d).
// Czysta logika na napisach: bez dysku, bez `realpath` (rozwiązuje wołający, `App/AppLocation.swift`).
import Foundation

/// Dlaczego bundel musi zostać przeniesiony (klasa do logu i do tekstu ekranu, bez ścieżki).
public enum AppLocationProblem: String, Equatable, Sendable, CaseIterable {
  /// `/Volumes/…`: uruchomienie wprost z obrazu dysku (DMG) albo z dysku zewnętrznego.
  case diskImage = "disk-image"
  /// `…/AppTranslocation/…`: macOS uruchomił kopię z losowego katalogu tylko do odczytu (Gatekeeper, H-D3-03).
  case translocated
  /// Każde inne miejsce poza folderami Aplikacje (Pobrane, Biurko, folder projektu).
  case elsewhere
}

public enum AppLocationVerdict: Equatable, Sendable {
  /// W `/Applications` albo `~/Applications`: zwykły start.
  case allowed
  /// Binarka spoza bundla `.app` albo `MC_DOCK_DEV=1`: bez kontroli miejsca.
  case development
  /// Wyłącznie ekran „Przenieś moduleONE do Aplikacji”.
  case mustMove(AppLocationProblem)

  /// Do logu (`lifecycle.location …`): klasa bez ścieżki.
  public var logDescription: String {
    switch self {
    case .allowed: return "allowed"
    case .development: return "development"
    case let .mustMove(p): return "must-move \(p.rawValue)"
    }
  }
}

public enum AppLocationRule {
  /// Znacznik translokacji Gatekeepera (`TRANSLOCATION` w node-path.ts).
  public static let translocationMarker = "/AppTranslocation/"
  /// Nazwa bundla w folderze Aplikacje po przeniesieniu (D3 §3.1 pkt 3: `/Applications/moduleONE.app`).
  public static let bundleName = "moduleONE.app"
  /// Systemowy folder Aplikacje.
  public static let systemApplications = "/Applications"

  /// Prefiksy dozwolonych miejsc: `/Applications/`, `<home>/Applications/` i to samo po `realpath(home)`
  /// (`allowedAppRoots` w node-path.ts). Puste katalogi domowe pomijane.
  public static func allowedRoots(home: String, resolvedHome: String? = nil) -> [String] {
    var roots = [systemApplications + "/"]
    for base in [home, resolvedHome ?? home] {
      let h = trimmingTrailingSlashes(base)
      guard !h.isEmpty else { continue }
      let root = h + "/Applications/"
      if !roots.contains(root) { roots.append(root) }
    }
    return roots
  }

  /// Werdykt dla ścieżki bundla (najlepiej po `realpath`, jak w CLI). `devOverride` = `MC_DOCK_DEV=1`.
  public static func classify(bundlePath: String, home: String, resolvedHome: String? = nil,
                              devOverride: Bool = false) -> AppLocationVerdict {
    let path = trimmingTrailingSlashes(bundlePath)
    guard path.lowercased().hasSuffix(".app") else { return .development }
    if devOverride { return .development }
    let probe = path + "/"
    // Kolejność jak w CLI: translokacja wyklucza zawsze (jej katalog `/private/var/folders/…` nie zdradza, skąd
    // przyszła kopia), potem dozwolone korzenie (katalog domowy na `/Volumes/…` ma własne `~/Applications`), dopiero
    // potem `/Volumes/` jako obraz dysku albo dysk zewnętrzny.
    if probe.contains(translocationMarker) { return .mustMove(.translocated) }
    if allowedRoots(home: home, resolvedHome: resolvedHome).contains(where: { probe.hasPrefix($0) }) { return .allowed }
    if probe.hasPrefix("/Volumes/") { return .mustMove(.diskImage) }
    return .mustMove(.elsewhere)
  }

  /// Gdzie „Przenieś” kopiuje bundel: `/Applications/moduleONE.app`, gdy folder systemowy jest zapisywalny dla
  /// użytkownika, inaczej `~/Applications/moduleONE.app` (bez hasła administratora, D3 §3.1 pkt 3).
  public static func moveDestination(home: String, systemApplicationsWritable: Bool) -> String {
    let dir = systemApplicationsWritable ? systemApplications : trimmingTrailingSlashes(home) + "/Applications"
    return dir + "/" + bundleName
  }

  static func trimmingTrailingSlashes(_ s: String) -> String {
    var out = Substring(s)
    while out.count > 1, out.hasSuffix("/") { out = out.dropLast() }
    return String(out)
  }
}
