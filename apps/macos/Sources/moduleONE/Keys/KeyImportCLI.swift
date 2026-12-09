// Ukryte polecenie importu klucza (GLOS, 14.11): `moduleONE --import-key <elevenlabs|openai>` czyta klucz ze STDIN
// (nigdy z argumentów — argv widać w `ps`), zapisuje go do sejfu `KeyVault` na pęku kluczy z przełącznikiem
// superagenta WYŁĄCZONYM i kończy proces bez startu aplikacji (bez okien, demona i drugiej instancji). Wpis tworzy
// binarka aplikacji, więc ACL wpisu = tożsamość podpisu tej aplikacji — uruchamiać na zainstalowanej, podpisanej
// stałą tożsamością kopii, inaczej zainstalowana aplikacja wpisu nie przeczyta (Ustawienia pokażą „Remove it and
// paste it again”). Odmowa przy terminalu na wejściu (wpisany klucz zostałby w historii/echu). Na wyjściu tylko
// dostawca, długość i maska z najwyżej 3 znakami; kody wyjścia: 0 zapisano, 2 użycie, 3 zły klucz, 4 pęk kluczy.
import Foundation
import MOCore

enum KeyImportCLI {
  static let flag = "--import-key"
  static let maxInput = 4096

  /// nil = zwykły start aplikacji (flagi nie ma).
  static func runIfRequested(_ args: [String]) -> Int32? {
    guard let i = args.firstIndex(of: flag) else { return nil }
    guard i + 1 < args.count, let p = KeyProvider(rawValue: args[i + 1]) else {
      say("usage: moduleONE \(flag) <\(KeyProvider.allCases.map(\.rawValue).joined(separator: "|"))>  (key on stdin)")
      return 2
    }
    guard isatty(STDIN_FILENO) == 0 else {
      say("refusing: pipe the key on stdin, do not type it")
      return 2
    }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard data.count <= maxInput, let raw = String(data: data, encoding: .utf8) else {
      say("invalid key (input)")
      return 3
    }
    let vault = KeyVault(store: KeychainSecretStore())
    switch vault.save(p, key: raw) {
    case let .saved(masked):
      say("ok: \(p.rawValue) key saved in the keychain (\(masked)), superagent off")
      return 0
    case let .invalid(problem):
      say("invalid key (\(problem.rawValue))")
      return 3
    case .failed:
      say("keychain write failed")
      return 4
    }
  }

  private static func say(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
  }
}
