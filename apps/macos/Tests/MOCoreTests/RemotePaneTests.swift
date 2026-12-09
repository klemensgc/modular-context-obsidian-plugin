// Settings › Remote access jako dane (WP-REMOTE PLAN §11; artboard `Remote-ustawienia.dc.html`): pięć stanów
// artboardu co do wiersza, tekstu i przycisku, zdanie arkusza włączenia, komenda z portem z `DockPaths`, wygasanie
// oczekujących, blokada, usługa bez `remote`, widoczność sekcji (flaga `experimental.remote`).
import CryptoKit
import Foundation
import Testing
@testable import MOCore

let paneNow: Int64 = 1_795_000_000_000
let paneUTC = TimeZone(identifier: "UTC")!

func realJWK() -> RemoteJWK { RemoteJWK(publicKey: P256.KeyAgreement.PrivateKey().publicKey) }

func paneRecord(enabled: Bool = true, password: Bool = true, origin: String? = "https://studio-mac.example.ts.net",
                devices: [RemoteDevice] = [], lock: Bool = false) -> RemoteRecord {
  var r = RemoteRecord.fresh(macName: "Studio Mac")
  r.enabled = enabled
  r.origin = origin
  if password {
    r.account.password = RemotePasswordVerifier(alg: "pbkdf2-sha256", iter: 600_000, salt: "AAECAwQFBgcICQoLDA0ODw",
                                                hash: "Jy1a2PyoDMql9KGLrwuAdAvK6l5zh-qw9CabdpAtYD4", setAt: paneNow - 3_600_000)
  }
  r.devices = devices
  if lock { r.account.lock = RemoteLock(at: paneNow - 60_000, reason: "too-many-failures") }
  return r
}

func paneDevice(_ id: String, _ name: String, via: String, seenAgo: Int64) -> RemoteDevice {
  RemoteDevice(id: id, name: name, kind: "iphone", signPub: realJWK(), ecdhPub: realJWK(), createdAt: paneNow - 86_400_000,
               approvedVia: via, lastSeenAt: paneNow - seenAgo, seq: 3, validAfter: 0, revokedAt: nil)
}

func panePending(_ id: String = "pend_00000000000000aa", expiresAt: Int64 = paneNow + 102_000) -> RemotePending {
  RemotePending(id: id, device: RemotePendingDevice(id: "dev_00000000000000cc", name: "iPad", kind: "ipad",
                                                    signPub: realJWK(), ecdhPub: realJWK()),
                words: "amber · fox · 42", via: "passkey", createdAt: paneNow - 18_000, expiresAt: expiresAt)
}

func listening() -> RemoteSyncStatus { var s = RemoteSyncStatus(); s.gate = "listening"; s.port = 47824; return s }

/// (id, tytuł, podpis, stan albo przyciski) — zwięzły odcisk wiersza do porównań.
func shape(_ rows: [RemoteRow]) -> [String] {
  rows.map { r in
    var t: String
    switch r.row.trailing {
    case .none: t = "-"
    case let .status(s, _, _): t = "[\(s)]"
    case .button: t = r.buttons.map(\.label).joined(separator: "|")
    }
    if let on = r.toggle { t = on ? "(on)" : "(off)" }
    return "\(r.id) · \(r.row.title) · \(r.row.subtitle) · \(t)"
  }
}

