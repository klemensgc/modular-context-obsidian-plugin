// Prowadzony pierwszy start Multiplayera pod wcięciem (etap 3, luka z etapu 5): karta w People z czterema krokami
// (Get Tailscale → Open Tailscale → Turn on → Invite), każdy z jednym zdaniem i jednym przyciskiem. Aplikacja sama
// sprawdza wynik kroku (odczyt Tailscale co `probeMs` i stan Multiplayera), więc człowiek nie potwierdza niczego
// drugim kliknięciem. Maszyna kroków: `MultiplayerSetupFlow` (etap 5); tu tylko kiedy karta stoi i co robi przycisk.
// Plik celowo bez „Setup” w nazwie: strażnik okna „Set Up This Mac” (testy.sh) czyta pliki Setup* i nie dopuszcza
// w nich adresów sieciowych; ta karta nie jest tym oknem.
//
// Zasady (testy w `Etap3RozmowaTests`):
//   · karta stoi przy włączonym dodatku Multiplayer, gdy pierwszy start nie jest zakończony i nie ma żadnej pary;
//   · pierwsza para albo „Not now” kończy pierwszy start na stałe (`MultiplayerFlags.setupDone`);
//   · przycisk nigdy nie wysyła niczego do innego Maca: otwiera stronę Tailscale, aplikację Tailscale, włącza
//     Multiplayer na tym Macu (ten sam gest co przełącznik w Ustawieniach) albo otwiera „+ Invite”.
import Foundation

public enum RightPeopleSetup {
  /// Co ile karta czyta Tailscale, gdy stoi.
  public static let probeMs: Double = 3_000
  public static let notNow = "Not now"
  public static let downloadURL = "https://tailscale.com/download/mac"

  /// Gest przycisku karty.
  public enum Go: Equatable, Sendable {
    case getTailscale, openTailscale, turnOn, invite
  }

  /// Karta stoi: dodatek włączony, pierwszy start niezakończony i żadnej pary.
  public static func shows(plugin: Bool, done: Bool, hasPair: Bool) -> Bool { plugin && !done && !hasPair }

  public static func go(_ s: MultiplayerSetupFlow.Step) -> Go? {
    switch s {
    case .getTailscale: return .getTailscale
    case .signIn: return .openTailscale
    case .turnOn: return .turnOn
    case .invite: return .invite
    case .starting, .done: return nil
    }
  }

  /// Numer kroku do kropek („1 of 4”); `starting` liczy się jako krok włączenia.
  public static func index(_ s: MultiplayerSetupFlow.Step) -> Int {
    switch s {
    case .getTailscale: return 0
    case .signIn: return 1
    case .turnOn, .starting: return 2
    case .invite, .done: return 3
    }
  }

  public static let steps = 4
}
