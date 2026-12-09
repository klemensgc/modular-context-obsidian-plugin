// Dodatki wpięte w aplikację, na atrapach (flagi w pamięci, pęk kluczy liczący wywołania, rura zbierająca linie):
//   · start z ustawieniami w kształcie bety 9 (Multiplayer i Phone włączone): po jednorazowym wyłączeniu Phone jest
//     wyłączony, jego okablowanie nie startuje, usługa dostaje dla zdalnego dostępu stan wyłączony, dane nietknięte;
//     Multiplayer zostaje włączony (z przełącznikiem zapisanym wcześniej gestem działa jak przed aktualizacją);
//     drugi start niczego nie wyłącza;
//   · świeża instalacja: dodatek Multiplayer włączony, ale bez gestu w panelu nic nie nasłuchuje (`enabled:false`, bez
//     ramki klucza, bez zapisu `switch-v1`), także po otwarciu Ustawień; dopiero „Turn on” zapisuje przełącznik;
//   · przełącznik w biegu: wyłączenie Phone przy działającym dostępie wysyła stan wyłączony, wyłączenie Multiplayera
//     wysyła `enabled:false`, ponowne włączenie wraca z tym samym kluczem;
//   · rejestr dodatków nie ma drogi do pęku kluczy i po podpięciu pliku aplikacji nie czyta go z dysku;
//   · superagent: tryb domyślnie i efektywnie Prepare.
import Foundation
import Testing
@testable import MOCore

private final class Flagi: FlagStorage {
  var values: [String: Any] = [:]
  func object(forKey k: String) -> Any? { values[k] }
  func set(_ v: Any?, forKey k: String) { values[k] = v }
  func removeObject(forKey k: String) { values[k] = nil }
}

/// Pęk kluczy z licznikiem wszystkich wywołań.
private final class Pek: SecretStore {
  let inner = SpySecretStore()
  var calls = 0
  func read(account: String) -> SecretRead { calls += 1; return inner.read(account: account) }
  func replace(account: String, label: String, data: Data) -> Bool { calls += 1; return inner.replace(account: account, label: label, data: data) }
  func update(account: String, data: Data) -> Bool { calls += 1; return inner.update(account: account, data: data) }
  func delete(account: String) -> Bool { calls += 1; return inner.delete(account: account) }
}