@Suite struct RemotePaneTests {
  @Test func stanWylaczony() {
    let i = RemotePaneInput(vault: .none, now: paneNow, timeZone: paneUTC)
    #expect(shape(RemotePane.rows(i)) == [
      "remote · Remote access · Off. Nothing listens for your phone. · (off)",
      "status · Status · Nothing listens for your phone. · [Off]",
    ])
    #expect(!RemotePane.showsReset(i))
    // Wyłączony rekord: to samo + Reset.
    let j = RemotePaneInput(vault: .record(paneRecord(enabled: false)), now: paneNow, timeZone: paneUTC)
    #expect(shape(RemotePane.rows(j)) == shape(RemotePane.rows(i)))
    #expect(RemotePane.showsReset(j))
  }

  @Test func stanWlaczonyNiepelny() {
    let r = paneRecord(password: false, origin: nil)
    let i = RemotePaneInput(vault: .record(r), now: paneNow, timeZone: paneUTC)
    let rows = RemotePane.rows(i)
    #expect(shape(rows) == [
      "remote · Remote access · Your phone can answer and prompt your agents. · (on)",
      "password · Password · Your phone asks for it the first time it signs in. · Set…",
      "address · Address · Your Mac's name on your private network. · Detect|Copy",
      "command · Command · Run this once in Terminal. To close the door later: tailscale serve --https=443 off. · Copy",
      "status · Status · No one can sign in without it. · [Set a password to finish]",
      "devices · Devices · No device has signed in yet. · -",
      "push · Phone notifications (experimental) · Only when an agent waits for you or a followed one finishes. · (off)",
      "tailnet · Private network only · Only devices on your private network can reach the sign-in page. · (on)",
    ])
    #expect(rows[2].buttons.last?.enabled == false)                     // Copy bez adresu wygaszone
    #expect(rows[3].code == "tailscale serve --bg --https=443 http://127.0.0.1:47824")
    // Z hasłem, bez adresu.
    let j = RemotePaneInput(vault: .record(paneRecord(origin: nil)), now: paneNow, timeZone: paneUTC)
    #expect(RemotePane.status(j).0 == "Add the address to finish")
    #expect(RemotePane.rows(j)[1].row.subtitle == "Set Nov 18")
    #expect(RemotePane.rows(j)[1].buttons.map(\.label) == ["Change…"])
  }

  @Test func stanSluchaZDwomaUrzadzeniami() {
    let r = paneRecord(devices: [paneDevice("dev_00000000000000a1", "iPhone", via: "password", seenAgo: 120_000),
                                 paneDevice("dev_00000000000000a2", "iPad", via: "mac", seenAgo: 3 * 3_600_000)])
    let i = RemotePaneInput(vault: .record(r), status: listening(), now: paneNow, timeZone: paneUTC)
    let rows = RemotePane.rows(i)
    #expect(shape(rows) == [
      "remote · Remote access · Your phone can answer and prompt your agents. · (on)",
      "password · Password · Set Nov 18 · Change…",
      "address · Address · Open this on your phone. · Detect|Copy",
      "command · Command · Run this once in Terminal. To close the door later: tailscale serve --https=443 off. · Copy",
      "status · Status · Listening on this Mac. Your phone reaches it once the Tailscale command above has run. · [Listening]",
      "device:dev_00000000000000a1 · iPhone · signed in with password · last seen 2 min ago · Revoke",
      "device:dev_00000000000000a2 · iPad · approved on this Mac · last seen 3 h ago · Revoke",
      "push · Phone notifications (experimental) · Only when an agent waits for you or a followed one finishes. · (off)",
      "tailnet · Private network only · Only devices on your private network can reach the sign-in page. · (on)",
    ])
    #expect(rows[2].field == "https://studio-mac.example.ts.net")
    #expect(rows[2].buttons.last?.action == .copy("https://studio-mac.example.ts.net"))
    #expect(rows[5].target == "dev_00000000000000a1")
    #expect(RemotePane.status(i).0 == "Listening" && RemotePane.status(i).1 == .ok)
    #expect(RemotePane.showsReset(i))
    // Odwołane urządzenie znika z listy.
    var rr = r
    rr.devices[1].revokedAt = paneNow
    #expect(!RemotePane.rows(RemotePaneInput(vault: .record(rr), status: listening(), now: paneNow)).contains { $0.id == "device:dev_00000000000000a2" })
  }

  @Test func stanOczekujaceUrzadzenie() {
    let r = paneRecord(devices: [paneDevice("dev_00000000000000a1", "iPhone", via: "password", seenAgo: 30_000)])
    let i = RemotePaneInput(vault: .record(r), status: listening(), pending: [panePending()], now: paneNow, timeZone: paneUTC)
    let rows = RemotePane.rows(i)
    let p = rows.first { $0.id == "pending:pend_00000000000000aa" }
    #expect(p?.row.title == "iPad wants to sign in · amber · fox · 42")
    #expect(p?.row.subtitle == "Check the same code on the phone. Expires in 1:42.")
    #expect(p?.buttons.map(\.label) == ["Allow", "Deny"])
    #expect(p?.buttons.map(\.action) == [.settings(.remoteAllow), .settings(.remoteDeny)])
    #expect(p?.target == "pend_00000000000000aa")
    #expect(rows.map(\.id).firstIndex(of: "pending:pend_00000000000000aa")! < rows.map(\.id).firstIndex(of: "device:dev_00000000000000a1")!)
    #expect(rows.first { $0.id == "device:dev_00000000000000a1" }?.row.subtitle == "signed in with password · last seen just now")
    // Po expiresAt znika.
    var j = i
    j.now = paneNow + 102_000
    #expect(!RemotePane.rows(j).contains { $0.id.hasPrefix("pending:") })
    #expect(RemotePane.livePending(j).isEmpty)
  }

  @Test func stanBlokadaHasla() {
    let i = RemotePaneInput(vault: .record(paneRecord(lock: true)), status: listening(), now: paneNow, timeZone: paneUTC)
    let rows = RemotePane.rows(i)
    #expect(rows.map(\.id) == ["remote", "password", "address", "command", "status", "lock", "devices", "push", "tailnet"])
    let last = rows[5]
    #expect(last.row.title == "Sign-in locked")
    #expect(last.row.subtitle == "Password sign-in is locked after 20 failed attempts.")
    #expect(last.buttons.map(\.label) == ["Unlock"])
    #expect(last.buttons.first?.action == .settings(.remoteUnlock))
    // Blokada zgłoszona tylko przez usługę (jeszcze nie w rekordzie) też widać.
    var s = listening(); s.locked = true
    #expect(RemotePane.rows(RemotePaneInput(vault: .record(paneRecord()), status: s, now: paneNow)).contains { $0.id == "lock" })
    #expect(!RemotePane.rows(RemotePaneInput(vault: .record(paneRecord()), status: listening(), now: paneNow)).contains { $0.id == "lock" })
  }

  @Test func zdanieArkuszaWlaczenia() {
    #expect(RemotePane.enableSheet == "This opens a second door to modularOS. It still listens only on this Mac; your private network carries it to your phone. Anyone who signs in can answer and prompt your agents, which means running commands on this Mac. Nothing goes through our servers.")
    #expect(RemotePane.turnOn == "Turn On" && RemotePane.cancel == "Cancel")
  }

  @Test func komendaZPortemZDockPaths() {
    let p = DockPaths(home: "/Users/test")
    #expect(p.remotePort == 47824)
    #expect(RemotePane.serveCommand(port: p.remotePort!) == "tailscale serve --bg --https=443 http://127.0.0.1:47824")
    let sb = DockPaths(home: "/Users/test", dir: "/private/tmp/x", port: 47980, remotePort: 47981)
    let i = RemotePaneInput(vault: .record(paneRecord()), remotePort: sb.remotePort, now: paneNow)
    #expect(RemotePane.rows(i).first { $0.id == "command" }?.code == "tailscale serve --bg --https=443 http://127.0.0.1:47981")
    var s = RemoteSyncStatus(); s.gate = "port-busy"
    #expect(RemotePane.status(RemotePaneInput(vault: .record(paneRecord()), status: s, remotePort: 47981, now: paneNow)).0
            == "Port 47981 is in use")
    #expect(RemotePane.status(RemotePaneInput(vault: .record(paneRecord()), status: s, now: paneNow)).0 == "Port 47824 is in use")
    #expect(RemotePane.closeCommand() == "tailscale serve --https=443 off")
  }

  @Test func uslugaBezRemote() {
    let i = RemotePaneInput(vault: .record(paneRecord()), serviceSupportsRemote: false, now: paneNow)
    let rows = RemotePane.rows(i)
    #expect(rows.count == 1)
    #expect(rows[0].toggle == nil)
    #expect(rows[0].row.trailing == .status("Needs a newer agents service", .neutral, dot: false))
    #expect(!RemotePane.showsReset(i))
  }

  @Test func nieczytelnyRekord() {
    let i = RemotePaneInput(vault: .unreadable, now: paneNow)
    let rows = RemotePane.rows(i)
    // Przełącznik czyta pęk ponownie (gest), więc Reset nie jest jedyną akcją po odmowie.
    #expect(rows.count == 1 && rows[0].toggle == false && rows[0].toggleEnabled == true)
    #expect(RemotePane.showsReset(i))
  }

  @Test func sekcjaTylkoZFlaga() {
    #expect(!SettingsSection.visible(superagent: false).contains(.remote))
    #expect(!SettingsSection.visible(superagent: true, remote: false).contains(.remote))
    #expect(SettingsSection.visible(superagent: false, remote: true).map(\.title)
            == ["General", "Glauka", "Models", "Customize", "Notifications", "Voice", "Claude Code", "Remote access", "Mode & device", "Plugins", "About"])     // + F4-APP „Glauka” po „General”
    let all = SettingsSection.visible(superagent: true, remote: true)
    #expect(all.firstIndex(of: .remote) == all.firstIndex(of: .claude)! + 1)
    #expect(SettingsSection(rawValue: "remote") == .remote)
  }

  @Test func liniaMenuPaska() {
    #expect(StatusMenuLayout.remoteSignIn == RemotePane.menuLine)
    var i = StatusMenuInput()
    #expect(!StatusMenuLayout.entries(i).contains(.hint("A device wants to sign in")))
    i.remoteSignIn = true
    #expect(StatusMenuLayout.entries(i).contains(.hint("A device wants to sign in")))
  }
}

