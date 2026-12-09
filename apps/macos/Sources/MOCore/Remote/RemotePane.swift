// Panel Settings › Remote access jako dane (WP-REMOTE PLAN §11):
// czysta funkcja (stan sejfu, status z `GET /api/remote/sync`, oczekujące urządzenia, czy usługa zna `remote`, zegar)
// → wiersze `OnbRow` w kolejności §11 (1 przełącznik, 2 hasło, 3 adres + komenda, 4 status, 5 urządzenia
// i oczekujące, 6 powiadomienia, 7 blokada, 8 Reset jako odnośnik). Widok (`RemoteSettingsView`) tylko to rysuje.
// Teksty po angielsku, co do słowa z PLAN §11 (przypięte `RemotePaneTests`). Bez AppKit.
import Foundation

/// Wiersz panelu: `OnbRow` (tytuł, podpis, przycisk główny) + to, czego `OnbRow` nie niesie.
public struct RemoteRow: Equatable, Sendable, Identifiable {
  public var row: OnbRow
  /// Przyciski przed głównym (`Allow` przed `Deny`; `Detect` przed `Copy`).
  public var more: [OnbButton]
  /// Przełącznik zamiast przycisku (wiersze 1 i 6): stan i czy można go ruszyć.
  public var toggle: Bool?
  public var toggleEnabled: Bool
  /// Urządzenie albo oczekujące, którego dotyczą `Revoke` / `Allow` / `Deny`.
  public var target: String?
  /// Wiersz adresu: bieżąca wartość pola (nil = puste).
  public var field: String?
  /// Wiersz komendy: tekst do skopiowania (krój stałej szerokości).
  public var code: String?

  public var id: String { row.id }

  public init(_ row: OnbRow, more: [OnbButton] = [], toggle: Bool? = nil, toggleEnabled: Bool = true,
              target: String? = nil, field: String? = nil, code: String? = nil) {
    self.row = row
    self.more = more
    self.toggle = toggle
    self.toggleEnabled = toggleEnabled
    self.target = target
    self.field = field
    self.code = code
  }

  /// Wszystkie przyciski wiersza w kolejności rysowania (do testów i widoku).
  public var buttons: [OnbButton] {
    var out = more
    if case let .button(b) = row.trailing { out.append(b) }
    return out
  }
}

public struct RemotePaneInput: Equatable, Sendable {
  public var vault: RemoteVaultState
  /// `status` z ostatniego poprawnego sync; nil = jeszcze nie było (albo dostęp wyłączony).
  public var status: RemoteSyncStatus?
  public var pending: [RemotePending]
  /// `remote` w `/api/capabilities`: nil = jeszcze nie wiadomo, false = usługa starsza niż ta funkcja.
  public var serviceSupportsRemote: Bool?
  /// Port furtki z `DockPaths.remotePort` (nil = katalog piaskownicy bez portu: domyślny w tekstach).
  public var remotePort: Int?
  /// Zegar aplikacji w ms (ważność oczekujących, „last seen”).
  public var now: Int64
  public var timeZone: TimeZone
  /// Klasa ostatniego błędu sync i liczba kolejnych nieudanych prób (`RemoteSnapshot.syncError`, szlif 5).
  public var syncError: String?
  public var syncErrorStreak: Int
  /// Jak Tailscale jest na tym Macu (`TailscaleProbe.install`) — od tego zależy polecenie do skopiowania.
  public var tailscale: TailscaleInstall

  public init(vault: RemoteVaultState, status: RemoteSyncStatus? = nil, pending: [RemotePending] = [],
              serviceSupportsRemote: Bool? = true, remotePort: Int? = DOCK_REMOTE_PORT_DEFAULT, now: Int64,
              timeZone: TimeZone = .current, syncError: String? = nil, syncErrorStreak: Int = 0,
              tailscale: TailscaleInstall = .cli) {
    self.tailscale = tailscale
    self.syncError = syncError
    self.syncErrorStreak = syncErrorStreak
    self.vault = vault
    self.status = status
    self.pending = pending
    self.serviceSupportsRemote = serviceSupportsRemote
    self.remotePort = remotePort
    self.now = now
    self.timeZone = timeZone
  }
}

