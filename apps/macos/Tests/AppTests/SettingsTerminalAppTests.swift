// Settings › Agents › „Type into Terminal.app windows”: klik w przełącznik okna klasycznego idzie tą samą drogą co
// operacja `agents.terminal-app` (`SettingsApply.setTerminalAppSend`, `POST /api/settings {terminalAppSend}`), okno
// pokazuje stan z odpowiedzi usługi, odmowa wraca do poprzedniej wartości ze zdaniem pod wierszem, a zmiana
// z zewnątrz (pytanie aplikacji po `modularos set`) pokazuje się w otwartym oknie. Wiersz, opis operacji i karta
// pytania mówią to samo. Usługa na niby (zapis żądań); nic nie idzie na porty aplikacji.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemFlags: FlagStorage {
  var d: [String: Any] = ["experimental.multiplayer": false]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class MemLog: AgentChangeLogging {
  func append(_ e: AgentChangeEntry) {}
  func recent(limit: Int) -> [AgentChangeEntry] { [] }
}

/// Usługa na niby o kształcie prawdziwej: `POST /api/settings` łączy pola i odpowiada `{ok, settings}`.
private final class Service {
  var settings: [String: Any] = ["terminalAppSend": false, "dotsSource": "auto"]
  var posts: [(path: String, body: [String: Any])] = []
  var status: Int? = 200
  func install(_ a: SettingsApply) {
    a.poster = { path, body, done in
      let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
      self.posts.append((path, o))
      guard self.status == 200 else { done(self.status, Data()); return }
      for (k, v) in o { self.settings[k] = v }
      done(200, (try? JSONSerialization.data(withJSONObject: ["ok": true, "settings": self.settings])) ?? Data())
    }
  }
}

@MainActor
private func controller() -> (SettingsController, Service) {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-terminal-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
  let flags = MemFlags()
  let c = SettingsController(store: store, plugins: Plugins(storage: flags, widget: store))
  c.pluginWiring = { _ in }
  c.agentSwitch = AgentSwitch(storage: flags)
  c.agentChanges = MemLog()
  let svc = Service()
  svc.install(c.apply)
  return (c, svc)
}

/// Wiersz tak, jak go rysuje strona Agents okna klasycznego.
@MainActor
private func row(_ c: SettingsController) -> SettingsItem? {
  var s = c.state
  s.page = .agents
  s.section = .claude
  return SettingsRows.model(s, c.actions).items.first { $0.id == "agentsTerminalApp" }
}

@Suite struct SettingsTerminalAppTests {
  @MainActor @Test func klikWPrzelacznikWlaczaKanalTaSamaDrogaCoOperacja() throws {
    let (c, svc) = controller()
    // Zanim usługa poda stan: wiersz stoi, ale jest wygaszony (nie zgadujemy wartości).
    let unread = try #require(row(c))
    #expect(unread.label == AgentCopy.terminalAppRow && !unread.enabled)

    // Stan z usługi (zmiana z zewnątrz, np. po kliknięciu pytania aplikacji) pokazuje się w otwartym oknie.
    c.apply.setTerminalAppSend(false)
    let off = try #require(row(c))
    #expect(off.enabled && off.control == .toggle(false))

    // Klik w przełącznik: ten sam zapis co operacja, wartość z odpowiedzi usługi.
    off.set?(true)
    #expect(svc.posts.last?.path == "/api/settings")
    #expect(svc.posts.last?.body["terminalAppSend"] as? Bool == true)
    #expect(svc.posts.last?.body.count == 1)
    #expect(svc.settings["terminalAppSend"] as? Bool == true)
    #expect(c.state.agents.terminalApp == true)
    #expect(try #require(row(c)).control == .toggle(true))

    // Usługa odmawia: wartość wraca, pod wierszem zdanie; następny udany zapis je zdejmuje.
    svc.status = 403
    try #require(row(c)).set?(false)
    let refused = try #require(row(c))
    #expect(refused.control == .toggle(true))
    #expect(refused.help.contains { $0.text == AgentCopy.terminalAppFailed && $0.tone == .red })
    svc.status = 200
    refused.set?(false)
    let saved = try #require(row(c))
    #expect(saved.control == .toggle(false) && !saved.help.contains { $0.text == AgentCopy.terminalAppFailed })
  }

  /// Odczyt co sekundę (`readAgents`) nie gubi stanu Terminal.app, który przyszedł z usługi.
  @MainActor @Test func odczytAgentsZachowujeStanTerminala() throws {
    let (c, _) = controller()
    c.apply.setTerminalAppSend(true)
    c.actions.setAgentsMayChange(false)
    #expect(c.state.agents.terminalApp == true)
  }

  /// Wiersz, opis operacji i karta pytania mówią to samo zdanie; mowa o promptach, nie o odpowiedziach.
  @Test func wierszOperacjaIKartaMowiaToSamo() throws {
    let spec = AgentOperations.spec(.agentsTerminalApp)
    #expect(spec.label == AgentCopy.terminalAppRow)
    #expect(spec.card == AgentCopy.terminalAppHelp)
    let url = AgentOpsCoverageTests.repo.appendingPathComponent("core/packages/shared/agent/operations.json")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let op = try #require((doc["operations"] as? [[String: Any]])?.first { $0["key"] as? String == "agents.terminal-app" })
    #expect(op["what"] as? String == AgentCopy.terminalAppHelp)
    #expect(op["rows"] as? [String] == ["SettingsRows.agentRows/agentsTerminalApp"])
    #expect(AgentCopy.terminalAppHelp.contains("prompts") && !AgentCopy.terminalAppHelp.contains("answers"))
  }

  /// Wykonawca operacji zapisuje tą samą funkcją co wiersz okna (jedna droga zapisu).
  @Test func wykonawcaZapisujeFunkcjaWiersza() throws {
    let src = try AgentOpsCoverageTests.source("Sources/moduleONE/AppOps/AppOpsExecutor.swift")
    let r = try #require(src.range(of: "private func terminalApp("))
    let body = String(src[r.lowerBound...].prefix(300))
    #expect(body.contains("apply.setTerminalAppSend("))
    #expect(!src.contains("\"terminalAppSend\""), "wykonawca ma własny zapis pola")
  }
}
