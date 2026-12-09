// Onboarding 2, pakiet A (projekt.md §4.2, §4.4–§4.7, makiety 2.x, 4.x, 5.x, 6.x): ekrany kroków poza Connect i Learn
// jako czyste funkcje faktów → `HubScreen`. Żaden ekran nie prosi o zgodę systemową sam: przyciski Talk/Look tylko
// otwierają arkusz (`GlaukaConsentSheet`), a prośba pada po „Allow” na arkuszu.
import Foundation

// MARK: - Meet Glauka (2.1–2.5)

public struct GlaukaStepInput: Equatable, Sendable {
  public var used: Bool
  public var needsClaude: Bool
  public var consent: [GlaukaConsentItem: GlaukaConsentStatus]
  public init(used: Bool = false, needsClaude: Bool = false, consent: [GlaukaConsentItem: GlaukaConsentStatus] = [:]) {
    self.used = used; self.needsClaude = needsClaude; self.consent = consent
  }
}

public enum GlaukaStep {
  public static func make(_ i: GlaukaStepInput) -> HubScreen {
    if i.needsClaude && !i.used {
      var s = HubScreen(title: HubCopy.glaukaTitle, lead: HubCopy.glaukaLead, blocks: [.message(HubCopy.glaukaNeedsClaude)],
                        primary: HubButton(HubCopy.installClaude, .installClaude), secondary: [HubButton(HubCopy.skip, .skip)])
      s.owl = true
      return s
    }
    if i.used {
      // Szlif 7 (makieta 2.2): wiersze z nazwami Type / Talk / Look ⌥V i zdaniem pod spodem.
      var items = [HubItem(HubCopy.glaukaType, text: HubCopy.glaukaMetUsed, trailing: HubCopy.used, mark: .done, trailingOK: true)]
      items.append(GlaukaConsent.ready(.talk, i.consent)
        ? HubItem(HubCopy.glaukaTalk, text: HubCopy.glaukaMetMic, trailing: HubCopy.allowed, mark: .done, trailingOK: true)
        : HubItem(HubCopy.glaukaTalk, text: HubCopy.glaukaTalkText, trailing: HubCopy.glaukaAsks, mark: .todo))
      switch i.consent[.screen] {
      case .allowed?:
        items.append(HubItem(HubCopy.glaukaLook, text: "Screen recording is allowed.", trailing: HubCopy.allowed, mark: .done,
                             trailingOK: true))
      case .needsRelaunch?:
        items.append(HubItem(HubCopy.glaukaLook, text: HubCopy.glaukaMetScreen, mark: .attention,
                             button: HubButton(HubCopy.restart, .restartApp)))
      default:
        items.append(HubItem(HubCopy.glaukaLook, text: HubCopy.glaukaLookText, trailing: HubCopy.glaukaAsks, mark: .todo))
      }
      var s = HubScreen(title: HubCopy.glaukaMetTitle, lead: HubCopy.glaukaMetLead,
                        blocks: [.items(header: nil, items), .note(HubCopy.glaukaLimits)],
                        primary: HubButton(HubCopy.continue, .next),
                        links: [HubButton(HubCopy.changeShortcuts, .changeShortcuts), HubButton(HubCopy.glaukaSettings, .glaukaSettings)])
      s.owl = true
      return s
    }
    func trail(_ use: GlaukaConsentUse) -> String {
      GlaukaConsent.ready(use, i.consent) ? HubCopy.allowed : HubCopy.glaukaAsks
    }
    let items = [
      HubItem(HubCopy.glaukaType, text: HubCopy.glaukaTypeText, trailing: HubCopy.glaukaTypeTrail, trailingOK: true),
      HubItem(HubCopy.glaukaTalk, text: HubCopy.glaukaTalkText, trailing: trail(.talk)),
      HubItem(HubCopy.glaukaLook, text: HubCopy.glaukaLookText,
              trailing: i.consent[.screen] == .needsRelaunch ? "After restart" : trail(.look)),
    ]
    var s = HubScreen(title: HubCopy.glaukaTitle, lead: HubCopy.glaukaLead,
                      blocks: [.items(header: nil, items), .example(label: HubCopy.glaukaTry, text: HubCopy.glaukaTryExample),
                               .note(HubCopy.glaukaShortcuts)],
                      primary: HubButton(HubCopy.showMeGlauka, .showGlauka), secondary: [HubButton(HubCopy.skip, .skip)],
                      links: [HubButton(HubCopy.changeShortcuts, .changeShortcuts)])
    s.owl = true
    return s
  }
}

