// Etap 3: kadry rozmowy pod wcięciem poza ekranem (okno nigdy nie wychodzi na ekran, `defer: true`, poza pulpitem).
// Rozmowa z pytaniem, odpowiedzią agenta, zakrytym fragmentem i wpisem prośby; pusta rozmowa; „+ Invite”; „Undo”;
// karta pierwszego startu; wiersz agenta odpowiadającego innym ze „Stop”; etap 4: prośba agenta z „Send · Not now”
// w rozmowie i „Install /ask” pod „⋯” w stopce kolumny. Tylko z MP_ETAP3_ZRZUTY=<katalog>; bez niej
// test od razu kończy się bez niczego.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let t0: Double = 1_799_971_200_000 + 10 * 3_600_000

private func peerJSON(_ id: String, _ name: String, state: String = "active") -> [String: Any] {
  ["peerId": id, "login": "\(name.lowercased())@example.test", "displayName": name,
   "address": "https://\(name.lowercased())-mini.example.ts.net:8443", "state": state, "keyId": String(repeating: "B", count: 43),
   "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(), "role": "person", "sameLogin": false,
   "alwaysAllow": false, "holdAnswers": false, "agentAnswers24h": 0]
}

@MainActor private func render<V: View>(_ name: String, _ dir: String, width: CGFloat, _ view: V) throws {
  let v = view.frame(width: width).fixedSize(horizontal: false, vertical: true)
    .padding(16).background(Color(white: 0.16)).environment(\.colorScheme, .dark)
  let host = NSHostingView(rootView: v)
  let w = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: width + 32, height: 900), styleMask: [.borderless],
                   backing: .buffered, defer: true)
  w.appearance = NSAppearance(named: .darkAqua)
  host.appearance = w.appearance
  w.contentView = host
  for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
  let size = host.fittingSize
  host.frame = NSRect(x: 0, y: 0, width: width + 32, height: max(size.height, 120))
  for _ in 0..<6 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
  let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
  host.cacheDisplay(in: host.bounds, to: rep)
  let png = try #require(rep.representation(using: .png, properties: [:]))
  try png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}

