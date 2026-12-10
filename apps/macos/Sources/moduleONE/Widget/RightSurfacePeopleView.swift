// Powierzchnia People pod wcięciem (etap 3, MULTIPLAYER-OD-NOWA §2.3–2.6): szerszy panel (560 pt, najmniej 440,
// wysokość 300–520) z wąską kolumną osób po lewej (głowa, imię, nazwa Maca drobno, jeden sygnał; „+ Invite” i stopka
// „Sam removed · Undo” na dole) i rozmową po prawej. Klik w sowę otwiera ostatnią rozmowę od razu. Rozmowa: nagłówek
// (imię, Mac drobno, tarcza tożsamości, menu „⋯” osoby), dymki (moje po prawej, ich po lewej), jedna linia stanu pod
// moją ostatnią wiadomością, dymek-zastępca, gdy agent pracuje, odpowiedź agenta z metką sesji, „1 item hidden · Show”
// pod wiadomością z zakrytym fragmentem, wpisy próśb (Allow · Always allow · Decline i reszta) i jedno pole na dole
// (Enter wysyła do agenta tej osoby). Nakładka „+ Invite” (Maki tej samej sieci), karta „Connect with” po otwarciu
// linku i karta pierwszego startu stoją w tym samym panelu. Etap 4 (`/ask`): prośba agenta tego Maca czekająca na
// „Send” to wpis rozmowy jak karta prośby (Send · Not now), osoba z taką prośbą ma kropkę w kolumnie, a „Install /ask”
// (jedno zdanie o skutku, potem „Undo”) stoi pod „⋯” w stopce kolumny obok „+ Invite”. Model, odczyty i wysyłka: `RightPeople`, `RightThread`,
// `RightThreadConsent`, `MPRemoveUndo`, `RightPeopleSetup` (MOCore); tu tylko rysunek i kliki. Paleta wcięcia: czerń,
// ciepła szarość, krem; żaden przycisk nie bierze fokusu klawiatury.
import AppKit
import MOCore
import SwiftUI

struct RightSurfacePeopleActions {
  /// Klik w osobę w kolumnie: rozmowa z nią (z polem wiadomości).
  var person: (String) -> Void = { _ in }
  /// Strzałka wysyłki w polu (ta sama droga co Enter w polu).
  var ask: () -> Void = {}
  var copy: (String) -> Void = { _ in }
  /// Tarcza w nagłówku rozmowy: tożsamość pokazana albo schowana.
  var shield: () -> Void = {}
  /// „Give to my agent” pod odpowiedzią: lista własnych sesji (nic nie wpisuje).
  var give: (String) -> Void = { _ in }
  /// Klik w sesję na liście: tekst odpowiedzi do tej sesji bez Entera.
  var giveTo: (String) -> Void = { _ in }
  /// Etap 4: „Send” i „Not now” przy prośbie agenta tego Maca w rozmowie (`agent/ask/{id}/send|decline`).
  var askSend: (String, String?) -> Void = { _, _ in }
  var askDecline: (String) -> Void = { _ in }
  /// Etap 4: „Install /ask” (skill i hook dla Claude Code, pytania agentów włączone) i „Undo” w stopce kolumny pod
  /// „⋯”; `more` otwiera i zamyka tę stopkę.
  var askInstall: () -> Void = {}
  var askUndo: () -> Void = {}
  var more: () -> Void = {}
  /// „+ Invite”: nakładka z Makami tej samej sieci (drugi klik zamyka).
  var invite: () -> Void = {}
  /// „Invite” przy Macu z nakładki.
  var inviteNearby: (MPNearbyMac) -> Void = { _ in }
  /// „Invite link…” w nakładce: link dla osoby z innej sieci (strona Multiplayera w Ustawieniach).
  var inviteLink: () -> Void = { SettingsWindow.show(section: .multiplayer) }
  var edge: (RightPeopleEdge) -> Void = { _ in }
  /// Naprawa pary jednym kliknięciem (wiersz osoby albo linia w rozmowie).
  var fix: (MPPairFix) -> Void = { _ in }
  /// „Earlier messages”.
  var earlier: () -> Void = {}
  /// „Show” / „Hide” przy zakrytym fragmencie mojej wiadomości (oryginał tylko w pamięci aplikacji).
  var reveal: (String) -> Void = { _ in }
  /// Wpis prośby: „Allow” / „Always allow”.
  var allow: (String, Bool) -> Void = { _, _ in }
  var decline: (String) -> Void = { _ in }
  /// „Start an agent” przy propozycji pracy.
  var start: (String) -> Void = { _ in }
  /// „Send” przy odpowiedzi trzymanej do przejrzenia.
  var sendHeld: (String) -> Void = { _ in }
  /// „Stop” przy pracy mojego agenta dla tej osoby.
  var stop: (String) -> Void = { _ in }
  /// „What it can do”.
  var scope: (String) -> Void = { _ in }
  /// „More…”, „Reply myself”, „Reply”: pełna karta prośby.
  var card: (String) -> Void = { _ in }
  /// „⋯” w nagłówku rozmowy: menu osoby.
  var personMenu: (String) -> Void = { _ in }
  /// „Undo” po „Remove”.
  var undo: (String) -> Void = { _ in }
  /// Karta pierwszego startu: przycisk kroku i „Not now”.
  var setupGo: (RightPeopleSetup.Go) -> Void = { _ in }
  var setupDismiss: () -> Void = {}
  /// „Connect” / „Cancel” na karcie linku otwartego z `modularos://`.
  var connectLink: () -> Void = { RightSurfaceStore.shared.connectLink() }
  var cancelLink: () -> Void = { MultiplayerInviteBox.shared.invite.cancelCard() }
  /// „Connect” na karcie „<imię> opened your invite”: `peers/accept` z kluczem z karty.
  var consentConnect: (RightPeopleLinkInvite) -> Void = { RightSurfaceStore.shared.people.connect($0) }
  var consentDecline: (RightPeopleLinkInvite) -> Void = { RightSurfaceStore.shared.people.decline($0) }
  /// „Open Settings” na karcie drogi kodem.
  var consentSettings: () -> Void = { SettingsWindow.show(section: .multiplayer) }
  /// „Hide” w kolumnie: sowa schodzi z pasa (przywraca menu ikony modularOS), powierzchnia się zamyka.
  var hide: () -> Void = {
    NotchVisibilityStore.shared.setPeople(hidden: true)
    RightSurfaceStore.shared.closePeople()
  }
}

