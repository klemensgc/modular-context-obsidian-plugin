// Jedno polecenie administratora (K0-34, D3 v2 §7.2, §14.2; WP2-10): tylko **budowanie** argv i rozpoznawanie
// wyniku — żadnego wywołania `osascript`, `/bin/sh`, `installer` ani innego procesu w tych testach. Sprawdza:
// argv bez interpolacji (ścieżka ze spacjami, `'`, `"`, `$(…)`, `;` to jeden nietknięty argument, AppleScript
// i skrypt roota są stałymi bez danych), kolejność w skrypcie roota (kopia do `mktemp` → `pkgutil --check-signature`
// → Team ID `HMU42KYSV9` → „Notarization: trusted” → `shasum` → `installer`), brak słów o ważności certyfikatu,
// kody 10–13 i mapowanie stderr `osascript` (`-128` = anulowane).
import Foundation
@testable import MOCore
import Testing

private let pakiet = UsbDisplayPackage(bundleID: "com.artinchip.usbdisplay", pkgId: "com.artinchip.usbdisplay", version: "1.2.0",
                                       teamID: "HMU42KYSV9",
                                       sha256: "ce38b4e35992745d0701034b5c5a4729892951a49a6fa30a380361ce339c2d78",
                                       file: "UsbDisplayV1.2.0.pkg")

