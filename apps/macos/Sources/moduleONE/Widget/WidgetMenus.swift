// Menu prawego kliku widgetu (WP-MINIMAL-A §7, D5: narzędzia z linii przeniesione do prawego kliku). Pięć menu:
//   · linia agenta (lista, „Others”, „More”, linia samoczynna, karta pytania albo zgody — nagłówek i tło):
//     Hide (w „Others” u ukrytego: Show, bez Pin) · — · What Glauka knows (przy włączonej Glauce) · — · Pin / Unpin · Auto (✓) ·
//     Stop turn · Close — przypięty przez grupę ma nad nimi wyszarzone „Pinned via {group}”;
//   · linia superagenta: Stop auto · Show log…;
//   · kropka w pasie (agent albo grupa, zależnie od „Dots show”): Hide · — · Pin · — · Keep open (✓) · Customize…;
//   · wiersz przypiętych w pasie: Unpin · — · Keep open (✓) · Customize… (bez Hide; FOLLOW, niżej);
//   · pas poza kropkami i puste miejsce treści: Talk to Glauka · — · Keep open (✓) · Customize…;
//   · znak workflowu (koniec albo wiersz śledzonych z biegnącym workflowem): Dismiss · — · reszta menu tego miejsca;
//   · chip projektu w „More”: Pin / Unpin (FOLLOW, niżej).
// Słowa menu z `WidgetFollowCopy` (MOCore).
// Gest łapie panel (`NotchPanel.onGesture`, `rightMouseDown`), linie i chipy znajduje kontroler z ramek widoku.
// Dziennik: `widget.menu line|super|band` (bez identyfikatorów).
import AppKit
import MOCore

extension WidgetController {
  /// Prawy klik w treść: linia agenta albo superagenta; false = nie linia (dalej kropki, chipy, pas).
  func contentMenu(_ e: NSEvent, at p: CGPoint) -> Bool {
    guard let id = lineAt(p) else { return false }
    if id == "superagent" {
      superMenu(e)
      return true
    }
    guard let line = viewState.body?.lines?.line(id), line.kind == .agent || line.kind == .end, !line.gone,
          let agentId = line.agentId else { return false }
    agentMenu(agentId, line: line, event: e)
    return true
  }

  /// Linia agenta: Hide / Show · — · What Glauka knows · — · Pin / Unpin · Auto · Stop turn · Close.
  func agentMenu(_ id: String, line: WidgetLine, event: NSEvent) {
    popUp(agentMenuItems(id, line: line), event)
  }

  /// Pozycje menu linii agenta. „Hide” niczego nie wysyła: wiersz schodzi do „Others”, pytanie czeka dalej.
  func agentMenuItems(_ id: String, line: WidgetLine) -> NSMenu {
    log("widget.menu line")
    let menu = NSMenu()
    menu.autoenablesItems = false
    if hiddenRows.contains(id) {
      add(menu, WidgetHideCopy.show) { [weak self] in self?.showAgent(id) }
    } else {
      add(menu, WidgetHideCopy.hide) { [weak self] in self?.hideAgent(id) }
    }
    menu.addItem(.separator())
    if glaukaOn {
      add(menu, "What Glauka knows") { [weak self] in self?.openAgentCard(id, line: line) }
      menu.addItem(.separator())
    }
    if case let .via(group) = line.pin {
      let info = NSMenuItem(title: WidgetFollowCopy.via(group), action: nil, keyEquivalent: "")
      info.isEnabled = false
      menu.addItem(info)
    }
    let followed = line.pin == .on
    // Ukryty nie stoi po stronie przypiętych: najpierw „Show”, dopiero potem przypięcie.
    if !hiddenRows.contains(id) {
      add(menu, followed ? WidgetFollowCopy.unfollow : WidgetFollowCopy.follow) { [weak self] in self?.togglePin(id) }
    }
    if let auto = WidgetR3Bridge.shared.autoFor?(id), auto.available {
      let item = add(menu, "Auto") { WidgetR3Bridge.shared.toggleAuto?(id) }
      item.state = auto.on ? .on : .off
    }
    let row = line.row
    let stop = add(menu, "Stop turn") { [weak self] in self?.stopTurn(id) }
    stop.isEnabled = row?.canStop == true
    let close = add(menu, "Close") { [weak self] in self?.dismissRow(id) }
    close.isEnabled = row?.canDismiss == true && !followed
    return menu
  }

  /// Karta agenta na lewej powierzchni Glauki (z menu: linia klawiszy kończy się samym `esc`). `↵` to ta sama droga co
  /// klik w wiersz: terminal albo, gdy agent czeka, jego pytanie w skorupie.
  func openAgentCard(_ id: String, line: WidgetLine) {
    log("widget.menu card")
    let store = AgentCardStore.shared
    store.terminal = { [weak self] agent in self?.enterTerminalPublic(agent) }
    store.answer = { [weak self] agent in self?.answerAgent(agent) }
    store.stateOf = { [weak self] agent in
      guard let l = self?.viewState.body?.lines?.drawnLines.first(where: { $0.agentId == agent }) else { return nil }
      return Self.rowState(l)
    }
    store.show(.init(agentId: id, name: line.name, state: Self.rowState(line), project: "", fromConversation: false))
  }