/// Karta prośby osoby do Twojego agenta (pełna karta, „More…”): model, stan listy „Choose another” i akcje karty.
struct RightSurfacePeopleRequest {
  var card: RightRequestCard
  var choosing = false
  var actions = RightSurfaceRequestActions()
}

/// Nakładka „+ Invite”: Maki tej samej sieci.
struct RightPeopleInviteSheet: Equatable {
  var looking: Bool
  var people: [MultiplayerNearby.Row]
  var macs: [MultiplayerNearby.Row]
}

/// Karta „Connect with” po otwarciu linku z zaproszeniem.
struct RightPeopleConnectCard: Equatable {
  var name: String
  var host: String
  var joining: Bool
  var sentence: String?
}

private typealias T = RightMessageTokens

enum PeopleLayout {
  static let pad: CGFloat = 12
  static let gap: CGFloat = 10
  static let row: CGFloat = 26
  static let column: CGFloat = 128
  static let columnPad: CGFloat = 8
  static let personRow: CGFloat = 34
  static let head = CGSize(width: 22, height: 18)
  static let radius: CGFloat = 10
  /// Szerokość znaku kroju 13 pt (szacunek do decyzji o „Show more” na karcie prośby).
  static let charWidth: CGFloat = 6.6
  /// Najniższe okno dymków rozmowy.
  static let threadMin: CGFloat = 60
}

private typealias P = PeopleLayout

struct RightSurfacePeopleView: View {
  let model: RightPeople
  var ask: RightPeopleAsk?
  var askPeer: String?
  var askRevision = 0
  var edge: RightPeopleEdge = .none
  var now: Double
  var width: CGFloat = SurfaceTokens.peopleWidth
  var actions = RightSurfacePeopleActions()
  var measured: (CGFloat) -> Void = { _ in }
  /// Pełna karta prośby do Twojego agenta (stara droga, „More…”): stoi zamiast kolumny i rozmowy.
  var request: RightSurfacePeopleRequest?
  /// Wpisy próśb w rozmowie (z `RightThreadConsent`).
  var consent: (RightThreadEntry) -> RightThreadConsentView? = { _ in nil }
  /// Stopka „Undo”.
  var banner: MPRemoveBanner?
  /// Nakładka „+ Invite” (nil = zamknięta).
  var inviteSheet: RightPeopleInviteSheet?
  /// Karta linku z `modularos://`.
  var connect: RightPeopleConnectCard?
  /// Karta pierwszego startu (nil = nie stoi).
  var setup: MultiplayerSetupFlow?
  /// Etap 4: stan „Install /ask” (`AskCommandInstall.shared.phase`) i stopka „⋯” kolumny otwarta.
  var askPhase: AskCommandModel.Phase = .unknown
  var moreOpen = false
  /// Strefa godzin i dni w rozmowie.
  var zone: TimeZone = .current
  @State private var hover: String?
  @State private var threadContent: CGFloat = 0
  @State private var threadFixed: CGFloat = 0

  var body: some View {
    if let r = request {
      requestBody(r)
    } else {
      surface
    }
  }

  // MARK: rozkład

  private var paneWidth: CGFloat { width - P.column - 1 }
  private var room: CGFloat { paneWidth - 2 * P.pad }

  /// Wysokość panelu: treść rozmowy i stałe części, w granicach 300–520.
  private var height: CGFloat {
    let want = threadFixed + max(P.threadMin, threadContent) + 2 * P.pad + 2 * P.gap
    return min(SurfaceTokens.peopleMaxHeight, max(SurfaceTokens.peopleMinHeight, want.rounded(.up)))
  }

  private var surface: some View {
    let h = height
    return HStack(spacing: 0) {
      column.frame(width: P.column, height: h)
      Rectangle().fill(WidgetUI.cardLine).frame(width: 1, height: h)
      pane(height: h).frame(width: paneWidth, height: h, alignment: .topLeading)
    }
    .frame(width: width, height: h, alignment: .topLeading)
    .overlay(alignment: .topTrailing) {
      if let s = inviteSheet { inviteOverlay(s, height: h) }
    }
    .onAppear { measured(h) }
    .onChange(of: h) { measured(h) }
    .onPreferenceChange(ThreadContentKey.self) { threadContent = $0 }
    .onPreferenceChange(ThreadFixedKey.self) { threadFixed = $0 }
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    .clipShape(SurfaceUI.shape())
    .accessibilityElement(children: .contain)
    .accessibilityLabel("People")
  }

  // MARK: kolumna osób