/// Arkusz zgód rozdzielony per użycie (projekt §4.2): Talk = mikrofon i mowa, Look = nagrywanie ekranu. Wygląd i teksty
/// ze wspólnego wzoru prośby o uprawnienie (`PermissionSheetModel`): wiersz ze zdaniem celu i przyciskiem, na dole
/// „Not now” i „Done”; oba zamykają arkusz i puszczają dalej to samo użycie.
public struct GlaukaConsentSheet: Equatable, Sendable {
  public var use: GlaukaConsentUse
  public var title: String
  public var lead: String
  public var rows: [GlaukaConsentRow]
  public var note: String?
  public var primary: String
  public var secondary: String

  public static func make(_ use: GlaukaConsentUse, _ s: [GlaukaConsentItem: GlaukaConsentStatus]) -> GlaukaConsentSheet {
    let rows = GlaukaConsent.items(for: use).map { GlaukaConsentRow(item: $0, status: s[$0] ?? .notAsked) }
    switch use {
    case .talk:
      let denied = rows.contains { $0.status == .denied && $0.item == .microphone }
      return GlaukaConsentSheet(use: use, title: HubCopy.talkSheetTitle, lead: HubCopy.talkSheetLead, rows: rows,
                                note: denied ? HubCopy.talkTypeStillWorks : nil,
                                primary: PermissionCopy.done, secondary: PermissionCopy.notNow)
    case .look:
      return GlaukaConsentSheet(use: use, title: HubCopy.lookSheetTitle, lead: HubCopy.lookSheetLead, rows: rows,
                                note: nil, primary: PermissionCopy.done, secondary: PermissionCopy.notNow)
    }
  }

  /// Zdanie celu wiersza w tym arkuszu.
  public static func why(_ item: GlaukaConsentItem, use: GlaukaConsentUse) -> String {
    switch item {
    case .microphone: return HubCopy.talkMicWhy
    case .speech: return HubCopy.talkSpeechWhy
    case .screen: return HubCopy.lookScreenWhy
    }
  }

  /// Stan zgody Glauki w języku wspólnego wiersza.
  public static func rowState(_ s: GlaukaConsentStatus) -> PermissionAskState {
    switch s {
    case .allowed: return .allowed
    case .notAsked: return .ask
    case .denied: return .denied
    case .needsRelaunch: return .needsReopen
    }
  }

  /// Uprawnienie macOS za zgodą Glauki (strona Prywatności dla „Open Settings”).
  public static func kind(_ item: GlaukaConsentItem) -> PermissionAskKind {
    switch item {
    case .microphone: return .microphone
    case .speech: return .speechRecognition
    case .screen: return .screenRecording
    }
  }

  /// Model wspólnego arkusza, który rysuje aplikacja.
  public var model: PermissionSheetModel {
    PermissionSheetModel(title: title, lead: lead, rows: rows.map {
      PermissionRowModel(id: $0.item.rawValue, title: $0.item.title, why: GlaukaConsentSheet.why($0.item, use: use),
                         state: GlaukaConsentSheet.rowState($0.status))
    }, note: note)
  }
}

extension GlaukaConsent {
  /// Zgody jednego użycia: Talk nie pyta o ekran, Look nie pyta o mikrofon (projekt §4.2).
  public static func items(for use: GlaukaConsentUse) -> [GlaukaConsentItem] {
    use == .talk ? [.microphone, .speech] : [.screen]
  }

  /// Arkusz przy pierwszym użyciu TEGO sposobu: osobne „pokazano” dla Talk i Look; nic nie brakuje = bez arkusza.
  public static func needsSheet(_ use: GlaukaConsentUse, _ s: [GlaukaConsentItem: GlaukaConsentStatus],
                                shownBefore: Bool) -> Bool {
    !shownBefore && items(for: use).contains { (s[$0] ?? .notAsked) != .allowed && s[$0] != .needsRelaunch }
  }
}

// MARK: - Pick your advisors (4.1–4.2)

