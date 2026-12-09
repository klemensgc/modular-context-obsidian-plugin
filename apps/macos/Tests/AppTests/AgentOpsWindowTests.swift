// Zgodność listy operacji polecenia `modularos` (core/packages/shared/agent/operations.json) z oknem Ustawień, które
// człowiek widzi: każda operacja `set` i `do` ze strony Ustawień ma wiersz, który okno klasyczne rysuje na stronie
// z listy (pod warunkami `shownWhen` strony i operacji), z tą samą etykietą co w liście; albo jawny wyjątek `noRow`
// z prawdziwą drogą. Warunek operacji jest potrzebny: bez niego wiersza nie ma. Wiersze powstają z tych samych czystych
// funkcji co w oknie (`SettingsRows.model`, `AboutPane.classic`), w stanie zbudowanym z warunków.
// Strona Multiplayera ma własny widok (`MultiplayerClassicView`): tam test sprawdza tylko, że wiersze operacji stoją
// w źródłach tego widoku i jego modelu (skan `AgentOpsCoverageTests.scanned`).
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@Suite struct AgentOpsWindowTests {
  struct Listed {
    var key: String
    var kind: String
    var page: String
    var label: String
    var rows: [String]
    var shownWhen: [String]
    var noRow: String?
  }

  struct Page {
    var path: [String]
    var shownWhen: [String]
    var opens: String?
  }

  static func list() throws -> (ops: [Listed], pages: [String: Page]) {
    let url = AgentOpsCoverageTests.repo.appendingPathComponent("core/packages/shared/agent/operations.json")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let ops = (doc["operations"] as? [[String: Any]] ?? []).map {
      Listed(key: $0["key"] as? String ?? "", kind: $0["kind"] as? String ?? "", page: $0["page"] as? String ?? "",
             label: $0["label"] as? String ?? "", rows: $0["rows"] as? [String] ?? [],
             shownWhen: $0["shownWhen"] as? [String] ?? [], noRow: $0["noRow"] as? String)
    }
    var pages: [String: Page] = [:]
    for p in doc["pages"] as? [[String: Any]] ?? [] {
      guard let id = p["id"] as? String else { continue }
      pages[id] = Page(path: p["path"] as? [String] ?? [], shownWhen: p["shownWhen"] as? [String] ?? [],
                       opens: p["opens"] as? String)
    }
    return (ops, pages)
  }

  /// Strona okna i dodatek dla strony listy: „Settings… > Strona [> Dodatek]” albo strona spoza paska bocznego, którą
  /// otwiera tylko `modularos show` (`opens`). nil = strona spoza okna Ustawień (sesja, „+”, Repair modularOS).
  static func place(_ p: Page) -> (page: SettingsPage, plugin: PluginID?)? {
    if let screen = p.opens {
      guard case let .settings(section)? = AppScreen(id: screen) else { return nil }
      let pl = SettingsState.place(section)
      return (pl.page, pl.plugin)
    }
    guard p.path.first == "Settings…", p.path.count >= 2,
          let page = SettingsPage.sidebar.first(where: { $0.title == p.path[1] }) else { return nil }
    guard p.path.count >= 3 else { return (page, nil) }
    guard let plugin = PluginID.allCases.first(where: { Plugins.info($0).title == p.path[2] }) else { return nil }
    return (page, plugin)
  }

  /// Warunki widoczności z listy i to, co każdy z nich zmienia w stanie okna. Warunek spoza tej mapy = błąd listy.
  static let conditions: [String: (inout SettingsState, inout AboutPaneInput) -> Void] = [
    "plugin:glauka": { s, _ in s.plugins[.glauka] = true },
    "plugin:voice": { s, _ in s.plugins[.voice] = true },
    "plugin:phone": { s, _ in s.plugins[.phone] = true; s.remoteFlag = true },
    "plugin:multiplayer": { s, _ in s.plugins[.multiplayer] = true; s.multiplayerFlag = true },
    "device": { s, _ in s.deviceRunning = true; s.widget.appMode = .device },
    "device-connected": { s, _ in s.module.present = true; s.canDisconnectModule = true },
    "restart-needed": { s, _ in s.restartNeeded = true },
    "source-build": { _, a in
      a.update = AboutUpdatePane.make(enabled: true, background: false, state: .idle, check: nil, checking: false,
                                      lastCheck: nil, restore: nil, now: Date(timeIntervalSince1970: 0))
    },
    "not-set-up": { s, _ in s.agents.installedByGesture = false },
    "install-id": { _, a in
      a.telemetry = TelemetryAboutInput(status: TelemetryServiceStatus(active: true, installId: "3f9a61d2-7b4e-4c19-a0d5-88e2f6b1c21e"),
                                        vault: .record(TelemetrySwitchRecord(enabled: true, noticeShown: true,
                                                                             noticeVersion: TelemetrySchema.noticeVersion)))
    },
    "elevenlabs-key": { s, _ in
      s.widget.replyVoice = .cloud
      s.voiceKey = VoiceKeyPane(cloudVoice: true, key: .stored(masked: "sk_…••••", superagent: false))
    },
    "remote-on": { s, _ in
      var r = RemoteRecord.fresh(macName: "Test Mac")
      r.enabled = true
      if case let .record(old) = s.remote.vault, old.account.lock != nil { r.account.lock = old.account.lock }
      s.remote = RemotePaneInput(vault: .record(r), now: 0)
    },
    "sign-in-locked": { s, _ in
      guard case var .record(r) = s.remote.vault else { return }
      r.account.lock = RemoteLock(at: 1, reason: "too-many-failures")
      s.remote = RemotePaneInput(vault: .record(r), now: 0)
    },
  ]

  /// Kolejność, w jakiej warunki zmieniają stan (blokada logowania po włączonym dostępie).
  static let order = ["plugin:glauka", "plugin:voice", "plugin:phone", "plugin:multiplayer", "device", "device-connected",
                      "restart-needed", "source-build", "not-set-up", "install-id", "elevenlabs-key", "remote-on",
                      "sign-in-locked"]

  /// Stan okna klasycznego po instalacji z .dmg (dodatki wyłączone, polecenie zainstalowane gestem, aktualizacje przez
  /// Sparkle, usługa odpowiada) z nałożonymi warunkami.
  static func state(_ conds: Set<String>) -> (SettingsState, AboutPaneInput) {
    var s = SettingsState()
    s.classic = true
    s.screen = .section
    s.agents.installedByGesture = true
    s.superagent.settings = SuperagentSettings()
    s.journal = false
    s.glauka = false
    s.speechModel = SpeechModelState(asset: .supported, download: .idle)
    s.notifications.reachable = true
    for p in PluginID.allCases { s.pluginAvailable[p] = Plugins.info(p).available || p == .codex }
    var about = AboutPaneInput(version: "1", update: AboutUpdatePane.make(enabled: false, background: false, state: .idle,
                                                                          check: nil, checking: false, lastCheck: nil,
                                                                          restore: nil, now: Date(timeIntervalSince1970: 0)),
                               telemetry: TelemetryAboutInput(status: nil, vault: .none))
    for c in order where conds.contains(c) { conditions[c]?(&s, &about) }
    return (s, about)
  }

  /// Wiersze strony (id → etykieta tak, jak ją rysuje okno). Na stronie About liczą się tylko wiersze z przyciskiem
  /// albo przełącznikiem: wiersz „Updates” stoi także w aplikacji z .dmg, ale bez niczego do kliknięcia.
  static func drawn(_ page: SettingsPage, _ plugin: PluginID?, _ conds: Set<String>) -> [String: String] {
    var (s, about) = state(conds)
    if page == .about {
      let rows = AboutPane.classic(about).rows.filter { r in
        if case .toggle = r.control { return true }
        return !r.buttons.isEmpty
      }
      return Dictionary(rows.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
    }
    s.page = page
    s.pluginDetail = plugin.flatMap { (s.plugins[$0] ?? false) ? $0 : nil }
    if plugin != nil && s.pluginDetail == nil { return [:] }
    var out: [String: String] = [:]
    for sec in s.shown {
      var t = s.with(section: sec)
      t.section = sec
      for it in SettingsRows.model(t, SettingsActions()).items where out[it.id] == nil { out[it.id] = it.label }
    }
    return out
  }

  /// Id wiersza okna z wpisu `rows` (`SettingsRows.<f>/<id>`, `SettingsPanes/<id>`, `RemotePane/<id>`, `AboutRow.<id>`);
  /// nil = akcja widoku, nie wiersz. `prefix`: wiersz dynamiczny (`plugin:*`).
  static func rowId(_ r: String) -> (id: String, prefix: Bool)? {
    var id: String
    if r.hasPrefix("SettingsRows."), let slash = r.firstIndex(of: "/") { id = String(r[r.index(after: slash)...]) }
    else if r.hasPrefix("SettingsPanes/") || r.hasPrefix("RemotePane/") { id = String(r[r.index(after: r.firstIndex(of: "/")!)...]) }
    else if r.hasPrefix("AboutRow.") { id = String(r.dropFirst("AboutRow.".count)) }
    else { return nil }
    if id.hasSuffix(":*") { id.removeLast(); return (id, true) }
    return (id, false)
  }

  /// Etykieta w liście a etykieta wiersza: ta sama, wielkość pierwszej litery bez znaczenia.
  static func same(_ a: String, _ b: String) -> Bool {
    a.prefix(1).lowercased() + a.dropFirst() == b.prefix(1).lowercased() + b.dropFirst()
  }

  /// Wiersze operacji obecne na stronie pod warunkami.
  static func hits(_ o: Listed, _ drawn: [String: String]) -> [String: String] {
    let ids = o.rows.compactMap(rowId)
    return drawn.filter { id, _ in ids.contains { $0.prefix ? id.hasPrefix($0.id) : id == $0.id } }
  }

  /// Operacje do sprawdzenia: `set` i `do` ze stron okna Ustawień.
  static func settingsOps() throws -> [(Listed, Page, SettingsPage, PluginID?)] {
    let (ops, pages) = try list()
    var out: [(Listed, Page, SettingsPage, PluginID?)] = []
    for o in ops where o.kind == "set" || o.kind == "do" {
      let p = try #require(pages[o.page], "\(o.key): strona \(o.page)")
      guard let pl = place(p) else {
        #expect(p.path.first != "Settings…", "\(o.key): droga \(p.path) nie prowadzi do strony paska bocznego")
        continue
      }
      out.append((o, p, pl.page, pl.plugin))
    }
    return out
  }

  @Test func kazdaZmianaMaWierszNaSwojejStronieZTaSamaEtykieta() throws {
    let scan = try AgentOpsCoverageTests.scanned().rows
    let ops = try Self.settingsOps()
    #expect(ops.count > 40)
    for (o, p, page, plugin) in ops {
      let conds = Set(p.shownWhen + o.shownWhen)
      for c in conds { #expect(Self.conditions[c] != nil, "\(o.key): warunek \(c) spoza listy") }
      if let why = o.noRow {
        // Wyjątek jest prawdziwy: okno nie rysuje wiersza operacji (ani po id, ani po etykiecie), a zdanie podaje
        // drogę w oknie albo polecenie modularos dla tego klucza.
        let drawn = Self.drawn(page, plugin, conds)
        #expect(Self.hits(o, drawn).isEmpty, "\(o.key): noRow, a okno rysuje \(o.rows)")
        #expect(!drawn.values.contains { Self.same($0, o.label) }, "\(o.key): noRow, a okno rysuje wiersz \"\(o.label)\"")
        #expect(why.contains("modularos \(o.kind) \(o.key)") || why.contains(" › "),
                "\(o.key): noRow bez drogi ani polecenia modularos: \(why)")
        continue
      }
      if plugin == .multiplayer {
        // Rysuje MultiplayerClassicView (osobny widok): wiersze operacji muszą stać w jego źródłach.
        #expect(!o.rows.isEmpty, "\(o.key): Multiplayer bez wierszy")
        for r in o.rows { #expect(scan[r] != nil, "\(o.key): \(r) nie ma w źródłach widoku Multiplayer") }
        continue
      }
      let hit = Self.hits(o, Self.drawn(page, plugin, conds))
      #expect(!hit.isEmpty, "\(o.key): okno nie rysuje żadnego z \(o.rows) na \(p.path) przy \(conds.sorted())")
      guard !hit.isEmpty else { continue }
      #expect(hit.values.contains { Self.same($0, o.label) },
              "\(o.key): etykieta \"\(o.label)\" w liście, w oknie \(hit.values.sorted())")
    }
  }

  /// Warunek operacji nie jest ozdobą: bez niego (przy samych warunkach strony) wiersza operacji nie ma.
  @Test func warunekOperacjiJestPotrzebny() throws {
    var checked = 0
    for (o, p, page, plugin) in try Self.settingsOps() where !o.shownWhen.isEmpty && o.noRow == nil && plugin != .multiplayer {
      let hit = Self.hits(o, Self.drawn(page, plugin, Set(p.shownWhen))).filter { Self.same($0.value, o.label) }
      #expect(hit.isEmpty, "\(o.key): wiersz stoi także bez \(o.shownWhen)")
      checked += 1
    }
    #expect(checked > 5)
  }

  /// Drogi w zdaniach listy („Settings… > A > B”) składają się wyłącznie ze stron paska bocznego i dodatków z Plugins.
  @Test func drogiWZdaniachListyProwadzaDoIstniejacychStron() throws {
    let url = AgentOpsCoverageTests.repo.appendingPathComponent("core/packages/shared/agent/operations.json")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var texts: [String] = []
    for part in ["screens", "operations", "notOperations"] {
      for e in doc[part] as? [[String: Any]] ?? [] {
        for f in ["what", "card", "why", "noRow"] { if let v = e[f] as? String { texts.append(v) } }
      }
    }
    let sidebar = SettingsPage.sidebar.map(\.title)
    let plugins = PluginID.allCases.map { Plugins.info($0).title }
    var found = 0
    for t in texts {
      for m in AgentOpsCoverageTests.matches(#"Settings… > ([A-Z][A-Za-z ]*?)(?: > ([A-Z][A-Za-z ]*?))?(?=[.,;:]| instead| when|$)"#, t) {
        found += 1
        #expect(sidebar.contains(m.groups[0]), "\"\(t)\": strony \"\(m.groups[0])\" nie ma w pasku bocznym")
        if !m.groups[1].isEmpty {
          #expect(m.groups[0] == SettingsPage.plugins.title && plugins.contains(m.groups[1]), "\"\(t)\": \(m.groups)")
        }
      }
    }
    #expect(found > 5)
  }
}
