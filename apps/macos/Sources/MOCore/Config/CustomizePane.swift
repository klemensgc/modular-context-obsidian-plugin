// Settings › Customize (WP-FOLLOW-CUSTOMIZE §5): cztery wiersze — „Dots show” (źródło kropek, demon `dotsSource`),
// „Layout” (strony pasa, aplikacja `widget-settings.json` → `sides`), „Projects” (grupy własne z folderami, demon
// `agent-projects.json`) i „Following” (liczba + „Unfollow All”). Czyste teksty, stan i ciała żądań; widok:
// `Settings/CustomizeSettingsView.swift`. Liczba kropek nie jest ustawieniem. Etykiety po angielsku.
import Foundation

/// Stan sekcji (część `SettingsState` aplikacji). Źródło: migawka agentów (menu paska) + `widget-settings.json`.
public struct CustomizePaneState: Equatable, Sendable {
  /// Demon zna Follow i grupy (`follow`, `groups` w migawce); inaczej wiersze demona wygaszone z notką.
  public var available: Bool
  public var setting: WidgetDotsSetting
  /// Źródło efektywne („Now: …”); nil = jeszcze nie wiadomo.
  public var effective: WidgetDotsSource?
  /// Wtyczka Obsidiana zgłasza taby (inaczej „Obsidian tabs” wygaszone).
  public var pluginConnected: Bool
  public var sides: WidgetSides
  public var projects: [WidgetProjectRow]
  public var followed: Int
  /// Wiersz, którego zapis się nie udał (`dots`, `projects`, `following`); nil = brak błędu.
  public var failed: String?
  /// Zdanie o błędzie zapisu (np. zły folder); nil = ogólne.
  public var failedText: String?
  /// Arkusz projektu (nil = zamknięty).
  public var sheet: CustomizeProjectDraft?

  public init(available: Bool = false, setting: WidgetDotsSetting = .auto, effective: WidgetDotsSource? = nil,
              pluginConnected: Bool = false, sides: WidgetSides = .default, projects: [WidgetProjectRow] = [],
              followed: Int = 0, failed: String? = nil, failedText: String? = nil, sheet: CustomizeProjectDraft? = nil) {
    self.available = available
    self.setting = setting
    self.effective = effective
    self.pluginConnected = pluginConnected
    self.sides = sides
    self.projects = projects
    self.followed = followed
    self.failed = failed
    self.failedText = failedText
    self.sheet = sheet
  }

  /// Grupy własne (tylko one są edytowalne; reszta grupuje się sama).
  public var customProjects: [WidgetProjectRow] { projects.filter(\.isCustomGroup) }
}

/// Szkic arkusza projektu.
public struct CustomizeProjectDraft: Equatable, Sendable {
  /// nil = nowy projekt.
  public var id: String?
  public var name: String
  public var folders: [String]
  public var saving: Bool
  public var error: String?

  public init(id: String? = nil, name: String = "", folders: [String] = [], saving: Bool = false, error: String? = nil) {
    self.id = id
    self.name = name
    self.folders = folders
    self.saving = saving
    self.error = error
  }

  public var isNew: Bool { id == nil }
  /// Zapis możliwy: nazwa 1–48 znaków, 1–16 folderów.
  public var canSave: Bool {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !n.isEmpty && n.count <= CustomizePane.nameMax && !folders.isEmpty && folders.count <= CustomizePane.foldersMax
      && !saving
  }
}

public enum CustomizePane {
  public static let title = "Customize"
  public static let dotsTitle = "Dots show"
  public static let needsPlugin = "Needs the Obsidian plugin."
  public static let layoutTitle = "Layout"
  public static let layoutSub = "Which side of the notch shows what you follow."
  public static let projectsTitle = "Projects"
  public static let projectsSub = "Other folders are grouped automatically by repo or folder."
  public static let newProject = "New project…"
  public static let edit = "Edit"
  public static let followingTitle = WidgetFollowCopy.following
  public static let unfollowAll = WidgetFollowCopy.unfollowAll
  public static let serviceDown = "Agents service doesn't support this yet, so these can't change."
  public static let saveFailed = "Couldn't save. Is the agents service running?"
  // Arkusz projektu.
  public static let sheetNew = "New project"
  public static let sheetEdit = "Edit project"
  public static let nameLabel = "Name"
  public static let foldersLabel = "Folders"
  public static let addFolder = "Add folder…"
  public static let sheetNote = "Every agent started in these folders belongs here."
  public static let save = "Save"
  public static let cancel = "Cancel"
  public static let delete = "Delete project"
  public static let pickPrompt = "Add Folders"
  public static let pickMessage = "Pick one or more folders. Everything inside them belongs to this project."
  public static let nameMax = 48
  public static let foldersMax = 16