private func katalog() -> String {
  let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("wpiecia-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
  return d
}

private let teraz: Int64 = 1_700_000_000_000

@Suite struct PluginWiringTests {
  @Test func startBetyDziewiecWylaczaTelefonZostawiaMultiplayerBezRuszaniaDanych() throws {
    let pek = Pek()
    let flagi = Flagi()
    // Beta 9: obie funkcje włączone, para Multiplayera i rekord telefonu w pęku.
    flagi.values = ["experimental.multiplayer": true, "experimental.remote": true]
    let plugins = Plugins(storage: flagi)
    let mpVault = MultiplayerVault(store: pek, now: { teraz }, generate: { MultiplayerPrivateJWK.generate() })
    let wlaczony = MultiplayerController(vault: mpVault, sink: LinesSink(), flag: { true }, displayName: { "Studio Mac" },
                                         checkBundle: { $0(.allow) }, panelShipped: true)
    #expect(wlaczony.enableFromPanel() == nil)
    let gated = GatedSecretStore(pek, isOn: { plugins.isOn(.phone) })
    let remoteVault = RemoteVault(store: gated, macName: { "Studio Mac" }, now: { paneNow })
    _ = try remoteVault.enable().get()
    let dane = pek.inner.items
    pek.calls = 0

    // Start: jednorazowe wyłączenie przed okablowaniem; Multiplayer je omija.
    #expect(plugins.disableAllOnce())
    #expect(plugins.isOn(.multiplayer) && !plugins.isOn(.phone))
    #expect(pek.calls == 0 && pek.inner.items == dane, "jednorazowe wyłączenie nie sięga do pęku")

    let rSink = LinesSink(), http = FakeRemoteHTTP()
    let remote = RemoteController(vault: remoteVault, sink: rSink, http: http, now: { paneNow }, after: { _, f in f() })
    remote.childStarted()
    remote.tick()
    #expect(rSink.lines.last?["t"] as? String == "remote.state")
    #expect(rSink.lines.last?["state"] is NSNull, "usługa dostaje zdalny dostęp wyłączony")
    #expect(!remote.shouldPoll && http.syncCalls == 0)
    #expect(pek.inner.items == dane, "pary, hasło telefonu i klucze nietknięte")

    // Multiplayer z przełącznikiem zapisanym gestem w becie 9: działa dalej, bez nowego klucza i bez nowej pary.
    let mpSink = LinesSink()
    let mp = MultiplayerController(vault: mpVault, sink: mpSink, flag: { plugins.isOn(.multiplayer) },
                                   displayName: { "Studio Mac" }, checkBundle: { $0(.allow) }, panelShipped: true)
    mp.helloSent()
    #expect(mpSink.lines.last?["enabled"] as? Bool == true)
    #expect(pek.inner.items == dane)

    // Człowiek włącza Phone w Plugins; drugi start niczego nie wyłącza.
    plugins.set(.phone, true)
    #expect(!Plugins(storage: flagi).disableAllOnce())
    #expect(plugins.isOn(.phone) && plugins.isOn(.multiplayer))
  }

  /// Linia zgody: dodatek Multiplayer włączony od razu nie otwiera nasłuchu ani nie zapisuje `switch-v1`. Usługa
  /// dostaje wyłącznie `enabled:false` i żadnej ramki klucza, także gdy klucz w pęku już jest (przełącznik wyłączony)
  /// i po otwarciu Ustawień. Dopiero gest „Turn on” w panelu zapisuje przełącznik i włącza nasłuch.
  @Test func swiezaInstalacjaMultiplayerWlaczonyAleNasluchDopieroPoGescie() throws {
    let flagi = Flagi()
    let plugins = Plugins(storage: flagi)
    #expect(plugins.disableAllOnce())
    #expect(plugins.isOn(.multiplayer))

    let pek = Pek()
    let vault = MultiplayerVault(store: pek, now: { teraz }, generate: { MultiplayerPrivateJWK.generate() })
    let sink = LinesSink()
    let mp = MultiplayerController(vault: vault, sink: sink, flag: { plugins.isOn(.multiplayer) },
                                   displayName: { "Studio Mac" }, checkBundle: { $0(.allow) }, panelShipped: true)
    mp.helloSent()
    mp.refresh()
    #expect(sink.lines.filter { $0["t"] as? String == "multiplayer.key" }.isEmpty, "bez gestu klucz nie wychodzi")
    #expect(sink.lines.compactMap { $0["enabled"] as? Bool }.allSatisfy { !$0 })
    #expect(sink.lines.contains { $0["t"] as? String == "multiplayer.state" })
    #expect(pek.inner.items.isEmpty, "nic nie powstaje w pęku bez gestu")

    // Otwarcie Settings › Multiplayer tylko czyta.
    let t = FakeMPTransport()
    let panel = MultiplayerPanel(controller: mp, client: MultiplayerClient(transport: t), command: "tailscale serve",
                                 thisMac: "laptop")
    panel.opened()
    panel.poll()
    #expect(t.posts.isEmpty)
    #expect(pek.inner.items.isEmpty)
    #expect(!panel.model.keys.isEmpty && panel.model.keys.first?.action == .turnOn)

    // Klucz z przerwanego włączenia (bez przełącznika) też nie wychodzi i nie włącza nasłuchu.
    let pek2 = Pek()
    let v2 = MultiplayerVault(store: pek2, now: { teraz }, generate: { MultiplayerPrivateJWK.generate() })
    #expect(v2.enable().isSuccess)
    #expect(v2.disable().isSuccess)
    let sink2 = LinesSink()
    let mp2 = MultiplayerController(vault: v2, sink: sink2, flag: { plugins.isOn(.multiplayer) },
                                    displayName: { "Studio Mac" }, checkBundle: { $0(.allow) }, panelShipped: true)
    mp2.helloSent()
    #expect(sink2.lines.filter { $0["t"] as? String == "multiplayer.key" }.isEmpty)
    #expect(sink2.lines.compactMap { $0["enabled"] as? Bool }.allSatisfy { !$0 })

    // Gest człowieka: „Turn on” w panelu zapisuje `switch-v1` i dopiero wtedy idzie klucz i `enabled:true`.
    panel.perform(.turnOn)
    guard case let .ready(_, sw) = vault.load() else { Issue.record("brak przełącznika po geście"); return }
    #expect(sw.enabled)
    #expect(sink.lines.contains { $0["t"] as? String == "multiplayer.key" })
    #expect(sink.lines.last?["enabled"] as? Bool == true)
  }

  @Test func przelacznikWBieguWylaczaIWlaczaBezRestartu() throws {
    let pek = Pek()
    let flagi = Flagi()
    flagi.values = ["experimental.multiplayer": true, "experimental.remote": true]
    let plugins = Plugins(storage: flagi)

    // Zdalny dostęp działa.
    let gated = GatedSecretStore(pek, isOn: { plugins.isOn(.phone) })
    let rv = RemoteVault(store: gated, macName: { "Studio Mac" }, now: { paneNow })
    _ = try rv.enable().get()
    let rSink = LinesSink()
    let remote = RemoteController(vault: rv, sink: rSink, http: FakeRemoteHTTP(), now: { paneNow }, after: { _, f in f() })
    remote.childStarted()
    #expect(rSink.lines.last?["state"] is [String: Any])
    // Wyłączenie Phone: `RemoteWiring.pluginChanged` wysyła bieżący stan.
    plugins.set(.phone, false)
    remote.sendState()
    #expect(rSink.lines.last?["state"] is NSNull)

    // Multiplayer działa, wyłączenie wysyła jedno `enabled:false`, ponowne włączenie ten sam klucz.
    let mpVault = MultiplayerVault(store: pek, now: { teraz }, generate: { MultiplayerPrivateJWK.generate() })
    let mpSink = LinesSink()
    let mp = MultiplayerController(vault: mpVault, sink: mpSink, flag: { plugins.isOn(.multiplayer) },
                                   displayName: { "Studio Mac" }, checkBundle: { $0(.allow) }, panelShipped: true)
    mp.helloSent()
    #expect(mp.enableFromPanel() == nil)
    guard case let .ready(identity, _) = mpVault.load() else { Issue.record("brak klucza"); return }
    let jwk = try #require(mpSink.lines.first { $0["t"] as? String == "multiplayer.key" }?["jwk"] as? [String: String])
    #expect(jwk["x"] == identity.jwk.x)
    #expect(mpSink.lines.last?["enabled"] as? Bool == true)
    let pary = pek.inner.items
    plugins.set(.multiplayer, false)
    mpSink.lines.removeAll()
    mp.refresh()
    #expect(mpSink.types == ["multiplayer.state"])
    #expect(mpSink.lines.first?["enabled"] as? Bool == false)
    mpSink.lines.removeAll()
    mp.refresh()
    #expect(mpSink.lines.isEmpty, "wyłączony nie wysyła dalej")
    // Ponowne włączenie: to samo dziecko ma już ten klucz, wraca `enabled:true` bez nowej pary.
    plugins.set(.multiplayer, true)
    mp.refresh()
    #expect(mpSink.lines.last?["enabled"] as? Bool == true)
    #expect(mpSink.lines.compactMap { ($0["jwk"] as? [String: String])?["x"] }.allSatisfy { $0 == identity.jwk.x })
    #expect(pek.inner.items == pary)
    // Nowe dziecko usługi dostaje ten sam klucz.
    mpSink.lines.removeAll()
    mp.helloSent()
    let again = try #require(mpSink.lines.first { $0["t"] as? String == "multiplayer.key" }?["jwk"] as? [String: String])
    #expect(again["x"] == identity.jwk.x)
  }

  /// Strażnik struktury: rejestr dodatków nie ma żadnej drogi do pęku kluczy (test atrapy pęku tego nie złapie, bo
  /// rejestr atrapy nie dostaje).
  @Test func rejestrDodatkowNieSiegaDoPekuKluczy() throws {
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/MOCore/Config/Plugins.swift")
    let text = try String(contentsOf: src, encoding: .utf8)
    for word in ["SecretStore", "KeyVault", "SecItem", "Keychain", "kSec"] {
      #expect(!text.contains(word), "Plugins.swift: \(word)")
    }
  }

  /// Po podpięciu pliku aplikacji `Plugins.standard` odpowiada z pamięci, bez odczytu z dysku przy każdym pytaniu.
  @Test func rejestrAplikacjiNieCzytaPlikuPrzyKazdymPytaniu() throws {
    let dir = katalog()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = WidgetSettingsStore.path(inDockDir: dir)
    let store = WidgetSettingsStore(path: path)
    store.update { $0.glaukaCharacter = true }
    let before = Plugins.widgetStore
    Plugins.widgetStore = store
    defer { Plugins.widgetStore = before }
    #expect(Plugins.standard.widget === store)
    // Plik na dysku mówi co innego (inny proces, ręczna zmiana): odpowiedź z pamięci aplikacji.
    try Data(#"{"version":5,"glaukaCharacter":false}"#.utf8).write(to: URL(fileURLWithPath: path))
    #expect(Plugins.standard.isOn(.glauka))
    try FileManager.default.removeItem(atPath: path)
    #expect(Plugins.standard.isOn(.glauka))
  }

  @Test func superagentDomyslnieIEfektywniePrepare() {
    #expect(SuperagentView().mode == .prepare)
    #expect(!SuperagentMode.choiceShown)
    for saved in ["countdown", "autopilot", "prepare", "nonsense"] {
      let v = SuperagentView.decode(["mode": saved, "available": true])
      #expect(v?.mode == .prepare, "\(saved)")
    }
    #expect(SuperagentView.decode(["available": true])?.mode == .prepare)
    // Gdy wybór wróci na ekran, zapisany tryb znowu obowiązuje.
    #expect(SuperagentMode.effective(.autopilot, choiceShown: true) == .autopilot)
  }
}
