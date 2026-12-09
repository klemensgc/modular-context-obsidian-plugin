// Powierzchnia People po prawej pod wcięciem: nagłówek z sową i liczbą osób, sparowane osoby jako pigułki (klik = wątek
// rozmowy z tą osobą), „+ Invite” (parowanie w Ustawieniach), karta prośby osoby do Twojego agenta („<imię> asks you”,
// `RightSurfaceRequestCard`, ta sama droga zgody co ekran w Ustawieniach), karta zgody na parę („<imię> opened your
// invite” z „Connect” i „Decline” przy drodze linkiem; przy drodze kodem jedno zdanie i „Open Settings”) i sekcja „In
// flight” (klik w wiersz = wątek tej osoby). Wątek: nagłówek z powrotem, głową, imieniem i tarczą (tożsamość po
// kliknięciu), separatory dni, dymki (moje po prawej, ich po lewej, najnowsze na dole), linie stanu, „Reply” przy
// otwartej wiadomości od osoby, „Give to my agent” i „Copy” pod odpowiedzią, jedno pole „Message <imię>…” na dole.
// Model, odczyty i wysyłka: `RightPeople`, `RightThread`, `RightPeopleAsk`, `RightPeopleAskFlow` (MOCore) na panelu
// Multiplayera; tu tylko rysunek i kliki. Paleta wcięcia: czerń, ciepła szarość, kremowe przyciski (wysyłka, „Reply”,
// „Give to my agent” i wybór sesji bez fokusu klawiatury); krój zwykły, maszynowy wyłącznie dla czasu. Wątek mieści się
// w `SurfaceTokens.maxHeight` i przewija się w środku; reszta mierzy się sama (`measured`), okno idzie za nią.
import AppKit
import MOCore
import SwiftUI

struct RightSurfacePeopleActions {
  /// Klik w osobę: wątek rozmowy z nią (z polem wiadomości).
  var person: (String) -> Void = { _ in }
  /// Strzałka wysyłki w polu wątku (jedyna droga wysyłki, ta sama co Enter w polu).
  var ask: () -> Void = {}
  /// „Send as shown”: tekst, w którym usługa coś zamaskowała.
  var sendAsShown: () -> Void = {}
  /// „‹” w nagłówku wątku: z powrotem People.
  var back: () -> Void = {}
  /// Klik w wiersz „In flight”: wątek osoby z tego wiersza (`peerId`).
  var flight: (String) -> Void = { _ in }
  var copy: (String) -> Void = { _ in }
  /// Tarcza w nagłówku wątku: tożsamość pokazana albo schowana.
  var shield: () -> Void = {}
  /// „Reply” przy otwartej wiadomości od osoby: karta wiadomości (ta sama droga co wiersz pytań od osób).
  var reply: (String) -> Void = { _ in }
  /// „Give to my agent” pod odpowiedzią: lista własnych sesji (nic nie wpisuje).
  var give: (String) -> Void = { _ in }
  /// Klik w sesję na liście: tekst odpowiedzi do tej sesji bez Entera.
  var giveTo: (String) -> Void = { _ in }
  /// „+ Invite”: parowanie w Settings › Plugins › Multiplayer.
  var invite: () -> Void = {}
  var edge: (RightPeopleEdge) -> Void = { _ in }
  /// Wiersz pytań od osób: karta pytania.
  var waiting: (String) -> Void = { _ in }
  /// „Connect” na karcie „<imię> opened your invite”: `peers/accept` z kluczem z karty (jedyna droga zgody tutaj).
  var consentConnect: (RightPeopleLinkInvite) -> Void = { RightSurfaceStore.shared.people.connect($0) }
  /// „Decline” na tej karcie.
  var consentDecline: (RightPeopleLinkInvite) -> Void = { RightSurfaceStore.shared.people.decline($0) }
  /// „Open Settings” na karcie drogi kodem: porównanie kodu i zgoda na stronie Multiplayera.
  var consentSettings: () -> Void = { SettingsWindow.show(section: .multiplayer) }
  /// „Hide from the notch” w nagłówku: sowa schodzi z pasa (wraca sama, gdy coś czeka na decyzję), powierzchnia się
  /// zamyka. Przywraca podmenu „Visible in the notch” w menu ikony modularOS.
  var hide: () -> Void = {
    NotchVisibilityStore.shared.setPeople(hidden: true)
    RightSurfaceStore.shared.closePeople()
  }
}