  /// „Now: Obsidian tabs”.
  public static func now(_ s: WidgetDotsSource?) -> String {
    guard let s else { return "Now: —" }
    return "Now: " + s.title
  }

  /// Podpis wiersza „Dots show”: efektywne źródło, a bez wtyczki przy jawnym „Obsidian tabs” — dlaczego Auto.
  public static func dotsSub(_ st: CustomizePaneState) -> String {
    if st.setting == .obsidianTabs && !st.pluginConnected { return needsPlugin + " " + now(st.effective) + "." }
    return now(st.effective)
  }

  /// Segmenty „Dots show”: (id, etykieta, aktywny).
  public static func dotsOptions(pluginConnected: Bool) -> [(id: String, label: String, enabled: Bool)] {
    WidgetDotsSetting.allCases.map { ($0.rawValue, $0.title, $0 != .obsidianTabs || pluginConnected) }
  }

  public static var layoutOptions: [(id: String, label: String)] {
    WidgetSides.allCases.map { ($0.rawValue, $0.title) }
  }

  /// „2 folders” / „1 folder”.
  public static func folders(_ n: Int) -> String { n == 1 ? "1 folder" : "\(n) folders" }

  // MARK: ciała żądań

  static func json(_ o: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
  }

  /// `POST /api/settings {dotsSource}`.
  public static func dotsPatch(_ s: WidgetDotsSetting) -> Data { json(["dotsSource": s.rawValue]) }
  public static let groupPath = "/api/projects/group"
  public static let groupUpdatePath = "/api/projects/group/update"
  public static let removePath = "/api/projects/remove"

  /// Nowa grupa: `POST /api/projects/group {name, paths}` (`cwd` = pierwszy folder, zgodność ze starym demonem).
  public static func createBody(_ d: CustomizeProjectDraft) -> Data {
    let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
    var o: [String: Any] = ["name": name, "paths": d.folders]
    if let first = d.folders.first { o["cwd"] = first }
    return json(o)
  }

  /// Zmiana grupy: `POST /api/projects/group/update {id, name, paths}`.
  public static func updateBody(_ d: CustomizeProjectDraft) -> Data? {
    guard let id = d.id else { return nil }
    return json(["id": id, "name": d.name.trimmingCharacters(in: .whitespacesAndNewlines), "paths": d.folders])
  }

  /// Usunięcie grupy: `POST /api/projects/remove {id}` (foldery zostają).
  public static func removeBody(id: String) -> Data { json(["id": id]) }

  /// Odpowiedź z błędem folderu (`400 bad-path` z `reason`) → jedno zdanie.
  public static func errorText(status: Int?, body: Data) -> String {
    guard let status else { return saveFailed }
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let code = (o?["error"] as? String) ?? (o?["code"] as? String)
    switch (status, code) {
    case (400, "bad-path"?): return "One of the folders can't be used. Pick a folder inside your home folder."
    case (400, _): return "Check the name and the folders."
    case (409, "limit"?): return "Up to 32 projects."
    case (404, _): return "This project is gone."
    default: return saveFailed
    }
  }

  /// Dodanie folderów z panelu wyboru: bez powtórek, najwyżej `foldersMax`.
  public static func adding(_ urls: [String], to d: CustomizeProjectDraft) -> CustomizeProjectDraft {
    var out = d
    for u in urls where !out.folders.contains(u) && out.folders.count < foldersMax { out.folders.append(u) }
    return out
  }
}