public struct AdvisorsStepInput: Equatable, Sendable {
  public var advisors: [Advisor]
  public var needsClaude: Bool
  public var contextPath: String?
  public var contextChars: Int
  public var contextSkipped: Int
  /// Ostatnie „Add folder…”: u ilu doradców ścieżka się zapisała i u ilu miała (0 z 0 = nieznane).
  public var contextAdded: Int
  public var contextOf: Int
  public var unavailable: Bool
  public init(advisors: [Advisor] = [], needsClaude: Bool = false, contextPath: String? = nil, contextChars: Int = 0,
              contextSkipped: Int = 0, contextAdded: Int = 0, contextOf: Int = 0, unavailable: Bool = false) {
    self.advisors = advisors; self.needsClaude = needsClaude; self.contextPath = contextPath
    self.contextChars = contextChars; self.contextSkipped = contextSkipped; self.unavailable = unavailable
    self.contextAdded = contextAdded; self.contextOf = contextOf
  }
}

public enum AdvisorsStep {
  public static func make(_ i: AdvisorsStepInput) -> HubScreen {
    let t = HubCopy.advisorsTitle
    if i.needsClaude {
      return HubScreen(title: t, lead: HubCopy.advisorsLead, blocks: [.message(HubCopy.advisorsNeedClaude)],
                       primary: HubButton(HubCopy.installClaude, .installClaude), secondary: [HubButton(HubCopy.skip, .skip)],
                       links: [HubButton(HubCopy.openAgentGallery, .openGallery)])
    }
    if i.unavailable {
      return HubScreen(title: t, lead: HubCopy.advisorsLead, blocks: [.message(HubCopy.mismatch)],
                       primary: HubButton(HubCopy.checkForUpdates, .checkUpdates), secondary: [HubButton(HubCopy.skip, .skip)])
    }
    let list = i.advisors.filter { !$0.isHost }
    let items = list.map { a in
      HubItem(a.name, text: a.perspective, toggle: a.enabled, toggleAction: .toggleAdvisor(a.id, !a.enabled), advisor: a)
    }
    let on = list.filter(\.enabled).count
    var read: HubItem
    if let p = i.contextPath {
      read = HubItem(HubCopy.somethingToRead, text: HubCopy.readLimit(p, min(i.contextChars, 24_000), added: i.contextAdded, of: i.contextOf),
                     button: HubButton(HubCopy.addFolder, .addFolder))
    } else {
      read = HubItem(HubCopy.somethingToRead, text: "Optional. A folder or a file the advisors you turned on may read.",
                     button: HubButton(HubCopy.addFolder, .addFolder, enabled: on > 0))
    }
    read.dimmed = on == 0
    var blocks: [HubBlock] = [.items(header: nil, items), .note(HubCopy.advisorsPick), .items(header: nil, [read])]
    if i.contextSkipped > 0 { blocks.append(.message(HubCopy.tooLarge(i.contextSkipped))) }
    // Szlif 6: przy „Turn the drum” nieruchoma miniatura bębna i zdanie o dymku; „Skip” znika przy włączonym doradcy.
    blocks.append(.drum(list.filter(\.enabled), HubItem(HubCopy.drumTitle, text: HubCopy.drumText + " " + HubCopy.drumAnswer,
                                                         button: HubButton(HubCopy.showMe, .showDrum, enabled: on > 0))))
    return HubScreen(title: t, lead: HubCopy.advisorsLead, blocks: blocks,
                     primary: HubButton(HubCopy.continue, .next, enabled: on > 0),
                     secondary: on > 0 ? [] : [HubButton(HubCopy.skip, .skip)],
                     links: [HubButton(HubCopy.openAgentGallery, .openGallery)])
  }
}

// MARK: - opcjonalne (5.1–5.3)

public enum OptionalSteps {
  public static func phone(on: Bool) -> HubScreen {
    var s = HubScreen(title: HubCopy.stepPhone, badge: on ? HubCopy.experimentalOn : HubCopy.experimentalOff, lead: HubCopy.phoneLead,
              blocks: [.items(header: HubCopy.whatItTakes, [
                HubItem(HubCopy.phoneTailscale, text: HubCopy.phoneTailscaleText),
                HubItem(HubCopy.phonePassword, text: HubCopy.phonePasswordText),
                HubItem(HubCopy.phoneLine, text: HubCopy.phoneLineText),
              ]), .message(HubCopy.phoneWarning)],
              // Szlif 9: funkcja eksperymentalna bez kremowego przycisku — obrys bez strzałki.
              secondary: [HubButton(HubCopy.openRemote, .openRemote), HubButton(HubCopy.notForMe, .notForMe(.phone))])
    s.badgeAmber = true
    return s
  }