@MainActor @Test func etap3Zrzuty() throws {
  guard let dir = ProcessInfo.processInfo.environment["MP_ETAP3_ZRZUTY"], !dir.isEmpty else { return }
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  let utc = TimeZone(identifier: "UTC")!
  let pairs = try MultiplayerDecode.peers(JSONSerialization.data(withJSONObject: [
    "ok": true, "peers": [peerJSON(nora, "Nora"), peerJSON(sam, "Sam", state: "paused")]]))

  // Rozmowa: moje pytanie z zakrytym fragmentem i odpowiedzią agenta Nory, drugie w pracy, prośba Nory czeka tu.
  var m = RightPeople()
  m.show()
  m.peers(.success(pairs))
  m.openThread(nora)
  let items: [MPThread.Item] = [
    MPThread.Item(id: "mpo_1", dir: "out", kind: "ask-agent", quote: "Which endpoint handles refunds? Key is •••", at: t0 - 40 * 60_000,
                  state: "answered", answer: MPThread.Answer(text: "POST /v2/refunds in billing/api.ts. It checks the order first, then calls Stripe.",
                                                             at: t0 - 36 * 60_000, viaAgent: true),
                  agent: MPThread.Item.Agent(stage: nil, since: nil), hidden: 1),
    MPThread.Item(id: "mpo_2", dir: "out", kind: "ask-agent", quote: "Is staging up after the deploy?", at: t0 - 4 * 60_000,
                  state: "working", agent: MPThread.Item.Agent(stage: "working", since: t0 - 3 * 60_000), workingAt: t0 - 3 * 60_000),
    MPThread.Item(id: "mpt_3", dir: "in", kind: "ask-agent", quote: "Can your agent check why the clinic form sends twice?",
                  at: t0 - 60_000, state: "received", remainingMs: 23 * 3_600_000, needs: "decide"),
  ]
  m.threadRead(.success(MPThread(peerId: nora, displayName: "Nora", items: items)), peerId: nora, at: t0)
  m.remember(original: "Which endpoint handles refunds? Key is sk_live_51Hx", taskId: "mpo_1")
  let consent: (RightThreadEntry) -> RightThreadConsentView? = { e in
    RightThreadConsentView(entry: e, loaded: true, scopeLine: "Your agent reads clinic-site, notes · read-only",
                           scope: ["Your agent reads clinic-site and notes.", "It only reads."], scopeOpen: false, allow: true,
                           canAllow: true, alwaysOn: false, bar: nil, text: nil, busy: false, said: nil)
  }
  for w in [SurfaceTokens.peopleWidth, SurfaceTokens.peopleMinWidth] {
    try render("rozmowa-\(Int(w))", dir, width: w,
               RightSurfacePeopleView(model: m, now: t0, width: w, consent: consent, zone: utc))
  }

  // Etap 4 w rozmowie: pytanie zadane z sesji (linia nadawcy), odpowiedź oddana poleceniu i prośba agenta czekająca
  // na „Send” (wpis jak karta prośby: Send · Not now); kropka przy Norze w kolumnie, stopka „⋯” z „Install /ask”.
  var a = m
  a.threadRead(.success(MPThread(peerId: nora, displayName: "Nora", items: [
    MPThread.Item(id: "mpo_5", dir: "out", kind: "ask-agent", quote: "Which port does the staging API use?", at: t0 - 30 * 60_000,
                  state: "answered", answer: MPThread.Answer(text: "8443 behind the proxy, 8080 inside.", at: t0 - 28 * 60_000, viaAgent: true),
                  agent: MPThread.Item.Agent(stage: nil, since: nil),
                  ask: MPThread.Item.Ask(by: "claude", session: "nora-api", typed: true, returned: true)),
    MPThread.Item(id: "mpa_6", dir: "out", kind: "ask-person", quote: "Can I restart the staging worker now?", at: t0 - 60_000,
                  state: "needs-send", needs: "send",
                  ask: MPThread.Item.Ask(by: "claude", session: "nora-api", typed: false, masked: 1, confirm: "c0ffee")),
  ])), peerId: nora, at: t0)
  a.askPeers = [nora]
  try render("rozmowa-send", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: a, now: t0, consent: consent, askPhase: .offer, moreOpen: true, zone: utc))
  try render("stopka-ask-zamknieta", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: a, now: t0, consent: consent, askPhase: .offer, moreOpen: false, zone: utc))
  try render("stopka-ask-undo", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: a, now: t0, consent: consent, askPhase: .done, moreOpen: true, zone: utc))

  // Pusta rozmowa (Sam).
  var e = m
  e.openThread(sam)
  e.threadRead(.success(MPThread(peerId: sam, displayName: "Sam", items: [])), peerId: sam, at: t0)
  try render("pusta-rozmowa", dir, width: SurfaceTokens.peopleWidth, RightSurfacePeopleView(model: e, now: t0, zone: utc))

  // „+ Invite”.
  let rows = [
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://ewa.example.ts.net:8443", macName: "Ewa’s MacBook Air", ownerName: "Ewa",
                                           login: "ewa@example.test", ip: nil, own: false), state: .ready),
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://old.example.ts.net:8443", macName: "Mini", ownerName: "Marek",
                                           login: "m@example.test", ip: nil, own: false), state: .older),
    MultiplayerNearby.Row(mac: MPNearbyMac(address: "https://home.example.ts.net:8443", macName: "Home iMac", ownerName: "Klem",
                                           login: "owner@example.test", ip: nil, own: true), state: .ready),
  ]
  try render("invite", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: m, now: t0, consent: consent,
                                    inviteSheet: RightPeopleInviteSheet(looking: false, people: Array(rows.prefix(2)),
                                                                        macs: [rows[2]]), zone: utc))

  // „Undo” po „Remove” Sama.
  var u = m
  u.removing = [sam]
  try render("undo", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: u, now: t0, consent: consent,
                                    banner: MPRemoveBanner(peerId: sam, text: "Sam removed", left: 0.6), zone: utc))

  // Po oknie „Undo”: usunięcie wyszło, stary odczyt par jeszcze pokazuje Sama, a kolumna go pomija (bez paska).
  var g = m
  g.removing = [sam]
  try render("po-usunieciu", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: g, now: t0, consent: consent, zone: utc))

  // Propozycja pracy agenta Nory tutaj: „Start an agent · Decline” (Decline kończy ją trasą `stop`).
  var pr = m
  pr.threadRead(.success(MPThread(peerId: nora, displayName: "Nora", items: [
    MPThread.Item(id: "mpt_4", dir: "in", kind: "ask-agent", quote: "Can your agent fix the double send on the clinic form?",
                  at: t0 - 5 * 60_000, state: "allowed", agent: MPThread.Item.Agent(stage: "needs-person", since: t0 - 60_000),
                  needs: "start"),
  ])), peerId: nora, at: t0)
  let proposal: (RightThreadEntry) -> RightThreadConsentView? = { e in
    RightThreadConsentView(entry: e, loaded: true, scopeLine: nil, scope: [], scopeOpen: false, allow: false, canAllow: false,
                           alwaysOn: false, bar: nil, text: "Change the submit handler in clinic-site so it sends once",
                           busy: false, said: nil)
  }
  try render("propozycja", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: pr, now: t0, width: SurfaceTokens.peopleWidth, consent: proposal, zone: utc))

  // Karta pierwszego startu (krok 1 i krok 3).
  var f = MultiplayerSetupFlow()
  try render("pierwszy-start-1", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: RightPeople(), now: t0, setup: f, zone: utc))
  f.handle(.tailscale(.connected))
  try render("pierwszy-start-3", dir, width: SurfaceTokens.peopleWidth,
             RightSurfacePeopleView(model: RightPeople(), now: t0, setup: f, zone: utc))

  // Wiersz agenta, który odpowiada innym, ze „Stop” (szerokość listy widgetu).
  let runs = [MPRunLine(taskId: "mpi_1", name: "Sam", state: "working", since: t0 - 3 * 60_000, peerId: sam),
              MPRunLine(taskId: "mpi_2", name: "Nora", state: "queued", since: t0, peerId: nora)]
  try render("superagent-stop", dir, width: 340, VStack(spacing: 0) {
    ForEach(runs, id: \.taskId) { r in MPRunLineView(run: r, now: t0, open: { _ in }, stop: { _ in }) }
  }.background(Color.black))
}
