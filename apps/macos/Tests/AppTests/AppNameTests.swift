// Nazwa aplikacji w jej oknach, menu i oknie „Move modularOS to Applications” (K0-87): pakiet ma niezlokalizowany
// CFBundleDisplayName = moduleONE (nazwa pliku moduleONE.app, warunek nazwy modularOS w Finderze), a nazwę na ekranie
// niosą {pl,en}.lproj/InfoPlist.strings. AppName czyta słownik zlokalizowany, więc okna dalej mówią „modularOS”.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private let ekranik = URL(fileURLWithPath: #filePath)   // …/apps/macos/Tests/AppTests/AppNameTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Słownik z prawdziwego `Resources/<język>.lproj/InfoPlist.strings` (to, co budowa kopiuje do pakietu).
private func infoPlistStrings(_ lang: String) throws -> [String: Any] {
  let data = try Data(contentsOf: ekranik.appendingPathComponent("Resources/\(lang).lproj/InfoPlist.strings"))
  return try #require(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
}

/// Pola nazwy w Info.plist zbudowanego pakietu (`ustaw_pola_plist` w `lib-app.sh`).
private let builtInfo: [String: Any] = [
  "CFBundleIdentifier": "com.receptionos.moduleone", "CFBundleExecutable": "moduleONE",
  "CFBundleName": "modularOS", "CFBundleDisplayName": "moduleONE", "LSHasLocalizedDisplayName": true,
]

@Test(arguments: ["pl", "en"]) func appNameReadsTheLocalizedNameNotTheFileName(lang: String) throws {
  let localized = try infoPlistStrings(lang)
  #expect(localized["CFBundleDisplayName"] as? String == "modularOS")
  #expect(localized["CFBundleName"] as? String == "modularOS")
  #expect(AppName.resolve(localized: localized, info: builtInfo) == "modularOS")
}

@Test func appNameNeverShowsTheFileNameWhenTheLocalizedNameIsMissing() {
  #expect(AppName.resolve(localized: nil, info: builtInfo) == "modularOS")
  #expect(AppName.resolve(localized: [:], info: builtInfo) == "modularOS")
  // Wszystkie pola = nazwa pliku wykonywalnego: zapas, nie „moduleONE”.
  let allFileName: [String: Any] = ["CFBundleExecutable": "moduleONE", "CFBundleName": "moduleONE",
                                    "CFBundleDisplayName": "moduleONE"]
  #expect(AppName.resolve(localized: nil, info: allFileName) == AppName.fallback)
  #expect(AppName.fallback == "modularOS")
}

@Test func appNameSkipsTheOldDevBuildNameAndWorksOutsideABundle() {
  let ekranikInfo: [String: Any] = ["CFBundleExecutable": "Ekranik", "CFBundleName": "Ekranik", "CFBundleDisplayName": "Ekranik"]
  #expect(AppName.resolve(localized: nil, info: ekranikInfo) == "modularOS")
  #expect(AppName.resolve(localized: nil, info: nil) == "modularOS")
}

@Test func theBundleFileNameStaysModuleONE() {
  // Okno „Move” przenosi pod tę nazwę; aktualizator, instalator i `mo` szukają jej w Aplikacjach.
  #expect(AppLocationRule.bundleName == "moduleONE.app")
}
