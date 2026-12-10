// Etap 5 (połączenie bez linku): Maki tej samej sieci Tailscale, tożsamość Tailscale zamiast kodu, link otwarty
// z `modularos://`, prowadzony pierwszy start pod wcięciem i dwie flagi. Same czyste funkcje i maszyna stanów:
//   · `MultiplayerNearby.candidates` czyta wynik `tailscale status --json` (ten sam jedyny odczyt co `TailscaleProbe`):
//     Maki z macOS, bez tagów (Mac z tagiem nie należy do człowieka), nie wygasłe, pod `*.ts.net`, bez tego Maca, najwyżej
//     16; ten sam `UserID` co ten Mac = Twój Mac. Usługa potem sprawdza, które odpowiadają jako modularOS (`peers/nearby`).
//   · `TailscaleWhois`: drugi i ostatni odczyt Tailscale w aplikacji, `tailscale whois --json <ip>`, wyłącznie dla
//     adresu z przestrzeni Tailscale (100.64.0.0/10 albo fd7a:115c:a1e0::/48). Login z niego idzie do usługi jako
//     `tsLogin`; usługa porównuje go z loginem pary i dowodzi klucza pod adresem, zanim cokolwiek zmieni.
//   · `MultiplayerURLOpen`: z `modularos://` bierze tylko `join#v1.…` (≤ 1024 znaków, dekoder linku); wynik to karta
//     „Connect with” na stronie. Nigdy samo dołączenie, włączenie Multiplayera ani schowek.
//   · `MultiplayerSetupFlow`: kroki pierwszego startu pod wcięciem (Tailscale → włącz → zaproś), z wydarzeń, bez efektów.
// Żadna funkcja tu nie uruchamia procesu ani nie pisze na dysk.
import Foundation

/// Mac tej samej sieci Tailscale z `status --json`.
public struct MPNearbyMac: Equatable, Sendable {
  /// Adres wejścia Multiplayera (`https://<DNSName>:8443`).
  public var address: String
  /// Nazwa Maca (`HostName`).
  public var macName: String
  /// Imię właściciela (`User.DisplayName`, inaczej login przed `@`).
  public var ownerName: String
  /// Login Tailscale właściciela (mała litera); nil = brak wpisu.
  public var login: String?
  /// Pierwszy adres Tailscale (dla `whois`).
  public var ip: String?
  /// Ten sam właściciel co ten Mac.
  public var own: Bool
  public var online: Bool

  public init(address: String, macName: String, ownerName: String, login: String?, ip: String?, own: Bool, online: Bool = true) {
    self.address = address; self.macName = macName; self.ownerName = ownerName; self.login = login; self.ip = ip
    self.own = own; self.online = online
  }
}

public enum MultiplayerNearby {
  /// Najwięcej Maców w jednym pytaniu do usługi (`NEARBY_MAX`).
  public static let max = 16

  /// Kandydaci z `tailscale status --json`: macOS, bez tagów, nie wygasli, z adresem `*.ts.net`, bez tego Maca;
  /// najpierw w sieci, potem Twoje Maki, potem po imieniu. Zły JSON = pusta lista.
  public static func candidates(fromStatusJSON d: Data) -> [MPNearbyMac] {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let me = o["Self"] as? [String: Any] else { return [] }
    let users = o["User"] as? [String: Any] ?? [:]
    let selfUser = (me["UserID"] as? NSNumber)?.stringValue
    let selfAddress = (me["DNSName"] as? String).flatMap { MultiplayerFields.address(dnsName: $0) }
    var out: [MPNearbyMac] = []
    for case let p as [String: Any] in (o["Peer"] as? [String: Any] ?? [:]).values {
      guard (p["OS"] as? String)?.lowercased() == "macos",
            (p["Tags"] as? [Any] ?? []).isEmpty,
            p["Expired"] as? Bool != true,
            let dns = p["DNSName"] as? String,
            let address = MultiplayerFields.address(dnsName: dns), address != selfAddress else { continue }
      let uid = (p["UserID"] as? NSNumber)?.stringValue
      let u = uid.flatMap { users[$0] as? [String: Any] }
      let login = MultiplayerFields.login(u?["LoginName"] as? String)?.lowercased()
      let display = (u?["DisplayName"] as? String).map { MultiplayerPane.clean($0) }.flatMap { $0.isEmpty ? nil : $0 }
      let owner = display ?? login.map { String($0.split(separator: "@").first ?? Substring($0)) } ?? "Someone"
      let host = MultiplayerPane.clean((p["HostName"] as? String) ?? String(dns.split(separator: ".").first ?? ""))
      let ip = (p["TailscaleIPs"] as? [String])?.first { TailscaleWhois.isTailnetIP($0) }
      out.append(MPNearbyMac(address: address, macName: host.isEmpty ? "Mac" : host, ownerName: owner, login: login,
                             ip: ip, own: uid != nil && uid == selfUser, online: p["Online"] as? Bool ?? true))
    }
    out.sort { a, b in
      if a.online != b.online { return a.online }
      if a.own != b.own { return a.own }
      let byOwner = a.ownerName.localizedCaseInsensitiveCompare(b.ownerName)
      if byOwner != .orderedSame { return byOwner == .orderedAscending }
      return a.macName.localizedCaseInsensitiveCompare(b.macName) == .orderedAscending
    }
    return Array(out.prefix(max))
  }