/// Karta prośby osoby do Twojego agenta w powierzchni People: model, stan listy „Choose another” i akcje karty.
struct RightSurfacePeopleRequest {
  var card: RightRequestCard
  var choosing = false
  var actions = RightSurfaceRequestActions()
}

private typealias T = RightMessageTokens

private enum P {
  static let pad: CGFloat = 12
  static let gap: CGFloat = 10
  static let row: CGFloat = 26
  static let head = CGSize(width: 22, height: 18)
  static let radius: CGFloat = 10
  /// Szerokość znaku kroju 13 pt (szacunek do decyzji o „Show more”).
  static let charWidth: CGFloat = 6.6
  /// Najniższe okno dymków wątku.
  static let threadMin: CGFloat = 52
}

struct RightSurfacePeopleView: View {
  let model: RightPeople
  var ask: RightPeopleAsk?
  var askPeer: String?
  var askRevision = 0
  var waiting: RightPeopleWaiting?
  var edge: RightPeopleEdge = .none
  var now: Double
  var width: CGFloat = SurfaceTokens.width
  var actions = RightSurfacePeopleActions()
  var measured: (CGFloat) -> Void = { _ in }
  /// Prośba osoby do Twojego agenta: karta stoi w miejscu pola pytania, pod nagłówkiem i nad „In flight”.
  var request: RightSurfacePeopleRequest?
  /// Strefa godzin i dni w wątku.
  var zone: TimeZone = .current
  @State private var hover: String?
  /// Wysokość dymków wątku i stałych części (nagłówek, pole) zmierzona przez układ.
  @State private var threadContent: CGFloat = 0
  @State private var threadFixed: CGFloat = 0

  var body: some View {
    if request == nil, let t = model.threadView(now: now, zone: zone) {
      threadBody(t)
    } else {
      root
    }
  }

  private var room: CGFloat { width - 2 * P.pad }