public enum RemotePane {
  public static let title = "Remote access"
  public static let lead = "Answer and prompt your agents from your phone."
  /// Zdanie arkusza włączenia (PLAN §11 wiersz 1, co do słowa). Jedno źródło także dla pytania aplikacji przy wcięciu:
  /// `card` operacji `remote.access` w liście operacji to dosłownie to zdanie (test listy w usłudze i `AppAskTests`).
  public static let enableSheet = "This opens a second door to modularOS. It still listens only on this Mac; your private network carries it to your phone. Anyone who signs in can answer and prompt your agents, which means running commands on this Mac. Nothing goes through our servers."
  public static let turnOn = "Turn On"
  public static let cancel = "Cancel"
  public static let needsNewer = "Needs a newer agents service"
  public static let lockText = "Password sign-in is locked after 20 failed attempts."
  /// Rekord nieczytelny (odmowa w oknie pęku kluczy, inny podpis, zły kształt): przełącznik czyta pęk jeszcze raz, więc
  /// Reset (kasuje sparowane telefony) nie jest jedyną drogą.
  public static let unreadable = "The saved remote access settings can't be read. Turn it on to read them again, or reset them to start again."
  public static let resetTitle = "Reset remote access…"
  public static let resetConfirm = "This removes the password, the address and every signed-in device. Phones have to sign in again."
  public static let addressPlaceholder = "https://your-mac.your-tailnet.ts.net"
  public static let passwordSheetTitle = "Password for remote access"
  public static let passwordSheetNote = "At least 10 characters. Your phone asks for it once per device."

  /// Po ilu kolejnych nieudanych sync panel mówi „Can't confirm”.
  public static let syncErrorAfter = 3
  public static let syncErrorNote = "Sign-ins from new devices are not saved until this clears. Restart modularOS."

  public static func port(_ i: RemotePaneInput) -> Int { i.remotePort ?? DOCK_REMOTE_PORT_DEFAULT }

  /// Komenda do skopiowania (PLAN §11 wiersz 3). Sama aplikacja Tailscale (bez `tailscale` w PATH) → pełna ścieżka binarki.
  public static func serveCommand(port: Int, tailscale: TailscaleInstall = .cli) -> String {
    "\(TailscaleProbe.commandName(tailscale)) serve --bg --https=443 http://127.0.0.1:\(port)"
  }
  public static func closeCommand(_ t: TailscaleInstall = .cli) -> String { "\(TailscaleProbe.commandName(t)) serve --https=443 off" }
  public static func commandNote(_ t: TailscaleInstall = .cli) -> String {
    let note = "Run this once in Terminal. To close the door later: \(closeCommand(t))."
    return t == .none ? notInstalled + " " + note : note
  }
  public static let notInstalled = "Tailscale is not installed on this Mac. Get it at tailscale.com/download."

  // MARK: status (wiersz 4)

  /// Tekst statusu i ton. Najpierw to, co aplikacja wie sama (wyłączone, brak hasła, brak adresu), potem `gate`.
  public static func status(_ i: RemotePaneInput) -> (String, OnbTone) {
    guard let r = i.vault.record, r.enabled else { return ("Off", .neutral) }
    if r.account.password == nil { return ("Set a password to finish", .waiting) }
    if r.origin == nil { return ("Add the address to finish", .waiting) }
    if let e = i.syncError, i.syncErrorStreak >= syncErrorAfter { return ("Can't confirm (\(e))", .bad) }
    switch i.status?.gate {
    case "listening"?: return ("Listening", .ok)
    case "port-busy"?: return ("Port \(port(i)) is in use", .bad)
    case "no-credential"?: return ("Set a password to finish", .waiting)
    case "no-origin"?: return ("Add the address to finish", .waiting)
    case "off"?: return ("Off", .neutral)
    case nil: return ("Checking…", .neutral)
    case let g?: return ("Not listening (\(g))", .bad)
    }
  }

  // MARK: czas

  static func formatter(_ f: String, _ tz: TimeZone) -> DateFormatter {
    let d = DateFormatter()
    d.locale = Locale(identifier: "en_US_POSIX")
    d.timeZone = tz
    d.dateFormat = f
    return d
  }

