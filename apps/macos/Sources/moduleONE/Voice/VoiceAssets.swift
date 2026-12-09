// Model mowy `DictationTranscriber` dla dyktowania na macOS 26 (D1 v2 §3.3 `VoiceAssets`, §8.2 „Model mowy pl-PL”,
// §10, §11; D1-02; H-D1-12; WP2-26 = WP5-11b). Zasób to nie zgoda TCC: pobiera go system (`AssetInventory`), wymaga
// sieci, raz na język; aplikacja rezerwuje język (`AssetInventory.reserve`, limit `maximumReservedLocales`) —
// SpeechAnalyzer odmawia modułu języka niezarezerwowanego dla aplikacji (`SFSpeechError.assetLocaleNotAllocated`), także
// gdy zasób zainstalował system albo inna aplikacja, więc `reserve(locale)` wołają też odczyt stanu w `Permissions`
// (zainstalowany, ale nie do zarezerwowania = `supported`) i start `DictationEngine`, nie tylko „Pobierz”.
//   · stan bez monitu i bez sieci: `status(locale)` = ostatni odczyt `Permissions.dictationAsset` (odczyt
//     `AssetInventory.status` w tle, zmiana → `Permissions.onDictationAssetChange` → `BoardWebConfig.refreshCaps()`,
//     czyli nowe `__mo` i `__moCaps` w obu widokach — także `model-missing` znika po pobraniu);
//   · pobranie: `install(locale)` — rezerwacja języka, `assetInstallationRequest(supporting:)` →
//     `downloadAndInstall()`, postęp z `AssetInstallationRequest.progress` (co 1 %) w `download(locale)` i
//     `onChange`; koniec → ponowny odczyt stanu zasobu teraz i po `reprobeAfter` (odczyt w toku sprzed końca pobrania
//     mógł oddać „do pobrania”); przerwane albo nieudane = `failed`, ponowne „Pobierz” zaczyna od początku
//     (`AssetInventory` nie wznawia, H-D1-12); bez blokowania kreatora i Stanu;
//   · kto woła: Settings › Plugins › Voice → wiersz „speech model” (`SettingsApply.downloadSpeechModel`; okno czyta
//     `status` i `download` co sekundę, bez `onChange`), to samo pobranie przez polecenie `modularos`
//     (`voice.speech-model`), okno Health (`StatusFix.downloadSpeechModel`). Notka mikrofonu przy wcięciu
//     (`WidgetVoiceNotice.modelMissing`) odsyła do Settings › Plugins › Voice, gdy ta strona jest (dodatek Voice);
//     kontrakt §7.7 nie ma wiadomości strona → host o pobranie.
// Wątek główny (zadanie pobrania w tle, wyniki przerzucane na główną kolejkę). Log tylko klasami (K0-32): język,
// procent przy końcu, domena i kod błędu — nigdy opis błędu.
import Foundation
import MOCore
import Speech

final class VoiceAssets {
  static let shared = VoiceAssets()

  /// Drugi odczyt stanu zasobu po pobraniu.
  static let reprobeAfter: TimeInterval = 2

  /// Zasób `DictationTranscriber` istnieje w tym systemie (macOS 26).
  static var supported: Bool {
    if #available(macOS 26, *) { return true }
    return false
  }

  /// Zmiana pobierania (postęp, koniec) — Stan przebudowuje wiersz „Model mowy”. Jeden słuchacz (okno Health);
  /// Ustawienia czytają stan same co sekundę.
  var onChange: (() -> Void)?

  private var downloads: [VoiceLocale: SpeechModelDownload] = [:]
  private var observations: [VoiceLocale: NSKeyValueObservation] = [:]

  private init() {}

  /// Stan zasobu dla języka (przed macOS 26 — `unsupported`). Bez monitu i bez sieci.
  func status(_ locale: VoiceLocale) -> AssetState {
    guard VoiceAssets.supported else { return .unsupported }
    return Permissions.shared.dictationAsset(locale)
  }

  /// Pobieranie zasobu dla języka (ostatnie albo w toku).
  func download(_ locale: VoiceLocale) -> SpeechModelDownload { downloads[locale] ?? .idle }