  /// `roughEdges` = znane usterki sejfu jeszcze nie poprawione (zdanie znika, gdy dojdą poprawki).
  public static func secrets(on: Bool, roughEdges: Bool = true) -> HubScreen {
    var blocks: [HubBlock] = [.items(header: nil, [
      HubItem(HubCopy.secretsHowLong, text: HubCopy.secretsHowLongText),
      HubItem(HubCopy.secretsKeychain, text: HubCopy.secretsKeychainText),
      HubItem(HubCopy.secretsWhole, text: HubCopy.secretsWholeText),
    ])]
    if roughEdges { blocks.append(.message(HubCopy.secretsRough)) }
    var s = HubScreen(title: HubCopy.stepSecrets, badge: on ? HubCopy.experimentalOn : HubCopy.experimentalOff,
                      lead: HubCopy.secretsLead, blocks: blocks,
                      secondary: [HubButton(HubCopy.openSecrets, .openSecrets), HubButton(HubCopy.notForMe, .notForMe(.secrets))])
    s.badgeAmber = true
    return s
  }

  /// `checking`: vault wybrany w Set Up jeszcze się czyta (zamiast „choose…” do pierwszej odpowiedzi).
  public static func obsidian(found: Bool, vault: String?, checking: Bool = false, on: Bool) -> HubScreen {
    HubScreen(title: HubCopy.obsidianTitle, badge: on ? HubCopy.on : HubCopy.off, lead: HubCopy.obsidianLead,
              blocks: [.items(header: nil, [
                HubItem(HubCopy.obsidian, text: found ? HubCopy.obsidianFound : HubCopy.obsidianMissing, mark: found ? .done : .todo),
                HubItem(HubCopy.obsidianVault, text: vault ?? (checking ? HubCopy.obsidianVaultChecking : HubCopy.obsidianVaultText),
                        trailing: vault, mark: vault != nil ? .done : checking ? .progress : .todo,
                        button: HubButton(HubCopy.choose, .chooseObsidianVault)),
                HubItem(HubCopy.obsidianClick, text: HubCopy.obsidianClickText, mark: on ? .done : .todo),
              ]), .note(HubCopy.obsidianChanges),
              .items(header: nil, [HubItem(HubCopy.noVaultYet, button: HubButton(HubCopy.startFromMaterial, .startVaultFromMaterial))])],
              primary: HubButton(HubCopy.addToVault, .addToObsidian, enabled: vault != nil && !on),
              secondary: [HubButton(HubCopy.notForMe, .notForMe(.obsidian))])
  }
}

// MARK: - This Mac (6.1–6.2)

public struct ThisMacInput: Equatable, Sendable {
  public enum WidgetPlace: Equatable, Sendable { case notch, top, waiting }
  public var facts: HubFacts
  public var lastEventAgo: String?
  public var codexConnected: Bool
  public var widget: WidgetPlace
  public var hookEntries: Int
  /// Ostatnie zdarzenie sesji Codexa („2 min ago”); nil = bez czasu.
  public var codexLastEventAgo: String?
  /// Wpisy modularOS w `~/.codex/hooks.json`; nil = nieznane (wiersz zmian bez liczby nie powstaje).
  public var codexHookEntries: Int?
  public init(facts: HubFacts, lastEventAgo: String? = nil, codexConnected: Bool = false, widget: WidgetPlace = .notch,
              hookEntries: Int = 13, codexLastEventAgo: String? = nil, codexHookEntries: Int? = nil) {
    self.facts = facts; self.lastEventAgo = lastEventAgo; self.codexConnected = codexConnected
    self.widget = widget; self.hookEntries = hookEntries
    self.codexLastEventAgo = codexLastEventAgo; self.codexHookEntries = codexHookEntries
  }
}