  /// „Set Nov 17”.
  public static func setOn(_ ms: Int64, tz: TimeZone) -> String {
    "Set " + formatter("MMM d", tz).string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
  }

  /// „just now”, „2 min ago”, „3 h ago”, „Nov 12”.
  public static func ago(_ ms: Int64, now: Int64, tz: TimeZone) -> String {
    let s = max(0, (now - ms) / 1000)
    if s < 60 { return "just now" }
    if s < 3600 { return "\(s / 60) min ago" }
    if s < 86_400 { return "\(s / 3600) h ago" }
    return formatter("MMM d", tz).string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
  }

  /// „1:42” do `expiresAt`.
  public static func countdown(_ expiresAt: Int64, now: Int64) -> String {
    let s = max(0, (expiresAt - now + 999) / 1000)
    return "\(s / 60):" + String(format: "%02d", s % 60)
  }

  /// Oczekujące jeszcze ważne (zegar aplikacji), najstarsze pierwsze.
  public static func livePending(_ i: RemotePaneInput) -> [RemotePending] {
    i.pending.filter { i.now < $0.expiresAt }.sorted { $0.createdAt < $1.createdAt }
  }

  // MARK: wiersze

  public static func rows(_ i: RemotePaneInput) -> [RemoteRow] {
    let toggleTitle = "Remote access"
    if i.serviceSupportsRemote == false {
      return [RemoteRow(OnbRow(id: "remote", icon: .sessions, title: toggleTitle,
                               subtitle: "Update modularOS to use remote access.", hint: true,
                               trailing: .status(needsNewer, .neutral, dot: false)))]
    }
    switch i.vault {
    case .unreadable:
      return [RemoteRow(OnbRow(id: "remote", icon: .warn, title: toggleTitle, subtitle: unreadable, hint: true),
                        toggle: false, toggleEnabled: true)]
    case .none:
      return [toggleRow(on: false),
              RemoteRow(OnbRow(id: "status", icon: .check, title: "Status", subtitle: "Nothing listens for your phone.",
                               trailing: .status("Off", .neutral, dot: false)))]
    case let .record(r):
      guard r.enabled else {
        return [toggleRow(on: false),
                RemoteRow(OnbRow(id: "status", icon: .check, title: "Status", subtitle: "Nothing listens for your phone.",
                                 trailing: .status("Off", .neutral, dot: false)))]
      }
      var out: [RemoteRow] = [toggleRow(on: true)]
      // 2. hasło
      if let p = r.account.password {
        out.append(RemoteRow(OnbRow(id: "password", icon: .keyboard, title: "Password", subtitle: setOn(p.setAt, tz: i.timeZone),
                                    trailing: .button(OnbButton("Change…", style: .secondary,
                                                                action: .settings(.remoteSetPassword))))))
      } else {
        out.append(RemoteRow(OnbRow(id: "password", icon: .keyboard, title: "Password",
                                    subtitle: "Your phone asks for it the first time it signs in.",
                                    trailing: .button(OnbButton("Set…", style: .primary, action: .settings(.remoteSetPassword))))))
      }
      // 3. adres + komenda
      out.append(RemoteRow(OnbRow(id: "address", icon: .sessions, title: "Address",
                                  subtitle: r.origin == nil ? "Your Mac's name on your private network." : "Open this on your phone.",
                                  trailing: .button(OnbButton("Copy", style: .secondary, enabled: r.origin != nil,
                                                              action: .copy(r.origin ?? "")))),
                           more: [OnbButton("Detect", style: .secondary, action: .settings(.remoteDetect))],
                           field: r.origin))
      let cmd = serveCommand(port: port(i), tailscale: i.tailscale)
      out.append(RemoteRow(OnbRow(id: "command", icon: .terminal, title: "Command", subtitle: commandNote(i.tailscale),
                                  trailing: .button(OnbButton("Copy", style: .secondary, action: .copy(cmd)))),
                           code: cmd))
      // 4. status
      let (st, tone) = status(i)
      out.append(RemoteRow(OnbRow(id: "status", icon: .check, title: "Status", subtitle: statusSentence(st),
                                  trailing: .status(st, tone, dot: tone == .ok))))
      // 7. blokada — zaraz pod statusem (pilne; artboard), nie na końcu przewijanej listy
      if r.account.lock != nil || i.status?.locked == true {
        out.append(RemoteRow(OnbRow(id: "lock", icon: .warn, title: "Sign-in locked", subtitle: lockText, hint: true,
                                    trailing: .button(OnbButton("Unlock", style: .primary, action: .settings(.remoteUnlock))))))
      }
      // 5. oczekujące, potem urządzenia
      for p in livePending(i) {
        out.append(RemoteRow(OnbRow(id: "pending:\(p.id)", icon: .warn, title: "\(p.device.name) wants to sign in · \(p.words)",
                                    subtitle: "Check the same code on the phone. Expires in \(countdown(p.expiresAt, now: i.now)).",
                                    trailing: .button(OnbButton("Deny", style: .secondary, action: .settings(.remoteDeny)))),
                             more: [OnbButton("Allow", style: .primary, action: .settings(.remoteAllow))], target: p.id))
      }
      let devs = r.activeDevices
      if devs.isEmpty {
        out.append(RemoteRow(OnbRow(id: "devices", icon: .module, title: "Devices", subtitle: "No device has signed in yet.")))
      }
      for d in devs {
        let via = d.approvedVia == "mac" ? "approved on this Mac" : "signed in with password"
        out.append(RemoteRow(OnbRow(id: "device:\(d.id)", icon: .module, title: d.name,
                                    subtitle: "\(via) · last seen \(ago(d.lastSeenAt, now: i.now, tz: i.timeZone))",
                                    trailing: .button(OnbButton("Revoke", style: .secondary, action: .settings(.remoteRevoke)))),
                             target: d.id))
      }
      // 6. powiadomienia
      out.append(RemoteRow(OnbRow(id: "push", icon: .speech, title: "Phone notifications (experimental)",
                                  subtitle: "Only when an agent waits for you or a followed one finishes."),
                           toggle: r.push.enabled))
      // 9. tylko prywatna sieć (ochrona `tailnetOnly`, domyślnie włączona; PLAN §15.3 T2)
      out.append(RemoteRow(OnbRow(id: "tailnet", icon: .check, title: "Private network only",
                                  subtitle: r.tailnetOnly ? tailnetOnText : tailnetOffText),
                           toggle: r.tailnetOnly))
      return out
    }
  }

