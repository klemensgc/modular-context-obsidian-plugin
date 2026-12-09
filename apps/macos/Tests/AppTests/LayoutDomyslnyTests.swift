// Wiersz „Layout” (Settings › Customize) przy braku zapisu stron: wybrany i pierwszy jest układ domyślny
// „Dots · Following” (kropki po lewej, śledzone po prawej). Wybór w wierszu idzie prawdziwą drogą okna
// (`CustomizeActions.setSides` → `WidgetSettingsStore.update`) i zapisuje jawną wartość w pliku, w obie strony.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private func tempStore() -> (WidgetSettingsStore, String) {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("layout-domyslny-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return (WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path)), dir.path)
}

private func layoutRow(_ store: WidgetSettingsStore) -> SettingsItem? {
  var s = SettingsState()
  s.section = .customize
  s.customize.available = true
  s.customize.sides = store.value.sides
  var a = SettingsActions()
  a.customize.setSides = { sd in store.update { $0.sides = sd } }
  return SettingsRows.items(s, a).first { $0.id == "layout" }
}

@Test func layoutBezZapisuPokazujeKropkiZLewej() throws {
  let (store, dir) = tempStore()
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let row = try #require(layoutRow(store))
  guard case let .choice(opts, selected) = row.kind else { Issue.record("Layout to wybór"); return }
  #expect(selected == WidgetSides.dotsFollowing.rawValue)
  #expect(opts.first?.id == selected)                                        // domyślny pierwszy
  #expect(!FileManager.default.fileExists(atPath: store.path))               // samo wyświetlenie nic nie zapisuje

  func saved() throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: store.path))) as? [String: Any])
  }
  row.choose?(WidgetSides.followingDots.rawValue)
  #expect(try saved()["sides"] as? String == "following-dots")
  #expect(WidgetSettingsStore(path: store.path).value.sides == .followingDots)
  guard case let .choice(_, sel2) = try #require(layoutRow(store)).kind else { return }
  #expect(sel2 == "following-dots")
  try #require(layoutRow(store)).choose?(WidgetSides.dotsFollowing.rawValue)
  #expect(try saved()["sides"] as? String == "dots-following")               // wybór równy domyślnemu też jawny
  #expect(WidgetSettingsStore(path: store.path).value.sidesChoice == .dotsFollowing)
}
