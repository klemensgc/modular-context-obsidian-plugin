// Etap 2: część „What my agent may read for others” strony Settings › Multiplayer (miejsce `agentRead` strony
// etapu 5). Osobny plik, bo strona klasyczna ma test źródła, który liczy jej kontrolki. Twarda linia ta sama: żaden
// przełącznik ani przycisk tej części nie bierze fokusu klawiatury (`.focusable(false)`), więc ani Enter, ani spacja
// nie zaznacza projektu i nie zmienia ustawień osoby. Na końcu części jeden wiersz „/ask in Claude” (etap 4): „Install /ask”
// albo „Remove /ask”, ten sam egzemplarz co People pod wcięciem i polecenie (`AskCommandInstall`).
import Combine
import MOCore
import SwiftUI

/// Etap 2: agent, który odpowiada innym — lista projektów, które może czytać, i ustawienia jednej osoby. Każda zmiana
/// to kliknięcie (nigdy klawisz). Zaznaczenie projektu podnosi zaufanie: usługa przyjmuje je tylko z procesu aplikacji
/// i dopiero po zapisie. „Always allow” włącza się wyłącznie na karcie prośby; tu tylko je wyłączasz.
struct MultiplayerAgentAnswerActions {
  var tickProject: (String, Bool) -> Void = { _, _ in }
  var alwaysAllow: (String, Bool) -> Void = { _, _ in }
  var holdAnswers: (String, Bool) -> Void = { _, _ in }
  /// Etap 4: „Install /ask” (skill i hook dla Claude Code, pytania agentów włączone) i „Remove /ask”.
  var askInstall: () -> Void = {}
  var askUninstall: () -> Void = {}
}

/// Stan części „Your agent” (z usługi; w testach bez połączenia).
final class MultiplayerAgentAnswerBox: ObservableObject {
  static let shared = MultiplayerAgentAnswerBox()
  @Published var projects: [MPAgentProject] = []
  @Published var people: [MultiplayerPeer] = []
  @Published var sentence: String?
  private let client: MultiplayerClient? = TestRun.isActive ? nil
    : MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port }))

  func refresh() {
    client?.agentProjects { r in DispatchQueue.main.async { if case let .success(p) = r { self.projects = p.projects } } }
    client?.peers { r in
      DispatchQueue.main.async {
        if case let .success(ps) = r { self.people = ps.filter { $0.role != "own" && $0.state == "active" } }
      }
    }
  }

  private func done(_ r: MultiplayerCallResult) {
    DispatchQueue.main.async {
      if case let .refused(status, code) = r {
        self.sentence = code == "not-saved" || status == 503 ? "Not saved · try again" : "The service said no (\(code ?? String(status)))"
      } else if case .failed = r { self.sentence = "The service didn’t answer · try again" } else { self.sentence = nil }
      self.refresh()
    }
  }

  var actions: MultiplayerAgentAnswerActions {
    MultiplayerAgentAnswerActions(
      tickProject: { [weak self] path, on in self?.client?.setAgentProject(path: path, on: on) { self?.done($0) } },
      alwaysAllow: { [weak self] id, on in self?.client?.setAlwaysAllow(peerId: id, on: on) { self?.done($0) } },
      holdAnswers: { [weak self] id, on in self?.client?.setHoldAnswers(peerId: id, on: on) { self?.done($0) } },
      askInstall: { AskCommandInstall.shared.install() },
      askUninstall: { AskCommandInstall.shared.uninstall() })
  }
}

/// Część „What my agent may read for others” strony Multiplayer (miejsce `MPClassicPart.agentRead`): jedno zdanie, menu
/// „…” z dwoma obniżeniami dla wszystkich naraz i projekty z podpisanymi przełącznikami. Ustawienia jednej osoby
/// (Always allow, Hold answers for review, „answered N today”) stoją w rozwinięciu osoby w People i w menu osoby pod
/// wcięciem (etap 3). Bez ramek; pigułki rysowane jednym obrazem (`fullOutline`), bez kresek przy bokach.
struct MultiplayerAgentAnswerSection: View {
  @ObservedObject var box = MultiplayerAgentAnswerBox.shared
  @ObservedObject var ask = AskCommandInstall.shared
  typealias UI = SettingsClassicUI

  private var rule: some View { Rectangle().fill(UI.rowLine).frame(height: 1) }

  /// Pozycje menu „…” (puste = menu nie stoi).
  static let answeredWord = "Answered today"
  static func answeredToday(_ people: [MultiplayerPeer]) -> String {
    "\(answeredWord) · \(people.reduce(0) { $0 + max(0, $1.agentAnswers24h ?? 0) })"
  }

  static func moreItems(_ people: [MultiplayerPeer], _ a: MultiplayerAgentAnswerActions) -> [(String, () -> Void)] {
    var items: [(String, () -> Void)] = []
    if people.contains(where: { $0.alwaysAllow == true }) {
      items.append((MPAgentPerson.allOff, { for p in people where p.alwaysAllow == true { a.alwaysAllow(p.peerId, false) } }))
    }
    if people.contains(where: { $0.holdAnswers != true }) {
      items.append((MPAgentPerson.allHold, { for p in people where p.holdAnswers != true { a.holdAnswers(p.peerId, true) } }))
    }
    return items
  }