  static func toggleRow(on: Bool) -> RemoteRow {
    RemoteRow(OnbRow(id: "remote", icon: .sessions, title: "Remote access",
                     subtitle: on ? "Your phone can answer and prompt your agents." : "Off. Nothing listens for your phone."),
              toggle: on)
  }

  static func statusSentence(_ s: String) -> String {
    switch s {
    case "Listening": return "Listening on this Mac. Your phone reaches it once the Tailscale command above has run."
    case "Set a password to finish": return "No one can sign in without it."
    case "Add the address to finish": return "Passkeys and phone keys need the HTTPS address."
    case "Checking…": return "Asking the agents service."
    default:
      if s.hasPrefix("Can't confirm") { return syncErrorNote }
      return s.hasPrefix("Port ") ? "Something else uses it. Quit it, then try again." : "Nothing listens for your phone."
    }
  }

  /// Odnośnik 8: tylko gdy jest co kasować.
  public static func showsReset(_ i: RemotePaneInput) -> Bool {
    guard i.serviceSupportsRemote != false else { return false }
    switch i.vault {
    case .none: return false
    case .unreadable, .record: return true
    }
  }

  /// Linia menu paska i baner: jest ważne oczekujące urządzenie.
  public static let menuLine = "A device wants to sign in"
  /// Przy Revoke urządzenia: hasło to pełne poświadczenie, więc odcięcie urządzenia nie odbiera mu hasła.
  public static let revokeNote = "A phone that knows the password can sign in again, so change the password too."
  public static let tailnetOnText = "Only devices on your private network can reach the sign-in page."
  public static let tailnetOffText = "Off. Any network that reaches this Mac's address can open the sign-in page."
}