  /// Agent czeka: jego pytanie w skorupie (jak klik w wiersz); bez narysowanego wiersza — terminal.
  func answerAgent(_ id: String) {
    if let l = viewState.body?.lines?.drawnLines.first(where: { $0.agentId == id }), case .open = l.action {
      lineTapped(l)
    } else {
      enterTerminalPublic(id)
    }
  }

  /// Stan wiersza do tytułu karty: z listy, a bez niej z barwy kropki.
  static func rowState(_ l: WidgetLine) -> WidgetRowState {
    if let s = l.row?.state { return s }
    switch l.hue {
    case .amber: return .waiting
    case .green: return .done
    case .red: return .failed
    case .cu: return .working
    case .dim: return .idle
    }
  }

  /// Linia superagenta: Stop auto · Show log… („Stop auto” zawsze osiągalne, także w odliczaniu).
  func superMenu(_ e: NSEvent) {
    log("widget.menu super")
    let menu = NSMenu()
    add(menu, "Stop auto") { WidgetR3Bridge.shared.superActions.stop() }
    add(menu, "Show log…") { WidgetR3Bridge.shared.superActions.showLog() }
    popUp(menu, e)
  }

  /// Pas poza kropkami i puste miejsce treści: Talk to Glauka · — · Keep open · Customize… · — · Report a problem….
  @discardableResult
  func bandMenu(_ e: NSEvent, dismiss: WidgetWorkflowSign? = nil) -> Bool {
    popUp(bandMenuItems(dismiss: dismiss), e)
    return true
  }

  /// Menu pasa; nad znakiem workflowu pierwsza pozycja to „Dismiss” (to samo co dwuklik), reszta bez zmian.
  func bandMenuItems(dismiss: WidgetWorkflowSign? = nil) -> NSMenu {
    log("widget.menu band")
    let menu = NSMenu()
    if let dismiss { addDismiss(menu, dismiss) }
    // Pozycje z `WidgetBandMenu` (MOCore): lista Twoich Maków tylko przy włączonym Multiplayerze i gdy ostatni odczyt
    // nie był pusty; odczyt liczby odświeża się na następne otwarcie menu.
    let right = RightSurfaceController.shared.store.driver
    let items = WidgetBandMenu.items(glauka: glaukaOn, multiplayer: OwnDraftStore.multiplayerOn(), ownMacs: right.surface.ownCount)
    right.probe()
    for item in items {
      switch item {
      case .talkToGlauka: add(menu, "Talk to Glauka") { [weak self] in self?.talkToGlauka() }
      case .yourMacs:
        add(menu, WidgetBandMenu.yourMacsTitle) { RightSurfaceController.shared.showList(peerId: nil, focus: true) }
      case .separator: menu.addItem(.separator())
      case .keepOpen:
        let k = add(menu, "Keep open") { [weak self] in self?.toggleKeepOpen() }
        k.state = keepOpen ? .on : .off
      case .customize: add(menu, WidgetFollowCopy.customize) { [weak self] in self?.openCustomize() }
      }
    }
    // Zgłoszenie: kreska i ostatnia pozycja menu pasa (formularz w osobnym oknie; nic nie wychodzi bez `send`).
    menu.addItem(.separator())
    add(menu, ReportCopy.menuItem) { ReportWindow.show(entry: .widgetMenu) }
    return menu
  }

  /// „Dismiss” i kreska na początku menu znaku workflowu.
  func addDismiss(_ menu: NSMenu, _ sign: WidgetWorkflowSign) {
    add(menu, WidgetWorkflowCopy.dismiss) { [weak self] in self?.dismissWorkflow(sign) }
    menu.addItem(.separator())
  }

  /// „Keep open” (✓) i „Customize…” na końcu menu pasa i kropek.
  func appendKeepOpen(_ menu: NSMenu) {
    let k = add(menu, "Keep open") { [weak self] in self?.toggleKeepOpen() }
    k.state = keepOpen ? .on : .off
    add(menu, WidgetFollowCopy.customize) { [weak self] in self?.openCustomize() }
  }

  @discardableResult
  func add(_ menu: NSMenu, _ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
    let t = WidgetMenuTarget(action)
    let item = NSMenuItem(title: title, action: #selector(WidgetMenuTarget.fire), keyEquivalent: "")
    item.target = t
    item.representedObject = t                    // menu trzyma cel, póki żyje
    menu.addItem(item)
    return item
  }

  func popUp(_ menu: NSMenu, _ e: NSEvent) {
    if let presentMenu { presentMenu(menu, e); return }
    guard let v = NSApp.windows.first(where: { $0 is NotchPanel })?.contentView else { return }
    NSMenu.popUpContextMenu(menu, with: e, for: v)
  }

  /// R3 (demon bez `follow`): kropka taba albo linia skupienia → Pin / Unpin · — · Keep open · Customize….
  func showFocusMenu(tabId: String, event: NSEvent) {
    guard let title = WidgetFocusLines.menuTitle(tabId: tabId, focus: viewState.focus) else { return }
    let on = title == WidgetFollowCopy.follow
    let menu = NSMenu()
    add(menu, title) { [weak self] in self?.setFocus(tabId, on: on) }
    menu.addItem(.separator())
    appendKeepOpen(menu)
    popUp(menu, event)
  }
}

/// Cel pozycji menu prawego kliku — `NSMenuItem` potrzebuje obiektu z selektorem.
final class WidgetMenuTarget: NSObject {
  private let action: () -> Void
  init(_ action: @escaping () -> Void) { self.action = action }
  @objc func fire() { action() }
}