public enum ThisMac {
  public static func make(_ i: ThisMacInput) -> HubScreen {
    let f = i.facts
    let n = HubSteps.thisMacProblems(f)
    var core: [HubItem] = []
    core.append(f.daemonRunning
      ? HubItem(HubCopy.agentsService, text: HubCopy.serviceRunning, mark: .done)
      : HubItem(HubCopy.agentsService, text: HubCopy.serviceDown, mark: .attention,
                button: HubButton(HubCopy.restart, .restartService, role: .primary)))
    switch f.hooks {
    case _ where f.claude == false:
      // Bez Claude Code na Macu nie ma czego podłączać: wiersz mówi, czego brakuje, i proponuje instalację.
      core.append(HubItem(HubCopy.claudeCode, text: HubCopy.claudeNotOnMac, mark: .off,
                          button: HubButton(HubCopy.install, .installClaude)))
    case .current?: core.append(HubItem(HubCopy.claudeCode, text: HubCopy.connectedAgo(i.lastEventAgo), mark: .done))
    case .outdated?, .failed?:
      core.append(HubItem(HubCopy.claudeCode, text: HubCopy.hooksOutdatedRow, mark: .attention,
                          button: HubButton(HubCopy.update, .goTo(.connect), role: .primary)))
    case .skipped?, .missing?, nil:
      core.append(HubItem(HubCopy.claudeCode, text: HubCopy.notConnected, mark: .off, button: HubButton("Connect", .goTo(.connect))))
    }
    let hooksNeedFix = f.hooks == .outdated || f.hooks == .failed
    // Bez Claude Code hooki należą do Codexa: ich naprawa ma wiersz także wtedy, gdy wybór Codexa jeszcze nie dotarł,
    // bo werdykt „This Mac” liczy je jako problem.
    if i.codexConnected || (f.claude == false && hooksNeedFix) {
      core.append(hooksNeedFix
        ? HubItem(HubCopy.codex, text: HubCopy.hooksOutdatedRow, mark: .attention,
                  button: HubButton(HubCopy.update, .goTo(.connect), role: .primary))
        : HubItem(HubCopy.codex, text: HubCopy.connectedAgo(i.codexLastEventAgo), mark: .done))
    }
    if f.serviceMismatch, f.daemonRunning {
      core.append(HubItem("Agents service version", text: HubCopy.mismatch, mark: .attention,
                          button: HubButton(HubCopy.checkForUpdates, .checkUpdates, role: .primary)))
    }
    let w: String
    switch f.daemonRunning ? i.widget : .waiting {
    case .notch: w = HubCopy.widgetNotch
    case .top: w = HubCopy.widgetTop
    case .waiting: w = HubCopy.widgetWaiting
    }
    core.append(HubItem(HubCopy.widget, text: w, mark: f.daemonRunning ? .done : .off))
    core.append(f.updatesOK
      ? HubItem(HubCopy.updates, text: HubCopy.upToDate, mark: .done)
      : HubItem(HubCopy.updates, text: "The last update did not finish.", mark: .attention,
                button: HubButton(HubCopy.checkForUpdates, .checkUpdates, role: .primary)))
    var changed: [HubItem] = []
    if f.hooks == .current || f.hooks == .outdated {
      if f.claude != false {
        changed.append(HubItem("~/.claude/settings.json", text: HubCopy.entriesAdded(i.hookEntries),
                               button: HubButton(HubCopy.undo, .undoHooks)))
      }
      if i.codexConnected, let n = i.codexHookEntries, n > 0 {
        changed.append(HubItem("~/.codex/hooks.json", text: HubCopy.entriesAdded(n), button: HubButton(HubCopy.undo, .undoHooks)))
      }
    }
    changed.append(HubItem(HubCopy.inApplications, text: HubCopy.uninstallText, button: HubButton(HubCopy.uninstall, .uninstall)))
    // Szlif 5: przy problemie naprawa w wierszu jest główną akcją, „Check again” obrysem, a sekcja zmian schowana.
    // Gdy wszystko działa — bez przycisku głównego, „Check again” jako cichy odnośnik.
    if n > 0 {
      return HubScreen(title: HubCopy.thingsNeedYou(n), lead: f.daemonRunning ? nil : HubCopy.thisMacDownLead,
                       blocks: [.items(header: nil, core), .note(HubCopy.supportNote)],
                       secondary: [HubButton(HubCopy.checkThisMacAgain, .checkThisMac), HubButton(HubCopy.copyReport, .copyReport)],
                       links: [HubButton(HubCopy.detailsForSupport, .details)], small: HubCopy.checkedMoment)
    }
    return HubScreen(title: HubCopy.everythingWorks, lead: nil,
                     blocks: [.items(header: nil, core), .items(header: HubCopy.changedOnMac, changed)],
                     secondary: [HubButton(HubCopy.copyReport, .copyReport)],
                     links: [HubButton(HubCopy.detailsForSupport, .details), HubButton(HubCopy.checkThisMacAgain, .checkThisMac)],
                     small: HubCopy.checkedMoment)
  }
}

