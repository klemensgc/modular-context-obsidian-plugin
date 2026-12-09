// „Let people reach this Mac”: wejście Multiplayera w sieci Tailscale włączane jednym kliknięciem. Kliknięcie uruchamia
// dokładnie to samo polecenie, które ekran pokazuje do skopiowania (`MultiplayerPane.command`), przez binarkę Tailscale
// znalezioną na stałej liście miejsc.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerServeTests`):
//   · nic nie uruchamia się samo: ani przy starcie, ani przy otwarciu ekranu, ani przy tworzeniu linku; polecenie
//     rusza wyłącznie z `turnOn()` / `turnOff()`, które woła klik w przycisk;
//   · binarka tylko z listy `candidates` (bez PATH powłoki użytkownika), bez sudo i bez powłoki: argumenty idą prosto
//     do procesu; argumenty włączenia są tymi samymi słowami co polecenie do skopiowania;
//   · każde uruchomienie ma limit czasu; brak binarki, kod wyjścia inny niż 0 albo limit = jedno zdanie i polecenie
//     do skopiowania (droga awaryjna przez Terminal);
//   · wyłączenie (`serve --https=8443 off`) zdejmuje tylko wejście Multiplayera, nigdy całej konfiguracji serve;
//   · po restarcie aplikacja pamięta tylko to, że wejście włączono stąd (ustawienie aplikacji `serveOnKey`, nie plik
//     usługi ani odczyt Tailscale): wiersz pokazuje „On · turned on from this Mac” bez uruchamiania czegokolwiek.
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

/// Stan wiersza „Let people reach this Mac”.
public enum MPServeState: Equatable, Sendable {
  /// Nic nie uruchomiono stąd (albo ostatnio wyłączono stąd).
  case idle
  case working
  case on
  case off
  /// Jedno zdanie błędu; widok pokazuje pod nim polecenie do skopiowania.
  case failed(String)
}

/// Wiersz „Let people reach this Mac” jako dane i jego dwa gesty. Po restarcie stan „on” wraca z ustawienia aplikacji
/// (wejście włączone stąd), bez sprawdzania i bez uruchamiania Tailscale.
public final class MultiplayerServeModel {
  public static let title = "Let people reach this Mac"
  public static let explain = "Opens the Multiplayer entrance on this Mac to your Tailscale network only."
  public static let sharing = "People on another Tailscale account also need this Mac shared with them in Tailscale."
  public static let sharingLink = "How to share a Mac in Tailscale"
  public static let sharingURL = URL(string: "https://tailscale.com/kb/1084/sharing")!
  public static let noBinary = "Tailscale isn’t installed where modularOS looks. Run this once in Terminal instead:"
  public static let refused = "Tailscale didn’t turn it on. Run this once in Terminal instead:"
  public static let tooSlow = "Tailscale didn’t answer in time. Run this once in Terminal instead:"
  public static let offRefused = "Tailscale didn’t turn it off. Run this once in Terminal instead:"
  public static let onWord = "On · turned on from this Mac"
  /// Ustawienie aplikacji: wejście włączone kliknięciem na tym Macu (zdejmuje je udane „Turn off”).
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
    if (store?.object(forKey: Self.serveOnKey) as? Bool) == true { state = .on }
    self.runner = runner
    self.candidates = candidates
    self.isExecutable = isExecutable
    self.background = background
    self.main = main
    self.log = log
  }

  /// Polecenie wyłączenia do skopiowania (gdy klik nie zadziałał).
  public static func offCommand(_ name: String) -> String { ([name] + MultiplayerServe.offArguments).joined(separator: " ") }

  /// Klik „Turn on”.
  public func turnOn() { run(MultiplayerServe.onArguments, success: .on, refusal: Self.refused) }

  /// Klik „Turn off”.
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