  /// Wiersz listy: Mac z odpowiedzią usługi i ze stanem pary tutaj.
  public struct Row: Equatable, Sendable {
    public enum State: Equatable, Sendable {
      /// modularOS z kluczem dowiedzionym pod adresem: „Invite”.
      case ready
      /// Starsza wersja modularOS (bez trasy klucza): „Send link” (link dla tego konta).
      case older
    }
    public var mac: MPNearbyMac
    public var state: State
  }

  /// Lista do pokazania: tylko Maki, które odpowiadają jako modularOS i nie mają tu pary (po adresie). Para usunięta
  /// znika z listy kontaktów, więc jej Mac wraca na tę listę i można go zaprosić od nowa.
  public static func rows(_ macs: [MPNearbyMac], answers: [MPNearbyAnswer], paired: Set<String>) -> [Row] {
    let byAddress = Dictionary(answers.map { ($0.address, $0.state) }, uniquingKeysWith: { a, _ in a })
    return macs.compactMap { m in
      if paired.contains(m.address) { return nil }
      switch byAddress[m.address] {
      case .modularos?: return Row(mac: m, state: .ready)
      case .older?: return Row(mac: m, state: .older)
      default: return nil
      }
    }
  }
}

extension MultiplayerNearby {
  /// Kolejność listy „+ Invite” na stronie: najpierw osoby, potem (pod małym podpisem „Your Macs”) własne Maki.
  public static func grouped(_ rows: [Row]) -> (people: [Row], macs: [Row]) {
    (rows.filter { !$0.mac.own }, rows.filter(\.mac.own))
  }
}

/// `tailscale whois --json <ip>`: jedyne inne argumenty, z jakimi aplikacja woła Tailscale (obok `status --json`).
public enum TailscaleWhois {
  /// Argumenty dla adresu z przestrzeni Tailscale; nil dla każdego innego napisu (nic się nie uruchamia).
  public static func args(_ ip: String) -> [String]? { isTailnetIP(ip) ? ["whois", "--json", ip] : nil }

  /// 100.64.0.0/10 (IPv4 CGNAT Tailscale) albo fd7a:115c:a1e0::/48 (IPv6 Tailscale); tylko cyfry i separatory.
  public static func isTailnetIP(_ s: String) -> Bool {
    if s.isEmpty || s.count > 45 { return false }
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    if parts.count == 4 {
      let n = parts.compactMap { p -> Int? in
        guard !p.isEmpty, p.count <= 3, p.allSatisfy(\.isASCII), p.allSatisfy(\.isNumber) else { return nil }
        return Int(p)
      }
      guard n.count == 4, n.allSatisfy({ $0 <= 255 }) else { return false }
      return n[0] == 100 && (64...127).contains(n[1])
    }
    let lower = s.lowercased()
    guard lower.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":") }) else { return false }
    return lower.hasPrefix("fd7a:115c:a1e0:")
  }

  /// Login z wyniku `whois --json` (`UserProfile.LoginName`, mała litera); nil przy węźle z tagiem albo złym JSON-ie.
  public static func login(fromJSON d: Data) -> String? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let u = o["UserProfile"] as? [String: Any] else { return nil }
    if let node = o["Node"] as? [String: Any], !((node["Tags"] as? [Any]) ?? []).isEmpty { return nil }
    return MultiplayerFields.login(u["LoginName"] as? String)?.lowercased()
  }

  /// Ten sam człowiek: login z `whois` i login pary (bez wielkości liter); brak któregoś = nie.
  public static func same(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b, !a.isEmpty else { return false }
    return a.lowercased() == b.lowercased()
  }
}

extension TailscaleProbe {
  /// Surowy `status --json` (te same argumenty co `detect()`); blokuje do 3 s — poza wątkiem głównym.
  public func statusJSON() -> Data? {
    guard let bin = binary(),
          let r = runner.run(path: bin, args: Self.args, env: Self.environment(base: baseEnv), timeout: Self.timeout),
          r.status == 0 else { return nil }
    return r.out
  }

  /// Login Tailscale pod adresem `ip` (`whois --json`); nil = adres spoza Tailscale, brak programu albo odpowiedzi.
  /// Blokuje do 3 s — poza wątkiem głównym.
  public func whoisLogin(ip: String) -> String? {
    guard let args = TailscaleWhois.args(ip), let bin = binary(),
          let r = runner.run(path: bin, args: args, env: Self.environment(base: baseEnv), timeout: Self.timeout),
          r.status == 0 else { return nil }
    return TailscaleWhois.login(fromJSON: r.out)
  }
}