  var body: some View {
    let a = box.actions
    let more = Self.moreItems(box.people, a)
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(verbatim: MPAgentPerson.sectionLine)
          .font(UI.help()).foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 6)
        if !more.isEmpty {
          // Pierwsza linia menu (nieklikalna): ile odpowiedzi agent wysłał bez kliknięcia przez ostatnie 24 h.
          Button(action: { MPMoreMenu.show(lines: [(Self.answeredToday(box.people), nil)] + more.map { ($0.0, Optional($0.1)) }) }) {
            Text(verbatim: "…").font(UI.body(.semibold)).foregroundStyle(UI.muted).frame(width: 22, height: 16)
          }
          .buttonStyle(.plain).focusable(false).help("Everyone at once").accessibilityLabel("More")
        }
      }
      .padding(.bottom, 2)
      if box.projects.isEmpty {
        Text(verbatim: "No projects yet · add one with + at the notch").font(UI.help()).foregroundStyle(UI.muted)
          .padding(.top, 4)
      }
      ForEach(Array(box.projects.enumerated()), id: \.element.id) { i, p in
        if i > 0 { rule }
        HStack(spacing: WindowTokens.Classic.rowGap) {
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: p.label).font(UI.body(.semibold)).foregroundStyle(UI.text)
            Text(verbatim: p.known ? p.shown : "\(p.shown) · gone from the board").font(UI.help()).foregroundStyle(UI.muted).lineLimit(1)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          Text(verbatim: p.on ? "Can read" : "Can’t read").font(UI.help()).foregroundStyle(UI.muted).fixedSize()
          Toggle(isOn: Binding(get: { p.on }, set: { a.tickProject(p.path, $0) })) { Text(verbatim: p.label) }
            .toggleStyle(SettingsSwitchStyle()).labelsHidden().focusable(false).accessibilityLabel("Let my agent read \(p.label)")
        }
        .padding(.vertical, WindowTokens.Classic.rowPad)
      }
      if let t = box.sentence { Text(verbatim: t).font(UI.help()).foregroundStyle(UI.muted).padding(.top, 4) }
      askRow(a)
    }
    .onAppear {
      box.refresh()
      ask.refresh()
    }
  }

  /// Etap 4: jeden wiersz „/ask in Claude” — jedno zdanie i jeden przycisk; stan nieznany (brak CLI usługi) = nic.
  @ViewBuilder private func askRow(_ a: MultiplayerAgentAnswerActions) -> some View {
    if let r = Self.askLine(ask.phase) {
      rule.padding(.top, 10)
      HStack(spacing: WindowTokens.Classic.rowGap) {
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: "/ask in Claude").font(UI.body(.semibold)).foregroundStyle(UI.text)
          Text(verbatim: r.line).font(UI.help()).foregroundStyle(UI.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let b = r.button {
          Button(action: { b == "Remove /ask" ? a.askUninstall() : a.askInstall() }) { Text(verbatim: b) }
            .moButton(.secondary, size: .small, arrow: false).fixedSize().focusable(false)
        }
      }
      .padding(.vertical, WindowTokens.Classic.rowPad)
    }
  }

  /// Zdanie i przycisk wiersza „/ask in Claude” dla stanu instalacji; nil = wiersza nie ma.
  static func askLine(_ p: AskCommandModel.Phase) -> (line: String, button: String?)? {
    switch p {
    case .unknown: return nil
    case .offer: return (AskCommandModel.offerLine, AskCommandModel.button)
    case .working: return ("One moment…", nil)
    case .done, .installed: return ("On · type /ask NAME question in Claude.", "Remove /ask")
    case let .failed(line): return (line, AskCommandModel.button)
    }
  }
}

/// Etap 3: ustawienia agenta dla jednej osoby w jej rozwinięciu (People w Ustawieniach): jedna linia stanu z „Turn off”
/// przy Always allow i podpisany przełącznik „Hold answers for review”.
struct MultiplayerAgentPersonRows: View {
  let person: MPAgentPerson
  var actions = MultiplayerAgentAnswerBox.shared.actions
  typealias UI = SettingsClassicUI

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(verbatim: person.line).font(UI.help()).foregroundStyle(UI.muted).lineLimit(1)
        Spacer(minLength: 6)
        if person.alwaysAllow {
          Button(action: { actions.alwaysAllow(person.peerId, false) }) { Text(verbatim: "Turn off") }
            .moButton(.secondary, size: .small, arrow: false).fixedSize().fullOutline().focusable(false)
            .help("Questions wait on a card again")
        }
      }
      HStack(spacing: 8) {
        Text(verbatim: MPAgentPerson.holdLabel).font(UI.help()).foregroundStyle(UI.muted).lineLimit(1)
        Spacer(minLength: 6)
        Toggle(isOn: Binding(get: { person.hold }, set: { actions.holdAnswers(person.peerId, $0) })) {
          Text(verbatim: MPAgentPerson.holdLabel)
        }
        .toggleStyle(SettingsSwitchStyle()).labelsHidden().focusable(false)
        .help(MPAgentPerson.holdHelp).accessibilityLabel(MPAgentPerson.holdLabel)
      }
    }
  }
}
