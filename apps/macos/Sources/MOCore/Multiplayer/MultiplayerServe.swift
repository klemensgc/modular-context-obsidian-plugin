// Wejście Multiplayera w sieci Tailscale (port 8443): jedno, stałe polecenie `tailscale serve`, to samo, które ekran
// pokazuje do skopiowania (`MultiplayerPane.command`), uruchamiane przez binarkę Tailscale znalezioną na stałej liście
// miejsc. Kiedy je uruchomić, rozstrzyga strażnik wejścia (`MultiplayerServeGuard`): przy włączonym Multiplayerze sam
// sprawdza wejście i je odtwarza. Dawna reguła „nic nie uruchamia się samo” jest uchylona; zostaje wszystko, co ją
// zastępuje (zasady niżej).
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerServeTests` i `MultiplayerServeGuardTests`):
//   · binarka tylko z listy `candidates` (bez PATH powłoki użytkownika), bez sudo i bez powłoki: argumenty idą prosto
//     do procesu; argumenty włączenia są tymi samymi słowami co polecenie do skopiowania;
//   · każde uruchomienie ma limit czasu; brak binarki, kod wyjścia inny niż 0 albo limit = jedno zdanie i polecenie
//     do skopiowania (droga awaryjna przez Terminal);
//   · wyłączenie (`serve --https=8443 off`) zdejmuje tylko wejście Multiplayera, nigdy całej konfiguracji serve;
//   · ustawienie aplikacji `serveOnKey` mówi tylko, że wejście otwarto stąd (wyłączenie Multiplayera zdejmuje je
//     wtedy i tylko wtedy); stan wejścia nigdy z niego nie pochodzi: model startuje jako `idle`, a prawdę o wejściu
//     mówi odczyt strażnika.
import Foundation

public enum MultiplayerServe {
  /// Miejsca binarki Tailscale, sprawdzane po kolei: aplikacja, potem instalacje CLI.
  public static let candidates = [
    TailscaleProbe.appBinary,
    "/usr/local/bin/tailscale",
    "/opt/homebrew/bin/tailscale",
  ]
  /// Limit jednego uruchomienia.
  public static let timeout: TimeInterval = 20

  /// Argumenty włączenia: polecenie z ekranu bez nazwy programu.
  public static var onArguments: [String] {
    ["serve", "--bg", "--https=\(MultiplayerAddress.servePort)", "http://127.0.0.1:\(DOCK_MP_PORT_DEFAULT)"]
  }

  /// Argumenty wyłączenia: tylko wejście Multiplayera (port 8443), nie strona telefonu ani reszta serve.
  public static var offArguments: [String] { ["serve", "--https=\(MultiplayerAddress.servePort)", "off"] }

  /// Pierwsza wykonywalna binarka z listy; nil = Tailscale nie stoi w żadnym ze znanych miejsc.
  public static func binary(in list: [String] = candidates,
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
    list.first(where: isExecutable)
  }

  /// Środowisko procesu: bez PATH i zmiennych powłoki użytkownika.
  public static func environment(home: String = NSHomeDirectory()) -> [String: String] {
    ["TAILSCALE_BE_CLI": "1", "HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
  }
}

/// Stan ostatniego uruchomienia polecenia wejścia (nie stan wejścia: ten mówi odczyt strażnika).
public enum MPServeState: Equatable, Sendable {
  /// W tym przebiegu aplikacji nic jeszcze nie uruchomiono.
  case idle
  case working
  case on
  case off
  /// Jedno zdanie błędu; widok pokazuje pod nim polecenie do skopiowania.
  case failed(String)
}

/// Polecenie wejścia i jego dwa kierunki: `turnOn()` (naprawa strażnika) i `turnOff()` (wyłączenie Multiplayera albo
/// `reach off`). Po restarcie stan zaczyna się od `idle`: zapamiętane ustawienie niczego nie pokazuje jako „on”.
public final class MultiplayerServeModel {
  public static let sharing = "People on another Tailscale account also need this Mac shared with them in Tailscale."
  public static let sharingLink = "How to share a Mac in Tailscale"
  public static let sharingURL = URL(string: "https://tailscale.com/kb/1084/sharing")!
  public static let noBinary = "Tailscale isn’t installed where modularOS looks. Run this once in Terminal instead:"
  public static let refused = "Tailscale didn’t turn it on. Run this once in Terminal instead:"
  public static let tooSlow = "Tailscale didn’t answer in time. Run this once in Terminal instead:"
  public static let offRefused = "Tailscale didn’t turn it off. Run this once in Terminal instead:"
  /// Ustawienie aplikacji: wejście otwarte z tego Maca (zapisuje je udane włączenie, zdejmuje udane wyłączenie).
  public static let serveOnKey = "multiplayer.serveTurnedOnHere"

  public private(set) var state: MPServeState = .idle
  public var onChange: (() -> Void)?

  private let runner: TailscaleRunner
  private let candidates: [String]
  private let isExecutable: (String) -> Bool
  private let background: (@escaping () -> Void) -> Void
  private let main: (@escaping () -> Void) -> Void
  private let log: (String) -> Void
  private let store: FlagStorage?

  public init(runner: TailscaleRunner = ProcessTailscaleRunner(), candidates: [String] = MultiplayerServe.candidates,
              isExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
              background: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) },
              main: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
              log: @escaping (String) -> Void = { _ in }, store: FlagStorage? = nil) {
    self.store = store
    self.runner = runner
    self.candidates = candidates
    self.isExecutable = isExecutable
    self.background = background
    self.main = main
    self.log = log
  }

  /// Polecenie wyłączenia do skopiowania (gdy wyłączenie nie zadziałało).
  public static func offCommand(_ name: String) -> String { ([name] + MultiplayerServe.offArguments).joined(separator: " ") }

  /// Otwarcie wejścia (naprawa strażnika).
  public func turnOn() { run(MultiplayerServe.onArguments, success: .on, refusal: Self.refused) }

  /// Zdjęcie wejścia: tylko port 8443.
  public func turnOff() { run(MultiplayerServe.offArguments, success: .off, refusal: Self.offRefused) }

  private func run(_ args: [String], success: MPServeState, refusal: String) {
    guard state != .working else { return }
    guard let bin = MultiplayerServe.binary(in: candidates, isExecutable: isExecutable) else {
      log("mp.serve no-binary")
      set(.failed(Self.noBinary))
      return
    }
    set(.working)
    let runner = self.runner
    background { [weak self] in
      let r = runner.run(path: bin, args: args, env: MultiplayerServe.environment(), timeout: MultiplayerServe.timeout)
      self?.main {
        guard let self else { return }
        guard let r else { self.log("mp.serve timeout"); self.set(.failed(Self.tooSlow)); return }
        self.log("mp.serve exit=\(r.status)")
        if r.status == 0 { self.remember(success == .on) }
        self.set(r.status == 0 ? success : .failed(refusal))
      }
    }
  }

  private func remember(_ on: Bool) {
    if on { store?.set(true, forKey: Self.serveOnKey) } else { store?.removeObject(forKey: Self.serveOnKey) }
  }

  private func set(_ s: MPServeState) {
    state = s
    onChange?()
  }
}