  private var root: some View {
    let people = model.people
    return ScrollView(.vertical, showsIndicators: false) {
      VStack(alignment: .leading, spacing: P.gap) {
        // Bez osób, gdy jedyną treścią jest karta zgody zapraszającego, nagłówek nie mówi „0 people”.
        header(count: model.peers == nil || (people.isEmpty && model.consentWaiting) ? nil : people.count)
        if let r = request {
          RightSurfaceRequestCard(card: r.card, choosing: r.choosing, width: width, actions: r.actions, embedded: true)
          flight
        } else if edge != .none {
          edgeCard
        } else {
          if let c = model.linkInvite {
            linkConsentCard(c)
          } else if let c = model.codeConsent {
            codeConsentCard(c)
          } else if let n = model.connected {
            Text(verbatim: RightPeopleLinkInvite.connectedLine(n)).font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.tx)
              .fixedSize(horizontal: false, vertical: true)
          }
          if let w = waiting { waitingRow(w) }
          if !(people.isEmpty && model.consentWaiting) {
            // Pierwsze parowanie: bez osób stoi sama karta zgody (nie ma do kogo pisać).
            peopleCard(people)
          }
          flight
        }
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

  // MARK: nagłówek

  /// Nagłówek z sową; liczba osób dopiero po pierwszym odczycie par (nil = jeszcze nieznana).
  private func header(count: Int?) -> some View {
    HStack(spacing: 8) {
      owl
      Text(verbatim: "People").font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx)
      Spacer(minLength: 6)
      if let count {
        Text(verbatim: count == 1 ? "1 person" : "\(count) people").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
          .lineLimit(1).fixedSize()
      }
      // Cichy przycisk ze słowami (zwykły klik): ta sama zmiana co prawy klik na sowie przy wcięciu.
      Button(NotchVisibilityCopy.hide) { actions.hide() }
        .moButton(.quiet, size: .small)
        .focusable(false)
        .help("Hide the People owl from the notch. It comes back when someone is waiting for you.")
    }
    .frame(height: P.row)
  }

  private var owl: some View {
    PersonHead(head: MPHead(metal: PeopleOwlMark.metal, outline: false))
      .frame(width: WidgetPersonAskLayout.width, height: WidgetPersonAskLayout.height)
  }

  // MARK: stan brzegowy

  private var edgeCard: some View {
    card {
      Text(verbatim: edge.sentence).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
      Button(edge.button) { actions.edge(edge) }
        .moButton(.secondary, size: .small)
        .fullOutline()
    }
  }

  // MARK: zgoda na parę

  /// „<imię> opened your invite”: login z Tailscale, „Connect” (para aktywna jednym kliknięciem, bez kodu) i „Decline”.
  /// Przyciski nie biorą fokusu klawiatury, więc Enter ani spacja ich nie naciskają.
  private func linkConsentCard(_ c: RightPeopleLinkInvite) -> some View {
    let busy = model.consentBusy == c.peerId
    return card {
      Text(verbatim: c.title).font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
      Text(verbatim: c.detail).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
      if let f = model.consentFailed {
        Text(verbatim: f).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Button(busy ? RightPeopleLinkInvite.connecting : RightPeopleLinkInvite.connect) { actions.consentConnect(c) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .disabled(model.consentBusy != nil)
          .accessibilityLabel("Connect with \(c.name)")
        Button(RightPeopleLinkInvite.decline) { actions.consentDecline(c) }
          .moButton(.secondary, size: .small)
          .fullOutline()
          .focusable(false)
          .disabled(model.consentBusy != nil)
        Spacer(minLength: 0)
      }
    }
  }

  /// Droga kodem: kod porównuje się w Settings; tu tylko zdanie i „Open Settings”.
  private func codeConsentCard(_ c: RightPeopleCodeConsent) -> some View {
    card {
      Text(verbatim: c.title).font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx)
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

  // MARK: pytania od osób

  private func waitingRow(_ w: RightPeopleWaiting) -> some View {
    Button { actions.waiting(w.questionId) } label: {
      HStack(spacing: 8) {
        Circle().fill(WidgetUI.amber).frame(width: 7, height: 7)
        Text(verbatim: w.count == 1 ? "1 question for you" : "\(w.count) questions for you")
          .font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.tx)
        Spacer(minLength: 6)
        Text(verbatim: "Open").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
      }
      .frame(height: P.row)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  // MARK: osoby

  /// Karta z osobami jako pigułkami (klik = wątek rozmowy z tą osobą) i „+ Invite”.
  private func peopleCard(_ people: [RightPeoplePerson]) -> some View {
    card {
      GlaukaPillFlow(spacing: 8) {
        ForEach(people, id: \.peerId) { p in
          Button(p.name) { actions.person(p.peerId) }
            .moButton(.secondary, size: .small)
            .fullOutline()
            .accessibilityLabel("Message \(p.name)")
        }
        Button("+ Invite") { actions.invite() }
          .moButton(.quiet, size: .small)
          .help("Pair with someone in Settings")
          .accessibilityLabel("Invite someone")
      }
      Text(verbatim: "Pick a person to open your conversation.").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
    }
  }

  // MARK: wątek rozmowy

  /// Wątek: nagłówek (i tożsamość), dymki przewijane w środku z najnowszymi na dole, pole na dole. Całość mieści się
  /// w `SurfaceTokens.maxHeight`: okno dymków dostaje to, co zostaje po stałych częściach.
  private func threadBody(_ t: RightThreadView) -> some View {
    let budget = SurfaceTokens.maxHeight - 2 * P.pad - 2 * P.gap - threadFixed
    let shown = max(P.threadMin, min(threadContent, budget))
    let rows = t.rows ?? []
    return VStack(alignment: .leading, spacing: P.gap) {
      VStack(alignment: .leading, spacing: 8) {
        threadHeader(t)
        if t.identityOpen, let id = t.identity { identityCard(id) }
      }
      .background(GeometryReader { g in Color.clear.preference(key: ThreadFixedKey.self, value: g.size.height) })
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          VStack(alignment: .leading, spacing: T.threadGap) {
            if t.more {
              Text(verbatim: RightThread.olderInSettings).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
                .frame(width: room, alignment: .center)
            }
            if t.rows == nil {
              Text(verbatim: t.failed ? RightThread.unreachable : RightThread.loading).font(WidgetUI.sans(12))
                .foregroundStyle(WidgetUI.dim).fixedSize(horizontal: false, vertical: true)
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
    }
    .padding(P.pad)
    .frame(width: width, alignment: .topLeading)
    .background(GeometryReader { g in Color.clear.preference(key: PeopleHeightKey.self, value: g.size.height) })
    .onPreferenceChange(PeopleHeightKey.self) { measured($0) }
    .onPreferenceChange(ThreadContentKey.self) { threadContent = $0 }
    .onPreferenceChange(ThreadFixedKey.self) { threadFixed = $0 }
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    .clipShape(SurfaceUI.shape())
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Conversation with \(t.name)")
  }

  /// „‹”, głowa, imię i tarcza (klik pokazuje, kto to jest).
  private func threadHeader(_ t: RightThreadView) -> some View {
    HStack(spacing: 8) {
      Button { actions.back() } label: {
        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).foregroundStyle(WidgetUI.tx2)
          .frame(width: 18, height: P.row).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .help("Back to People")
      .accessibilityLabel("Back to People")
      PersonHead(head: MPHead(metal: t.metal, outline: false))
        .frame(width: P.head.width, height: P.head.height)
      Text(verbatim: t.name).font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1).truncationMode(.tail)
      if t.identity != nil {
        Button { actions.shield() } label: {
          Image(systemName: "checkmark.shield").font(.system(size: 12, weight: .regular))
            .foregroundStyle(t.identityOpen ? WidgetUI.tx : WidgetUI.dim)
            .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(t.identityOpen ? "Hide who this is" : "Who this is")
        .accessibilityLabel(t.identityOpen ? "Hide identity" : "Show identity")
      }
      Spacer(minLength: 6)
    }
    .frame(height: P.row)
  }

  /// Tożsamość pod tarczą: „Verified by Tailscale”, konto i kod słowny (te same dane co karta wiadomości).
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
    .overlay(RoundedRectangle(cornerRadius: P.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func threadRow(_ r: RightThreadRow, _ t: RightThreadView) -> some View {
    switch r.kind {
    case let .day(d):
      Text(verbatim: d).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        .frame(width: room, alignment: .center).padding(.vertical, 2)
    case let .bubble(mine, text):
      bubble(text, mine: mine)
    case let .meta(mine, text, tone):
      Text(verbatim: text).font(WidgetUI.sans(12)).foregroundStyle(self.tone(tone))
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(mine ? .trailing : .leading)
        .frame(width: room, alignment: mine ? .trailing : .leading)
    case let .reply(id, button, expires):
      HStack(spacing: 8) {
        Button(button) { actions.reply(id) }
          .moButton(.primary, size: .small, arrow: false)
          .focusable(false)
          .help("Open the message to reply")
        Text(verbatim: expires).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        Spacer(minLength: 0)
      }
      .frame(width: room, height: T.buttonRow)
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
    }
  }

  /// Dymek: mój po prawej (krem), ich po lewej; tekst zawija się w całości.
  private func bubble(_ text: String, mine: Bool) -> some View {
    let textW = room * T.bubbleShare - 2 * T.bubblePadH
    let shape = UnevenRoundedRectangle(cornerRadii: .init(topLeading: T.bubbleRadius, bottomLeading: mine ? T.bubbleRadius : T.bubbleTail,
                                                          bottomTrailing: mine ? T.bubbleTail : T.bubbleRadius, topTrailing: T.bubbleRadius),
                                       style: .continuous)
    let shown = text.isEmpty ? "(empty)" : text
    return HStack(spacing: 0) {
      if mine { Spacer(minLength: 0) }
      Text(verbatim: shown).font(WidgetUI.sans(13)).foregroundStyle(mine ? WidgetUI.stage : WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
        // Krótki tekst: dymek tak szeroki jak tekst; dłuższy zawija się w najszerszym dymku.
        .frame(width: Self.bubbleWidth(shown, max: textW), alignment: .leading)
        .textSelection(.enabled)
        .padding(.vertical, T.bubblePadV)
        .padding(.horizontal, T.bubblePadH)
        .background(shape.fill(mine ? WidgetUI.tx : WidgetUI.option))
      if !mine { Spacer(minLength: 0) }
    }
    .frame(width: room)
  }

  /// Szerokość tekstu dymka: najdłuższy wiersz krojem wątku, najwyżej `max`.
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
    .overlay(RoundedRectangle(cornerRadius: P.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
  }

  /// Jedno pole na dole wątku: tekst, kursor, strzałka wysyłki (klik, bez fokusu), pod nim to, co wyjdzie po masce,
  /// i zdanie stanu („Checking what leaves…”, „Sending…”).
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
        .help("Send to \(a.name)")
        .accessibilityLabel("Send to \(a.name)")
      }
      .padding(.leading, T.fieldPadLeading)
      .padding(.trailing, T.fieldPadTrailing)
      .padding(.vertical, T.fieldPadV)
      .frame(width: room, alignment: .leading)
      .frame(minHeight: T.fieldMin)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
      if let m = a.masked {
        Text(verbatim: m).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let s = a.sentence {
        Text(verbatim: s).font(WidgetUI.sans(12)).foregroundStyle(tone(a.sentenceTone))
          .fixedSize(horizontal: false, vertical: true)
      }
      if a.canSendAsShown {
        HStack(spacing: 8) {
          Button("Send as shown") { actions.sendAsShown() }
            .moButton(.primary, size: .small, arrow: false)
            .focusable(RightQuestion.takesKeyboardFocus(.sendQuestionAsShown))
          Spacer(minLength: 0)
        }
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

  // MARK: In flight

  @ViewBuilder private var flight: some View {
    let rows = model.flight(now: now)
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        Rectangle().fill(WidgetUI.cardLine).frame(height: 1).padding(.bottom, 8)
        Text(verbatim: "IN FLIGHT").font(WidgetUI.sans(12, .semibold)).tracking(0.8).foregroundStyle(WidgetUI.dim)
          .frame(height: 18)
          .accessibilityLabel("In flight")
        ForEach(rows, id: \.id) { r in flightRow(r) }
      }
    }
  }

  private func flightRow(_ r: RightFlightRow) -> some View {
    let answered = r.state == .answered
    let row = HStack(spacing: 8) {
      Group {
        switch r.state {
        case .waiting: Text(verbatim: "→").foregroundStyle(WidgetUI.amber)
        case .answered: Text(verbatim: "✓").foregroundStyle(WidgetUI.green)
        case .ended: Text(verbatim: "·").foregroundStyle(WidgetUI.dim)
        }
      }
      .font(WidgetUI.sans(13, .semibold))
      .frame(width: 12)
      Text(verbatim: r.name).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1).fixedSize()
      // „answered” zaraz po temacie; temat ucina się na końcu, słowo zostaje.
      HStack(spacing: 0) {
        Text(verbatim: r.topic).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2).lineLimit(1).truncationMode(.tail)
        if answered {
          Text(verbatim: r.topic.isEmpty ? "answered" : " · answered").font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2)
            .lineLimit(1).fixedSize()
        }
      }
      Spacer(minLength: 4)
      switch r.state {
      case .answered:
        EmptyView()
      case let .ended(w):
        Text(verbatim: w).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).fixedSize()
      case .waiting:
        EmptyView()
      }
      if r.unread { Circle().fill(WidgetUI.green).frame(width: 6, height: 6) }
      Text(verbatim: r.time).font(R2UI.counter()).foregroundStyle(WidgetUI.dim).fixedSize()
    }
    .padding(.horizontal, 6)
    .frame(height: P.row)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
      .fill(request == nil && hover == "f:" + r.id ? WidgetUI.rowHover : .clear))
    .contentShape(Rectangle())
    return Group {
      // Z kartą prośby na wierzchu wiersze tylko informują; bez niej klik otwiera wątek tej osoby.
      if request == nil {
        Button { actions.flight(r.peerId) } label: { row }
          .buttonStyle(.plain)
          .onHover { h in hover = h ? "f:" + r.id : (hover == "f:" + r.id ? nil : hover) }
          .help("Open the conversation")
          .accessibilityLabel(answered ? "\(r.name): \(r.topic), answered" : "\(r.name): \(r.topic)")
      } else {
        row.accessibilityElement(children: .combine)
      }
    }
  }

  // MARK: pomocnicze

  private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 8) { content() }
      .padding(P.pad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: P.radius, style: .continuous).fill(WidgetUI.card))
      .overlay(RoundedRectangle(cornerRadius: P.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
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

/// Wysokość dymków wątku (cała treść okna przewijanego).
private struct ThreadContentKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Stałe części wątku (nagłówek z tożsamością i pole): suma.
private struct ThreadFixedKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}