// MARK: - Try this now (6.3), What's new (6.4)

public enum TryNow {
  /// `needsClaude` = Claude Code nie ma na Macu: punkty Glauki i doradców mówią, czego potrzebują, a punkt 2 mówi,
  /// gdzie odpowiedzieć Codexowi (`codexOnly`: podłączony jest tylko Codex).
  public static func make(glaukaReady: Bool, advisorsReady: Bool, needsClaude: Bool = false, codexOnly: Bool = false) -> HubScreen {
    let glaukaWhy = needsClaude ? HubCopy.tryNeedsClaude : HubCopy.tryNeedsGlauka
    let advisorsWhy = needsClaude ? HubCopy.tryNeedsClaude : HubCopy.tryNeedsAdvisors
    let items = [
      HubItem(HubCopy.try1, text: HubCopy.try1Text, number: 1),
      codexOnly ? HubItem(HubCopy.try2Codex, text: HubCopy.try2CodexText, number: 2)
                : HubItem(HubCopy.try2, text: HubCopy.try2Text, number: 2),
      HubItem(HubCopy.try3, text: glaukaReady ? HubCopy.try3Text : glaukaWhy, dimmed: !glaukaReady, number: 3),
      HubItem(HubCopy.try4, text: glaukaReady ? HubCopy.try4Text : glaukaWhy, dimmed: !glaukaReady, number: 4),
      HubItem(HubCopy.try5, text: advisorsReady && !needsClaude ? HubCopy.try5Text : advisorsWhy,
              dimmed: !advisorsReady || needsClaude, number: 5),
    ]
    return HubScreen(title: HubCopy.tryTitle, lead: HubCopy.tryLead, blocks: [.items(header: nil, items), .note(HubCopy.tryFooter)],
                     primary: HubButton(HubCopy.close, .close))
  }
}

public enum WhatsNewScreen {
  /// `telemetry`: wiersz informacji o raportach (pierwszy na liście), dopóki człowiek go nie zobaczy; nil = bez wiersza.
  /// Bez innych nowości ekran pokazuje sam ten wiersz, nie całą historię.
  public static func make(_ items: [WhatsNewItem], telemetry: TelemetryNoticeVariant? = nil) -> HubScreen {
    let news = items.isEmpty && telemetry == nil ? WhatsNew.all : items
    let shown = (telemetry == nil ? [] : [TelemetryNotice.item()]) + news
    let rows = shown.map { HubItem($0.title, text: $0.text, button: $0.action) }   // szlif 11: bez kropek
    // ⌥G przyszedł z poziomem 3; po aktualizacji z beta.3 to już nie nowość.
    var blocks: [HubBlock] = [.items(header: nil, rows)]
    if shown.contains(where: { $0.level == 3 }) { blocks.append(.notice(HubCopy.whatsNewSilent, .none)) }
    let lead = telemetry == .agentInstall && news.isEmpty ? TelemetryCopy.agentLead : HubCopy.whatsNewLead(shown.count)
    return HubScreen(title: HubCopy.whatsNewTitle, lead: lead, blocks: blocks,
                     primary: HubButton(HubCopy.gotIt, .gotIt), links: [HubButton(HubCopy.changeShortcuts, .changeShortcuts)])
  }
}

// MARK: - lista „Get started”

/// Postęp instalacji pozycji listy. Pasek z procentem tylko przy pobieraniu; sprawdzanie podpisu i kopiowanie mają
/// własne zdanie i pasek bez wartości, żeby pełny pasek pobierania nie wyglądał jak koniec instalacji.
public struct HubInstallProgress: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case downloading(percent: Int?)
    case verifying, installing
    /// Paczka oddana systemowemu Instalatorowi; pozycja czeka, aż lista wykryje program.
    case handedOff
    /// „Cancel” kliknięte, sprzątanie trwa poza wątkiem głównym.
    case cancelling
    case failed
  }
  public var phase: Phase
  public init(_ phase: Phase) { self.phase = phase }

  /// Ułamek paska; nil = pasek bez wartości (albo bez paska).
  public var fraction: Double? {
    if case let .downloading(p?) = phase { return Double(min(max(p, 0), 100)) / 100 }
    return nil
  }

  /// Trwa (pasek i „Cancel”).
  public var active: Bool {
    switch phase {
    case .downloading, .verifying, .installing: return true
    case .handedOff, .cancelling, .failed: return false
    }
  }

  /// Stan instalatora na wiersz listy; nil = nic nie trwa (bezczynny albo skopiowany i czeka na wykrycie przy
  /// najbliższym odczycie — wtedy wiersz pokazuje jeszcze „Installing…”).
  public static func of(_ s: AppInstallState) -> HubInstallProgress? {
    switch s {
    case .idle: return nil
    case let .downloading(p): return HubInstallProgress(.downloading(percent: p))
    case .verifying: return HubInstallProgress(.verifying)
    case .installing, .done(.installed): return HubInstallProgress(.installing)
    case .done(.handedToInstaller): return HubInstallProgress(.handedOff)
    case .failed: return HubInstallProgress(.failed)
    case .cancelling: return HubInstallProgress(.cancelling)
    }
  }
}