  private var column: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        PersonHead(head: MPHead(metal: PeopleOwlMark.metal, outline: false))
          .frame(width: P.head.width, height: P.head.height)
        Text(verbatim: "People").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1)
        Spacer(minLength: 2)
        Button { actions.hide() } label: {
          Text(verbatim: "Hide").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(NotchVisibilityCopy.hideHelp)
        .accessibilityLabel(NotchVisibilityCopy.hide)
      }
      .frame(height: P.row)
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(model.column, id: \.peerId) { r in personRow(r) }
        }
      }
      Spacer(minLength: 0)
      if let b = banner { undoBanner(b) }
      // Przed włączeniem (karta pierwszego startu) zapraszać nie ma kogo: „+ Invite” wraca w kroku 4.
      if setup == nil {
        if moreOpen, Self.askOffered(askPhase) { askFooter }
        HStack(spacing: 0) {
          Button { actions.invite() } label: {
            Text(verbatim: "+ Invite").font(WidgetUI.sans(12, .medium))
              .foregroundStyle(inviteSheet != nil ? WidgetUI.tx : WidgetUI.tx2)
              .frame(maxWidth: .infinity, alignment: .leading)
              .frame(height: P.row)
              .padding(.horizontal, 6)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .focusable(false)
          .help("Invite a Mac on your Tailscale network")
          .accessibilityLabel("Invite someone")
          if Self.askOffered(askPhase) {
            Button { actions.more() } label: {
              Text(verbatim: "⋯").font(WidgetUI.sans(15, .semibold)).foregroundStyle(moreOpen ? WidgetUI.tx : WidgetUI.dim)
                .frame(width: 24, height: P.row).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(moreOpen ? "Close" : "/ask in Claude")
            .accessibilityLabel(moreOpen ? "Close more" : "More")
          }
        }
      }
    }
    .padding(.horizontal, P.columnPad)
    .padding(.vertical, P.pad - 4)
  }

  private func personRow(_ r: RightPeopleColumnRow) -> some View {
    let selected = model.threadPeer == r.peerId
    let key = "p:" + r.peerId
    return Button { if !r.invited { actions.person(r.peerId) } } label: {
      HStack(spacing: 6) {
        PersonHead(head: MPHead(metal: r.metal, outline: r.invited))
          .frame(width: 18, height: 15)
          .opacity(r.invited ? 0.6 : 1)
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: r.name).font(WidgetUI.sans(12, .semibold))
            .foregroundStyle(r.invited ? WidgetUI.dim : WidgetUI.tx).lineLimit(1).truncationMode(.tail)
          if !r.detail.isEmpty {
            Text(verbatim: r.detail).font(WidgetUI.sans(12))
              .foregroundStyle(r.stateWord && !r.invited ? WidgetUI.tx2 : WidgetUI.dim)
              .lineLimit(1).truncationMode(.tail)
          }
        }
        Spacer(minLength: 0)
        signal(r.signal)
      }
      .padding(.horizontal, 6)
      .frame(height: P.personRow)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(selected ? WidgetUI.option : hover == key ? WidgetUI.rowHover : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .disabled(r.invited)
    .onHover { h in hover = h ? key : (hover == key ? nil : hover) }
    .help(r.invited ? "Waiting for \(r.name) to accept" : "Open the conversation")
    .accessibilityLabel(r.invited ? "\(r.name), invited" : "Conversation with \(r.name)")
  }

  /// Jeden sygnał przy osobie: prośba czeka (miedź), nowa odpowiedź (krem), coś w drodze (pusta kropka).
  @ViewBuilder private func signal(_ s: RightPeopleColumnRow.Signal) -> some View {
    switch s {
    case .none: EmptyView()
    case .request: Circle().fill(WidgetUI.cu).frame(width: 6, height: 6)
    case .unread: Circle().fill(WidgetUI.tx).frame(width: 6, height: 6)
    case .busy: Circle().strokeBorder(WidgetUI.dim, lineWidth: 1).frame(width: 6, height: 6)
    }
  }

  /// Etap 4: pod „⋯” stoi coś tylko wtedy, gdy „/ask” nie jest zainstalowane albo instalacja trwa, właśnie się
  /// skończyła lub nie wyszła (zainstalowane wcześniej i stan nieznany: bez „⋯”).
  static func askOffered(_ p: AskCommandModel.Phase) -> Bool {
    switch p {
    case .offer, .working, .done, .failed: return true
    case .unknown, .installed: return false
    }
  }

  /// Etap 4: stopka „⋯” — „Install /ask” z jednym zdaniem o skutku; po instalacji zdanie i „Undo”; przy błędzie
  /// zdanie i „Try again”. Jedno tło, bez ramki.
  private var askFooter: some View {
    VStack(alignment: .leading, spacing: 6) {
      switch askPhase {
      case .offer:
        Text(verbatim: AskCommandModel.offerLine).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
          .fixedSize(horizontal: false, vertical: true)
        // Na tle stopki przycisk wypełniony (jak „Send” we wpisie), bez obwódki — bez ramki w ramce.
        Button(AskCommandModel.button) { actions.askInstall() }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
      case .working:
        Text(verbatim: AskCommandModel.working).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
          .fixedSize(horizontal: false, vertical: true)
      case .done:
        Text(verbatim: AskCommandModel.doneLine).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
          .fixedSize(horizontal: false, vertical: true)
        Button(AskCommandModel.undo) { actions.askUndo() }
          .moButton(.quiet, size: .small)
          .focusable(false)
      case let .failed(line):
        Text(verbatim: line).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
          .fixedSize(horizontal: false, vertical: true)
        Button("Try again") { actions.askInstall() }
          .moButton(.quiet, size: .small)
          .focusable(false)
      case .unknown, .installed:
        EmptyView()
      }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(WidgetUI.card))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("/ask in Claude")
  }

  /// „Sam removed · Undo” z paskiem czasu albo „Couldn’t remove Sam yet · retrying”.
  private func undoBanner(_ b: MPRemoveBanner) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Text(verbatim: b.text).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if b.left != nil {
          Button { actions.undo(b.peerId) } label: {
            Text(verbatim: MPRemoveBanner.undo).font(WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.tx)
          }
          .buttonStyle(.plain)
          .focusable(false)
          .accessibilityLabel("Undo remove")
        }
      }
      if let l = b.left {
        GeometryReader { g in
          Capsule().fill(WidgetUI.line).overlay(alignment: .leading) {
            Capsule().fill(WidgetUI.tx2).frame(width: g.size.width * l)
          }
        }
        .frame(height: 2)
      }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 6)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(WidgetUI.card))
  }

  // MARK: prawa strona

  @ViewBuilder private func pane(height h: CGFloat) -> some View {
    if let f = setup, let c = f.card {
      VStack(alignment: .leading, spacing: P.gap) {
        setupCard(f, c)
        Spacer(minLength: 0)
      }
      .padding(P.pad)
    } else if edge != .none {
      VStack(alignment: .leading, spacing: P.gap) {
        edgeCard
        Spacer(minLength: 0)
      }
      .padding(P.pad)
    } else if let t = model.threadView(now: now, zone: zone) {
      threadBody(t, height: h)
    } else {
      VStack(alignment: .leading, spacing: P.gap) {
        cards
        if model.people.isEmpty && !model.consentWaiting && connect == nil {
          Text(verbatim: "No one here yet. Invite someone with + Invite.").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        } else if !model.people.isEmpty {
          Text(verbatim: "Pick someone on the left.").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        }
        Spacer(minLength: 0)
      }
      .padding(P.pad)
    }
  }

  /// Karty nad rozmową: zgoda na parę, link otwarty z `modularos://`, „Connected with …”.
  @ViewBuilder private var cards: some View {
    if let c = connect { connectCard(c) }
    if let c = model.linkInvite {
      linkConsentCard(c)
    } else if let c = model.codeConsent {
      codeConsentCard(c)
    } else if let n = model.connected {
      Text(verbatim: RightPeopleLinkInvite.connectedLine(n)).font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: pierwszy start

  private func setupCard(_ f: MultiplayerSetupFlow, _ c: MultiplayerSetupFlow.Card) -> some View {
    let i = RightPeopleSetup.index(f.step)
    return card {
      HStack(spacing: 4) {
        ForEach(0..<RightPeopleSetup.steps, id: \.self) { k in
          Capsule().fill(k <= i ? WidgetUI.tx : WidgetUI.line).frame(width: 14, height: 3)
        }
        Spacer(minLength: 0)
        Text(verbatim: "\(i + 1) of \(RightPeopleSetup.steps)").font(R2UI.counter()).foregroundStyle(WidgetUI.dim)
      }
      Text(verbatim: c.title).font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx)
      Text(verbatim: c.text).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        if let b = c.button, let g = RightPeopleSetup.go(f.step) {
          Button(b) { actions.setupGo(g) }
            .moButton(.primary, size: .small, arrow: false)
            .focusable(false)
        } else {
          Text(verbatim: "Checking…").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        }
        Button(RightPeopleSetup.notNow) { actions.setupDismiss() }
          .moButton(.quiet, size: .small)
          .focusable(false)
        Spacer(minLength: 0)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(c.title)
  }

  // MARK: stan brzegowy

  private var edgeCard: some View {
    card {
      Text(verbatim: edge.sentence).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
      Button(edge.button) { actions.edge(edge) }
        .moButton(.secondary, size: .small)
        .fullOutline()
        .focusable(false)
    }
  }

  // MARK: zgoda na parę i link

  /// „<imię> opened your invite”: login z Tailscale, „Connect” (para aktywna jednym kliknięciem) i „Decline”.
  private func linkConsentCard(_ c: RightPeopleLinkInvite) -> some View {
    let busy = model.consentBusy == c.peerId
    return card {
      Text(verbatim: c.title).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
      Text(verbatim: c.detail).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
      if let f = model.consentFailed {
        Text(verbatim: f).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber).fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Button(busy ? RightPeopleLinkInvite.connecting : RightPeopleLinkInvite.connect) { actions.consentConnect(c) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .disabled(model.consentBusy != nil)
          .accessibilityLabel("Connect with \(c.name)")
        Button(RightPeopleLinkInvite.decline) { actions.consentDecline(c) }
          .moButton(.quiet, size: .small)
          .focusable(false)
          .disabled(model.consentBusy != nil)
        Spacer(minLength: 0)
      }
    }
  }

  private func codeConsentCard(_ c: RightPeopleCodeConsent) -> some View {
    card {
      Text(verbatim: c.title).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
      Text(verbatim: RightPeopleCodeConsent.sentence).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Button(RightPeopleCodeConsent.button) { actions.consentSettings() }
          .moButton(.secondary, size: .small)
          .fullOutline()
          .focusable(false)
        Spacer(minLength: 0)
      }
    }
  }

  /// Link otwarty z `modularos://`: imię, Mac, jedno zdanie, „Connect” i „Cancel” (nic nie łączy bez kliknięcia).
  private func connectCard(_ c: RightPeopleConnectCard) -> some View {
    card {
      Text(verbatim: "Connect with \(c.name)").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        .lineLimit(1)
      Text(verbatim: c.host).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.middle)
      if let s = c.sentence {
        Text(verbatim: s).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Button(c.joining ? RightPeopleLinkInvite.connecting : RightPeopleLinkInvite.connect) { actions.connectLink() }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .disabled(c.joining)
        Button("Cancel") { actions.cancelLink() }
          .moButton(.quiet, size: .small)
          .focusable(false)
        Spacer(minLength: 0)
      }
    }
  }

  // MARK: „+ Invite”

  private func inviteOverlay(_ s: RightPeopleInviteSheet, height h: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(verbatim: "Invite").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        Spacer(minLength: 0)
        Button { actions.invite() } label: {
          Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(WidgetUI.dim)
            .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("Close")
      }
      .frame(height: P.row)
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 0) {
          if s.looking {
            Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyLooking).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
              .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
          } else if s.people.isEmpty && s.macs.isEmpty {
            Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyEmpty).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
              .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
          }
          ForEach(s.people, id: \.mac.address) { r in nearbyRow(r) }
          if !s.macs.isEmpty {
            Text(verbatim: MultiplayerSettingsClassic.Copy.yourMacs).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
              .padding(.top, 8).padding(.bottom, 2)
            ForEach(s.macs, id: \.mac.address) { r in nearbyRow(r) }
          }
        }
      }
      Spacer(minLength: 0)
      HStack(spacing: 6) {
        Text(verbatim: "Another network?").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        Button { actions.inviteLink() } label: {
          Text(verbatim: "Invite link…").font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.tx2)
        }
        .buttonStyle(.plain)
        .focusable(false)
        Spacer(minLength: 0)
      }
    }
    .padding(P.pad)
    .frame(width: paneWidth, height: h, alignment: .topLeading)
    .background(SurfaceUI.fill)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Invite")
  }

  private func nearbyRow(_ r: MultiplayerNearby.Row) -> some View {
    HStack(spacing: 8) {
      if r.mac.own {
        MachineMark(label: String(r.mac.macName.prefix(1)).uppercased(), dimmed: false).frame(width: 22, height: 18)
      } else {
        PersonHead(head: MPHead(metal: "patina", outline: true)).frame(width: 22, height: 18)
      }
      Text(verbatim: r.mac.own ? r.mac.macName : r.mac.ownerName).font(WidgetUI.sans(13, .semibold))
        .foregroundStyle(WidgetUI.tx).lineLimit(1).layoutPriority(1)
      if !r.mac.own {
        Text(verbatim: r.mac.macName).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.tail)
          .layoutPriority(-1)
      }
      Spacer(minLength: 6)
      switch r.state {
      case .ready:
        Button(MultiplayerSettingsClassic.Copy.nearbyInvite) { actions.inviteNearby(r.mac) }
          .moButton(.secondary, size: .small, arrow: false)
          .fullOutline()
          .focusable(false)
          .accessibilityLabel("Invite \(r.mac.own ? r.mac.macName : r.mac.ownerName)")
      case .older:
        Text(verbatim: MultiplayerSettingsClassic.Copy.nearbyOlder).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
      }
    }
    .frame(height: 32)
  }

  // MARK: rozmowa

  private func threadBody(_ t: RightThreadView, height h: CGFloat) -> some View {
    let budget = h - 2 * P.pad - 2 * P.gap - threadFixed
    let shown = max(P.threadMin, min(threadContent, budget))
    let rows = t.rows ?? []
    return VStack(alignment: .leading, spacing: P.gap) {
      VStack(alignment: .leading, spacing: 8) {
        cards
        threadHeader(t)
        if t.identityOpen, let id = t.identity { identityCard(id) }
      }
      .background(GeometryReader { g in Color.clear.preference(key: ThreadFixedKey.self, value: g.size.height) })
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          VStack(alignment: .leading, spacing: T.threadGap) {
            if t.more {
              Button { actions.earlier() } label: {
                Text(verbatim: RightThread.earlier).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
                  .frame(width: room, height: 20).contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .focusable(false)
            }
            if t.rows == nil {
              Text(verbatim: t.failed ? RightThread.unreachable : RightThread.loading).font(WidgetUI.sans(12))
                .foregroundStyle(WidgetUI.dim).fixedSize(horizontal: false, vertical: true)
            } else if rows.isEmpty {
              Text(verbatim: "No messages yet").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
                .frame(width: room, alignment: .center).padding(.vertical, 12)
            }
            ForEach(rows, id: \.id) { r in threadRow(r, t) }
            Color.clear.frame(height: 1).id("end")
          }
          .frame(width: room, alignment: .topLeading)
          .background(GeometryReader { g in Color.clear.preference(key: ThreadContentKey.self, value: g.size.height) })
        }
        .defaultScrollAnchor(.bottom)
        .frame(width: room, height: shown)
        .onChange(of: rows.count) { proxy.scrollTo("end", anchor: .bottom) }
        .onChange(of: t.give) { if t.give != nil { proxy.scrollTo("end", anchor: .bottom) } }
      }
      threadField(t)
        .background(GeometryReader { g in Color.clear.preference(key: ThreadFixedKey.self, value: g.size.height) })
      Spacer(minLength: 0)
    }
    .padding(P.pad)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Conversation with \(t.name)")
  }

  /// Imię, nazwa Maca drobno, tarcza (klik pokazuje, kto to jest) i „⋯” (menu osoby).
  private func threadHeader(_ t: RightThreadView) -> some View {
    HStack(spacing: 6) {
      Text(verbatim: t.name).font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1)
        .layoutPriority(1)
      if !t.mac.isEmpty, t.mac != t.name {
        Text(verbatim: t.mac).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.tail)
      }
      if t.identity != nil {
        Button { actions.shield() } label: {
          Image(systemName: "checkmark.shield").font(.system(size: 11, weight: .regular))
            .foregroundStyle(t.identityOpen ? WidgetUI.tx : WidgetUI.dim)
            .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(t.identityOpen ? "Hide who this is" : "Who this is")
        .accessibilityLabel(t.identityOpen ? "Hide identity" : "Show identity")
      }
      Spacer(minLength: 6)
      Button { actions.personMenu(t.peerId) } label: {
        Text(verbatim: "⋯").font(WidgetUI.sans(15, .semibold)).foregroundStyle(WidgetUI.tx2)
          .frame(width: 24, height: 20).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .help("Your agent for \(t.name), mute, remove")
      .accessibilityLabel("More for \(t.name)")
    }
    .frame(height: P.row)
  }

  /// Tożsamość pod tarczą: „Verified by Tailscale”, konto i kod słowny.
  private func identityCard(_ id: RightThreadIdentity) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: RightThreadIdentity.verified).font(WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.tx)
      HStack(alignment: .top, spacing: 0) {
        Text(verbatim: "account").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).frame(width: T.identityLabel, alignment: .leading)
        Text(verbatim: id.login).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let w = id.words {
        HStack(alignment: .top, spacing: 0) {
          Text(verbatim: "code").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).frame(width: T.identityLabel, alignment: .leading)
          Text(verbatim: w).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        }
      }
    }
    .padding(.vertical, T.identityPadV)
    .padding(.horizontal, T.identityPadH)
    .frame(width: room, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: P.radius, style: .continuous).fill(WidgetUI.card))
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func threadRow(_ r: RightThreadRow, _ t: RightThreadView) -> some View {
    switch r.kind {
    case let .day(d):
      Text(verbatim: d).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        .frame(width: room, alignment: .center).padding(.vertical, 2)
    case let .bubble(mine, text):
      bubble(text, mine: mine)
    case let .sender(mine, text):
      Text(verbatim: text).font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        .frame(width: room, alignment: mine ? .trailing : .leading)
        .padding(.bottom, -2)
    case let .meta(mine, text, tone):
      Text(verbatim: text).font(WidgetUI.sans(12)).foregroundStyle(self.tone(tone))
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(mine ? .trailing : .leading)
        .frame(width: room, alignment: mine ? .trailing : .leading)
    case let .hidden(id, text, action):
      HStack(spacing: 4) {
        Spacer(minLength: 0)
        Image(systemName: "eye.slash").font(.system(size: 9)).foregroundStyle(WidgetUI.dim)
        Text(verbatim: text).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        if let a = action {
          Text(verbatim: "·").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
          Button { actions.reveal(id) } label: {
            Text(verbatim: a).font(WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.tx2)
          }
          .buttonStyle(.plain)
          .focusable(false)
          .help(a == RightThread.show ? "Show what you typed (only on this Mac)" : "Hide it again")
        }
      }
      .frame(width: room)
    case let .working(mine, label, text, stop):
      working(mine: mine, label: label, text: text, stop: stop)
    case let .request(e):
      requestEntry(e, consent(e))
    case let .tools(id, answer):
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Button(RightThread.give) { actions.give(id) }
            .moButton(.secondary, size: .small)
            .fullOutline()
            .focusable(false)
            .help("Type this answer into one of your sessions, without sending it")
          Button(RightThread.copy) { actions.copy(answer) }
            .moButton(.quiet, size: .small)
            .focusable(false)
            .disabled(answer.isEmpty)
          Spacer(minLength: 0)
        }
        .frame(height: T.buttonRow)
        if let g = t.give, g.taskId == id { giveList(g) }
      }
      .frame(width: room, alignment: .leading)
    case let .given(text):
      Text(verbatim: text).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: room, alignment: .leading)
    case let .fix(mine, fix, button):
      HStack(spacing: 8) {
        if mine { Spacer(minLength: 0) }
        Button(button) { actions.fix(fix) }
          .moButton(.secondary, size: .small)
          .fullOutline()
          .focusable(false)
          .disabled(model.fixBusy != nil)
        if !mine { Spacer(minLength: 0) }
      }
      .frame(width: room, height: T.buttonRow)
    case let .askSend(a):
      askEntry(a)
    }
  }

  /// Etap 4: prośba agenta tego Maca czeka na „Send” — wpis jak karta prośby: kto chce wysłać, dokładny tekst,
  /// „Send” i „Not now”. Bez ramki: jedno tło karty.
  private func askEntry(_ a: RightThreadAskEntry) -> some View {
    let busy = model.askBusy != nil
    return VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: a.line).font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.dim)
        .fixedSize(horizontal: false, vertical: true)
      Text(verbatim: a.text.isEmpty ? "(empty)" : a.text).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
      HStack(spacing: 6) {
        Button(RightThread.askSendButton) { actions.askSend(a.askId, a.confirm) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .disabled(busy)
          .help("Send this question as shown")
        Button(RightThread.askNotNow) { actions.askDecline(a.askId) }
          .moButton(.quiet, size: .small)
          .focusable(false)
          .disabled(busy)
        Spacer(minLength: 0)
      }
    }
    .padding(10)
    .frame(width: room, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: P.radius, style: .continuous).fill(WidgetUI.card))
    .accessibilityElement(children: .contain)
  }

  /// Dymek-zastępca, zanim przyjdzie odpowiedź: metka nad nim, trzy kropki, linia stanu pod nim; „Stop” przy agencie
  /// tutaj.
  private func working(mine: Bool, label: String, text: String, stop: String?) -> some View {
    VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
      Text(verbatim: label).font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.dim).lineLimit(1)
      HStack(spacing: 4) {
        ForEach(0..<3, id: \.self) { _ in Circle().fill(WidgetUI.dim).frame(width: 5, height: 5) }
      }
      .padding(.vertical, 10)
      .padding(.horizontal, T.bubblePadH)
      .background(bubbleShape(mine: mine).fill(WidgetUI.option))
      HStack(spacing: 8) {
        Text(verbatim: text).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        if let id = stop {
          Button(RightThreadConsentView.stopWord) { actions.stop(id) }
            .moButton(.quiet, size: .small)
            .focusable(false)
            .help("Stop your agent now")
        }
      }
    }
    .frame(width: room, alignment: mine ? .trailing : .leading)
    .accessibilityElement(children: .combine)
  }

  /// Wpis prośby w rozmowie: zakres (jedna linia, rozwijana), zdanie, gdy agent tutaj nie może, i przyciski gestu.
  /// Bez ramki: jedno tło karty.
  private func requestEntry(_ e: RightThreadEntry, _ v: RightThreadConsentView?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if let v {
        if let txt = v.text {
          Text(verbatim: e.need == .send ? RightThreadConsentView.held : txt).font(WidgetUI.sans(12, .medium))
            .foregroundStyle(e.need == .send ? WidgetUI.dim : WidgetUI.tx2).fixedSize(horizontal: false, vertical: true)
          if e.need == .send {
            Text(verbatim: txt).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx).fixedSize(horizontal: false, vertical: true)
          }
        }
        if e.need == .decide {
          if let s = v.scopeLine {
            HStack(spacing: 6) {
              Button { actions.scope(e.taskId) } label: {
                HStack(spacing: 4) {
                  Text(verbatim: s).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1)
                  Image(systemName: v.scopeOpen ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(WidgetUI.dim)
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .focusable(false)
              .help(RightThreadConsentView.whatItCanDo)
              Spacer(minLength: 0)
              expiresText(e)
            }
            if v.scopeOpen {
              ForEach(Array(v.scope.enumerated()), id: \.offset) { _, l in
                Text(verbatim: "· " + l).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).fixedSize(horizontal: false, vertical: true)
              }
            }
          }
          if let b = v.bar {
            Text(verbatim: b).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber).fixedSize(horizontal: false, vertical: true)
          }
        }
        if let s = v.said {
          Text(verbatim: s).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber).fixedSize(horizontal: false, vertical: true)
        }
        if v.scopeLine == nil || e.need != .decide { expiresText(e) }
        // Przyciski w jednym rzędzie, a gdy się nie mieszczą (wąskie okno), gest zgody nad „Decline”.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 6) { entryButtons(e, v, part: .all); Spacer(minLength: 0) }
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) { entryButtons(e, v, part: .first); Spacer(minLength: 0) }
            HStack(spacing: 6) { entryButtons(e, v, part: .rest); Spacer(minLength: 0) }
          }
        }
      } else {
        Text(verbatim: "…").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
      }
    }
    .padding(10)
    .frame(width: room, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: P.radius, style: .continuous).fill(WidgetUI.card))
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func expiresText(_ e: RightThreadEntry) -> some View {
    if let x = e.expires {
      Text(verbatim: x).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize()
    }
  }

  /// Część rzędu przycisków wpisu: całość albo (w wąskim oknie) gest zgody i reszta osobno.
  private enum EntryPart { case all, first, rest }

  @ViewBuilder private func entryButtons(_ e: RightThreadEntry, _ v: RightThreadConsentView, part: EntryPart) -> some View {
      switch e.need {
      case .decide:
        if v.allow, part != .rest {
          Button(RightThreadConsentView.allowWord) { actions.allow(e.taskId, false) }
            .moButton(.primary, size: .small, arrow: false)
            .focusable(false)
            .disabled(!v.canAllow)
          if !v.alwaysOn {
            Button(RightThreadConsentView.alwaysWord) { actions.allow(e.taskId, true) }
              .moButton(.secondary, size: .small, arrow: false)
              .fullOutline()
              .focusable(false)
              .disabled(!v.canAllow)
              .help("Answer this person’s questions without asking you each time")
          }
        }
        if part != .first || !v.allow {
          Button(RightThreadConsentView.declineWord) { actions.decline(e.taskId) }
            .moButton(.quiet, size: .small)
            .focusable(false)
            .disabled(v.busy)
          Button(e.person ? RightThreadConsentView.replyMyself : RightThreadConsentView.moreWord) { actions.card(e.taskId) }
            .moButton(.quiet, size: .small)
            .focusable(false)
        }
      case .start where part != .rest:
        Button(RightThreadConsentView.startWord) { actions.start(e.taskId) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .disabled(v.busy)
        Button(RightThreadConsentView.declineWord) { actions.decline(e.taskId) }
          .moButton(.quiet, size: .small)
          .focusable(false)
          .disabled(v.busy)
      case .reply where part != .rest:
        Button(RightThreadConsentView.replyWord) { actions.card(e.taskId) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
      case .send where part != .rest:
        Button(RightThreadConsentView.sendWord) { actions.sendHeld(e.taskId) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .disabled(v.busy)
        Button(RightThreadConsentView.declineWord) { actions.decline(e.taskId) }
          .moButton(.quiet, size: .small)
          .focusable(false)
          .disabled(v.busy)
      default:
        EmptyView()
      }
  }

  private func bubbleShape(mine: Bool) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(cornerRadii: .init(topLeading: T.bubbleRadius, bottomLeading: mine ? T.bubbleRadius : T.bubbleTail,
                                              bottomTrailing: mine ? T.bubbleTail : T.bubbleRadius, topTrailing: T.bubbleRadius),
                           style: .continuous)
  }

  /// Dymek: mój po prawej (krem), ich po lewej; tekst zawija się w całości.
  private func bubble(_ text: String, mine: Bool) -> some View {
    let textW = room * T.bubbleShare - 2 * T.bubblePadH
    let shown = text.isEmpty ? "(empty)" : text
    return HStack(spacing: 0) {
      if mine { Spacer(minLength: 0) }
      Text(verbatim: shown).font(WidgetUI.sans(13)).foregroundStyle(mine ? WidgetUI.stage : WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.bubbleWidth(shown, max: textW), alignment: .leading)
        .textSelection(.enabled)
        .padding(.vertical, T.bubblePadV)
        .padding(.horizontal, T.bubblePadH)
        .background(bubbleShape(mine: mine).fill(mine ? WidgetUI.tx : WidgetUI.option))
      if !mine { Spacer(minLength: 0) }
    }
    .frame(width: room)
  }

  /// Szerokość tekstu dymka: najdłuższy wiersz krojem rozmowy, najwyżej `max`.
  static func bubbleWidth(_ s: String, max: CGFloat) -> CGFloat {
    let font = RightSurfaceMessageCard.nsFont(13)
    let widest = s.split(separator: "\n", omittingEmptySubsequences: false)
      .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    return Swift.min(max, ceil(widest) + 1)
  }

  /// Lista własnych sesji pod „Give to my agent”: bez wyboru domyślnego, klik w wiersz wpisuje tekst bez Entera.
  private func giveList(_ g: RightThreadGive) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      if let list = g.sessions {
        Text(verbatim: list.isEmpty ? RightThread.noSessions : RightThread.pickSession).font(WidgetUI.sans(12))
          .foregroundStyle(WidgetUI.dim).fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 2)
        ForEach(list, id: \.sid) { s in
          Button { actions.giveTo(s.sid) } label: {
            HStack(spacing: 8) {
              Text(verbatim: s.name).font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.tx).lineLimit(1)
              if let p = s.project {
                Text(verbatim: p).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.tail)
              }
              Spacer(minLength: 4)
              if g.busy == s.sid { Text(verbatim: "Typing…").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).fixedSize() }
            }
            .padding(.horizontal, 6)
            .frame(height: P.row)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(hover == "g:" + s.sid ? WidgetUI.rowHover : .clear))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .focusable(false)
          .disabled(g.busy != nil)
          .onHover { h in hover = h ? "g:" + s.sid : (hover == "g:" + s.sid ? nil : hover) }
          .help("Type the answer into \(s.name) without sending it")
          .accessibilityLabel("Give to \(s.name)")
        }
      } else {
        Text(verbatim: RightThread.readingSessions).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
      }
      if let f = g.failed {
        Text(verbatim: f).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(8)
    .frame(width: room, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: P.radius, style: .continuous).fill(WidgetUI.card))
  }

  /// Jedno pole na dole rozmowy: tekst, kursor, strzałka wysyłki (klik, bez fokusu) i zdanie stanu pod nim.
  @ViewBuilder private func threadField(_ t: RightThreadView) -> some View {
    let a = ask ?? RightPeopleAsk(peerId: t.peerId, name: t.name, text: "", placeholder: RightThread.placeholder(t.name),
                                  editable: false, canAsk: false)
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        fieldText(a)
        Button { actions.ask() } label: {
          Image(systemName: "arrow.up").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(a.canAsk ? WidgetUI.stage : WidgetUI.dim)
            .frame(width: T.arrow, height: T.arrow)
            .background(Circle().fill(a.canAsk ? WidgetUI.tx : WidgetUI.line))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(RightQuestion.takesKeyboardFocus(.sendQuestion))
        .disabled(!a.canAsk)
        .help("Send to \(a.name)’s agent")
        .accessibilityLabel("Send to \(a.name)’s agent")
      }
      .padding(.leading, T.fieldPadLeading)
      .padding(.trailing, T.fieldPadTrailing)
      .padding(.vertical, T.fieldPadV)
      .frame(width: room, alignment: .leading)
      .frame(minHeight: T.fieldMin)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
      if let s = a.sentence {
        Text(verbatim: s).font(WidgetUI.sans(12)).foregroundStyle(tone(a.sentenceTone))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// Tekst pola krojem zwykłym, zawijany (najwyżej kilka ostatnich wierszy), kremowy kursor przy pisaniu.
  private func fieldText(_ a: RightPeopleAsk) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      if a.text.isEmpty {
        Rectangle().fill(WidgetUI.tx).frame(width: 1.5, height: 15).opacity(a.editable ? 1 : 0)
        Text(verbatim: a.placeholder).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim).padding(.leading, 2).lineLimit(1)
      } else {
        (Text(verbatim: a.text).foregroundColor(WidgetUI.tx)
          + Text(verbatim: a.editable ? "▏" : "").foregroundColor(WidgetUI.tx))
          .font(WidgetUI.sans(13))
          .lineLimit(T.fieldLines)
          .truncationMode(.head)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(a.text.isEmpty ? a.placeholder : a.text)
  }

  /// Szacunek wierszy tekstu przy szerokości karty (decyzja o „Show more” na karcie prośby).
  static func lines(_ s: String, width: CGFloat) -> Int {
    let cols = max(10, Int((width - 2 * P.pad - 24) / P.charWidth))
    return RightQuestion.wrap(s, cols: cols).count
  }

  // MARK: pełna karta prośby („More…”)

  private func requestBody(_ r: RightSurfacePeopleRequest) -> some View {
    ScrollView(.vertical, showsIndicators: false) {
      VStack(alignment: .leading, spacing: P.gap) {
        HStack(spacing: 8) {
          PersonHead(head: MPHead(metal: PeopleOwlMark.metal, outline: false))
            .frame(width: WidgetPersonAskLayout.width, height: WidgetPersonAskLayout.height)
          Text(verbatim: "People").font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx)
          Spacer(minLength: 6)
        }
        .frame(height: P.row)
        RightSurfaceRequestCard(card: r.card, choosing: r.choosing, width: width, actions: r.actions, embedded: true)
      }
      .padding(P.pad)
      .frame(width: width, alignment: .topLeading)
      .background(GeometryReader { g in Color.clear.preference(key: PeopleHeightKey.self, value: g.size.height) })
    }
    .onPreferenceChange(PeopleHeightKey.self) { measured($0) }
    .frame(width: width, alignment: .topLeading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    .clipShape(SurfaceUI.shape())
    .accessibilityElement(children: .contain)
    .accessibilityLabel("People")
  }

  // MARK: pomocnicze

  private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 8) { content() }
      .padding(P.pad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: P.radius, style: .continuous).fill(WidgetUI.card))
  }

  private func tone(_ t: MPTone) -> Color {
    switch t {
    case .tx: return WidgetUI.tx
    case .tx2: return WidgetUI.tx2
    case .dim: return WidgetUI.dim
    case .amber: return WidgetUI.amber
    case .red: return WidgetUI.red
    case .copper: return WidgetUI.cu
    }
  }
}

private struct PeopleHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Wysokość dymków rozmowy (cała treść okna przewijanego).
private struct ThreadContentKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Stałe części rozmowy (nagłówek z kartami i tożsamością, pole): suma.
private struct ThreadFixedKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}