  /// Pobranie i instalacja zasobu z postępem; w toku — nic.
  func install(_ locale: VoiceLocale) {
    guard #available(macOS 26, *) else {
      log("głos: model mowy \(locale.rawValue) — pobranie pominięte (system przed macOS 26)")
      return
    }
    if case .running = download(locale) { return }
    set(locale, .running(fraction: 0))
    log("głos: model mowy \(locale.rawValue) — pobieranie")
    Task.detached(priority: .utility) {
      let outcome = await VoiceAssets.run(locale) { p in
        DispatchQueue.main.async { VoiceAssets.shared.watch(locale, p) }
      }
      DispatchQueue.main.async { VoiceAssets.shared.finished(locale, outcome) }
    }
  }

  /// Moduł rozpoznawania dla języka — ten sam preset co odczyt stanu w `Permissions.probeDictationAsset` i silnik
  /// `DictationEngine` (zasób zależy od presetu, H-D1-13).
  @available(macOS 26, *)
  static func transcriber(_ locale: VoiceLocale) -> DictationTranscriber {
    DictationTranscriber(locale: Locale(identifier: locale.rawValue), preset: .progressiveLongDictation)
  }

  /// Rezerwacja języka dla aplikacji (w tle; bez sieci, bez monitu): już zarezerwowany — nic. nil = zarezerwowany,
  /// inaczej klasa odmowy do logu (domena i kod błędu, limit języków — nigdy opis).
  @available(macOS 26, *)
  static func reserve(_ locale: VoiceLocale) async -> String? {
    let l = Locale(identifier: locale.rawValue)
    if await reserved(l) { return nil }
    do {
      try await AssetInventory.reserve(locale: l)
      return nil
    } catch {
      let e = error as NSError
      return "\(e.domain) \(e.code), limit \(AssetInventory.maximumReservedLocales)"
    }
  }

  /// Język jest wśród zarezerwowanych przez aplikację (porównanie kodu języka i regionu, nie zapisu identyfikatora).
  @available(macOS 26, *)
  private static func reserved(_ l: Locale) async -> Bool {
    await AssetInventory.reservedLocales.contains {
      $0.language.languageCode == l.language.languageCode && ($0.region == nil || $0.region == l.region)
    }
  }

  // MARK: pobranie (w tle)

  private enum Outcome {
    case installed
    /// `assetInstallationRequest` = nil: zasób już jest (albo pobiera go inna aplikacja).
    case nothingToDo
    /// Klasa błędu do logu (domena i kod).
    case failed(String)
  }

  @available(macOS 26, *)
  private static func run(_ locale: VoiceLocale, progress: @escaping (Progress) -> Void) async -> Outcome {
    let module = transcriber(locale)
    // Rezerwacja języka (D1-02): bez niej system może usunąć zasób, a analizator odmówi modułu. Odmowa (limit języków)
    // nie zatrzymuje pobrania — jeśli rezerwacja jest konieczna, pobranie samo zgłosi błąd.
    if let why = await reserve(locale) {
      DispatchQueue.main.async { log("głos: model mowy \(locale.rawValue) — rezerwacja języka odrzucona (\(why))") }
    }
    do {
      guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return .nothingToDo }
      progress(request.progress)
      try await request.downloadAndInstall()
      return .installed
    } catch {
      let e = error as NSError
      return .failed("\(e.domain) \(e.code)")
    }
  }

  // MARK: wątek główny

  private func watch(_ locale: VoiceLocale, _ p: Progress) {
    guard case .running = download(locale) else { return }
    observations[locale]?.invalidate()
    observations[locale] = p.observe(\.fractionCompleted, options: [.initial, .new]) { p, _ in
      let f = p.fractionCompleted
      DispatchQueue.main.async { VoiceAssets.shared.progressed(locale, f) }
    }
  }

  private func progressed(_ locale: VoiceLocale, _ f: Double) {
    guard case .running = download(locale) else { return }
    let next = SpeechModelDownload.running(fraction: f)
    guard next.percent != download(locale).percent else { return }
    set(locale, next)
  }

  private func finished(_ locale: VoiceLocale, _ outcome: Outcome) {
    observations[locale]?.invalidate()
    observations[locale] = nil
    let percent = download(locale).percent ?? 0
    switch outcome {
    case .installed:
      log("głos: model mowy \(locale.rawValue) — zainstalowany")
      set(locale, .idle)
    case .nothingToDo:
      log("głos: model mowy \(locale.rawValue) — nic do pobrania")
      set(locale, .idle)
    case let .failed(why):
      log("głos: model mowy \(locale.rawValue) — pobranie nie wyszło przy \(percent) % (\(why))")
      set(locale, .failed)
    }
    reprobe(locale)
    DispatchQueue.main.asyncAfter(deadline: .now() + VoiceAssets.reprobeAfter) { [weak self] in self?.reprobe(locale) }
  }

  /// Ponowny odczyt `AssetInventory.status` (zmiana → `refreshCaps`) i przebudowa wiersza Stanu.
  private func reprobe(_ locale: VoiceLocale) {
    _ = Permissions.shared.dictationAsset(locale)
    BoardWebConfig.refreshCaps()
    onChange?()
  }

  private func set(_ locale: VoiceLocale, _ d: SpeechModelDownload) {
    downloads[locale] = d
    onChange?()
  }
}