/// Wiersz listy: znak stanu, tytuł, jedno zdanie, przycisk po prawej i ciche odnośniki („Skip”, „Cancel”).
public struct HubChecklistRow: Equatable, Sendable, Identifiable {
  public var id: HubStepID
  public var title: String
  public var text: String
  public var mark: HubMark
  /// Następny sensowny krok (pomarańczowa obwódka; jego przycisk jest wypełniony).
  public var next: Bool
  public var button: HubButton?
  public var links: [HubButton]
  public var progress: HubInstallProgress?
  /// Klik w wiersz otwiera ekran kroku w tym samym oknie.
  public var opens: Bool

  public init(id: HubStepID, title: String, text: String, mark: HubMark, next: Bool = false, button: HubButton? = nil,
              links: [HubButton] = [], progress: HubInstallProgress? = nil, opens: Bool = false) {
    self.id = id; self.title = title; self.text = text; self.mark = mark; self.next = next; self.button = button
    self.links = links; self.progress = progress; self.opens = opens
  }
}

public struct HubChecklist: Equatable, Sendable {
  public var rows: [HubChecklistRow]
  public init(rows: [HubChecklistRow]) { self.rows = rows }
  public var done: Int { rows.filter { $0.mark == .done }.count }
  public var title: String { HubCopy.windowTitle }
  public var sub: String { HubCopy.checklistSub(done, rows.count) }
  public var footer: String { HubCopy.checklistFooter }

  /// `installing`: pozycje w trakcie instalacji (tylko z prawdziwego instalatora; strona pobierania nie ma postępu).
  public static func make(_ f: HubFacts, installing: [HubStepID: HubInstallProgress] = [:]) -> HubChecklist {
    let up = HubSteps.nextUp(f)
    return HubChecklist(rows: HubStepID.core.map { id in
      let r = HubSteps.row(id, f)
      var row = HubChecklistRow(id: id, title: id.title, text: "", mark: r.mark, next: id == up, button: nil, links: [],
                                progress: nil, opens: false)
      fill(&row, f, installing[id])
      return row
    })
  }

