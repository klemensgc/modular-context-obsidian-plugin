// Szkic Glauki do agenta na innym Twoim Macu w aplikacji: jeden `OwnDraftDriver` (MOCore) na kliencie tras
// Multiplayera w procesie aplikacji (`LocalHTTP`, ten sam co panel Settings › Multiplayer), takt raz na sekundę tylko
// wtedy, gdy szkic albo otwarta linia istnieją. Bez flagi `experimental.multiplayer` i bez włączonego Multiplayera
// szkic się nie otwiera, nic nie wychodzi i nic nie jest odpytywane. Wątek główny.
import AppKit
import MOCore

final class OwnDraftStore: ObservableObject {
  static let shared = OwnDraftStore()

  @Published private(set) var desk = OwnDesk()
  /// Postać bierze klawiaturę przy otwarciu szkicu (raz, nie w każdym takcie).
  var onFocus: () -> Void = {}
  /// Ten sam sterownik dostaje wybór adresata z listy po prawej (`RightSurfaceLink`).
  let driver: OwnDraftDriver
  private var timer: Timer?

  private init() {
    driver = OwnDraftDriver(
      client: MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port })),
      isOn: { OwnDraftStore.multiplayerOn() },
      clock: { Date().timeIntervalSince1970 * 1000 },
      copy: { s in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
      })
    driver.changed = { [weak self] in self?.sync() }
  }

  /// Multiplayer włączony na tym Macu (flaga i gest w panelu), ta sama reguła co odczyt skrzynki.
  static func multiplayerOn() -> Bool {
    guard Flags.standard.multiplayer else { return false }
    let s = MultiplayerWiring.shared.controller.status
    return s.sectionVisible && s.enabledOnThisMac && !s.disablePending
  }

  /// Multiplayer widać na tym Macu: jak `multiplayerOn()`, ale ponowny odczyt pęku po geście (okno pęku czeka na
  /// człowieka) przeczekuje zamiast gasić (`MultiplayerController.shownOnThisMac`). Wyłącznie do tego, co stoi na
  /// ekranie (People, sowa, pole wiadomości, okno prawej powierzchni, karta pytania); akcje pilnuje `multiplayerOn()`.
  static func multiplayerShown() -> Bool {
    guard Flags.standard.multiplayer else { return false }
    return MultiplayerWiring.shared.controller.shownOnThisMac
  }

  /// Szkic stoi na lewej powierzchni tylko przy włączonej postaci Glauki; bez niej rysuje go i bierze klawiaturę
  /// wyłącznie prawa powierzchnia (`RightSurfaceStore.draftHere`), więc nic nie trafia do niewidocznego pola.
  static var drawsLeft: Bool { WidgetSettingsStore.app.value.glaukaCharacter }

  /// Szkic na lewej powierzchni (wybór adresata, `↵ send again`, `↵ send another`).
  func open(_ a: OwnAddressee, text: String = "") {
    guard OwnDraftStore.multiplayerOn() else { return }
    driver.open(a, text: text)
    if OwnDraftStore.drawsLeft { onFocus() }
  }

  /// Postać pokazana albo schowana (przezroczysta w oknie): maska liczy przerwę od pokazania.
  func screen(_ on: Bool) { driver.screen(on) }

  /// Szkic i linie do narysowania po lewej; bez włączonego Multiplayera albo bez postaci Glauki nic.
  var shown: (draft: OwnDraft?, lines: [OwnLine])? {
    OwnDraftStore.left(desk, multiplayer: OwnDraftStore.multiplayerOn(), glauka: OwnDraftStore.drawsLeft)
  }

  /// Co rysuje lewa powierzchnia: szkic i linie tylko przy włączonym Multiplayerze i włączonej postaci Glauki.
  static func left(_ desk: OwnDesk, multiplayer: Bool, glauka: Bool) -> (draft: OwnDraft?, lines: [OwnLine])? {
    guard glauka, multiplayer, desk.draft != nil || !desk.lines.isEmpty else { return nil }
    return (desk.draft, desk.lines)
  }

  func actions(speak: @escaping () -> Void = {}, glauka: @escaping () -> Void = {}) -> OwnDraftActions {
    OwnDraftActions(type: { [weak self] in self?.driver.type($0) },
                    enter: { [weak self] in self?.driver.enter(isRepeat: $0) },
                    sendAsShown: { [weak self] in self?.driver.sendAsShown(isRepeat: $0) },
                    escape: { [weak self] in self?.driver.escape(isRepeat: $0) },
                    focus: { [weak self] in self?.driver.focus($0) },
                    copy: { [weak self] in self?.driver.copyText() },
                    speak: speak, glauka: glauka,
                    dismiss: { [weak self] in self?.driver.dismissFinished() },
                    list: { [weak self] in
                      RightSurfaceController.shared.showList(peerId: self?.desk.draft?.addressee.peerId, focus: true)
                    })
  }

  private func sync() {
    desk = driver.desk
    let busy = desk.draft != nil || desk.lines.contains { !$0.final }
    if busy, timer == nil {
      timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.driver.tick() }
    } else if !busy, let t = timer {
      t.invalidate()
      timer = nil
    }
  }
}