@Suite struct RemotePaneSyncErrorTests {
  /// Szlif 5: dwie nieudane próby to jeszcze „Listening”; trzecia → „Can't confirm (<klasa>)” w tonie `.bad`.
  @Test func bladSyncPoTrzechProbach() {
    let r = paneRecord()
    for cls in ["http-403", "http-503", "bad-mac"] {
      let two = RemotePaneInput(vault: .record(r), status: listening(), now: paneNow, timeZone: paneUTC, syncError: cls, syncErrorStreak: 2)
      #expect(RemotePane.status(two).0 == "Listening")
      let three = RemotePaneInput(vault: .record(r), status: listening(), now: paneNow, timeZone: paneUTC, syncError: cls, syncErrorStreak: 3)
      #expect(RemotePane.status(three).0 == "Can't confirm (\(cls))" && RemotePane.status(three).1 == .bad)
      let row = RemotePane.rows(three).first { $0.id == "status" }!
      #expect(row.row.subtitle == "Sign-ins from new devices are not saved until this clears. Restart modularOS.")
    }
  }
}

@Suite struct RemotePaneTailnetTests {
  /// Luka R-14 (fala 4): ochrona `tailnetOnly` ma własny przełącznik, domyślnie włączony.
  @Test func przelacznikTylkoPrywatnaSiec() {
    var r = paneRecord()
    #expect(r.tailnetOnly)
    var row = RemotePane.rows(RemotePaneInput(vault: .record(r), status: listening(), now: paneNow, timeZone: paneUTC)).last!
    #expect(row.id == "tailnet")
    #expect(row.toggle == true)
    #expect(row.row.subtitle == RemotePane.tailnetOnText)
    r.tailnetOnly = false
    row = RemotePane.rows(RemotePaneInput(vault: .record(r), status: listening(), now: paneNow, timeZone: paneUTC)).last!
    #expect(row.toggle == false)
    #expect(row.row.subtitle == RemotePane.tailnetOffText)
    // Wyłączony dostęp: przełącznika nie widać.
    let off = RemotePane.rows(RemotePaneInput(vault: .record(paneRecord(enabled: false)), now: paneNow, timeZone: paneUTC))
    #expect(!off.contains { $0.id == "tailnet" })
  }
}