  private static func fill(_ row: inout HubChecklistRow, _ f: HubFacts, _ inst: HubInstallProgress?) {
    let skipped = row.mark == .skipped
    switch row.id {
    case .connect:
      row.opens = true
      switch row.mark {
      case .done: row.text = HubCopy.connectDone
      case .attention: row.text = HubCopy.connectOutdated; row.button = HubButton(HubCopy.updateAction, .goTo(.connect))
      default: row.text = skipped ? HubCopy.skippedRow : HubCopy.connectTodo; row.button = HubButton(HubCopy.connectAction, .goTo(.connect))
      }
    case .learn:
      row.opens = true
      let l = f.onboarding?.learn
      switch row.mark {
      case .done: row.text = HubCopy.learnDone(l?.learned?.prompts ?? l?.collection?.prompts ?? 0)
      case .progress:
        if let c = l?.collection { row.text = HubCopy.learnRead(c.prompts) } else { row.text = HubCopy.learnReadingRow }
        row.button = HubButton(HubCopy.openAction, .goTo(.learn))
      case .skipped: row.text = HubCopy.learnSkippedRow; row.button = HubButton(HubCopy.startAction, .goTo(.learn))
      default: row.text = HubCopy.learnTodo; row.button = HubButton(HubCopy.startAction, .goTo(.learn))
      }
    case .review:
      switch row.mark {
      case .done: row.text = HubCopy.reviewText; row.opens = true
      case .off: row.text = HubCopy.reviewWaiting
      default: row.text = HubCopy.reviewText; row.opens = true; row.button = HubButton(HubCopy.reviewAction, .goTo(.review))
      }
    case .obsidian:
      if row.mark == .done { row.text = HubCopy.obsidianDone; return }
      if !f.obsidianPlugin {
        row.text = HubCopy.obsidianPluginOff
        row.button = HubButton(HubCopy.openPlugins, .openPlugins)
        return
      }
      if installRow(&row, inst) { return }
      row.text = skipped ? HubCopy.skippedRow : HubCopy.obsidianTodo
      row.button = HubButton(HubCopy.install, .installObsidian)
      if !skipped { row.links = [HubButton(HubCopy.skip, .skipItem(.obsidian))] }
    case .tailscale:
      if row.mark == .done { row.text = HubCopy.tailscaleDone; return }
      if f.tailscale != .installed, f.tailscale != .needsLogin, installRow(&row, inst) { return }
      switch f.tailscale {
      case .needsLogin?: row.text = HubCopy.tailscaleNeedsLogin; row.button = HubButton(HubCopy.signIn, .openTailscale)
      case .installed?: row.text = HubCopy.tailscaleInstalled; row.button = HubButton(HubCopy.openTailscale, .openTailscale)
      default: row.text = HubCopy.tailscaleTodo; row.button = HubButton(HubCopy.install, .installTailscale)
      }
      if skipped { row.text = HubCopy.skippedRow } else { row.links = [HubButton(HubCopy.skip, .skipItem(.tailscale))] }
    default: break
    }
    if row.next, var b = row.button { b.role = .primary; row.button = b }
  }

  /// Wiersz w trakcie instalacji albo po niej (przed wykryciem programu); false = instalator nic nie robi.
  private static func installRow(_ row: inout HubChecklistRow, _ inst: HubInstallProgress?) -> Bool {
    guard let inst else { return false }
    let id = row.id
    switch inst.phase {
    case let .downloading(p): row.text = HubCopy.downloading(p)
    case .verifying: row.text = HubCopy.verifying
    case .installing: row.text = HubCopy.installingNow
    case .handedOff: row.text = HubCopy.finishInInstaller
    case .cancelling: row.text = HubCopy.cancelling
    case .failed:
      // Zapas: strona pobierania producenta, gdy instalacja w aplikacji nie wyszła.
      row.text = HubCopy.installFailed
      row.button = HubButton(HubCopy.download, .downloadPage(id))
      row.links = [HubButton(HubCopy.tryAgain, id == .obsidian ? .installObsidian : .installTailscale)]
      return true
    }
    row.progress = inst
    if inst.active { row.links = [HubButton(HubCopy.cancel, .cancelInstall(id))] }
    return true
  }
}

// MARK: - Review what it learned, Tailscale (ekrany kroków listy)

public enum ReviewStep {
  /// Ekran wyniku Learn pod tytułem pozycji listy, bez sowy (persona jest dodatkiem); przed notatkami — zdanie
  /// i przejście do Learn.
  public static func make(_ learn: LearnFlow) -> HubScreen {
    guard let s = learn.status, s.phase == .learned else {
      return HubScreen(title: HubCopy.reviewTitle, lead: HubCopy.reviewWaiting,
                       primary: HubButton(HubCopy.stepLearn, .goTo(.learn)), secondary: [HubButton(HubCopy.back, .showList)])
    }
    var scr = LearnScreen.learned(s)
    scr.title = HubCopy.reviewTitle
    scr.owl = false
    scr.primary = HubButton(HubCopy.done, .showList)
    return scr
  }
}

extension OptionalSteps {
  /// Ekran kroku Tailscale (z menu albo z listy): stan z faktów, te same przyciski co wiersz listy.
  public static func tailscale(_ state: TailscaleState?, skipped: Bool = false) -> HubScreen {
    let row = HubChecklist.make(HubFacts(flags: HubFlagSet(skipped: skipped ? [.tailscale] : []), tailscale: state))
      .rows.first { $0.id == .tailscale }
    return HubScreen(title: HubCopy.tailscaleTitle, badge: state == .connected ? HubCopy.connected : nil,
                     lead: HubCopy.tailscaleLead, blocks: [.note(row?.text ?? HubCopy.tailscaleTodo)],
                     primary: row?.button, secondary: row?.links ?? [])
  }
}