/// Katalog zasobów z każdym znakiem, który powłoka albo AppleScript zinterpretowałyby w treści skryptu.
private let trudneZasoby = URL(fileURLWithPath:
  #"/Users/jan/Aplikacje testowe/mo 'dev' "x" $(touch PWNED); echo ;/moduleONE.app/Contents/Resources"#)
private let trudnyPkg = trudneZasoby.path + "/UsbDisplayV1.2.0.pkg"

private func zbuduj(_ zasoby: URL = trudneZasoby, language: String = "pl") throws -> AdminInvocation {
  try AdminCommand.installDriver(package: pakiet, resourcesDirectory: zasoby, language: language, fileExists: { _ in true })
}

/// Linie skryptu roota bez pustych.
private var linieSkryptu: [String] {
  AdminCommand.installScript.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Indeks pierwszej linii skryptu zawierającej `fragment` (nil = brak).
private func linia(_ fragment: String) -> Int? { linieSkryptu.firstIndex { $0.contains(fragment) } }

@Suite struct AdminCommandTests {
  // MARK: argv

  @Test func argvMaPostacOsascriptZDanymiTylkoNaKoncu() throws {
    let inv = try zbuduj()
    #expect(inv.executable == "/usr/bin/osascript")
    #expect(inv.argv.first == "/usr/bin/osascript")
    let n = AdminCommand.appleScript.count
    // -e <linia> × n, potem skrypt roota, pkg, suma, Team ID, tekst monitu.
    #expect(inv.arguments.count == 2 * n + 5)
    for (i, l) in AdminCommand.appleScript.enumerated() {
      #expect(inv.arguments[2 * i] == "-e")
      #expect(inv.arguments[2 * i + 1] == l)
    }
    #expect(Array(inv.arguments.suffix(5)) == [AdminCommand.installScript, trudnyPkg, pakiet.sha256, "HMU42KYSV9",
                                               "modularOS instaluje sterownik ekranu modułu moduleONE (UsbDisplay)."])
  }

  @Test func sciezkaZeSpacjamiIApostrofemToJedenNietknietyArgument() throws {
    let inv = try zbuduj()
    #expect(inv.arguments.filter { $0 == trudnyPkg }.count == 1)
    #expect(trudnyPkg.contains(" ") && trudnyPkg.contains("'") && trudnyPkg.contains("$(") && trudnyPkg.contains(";"))
    // Żaden inny argument nie niesie kawałka ścieżki, sumy ani Team ID (dane wyłącznie we własnych elementach argv).
    let stale = inv.arguments.dropLast(4)                                    // -e … + skrypt roota
    for a in stale {
      #expect(!a.contains("Aplikacje"))
      #expect(!a.contains("PWNED"))
      #expect(!a.contains("HMU42KYSV9"))
      #expect(!a.contains(pakiet.sha256))
      #expect(!a.contains("UsbDisplayV1.2.0.pkg"))
    }
  }

  @Test func appleScriptCytujeKazdyArgumentIProsiOUprawnienia() {
    let s = AdminCommand.appleScript.joined(separator: "\n")
    #expect(AdminCommand.appleScript.first == "on run argv")
    #expect(AdminCommand.appleScript.last == "end run")
    // Skrypt (item 1) i każdy argument (item i) przez `quoted form of`; ostatni element argv = tylko tekst monitu.
    #expect(s.contains(#""/bin/sh -c " & quoted form of (item 1 of argv) & " sh""#))
    #expect(s.contains("repeat with i from 2 to ((count of argv) - 1)"))
    #expect(s.contains(#"set c to c & " " & quoted form of (item i of argv)"#))
    #expect(s.contains("do shell script c with administrator privileges with prompt (item -1 of argv)"))
    // Żadnego `item N` bez `quoted form of` poza tekstem monitu.
    let bezCytatu = s.replacingOccurrences(of: "quoted form of (item 1 of argv)", with: "")
      .replacingOccurrences(of: "quoted form of (item i of argv)", with: "")
      .replacingOccurrences(of: "with prompt (item -1 of argv)", with: "")
    #expect(!bezCytatu.contains("item "))
    // Brak danych i interpolacji w AppleScript.
    #expect(!s.contains("$"))
    #expect(!s.contains("HMU42KYSV9"))
    #expect(!s.contains("/Applications"))
    #expect(!s.contains("installer"))
  }

  @Test func ogolnyBudowniczyIWalidacja() throws {
    let inv = try AdminCommand.invocation(script: "echo \"$1\"", arguments: ["a b", "c'd"], prompt: "p")
    #expect(Array(inv.arguments.suffix(4)) == ["echo \"$1\"", "a b", "c'd", "p"])
    let bezArg = try AdminCommand.invocation(script: "true", arguments: [], prompt: "p")
    #expect(Array(bezArg.arguments.suffix(2)) == ["true", "p"])
    #expect(throws: AdminCommand.BuildError.badArgument) { try AdminCommand.invocation(script: "", arguments: [], prompt: "p") }
    #expect(throws: AdminCommand.BuildError.badArgument) { try AdminCommand.invocation(script: "true", arguments: [], prompt: "") }
    #expect(throws: AdminCommand.BuildError.badArgument) {
      try AdminCommand.invocation(script: "true", arguments: ["a\u{0}b"], prompt: "p")
    }
  }

  @Test func tekstMonituWgJezyka() throws {
    #expect(try zbuduj(language: "pl").arguments.last == "modularOS instaluje sterownik ekranu modułu moduleONE (UsbDisplay).")
    #expect(try zbuduj(language: "en").arguments.last == "modularOS is installing the display driver for moduleONE (UsbDisplay).")
    #expect(AdminCommand.installPrompt(language: "xx") == AdminCommand.installPrompt(language: "pl"))
    #expect(!AdminCommand.installPrompt(language: "pl").contains("ModuleONE"))  // marka: moduleONE
    #expect(AdminCommand.installPrompt(language: "en").hasPrefix("modularOS "))  // K0-87: aplikacja = modularOS
  }

  @Test func pkgZZasobowAplikacjiBezPodkatalogu() throws {
    let zasoby = URL(fileURLWithPath: "/Applications/moduleONE.app/Contents/Resources")
    let inv = try zbuduj(zasoby)
    #expect(inv.arguments.contains("/Applications/moduleONE.app/Contents/Resources/UsbDisplayV1.2.0.pkg"))
    // Ścieżka po standaryzacji (bez „..”), bezwzględna.
    let krzywa = URL(fileURLWithPath: "/Applications/moduleONE.app/Contents/MacOS/../Resources")
    #expect(try zbuduj(krzywa).arguments.contains("/Applications/moduleONE.app/Contents/Resources/UsbDisplayV1.2.0.pkg"))
  }

  @Test func brakPkgAlboZlyOpisToUszkodzonaInstalacja() {
    #expect(throws: UsbDisplayPackageError.missingPackage) {
      try AdminCommand.installDriver(package: pakiet, resourcesDirectory: trudneZasoby, fileExists: { _ in false })
    }
    let obcy = UsbDisplayPackage(bundleID: pakiet.bundleID, pkgId: pakiet.pkgId, version: pakiet.version, teamID: "ABCDE12345",
                                 sha256: pakiet.sha256, file: pakiet.file)
    #expect(throws: UsbDisplayPackageError.invalidField("teamID")) {
      try AdminCommand.installDriver(package: obcy, resourcesDirectory: trudneZasoby, fileExists: { _ in true })
    }
    let zlaSuma = UsbDisplayPackage(bundleID: pakiet.bundleID, pkgId: pakiet.pkgId, version: pakiet.version, teamID: pakiet.teamID,
                                    sha256: "x; /bin/rm -rf /", file: pakiet.file)
    #expect(throws: UsbDisplayPackageError.invalidField("sha256")) {
      try AdminCommand.installDriver(package: zlaSuma, resourcesDirectory: trudneZasoby, fileExists: { _ in true })
    }
    let zlyPlik = UsbDisplayPackage(bundleID: pakiet.bundleID, pkgId: pakiet.pkgId, version: pakiet.version, teamID: pakiet.teamID,
                                    sha256: pakiet.sha256, file: "../../../tmp/x.pkg")
    #expect(throws: UsbDisplayPackageError.invalidField("file")) {
      try AdminCommand.installDriver(package: zlyPlik, resourcesDirectory: trudneZasoby, fileExists: { _ in true })
    }
  }

  // MARK: skrypt roota

  @Test func kolejnoscKrokowSkryptuRoota() throws {
    let kroki = [
      "set -eu",
      "/usr/bin/mktemp -d /private/tmp/moduleone-pkg.XXXXXX",
      #"/bin/cp "$1" "$d/p.pkg""#,
      #"/usr/sbin/pkgutil --check-signature "$d/p.pkg""#,
      #"/usr/bin/grep -qF "($3)""#,
      "/usr/bin/grep -qF 'Notarization: trusted'",
      #"/usr/bin/shasum -a 256 "$d/p.pkg""#,
      #"/usr/sbin/installer -pkg "$d/p.pkg" -target /"#,
    ]
    let indeksy = try kroki.map { try #require(linia($0), "brak kroku: \($0)") }
    #expect(indeksy == indeksy.sorted())
    #expect(Set(indeksy).count == indeksy.count)                             // każdy krok w osobnej linii
    #expect(linieSkryptu.first == "set -eu")
    #expect(linieSkryptu.last == #"/usr/sbin/installer -pkg "$d/p.pkg" -target /"#)
    // Katalog tymczasowy sprzątany przy każdym wyjściu.
    #expect(AdminCommand.installScript.contains(#"trap '/bin/rm -rf "$d"' EXIT"#))
  }

  @Test func kodyOdmowWKolejnosci() throws {
    #expect(linia("pkgutil --check-signature") != nil)
    #expect(linia("pkgutil --check-signature") == linia("|| exit 10"))
    #expect(linieSkryptu[try #require(linia("|| exit 11"))].contains(#""($3)""#))
    #expect(linieSkryptu[try #require(linia("|| exit 12"))].contains("'Notarization: trusted'"))
    #expect(linieSkryptu[try #require(linia("|| exit 13"))].contains(#"= "$2" ]"#))
    #expect(AdminRefusal.allCases.map(\.rawValue) == [10, 11, 12, 13])
    #expect(AdminRefusal.allCases.map(\.logClass) == ["podpis", "team-id", "notaryzacja", "suma"])
  }

  @Test func argumentyTylkoWeWlasciwychMiejscach() {
    // $1 (pkg z bundla) tylko w kopii; instalowana i sprawdzana jest kopia w katalogu roota (TOCTOU).
    #expect(linieSkryptu.filter { $0.contains("$1") } == [#"/bin/cp "$1" "$d/p.pkg""#])
    #expect(linieSkryptu.filter { $0.contains("$2") }.count == 1)
    #expect(linieSkryptu.filter { $0.contains("$3") }.count == 1)
    #expect(!AdminCommand.installScript.contains("$4"))
    #expect(!AdminCommand.installScript.contains("$@"))
    #expect(!AdminCommand.installScript.contains("eval"))
    // Każde wystąpienie zmiennej w cudzysłowie.
    for v in ["$1", "$2", "$3", "$d", "$s"] {
      let wszystkie = AdminCommand.installScript.components(separatedBy: v).count - 1
      let wCudzyslowie = AdminCommand.installScript.components(separatedBy: "\"\(v)").count - 1
        + AdminCommand.installScript.components(separatedBy: "\"(\(v))\"").count - 1
      #expect(wszystkie == wCudzyslowie, "niecytowane \(v)")
    }
  }

  @Test func programyZeSciezkaBezwzgledna() {
    // Pierwsze słowo każdego polecenia (po `;`, `|`, `||`, `$(`) jest wbudowane w sh albo ma ścieżkę bezwzględną.
    let wbudowane: Set<String> = ["set", "d=", "s=", "trap", "printf", "[", "exit"]
    let polecenia = AdminCommand.installScript
      .replacingOccurrences(of: "||", with: "\n").replacingOccurrences(of: "|", with: "\n")
      .replacingOccurrences(of: ";", with: "\n").replacingOccurrences(of: "$(", with: "\n")
      .components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    for p in polecenia {
      let slowo = String(p.split(separator: " ").first ?? "")
      #expect(slowo.hasPrefix("/") || wbudowane.contains(slowo), "polecenie bez ścieżki: \(p)")
    }
    for prog in ["/usr/bin/mktemp", "/bin/cp", "/usr/sbin/pkgutil", "/usr/bin/grep", "/usr/bin/shasum", "/usr/bin/cut",
                 "/usr/sbin/installer", "/bin/rm"] {
      #expect(AdminCommand.installScript.contains(prog + " "), "brak \(prog)")
    }
  }

  @Test func bezSlowOWaznosciCertyfikatu() {
    // K0-34: certyfikat producenta wygasa 2027-02-01, podpis ze znacznikiem czasu zostaje ważny (H-D4-14).
    let s = AdminCommand.installScript.lowercased()
    for slowo in ["expire", "valid", "ważn", "wygas", "date", "2027", "trusted timestamp"] {
      #expect(!s.contains(slowo), "skrypt roota sprawdza ważność: \(slowo)")
    }
    #expect(AdminCommand.installScript.contains("Notarization: trusted"))
  }

  @Test func skryptRootaBezDanych() {
    for dana in ["HMU42KYSV9", "ce38b4e3", "UsbDisplayV1.2.0.pkg", "/Applications", "moduleONE.app", "com.artinchip"] {
      #expect(!AdminCommand.installScript.contains(dana))
    }
  }

  // MARK: wynik

  @Test func wynikZKoduIStderr() {
    #expect(AdminCommand.outcome(exitStatus: 0, stderr: "") == .success)
    #expect(AdminCommand.outcome(exitStatus: 0, stderr: "cokolwiek (13)") == .success)
    let e = "0:310: execution error: The command exited with a non-zero status."
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: e + " (10)\n") == .refused(.signature))
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: e + " (11)") == .refused(.teamID))
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: e + " (12)") == .refused(.notarization))
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: e + " (13)") == .refused(.checksum))
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: "0:310: execution error: User canceled. (-128)\n") == .cancelled)
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: "0:310: execution error: Użytkownik anulował. (-128)") == .cancelled)
    // Błąd installera: komunikat w wielu liniach, numer na końcu.
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: "0:310: execution error: installer: Error - (2)\nfoo (1)") == .failed(code: 1))
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: "") == .failed(code: nil))
    #expect(AdminCommand.outcome(exitStatus: 127, stderr: "osascript: not found") == .failed(code: nil))
    #expect(AdminCommand.outcome(exitStatus: 1, stderr: "(10) i coś dalej") == .failed(code: nil))
    #expect(AdminOutcome.refused(.teamID).logClass == "odmowa-team-id")
    #expect(AdminOutcome.failed(code: nil).logClass == "błąd(?)")
  }
}