/// `modularos://…` otwarty z innej aplikacji (przeglądarka, wiadomość).
public enum MultiplayerURLOpen {
  /// Link z zaproszeniem do pokazania na karcie „Connect with”; nil dla każdego innego adresu (inny host, inna wersja,
  /// za długi, nie do odczytania albo wygasły). Nic tu nie łączy, nie włącza i nie dotyka schowka.
  public static func link(_ url: URL, now: Date = Date()) -> String? {
    let s = url.absoluteString
    guard s.count <= MultiplayerInviteLink.maxLength, url.scheme?.lowercased() == "modularos",
          url.host?.lowercased() == "join", s.hasPrefix(MultiplayerInviteLink.prefix),
          MultiplayerInviteLink.decode(s, now: now) != nil else { return nil }
    return s
  }
}

/// Flagi etapu 5 (UserDefaults aplikacji).
public enum MultiplayerFlags {
  /// „Trust new key” i „Pair” jednym kliknięciem przez tożsamość Tailscale (`whois` + dowód klucza). Domyślnie wyłączone.
  public static let tailscaleIdentity = "multiplayer.tailscaleIdentity"
  /// Prowadzony pierwszy start pod wcięciem zakończony albo zamknięty.
  public static let setupDone = "multiplayer.setupDone"

  public static func identityOn(_ s: FlagStorage) -> Bool { s.object(forKey: tailscaleIdentity) as? Bool ?? false }
  public static func setIdentity(_ on: Bool, _ s: FlagStorage) { s.set(on, forKey: tailscaleIdentity) }
  public static func setupDone(_ s: FlagStorage) -> Bool { s.object(forKey: setupDone) as? Bool ?? false }
  public static func markSetupDone(_ s: FlagStorage) { s.set(true, forKey: setupDone) }
}

/// Prowadzony pierwszy start Multiplayera pod wcięciem: jedna karta, jeden krok, jeden przycisk. Maszyna stanów bez
/// efektów; skutki (otwarcie Tailscale, włączenie, strona zaproszenia) wykonuje właściciel karty po `next`.
public struct MultiplayerSetupFlow: Equatable, Sendable {
  public enum Step: String, Equatable, Sendable, CaseIterable {
    /// Brak programu Tailscale.
    case getTailscale
    /// Tailscale jest, ale nie działa albo czeka na logowanie.
    case signIn
    /// Tailscale połączony, Multiplayer wyłączony.
    case turnOn
    /// Włączony, czeka na nasłuch.
    case starting
    /// Słucha: zaproś kogoś (lista Maców tej sieci).
    case invite
    /// Koniec: karta znika (i nie wraca: `MultiplayerFlags.setupDone`).
    case done
  }

  public enum Event: Equatable, Sendable {
    case tailscale(TailscaleState)
    case multiplayer(on: Bool, listening: Bool)
    /// Pierwsza para stoi (Mac albo osoba).
    case paired
    /// Człowiek zamknął kartę („Not now”).
    case dismissed
  }

  public private(set) var step: Step
  private var tailscale: TailscaleState = .none
  private var on = false
  private var listening = false

  public init(done: Bool = false) { step = done ? .done : .getTailscale }

  public mutating func handle(_ e: Event) {
    if step == .done { return }
    switch e {
    case let .tailscale(t): tailscale = t
    case let .multiplayer(o, l): on = o; listening = l
    case .paired, .dismissed: step = .done; return
    }
    step = Self.step(tailscale: tailscale, on: on, listening: listening)
  }

  static func step(tailscale: TailscaleState, on: Bool, listening: Bool) -> Step {
    if listening { return .invite }
    switch tailscale {
    case .none: return .getTailscale
    case .installed, .needsLogin: return .signIn
    case .connected: return on ? .starting : .turnOn
    }
  }

  /// Wartość `multiplayer.setup` polecenia `modularos`.
  public static func word(_ s: Step) -> String {
    switch s {
    case .getTailscale: return "get tailscale"
    case .signIn: return "sign in"
    case .turnOn: return "turn on"
    case .starting: return "starting"
    case .invite: return "invite"
    case .done: return "done"
    }
  }

  /// Słowa karty: tytuł, jedno zdanie i przycisk (nil = bez przycisku, tylko czekanie).
  public struct Card: Equatable, Sendable {
    public var title: String
    public var text: String
    public var button: String?
  }

  public var card: Card? {
    switch step {
    case .getTailscale: return Card(title: "Talk to other Macs", text: "Multiplayer works over Tailscale. Get it first.", button: "Get Tailscale")
    case .signIn: return Card(title: "Sign in to Tailscale", text: "Open Tailscale and sign in. Come back here after.", button: "Open Tailscale")
    case .turnOn: return Card(title: "Turn on Multiplayer", text: "Macs and people you pair with can reach this Mac.", button: "Turn on")
    case .starting: return Card(title: "Starting…", text: "One moment.", button: nil)
    case .invite: return Card(title: "Invite someone", text: "Pick a Mac on your Tailscale network.", button: "Invite")
    case .done: return nil
    }
  }
}
