// Pokrycie listy operacji polecenia `modularos` (core/packages/shared/agent/operations.json) na kodzie Ustawień:
//   · każdy wiersz `SettingsRows.swift` i każda akcja ośmiu osobnych widoków (About, automatyczna zgoda na odczyty,
//     Customize, Models, Multiplayer w obu wyglądach, Notifications, Superagent, klucz głosu), a także wiersze
//     z modeli MOCore, które te widoki rysują (`AboutRow`, `AboutAction`, `MPAction`, wiersze `SettingsPanes`
//     i `RemotePane`, zgody `SetupConsentID`), ma klucz (`rows` operacji) albo wpis w `notOperations` z powodem;
//   · wiersz, który kod oznacza podniesieniem zaufania (`trust`, `needsTrust`, `offByTrust`, `trustWords`) albo
//     arkuszem potwierdzenia, ma operację klasy `exposes` albo `person-only`, nigdy `local`; linia zaufania Z3
//   · wygenerowany typ (`AgentOpKey`) ma te same klucze co lista;
//   · każdy ekran (`screens`) i każda droga (`pages`, zdania `what`, `card`, `why`) wskazuje stronę, która jest
//     w gotowej aplikacji i przy budowie ze źródeł; `show sources` trafia w obu na przełączniki źródeł.
// Test czyta źródła (#filePath), bo wiersze powstają w czystych funkcjach z domknięciami akcji.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@Suite struct AgentOpsCoverageTests {
  static let macos = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
  static let repo = macos.deletingLastPathComponent().deletingLastPathComponent()
  static let settingsDir = macos.appendingPathComponent("Sources/moduleONE/Settings")
  /// Także część agenta strony Multiplayer (`MultiplayerAgentAnswerView`: projekty, osoby i wiersz „/ask in Claude”).
  static let views = ["AboutSettingsView", "AutoApproveReadsRow", "CustomizeSettingsView", "ModelsSettingsView",
                      "MultiplayerAgentAnswerView", "MultiplayerClassicView", "MultiplayerSettingsView",
                      "NotificationsSettingsView", "SuperagentSettingsView", "VoiceKeyViews"]

  struct Op { var key: String; var cls: String; var rows: [String] }

  static func list() throws -> (ops: [Op], not: Set<String>) {
    let url = repo.appendingPathComponent("core/packages/shared/agent/operations.json")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let ops = (doc["operations"] as? [[String: Any]] ?? []).map {
      Op(key: $0["key"] as? String ?? "", cls: $0["class"] as? String ?? "", rows: $0["rows"] as? [String] ?? [])
    }
    let not = Set((doc["notOperations"] as? [[String: Any]] ?? []).compactMap { $0["row"] as? String })
    return (ops, not)
  }

  static func source(_ path: String) throws -> String {
    try String(contentsOf: macos.appendingPathComponent(path), encoding: .utf8)
  }

  static func matches(_ pattern: String, _ text: String) -> [(range: NSRange, groups: [String])] {
    let re = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
      (m.range, (1..<m.numberOfRanges).map { i in
        Range(m.range(at: i), in: text).map { String(text[$0]) } ?? ""
      })
    }
  }

  /// Wiersze `SettingsRows.swift` (`SettingsRows.<funkcja>/<id>`, dynamiczne jako `<prefiks>:*`) i wiersze oznaczone
  /// zaufaniem albo arkuszem.
  static func settingsRows(_ text: String) -> (rows: Set<String>, trust: Set<String>) {
    guard let start = text.range(of: "enum SettingsRows {") else { return ([], []) }
    let body = String(text[start.lowerBound...])
    var rows = Set<String>()
    var trust = Set<String>()
    let funcs = matches(#"^  static (?:func|let) (\w+)"#, body)
    for (i, f) in funcs.enumerated() {
      let from = f.range.location
      let to = i + 1 < funcs.count ? funcs[i + 1].range.location : (body as NSString).length
      let chunk = (body as NSString).substring(with: NSRange(location: from, length: to - from))
      let name = f.groups[0]
      // Pozycje identyfikatorów wierszy w kolejności tekstu: literał budowy wiersza albo prefiks dynamiczny.
      var ids: [(Int, String)] = []
      for m in matches(#"\b(?:toggle|choice|action|info|SettingsItem)\(\s*"([^"\\]+)""#, chunk) { ids.append((m.range.location, m.groups[0])) }
      for m in matches(#"\b(?:toggle|choice|action|info|SettingsItem)\(\s*"(\w+):\\\("#, chunk) { ids.append((m.range.location, m.groups[0] + ":*")) }
      for m in matches(#"hasPrefix\("(\w+):"\)"#, chunk) { ids.append((m.range.location, m.groups[0] + ":*")) }
      ids.sort { $0.0 < $1.0 }
      for (_, id) in ids { rows.insert("SettingsRows.\(name)/\(id)") }
      let markers = #"\.trust = |\.offByTrust = true|\.trustWords = |needsTrust: |\.sheet\(\."#
      for m in matches(markers, chunk) {
        guard let near = ids.last(where: { $0.0 < m.range.location }) else { continue }
        trust.insert("SettingsRows.\(name)/\(near.1)")
      }
    }
    return (rows, trust)
  }

  /// Pola struktur `…Actions` w pliku widoku (`<Struktura>.<pole>`).
  static func actionFields(_ text: String) -> Set<String> {
    var out = Set<String>()
    for s in matches(#"^struct (\w+Actions) \{\n((?:.*\n)*?)\}"#, text) {
      for f in matches(#"^  var (\w+):"#, s.groups[1]) { out.insert("\(s.groups[0]).\(f.groups[0])") }
    }
    return out
  }

  /// Przypadki enuma z pliku (`<Enum>.<case>`), także z wartościami powiązanymi.
  static func enumCases(_ name: String, _ text: String) -> Set<String> {
    guard let m = matches(#"public enum \#(name)\b[^{]*\{\n((?:.*\n)*?)\}"#, text).first else { return [] }
    var out = Set<String>()
    for line in m.groups[0].split(separator: "\n") {
      let t = line.trimmingCharacters(in: .whitespaces)
      guard t.hasPrefix("case ") else { continue }
      for part in t.dropFirst(5).split(separator: ",") {
        let n = part.trimmingCharacters(in: .whitespaces).prefix { $0.isLetter || $0.isNumber }
        if !n.isEmpty { out.insert("\(name).\(n)") }
      }
    }
    return out
  }

  /// Wszystkie wiersze i akcje, które lista musi pokryć, z plikiem źródłowym.
  static func scanned() throws -> (rows: [String: String], trust: Set<String>, perView: [String: Int]) {
    var rows: [String: String] = [:]
    let s = try source("Sources/moduleONE/Settings/SettingsRows.swift")
    let sr = settingsRows(s)
    for r in sr.rows { rows[r] = "SettingsRows.swift" }
    var perView: [String: Int] = [:]
    for v in views {
      let t = try source("Sources/moduleONE/Settings/\(v).swift")
      var found = actionFields(t)
      if v == "AutoApproveReadsRow" { found.insert("AutoApproveReadsRow/\(AutoApproveReadsRow.id)") }
      if v == "MultiplayerClassicView" {
        for m in matches(#"\b(invite|serve|entrance)\.(\w+)\("#, t) { found.insert("MultiplayerClassicView/\(m.groups[0]).\(m.groups[1])") }
      }
      perView[v] = found.count
      for r in found { rows[r] = "\(v).swift" }
    }
    let about = try source("Sources/MOCore/Config/AboutPane.swift")
    for r in AboutRow.allCases { rows["AboutRow.\(r.rawValue)"] = "AboutPane.swift" }
    for c in enumCases("AboutAction", about) { rows[c] = "AboutPane.swift" }
    for m in matches(#"AboutClassicRow\(id: "(\w+)""#, about) { rows["AboutClassicRow/\(m.groups[0])"] = "AboutPane.swift" }
    for c in enumCases("MPAction", try source("Sources/MOCore/Multiplayer/MultiplayerPane.swift")) { rows[c] = "MultiplayerPane.swift" }
    for m in matches(#"(?:Onb)?Row\(id: "([^"\\]+)""#, try source("Sources/MOCore/Config/SettingsPanes.swift")) {
      rows["SettingsPanes/\(m.groups[0])"] = "SettingsPanes.swift"
    }
    let remote = try source("Sources/MOCore/Remote/RemotePane.swift")
    for m in matches(#"OnbRow\(id: "(\w+)""#, remote) { rows["RemotePane/\(m.groups[0])"] = "RemotePane.swift" }
    for m in matches(#"OnbRow\(id: "(\w+):\\\("#, remote) { rows["RemotePane/\(m.groups[0]):*"] = "RemotePane.swift" }
    for c in SetupConsentID.allCases { rows["SetupConsentID.\(c)"] = "SetupContract.swift" }
    return (rows, sr.trust, perView)
  }

  @Test func kazdyWierszUstawienMaKluczAlboPowod() throws {
    let (ops, not) = try Self.list()
    let covered = Set(ops.flatMap(\.rows)).union(not)
    let (rows, _, _) = try Self.scanned()
    let missing = rows.keys.filter { !covered.contains($0) }.sorted()
    #expect(missing.isEmpty, "wiersze bez klucza i bez notOperations: \(missing.map { "\($0) (\(rows[$0]!))" })")
  }

  @Test func skanObejmujeOsiemOsobnychWidokowIWierszeZaufania() throws {
    let (rows, trust, perView) = try Self.scanned()
    for v in Self.views { #expect((perView[v] ?? 0) > 0, "\(v): skan nic nie znalazł") }
    // Kotwice: wiersze, które dziś stoją w kodzie (gdyby skan przestał je widzieć, test pokrycia byłby pusty).
    for r in ["SettingsRows.general/name", "SettingsRows.plugins/plugin:*", "SettingsRows.remote/pending:*",
              "SettingsRows.notch/sounds", "MPAction.grantRole", "AboutRow.reports", "SetupConsentID.gmail",
              "CustomizeActions.setDots", "VoiceKeyActions.save", "MultiplayerClassicView/invite.createAndCopy",
              "MultiplayerAgentAnswerActions.askInstall", "MultiplayerAgentAnswerActions.askUninstall"] {
      #expect(rows[r] != nil, "\(r) nie znaleziony w źródłach")
    }
    for r in ["SettingsRows.remote/remote", "SettingsRows.remote/tailnet", "SettingsRows.remote/lock",
              "SettingsRows.remote/pending:*", "SettingsRows.remote/password", "SettingsRows.remote/reset",
              "SettingsRows.superagent/mode"] {
      #expect(trust.contains(r), "\(r) nie oznaczony zaufaniem")
    }
  }

  @Test func wierszZaufaniaNigdyLocal() throws {
    let (ops, not) = try Self.list()
    let (_, trust, _) = try Self.scanned()
    for r in trust.sorted() {
      #expect(!not.contains(r), "\(r): wiersz zaufania w notOperations")
      let mine = ops.filter { $0.rows.contains(r) }
      #expect(!mine.isEmpty, "\(r): wiersz zaufania bez operacji")
      for o in mine { #expect(o.cls == "exposes" || o.cls == "person-only", "\(r) → \(o.key) ma klasę \(o.cls)") }
    }
  }

  @Test func typWygenerowanyMaKluczeListy() throws {
    let (ops, _) = try Self.list()
    #expect(AgentOpKey.allCases.map(\.rawValue) == ops.map(\.key))
    for o in ops {
      let spec = AgentOperations.spec(try #require(AgentOpKey(rawValue: o.key)))
      #expect(spec.opClass.rawValue == o.cls, "\(o.key)")
      if spec.opClass == .exposes { #expect(spec.card?.isEmpty == false && spec.button?.isEmpty == false, "\(o.key)") }
    }
  }

  /// Każdy ekran z listy otwiera w aplikacji coś, co jest w obu rodzajach budowy. Strony okna Repair modularOS stoją
  /// w pasku bocznym gotowej aplikacji i budowy ze źródeł, a `sources` w obu trafia na stronę z przełącznikami źródeł
  /// (w gotowej aplikacji „Your vault”, przy budowie ze źródeł „What modularOS may do”).
  @MainActor @Test func ekranyListyIstniejaWObuRodzajachBudowy() throws {
    for id in AgentOperations.screens {
      let screen = try #require(AppScreen(id: id), "\(id): ekran spoza aplikacji")
      guard let page = screen.setupPage else { continue }
      #expect(SetupController.showScreen(page) == id, "\(id): zdanie o wołającym nie trafi na stronę")
      for ready in [true, false] {
        let shown = try #require(screen.shownSetupPage(readyApp: ready))
        #expect(SetupPage.sidebar(readyApp: ready).contains(shown), "\(id), readyApp \(ready): \(shown)")
      }
    }
    var s = SetupViewState()
    var p = SetupPermissionsVM()
    p.data = [.init(id: .files, title: "Folders I choose", body: "Reads folders.", on: true, doneInTerminal: false,
                    advanced: false),
              .init(id: .gmail, title: "Gmail", body: "Reads mail.", on: false, doneInTerminal: false, advanced: false)]
    s.permissions = p
    for ready in [true, false] {
      s.page = try #require(AppScreen.sources.shownSetupPage(readyApp: ready))
      let actions = SetupClassicPages.toggles(s, readyApp: ready).map(\.action)
      #expect(actions.contains(.toggleConsent(.gmail, true)), "readyApp \(ready): \(s.page) bez przełącznika Gmail")
    }
  }

  /// Drogi z listy (`pages`) i zdania dla Claude nie podają strony, której osoba w gotowej aplikacji nie zobaczy:
  /// po „Repair modularOS” tylko strony obecne w obu rodzajach budowy, po „Settings…” strona paska bocznego okna
  /// Ustawień i dodatek z zakładki Plugins. Strona spoza paska bocznego nie ma drogi od „Settings…”: ma tytuł strony
  /// i ekran `opens`, który ją otwiera.
  @Test func drogiListyWskazujaStronyGotowejAplikacji() throws {
    let repair = SetupCopy.Classic.windowTitle
    let both = Set(SetupPage.sidebar(readyApp: true)).intersection(SetupPage.sidebar(readyApp: false)).map(\.title)
    let missing = SetupPage.allCases.filter { !SetupPage.sidebar(readyApp: true).contains($0) }.map(\.title)
    #expect(!missing.isEmpty)
    let plugins = PluginID.allCases.map { Plugins.info($0).title }
    let sidebar = SettingsPage.sidebar.map(\.title)
    let url = Self.repo.appendingPathComponent("core/packages/shared/agent/operations.json")
    let doc = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    var opens: [String: String] = [:]
    for p in doc["pages"] as? [[String: Any]] ?? [] {
      if let id = p["id"] as? String, let o = p["opens"] as? String { opens[id] = o }
    }
    for (id, path) in AgentOperations.pages {
      if let screen = opens[id] {
        guard case let .settings(section)? = AppScreen(id: screen) else { Issue.record("\(id): \(screen)"); continue }
        let page = SettingsState.place(section).page
        #expect(!SettingsPage.sidebar.contains(page), "\(id): strona jest w pasku bocznym, niech ma drogę od Settings…")
        #expect(path == [page.title], "\(id): \(path)")
        continue
      }
      switch path.first {
      case repair:
        for n in path.dropFirst() { #expect(both.contains(n), "\(id): \"\(n)\" nie ma w obu rodzajach budowy") }
      case "Settings…":
        #expect(path.count >= 2 && sidebar.contains(path[1]), "\(id): \(path)")
        if path.count >= 3 { #expect(path[1] == SettingsPage.plugins.title && plugins.contains(path[2]), "\(id): \(path)") }
        #expect(path.count <= 3, "\(id): \(path)")
      case SettingsPage.notch.title:
        // Lista przy wcięciu (stan na żywo sesji wołającej) albo pole „+” obok kropek, nie okno Ustawień.
        #expect(path == [SettingsPage.notch.title] || path == [SettingsPage.notch.title, "+"], "\(id): \(path)")
      default:
        Issue.record("\(id): droga spoza okien aplikacji \(path)")
      }
    }
    var texts: [String] = []
    for part in ["screens", "operations", "notOperations"] {
      for e in doc[part] as? [[String: Any]] ?? [] {
        for f in ["what", "card", "why"] { if let v = e[f] as? String { texts.append(v) } }
      }
    }
    #expect(texts.count > 100)
    for t in texts { for m in missing { #expect(!t.contains(m), "\"\(t)\" podaje stronę \"\(m)\"") } }
  }

  /// Pomocnik Sejfu pozwala agentom prosić o klucze z pęku: włączenie czeka na pytanie aplikacji, wyłączenie nie.
  @Test func sejfPytaTylkoPrzyWlaczeniu() {
    let spec = AgentOperations.spec(.pluginsSecrets)
    #expect(spec.needsAsk("on"))
    #expect(!spec.needsAsk("off"))
    #expect(spec.button == "Turn on Secrets")
  }
}
