// Okno „Get started” w wersji klasycznej: zwykłe okno macOS ze standardowym paskiem tytułu i lista pięciu
// pozycji w dowolnej kolejności — Connect your agents, Learn how you work, Review what it learned, Obsidian,
// Tailscale. Kremowy znak z ciemnym ptaszkiem = zrobione, pomarańczowa obwódka kółka = następny sensowny krok (jedyny
// pomarańcz w oknie), puste kółko = do zrobienia, kreska = pominięte (zostaje na liście). Każda akcja ma widoczny
// przycisk (główny kremowy z ciemnym tekstem); instalacja ma kremowy pasek postępu z „Cancel”. Paleta wcięcia.
// Klik w pozycję z ekranem (Connect, Learn, Review) pokazuje ten ekran w tym samym oknie, z powrotem „‹ Get started”.
// Pod listą osobny wiersz „Work with someone” (poza pięcioma pozycjami i poza licznikiem „N of 5 done”): „Invite”
// otwiera Settings › Plugins › Multiplayer na części „Invite someone”; bez Tailscale zdanie mówi, że najpierw potrzebny
// jest Tailscale, a przycisk jest nieaktywny. Sam przycisk niczego nie włącza: przełącznik Multiplayera zapisuje
// dopiero „Turn on” na stronie Ustawień.
// Dane: `HubChecklist` i `HubModel` z `HubController`; widok bez własnego stanu. Żaden przycisk okna nie jest domyślny,
// a przycisk zgody albo zmiany na Macu nie bierze fokusu klawiatury (`GetStartedKeys.takesKeyboardFocus`).
import MOCore
import SwiftUI

/// Kolory okna klasycznego: te same tokeny co okno Ustawień (`WindowTokens.Classic`, paleta wcięcia).
enum HubClassicColor {
  typealias T = WindowTokens.Classic
  static let bg = T.fill.color
  static let line = T.line.color
  static let tx = T.text.color
  static let dim = T.muted.color
  static let foot = T.muted.color
  static let ring = T.ring.color
  static let done = T.doneMark.color
  static let tick = T.doneTick.color
  static let orange = T.next.color
  static let progress = T.progress.color
  static let track = T.track.color
  static let border = T.border.color
  static let primary = ButtonTokens.fill.color
  static let primaryLabel = ButtonTokens.label.color
  /// Druga linia tekstu (zdanie pod tytułem ekranu, drugie zdanie komunikatu).
  static let tx2 = T.sideText.color
  /// Karta (tabela, komunikat, pudełko polecenia): tło i obrys pola Ustawień.
  static let card = T.control.color
  static let cardLine = T.controlLine.color
  static let amber = WidgetTokens.amber.color
  static let red = WidgetTokens.red.color

  /// Ton stanu: gotowe = krem (jak znak „zrobione”), czeka = bursztyn, błąd = czerwień, reszta przygaszona.
  static func tone(_ t: OnbTone) -> Color {
    switch t {
    case .neutral: return dim
    case .ok: return done
    case .waiting: return amber
    case .bad: return red
    }
  }
}

/// Krój okna „Get started”: Inter Tight, gdy jest w systemie, inaczej systemowy; pismo maszynowe wyłącznie w pudełku
/// polecenia i w podglądzie zmian.
enum HubClassicFont {
  static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    WidgetUI.hasInterTight ? Font.custom("Inter Tight", size: size).weight(weight) : .system(size: size, weight: weight)
  }

  static func command(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

struct HubClassicRoot: View {
  @ObservedObject var controller: HubController
  @ObservedObject var connect: ConnectController
  /// Każda akcja, która z widoku okna dochodzi do kontrolera (testy liczą; w aplikacji nil).
  static var pressed: ((GetStartedPress) -> Void)?

  var body: some View {
    var m = controller.model
    if m.selected == .connect { m.connect = controller.connectScreen(connect.screen) }
    let c = controller
    return HubClassicView(model: m, checklist: controller.checklist, listShown: controller.listShown,
                          perform: { a in Self.pressed?(.hub(a)); c.perform(a) },
                          connectPerform: { e in Self.pressed?(.connect(e)); c.connectPerform(e) }, copy: connect.copy,
                          first: controller.first, firstPerform: { a in Self.pressed?(.first(a)); c.performFirst(a) },
                          tour: controller.tour, player: controller.player, tourNext: controller.tourNext,
                          tourSkip: controller.tourSkip, connectAsked: controller.connectAsked)
  }
}

struct HubClassicView: View {
  /// Szerokość okna i wysokość ekranu kroku; lista ma wysokość z treści (okno dopasowuje się samo).
  static let size = CGSize(width: 620, height: 520)
  /// Ekran kroku otwarty na prośbę agenta (ramka „Claude asked to show this.” nad treścią): okno wyższe o tyle, żeby
  /// cała tabela zgody i oba przyciski były widoczne bez przewijania.
  static let askedExtra: CGFloat = 64

  /// Najwyższy ekran kroku liczony z treści (mniejszy ekran: wysokość widocznej części ekranu bez paska tytułu).
  static let fittedMax: CGFloat = 860

  /// Wysokość ekranu kroku: stała, a przy ramce prośby agenta wyższa o `askedExtra`. Krok Learn (ekran zgody na odczyt
  /// dawnych promptów) liczy wysokość z treści, nie niższą od stałej: każde zdanie, cała tabela i oba przyciski są
  /// widoczne bez przewijania w każdym wariancie (z ramką prośby i bez, z Glauką i bez). Pozostałe kroki bez zmian.
  static func stepHeight(_ m: HubModel) -> CGFloat {
    let base = size.height + (agentAsked(m.screen) ? askedExtra : 0)
    guard m.selected == .learn, m.screen != nil else { return base }
    return max(base, min(contentHeight(m), fittedLimit()))
  }

  /// Górny limit wysokości liczonej z treści; powyżej treść przewija się jak dotąd.
  static func fittedLimit() -> CGFloat {
    let visible = NSScreen.main.map { $0.visibleFrame.height - 40 } ?? fittedMax
    return max(size.height, min(fittedMax, visible))
  }

  private static var measured: (model: HubModel, height: CGFloat)?

  /// Wysokość ekranu kroku z treści: ten sam widok co w oknie, z przewijaniem rozwiniętym do pełnej wysokości.
  static func contentHeight(_ m: HubModel) -> CGFloat {
    if let c = measured, c.model == m { return c.height }
    let h: CGFloat = MainActor.assumeIsolated {
      let v = NSHostingView(rootView: HubClassicView(model: m, checklist: HubChecklist(rows: []), listShown: false,
                                                     measuring: true))
      return ceil(v.fittingSize.height)
    }
    measured = (m, h)
    return h
  }

  /// Pierwszy blok ekranu to zdanie o prośbie agenta (`AgentCopy.shownOnRequest`).
  static func agentAsked(_ s: HubScreen?) -> Bool {
    guard case let .notice(text, _)? = s?.blocks.first else { return false }
    return AgentCaller.allCases.contains { AgentCopy.shownOnRequest($0) == text }
  }
  let model: HubModel
  let checklist: HubChecklist
  let listShown: Bool
  var perform: (HubAction) -> Void = { _ in }
  var connectPerform: (ConnectEvent) -> Void = { _ in }
  var copy: (String) -> Void = { _ in }
  /// Lista pierwszego okna (trzy kroki i „More”); nil = dawna lista pięciu pozycji.
  var first: FirstLaunchList?
  var firstPerform: (FirstLaunchAction) -> Void = { _ in }
  /// Polecenie instalacji rozwinięte od razu (uprząż kadrów).
  var connectCommandShown = false
  /// Pokaz „How modularOS works” przed listą (nil = bez pokazu).
  var tour: HowItWorksTour?
  var player: HowItWorksPlayer?
  var tourNext: () -> Void = {}
  var tourSkip: () -> Void = {}
  /// Krok Connect otwarty na prośbę agenta: zdanie o wołającym w wierszu powrotu nad ekranem; nil = bez prośby.
  var connectAsked: String?
  /// Pomiar wysokości ekranu kroku (`contentHeight`): treść w pełnej wysokości, bez stałej ramki.
  var measuring = false

  var body: some View {
    Group {
      if listShown, let tour, let player {
        HowItWorksView(tour: tour, player: player, next: tourNext, skip: tourSkip)
      } else if listShown, let first {
        FirstLaunchListView(list: first, perform: firstPerform).fixedSize(horizontal: false, vertical: true)
      } else if listShown {
        HubChecklistView(checklist: checklist, perform: perform).fixedSize(horizontal: false, vertical: true)
      } else if measuring {
        detail.fixedSize(horizontal: false, vertical: true)
      } else {
        detail.frame(height: HubClassicView.stepHeight(model))
      }
    }
    .frame(width: HubClassicView.size.width, alignment: .topLeading)
    .background(HubClassicColor.bg)
  }

  /// „‹ Get started” (jedyny skrót okna: `cancelAction`, przycisk niczego nie zmienia).
  private var back: some View {
    Button { perform(.showList) } label: {
      HStack(spacing: 4) {
        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
        Text(HubCopy.back)
      }
    }
      .moButton(.quiet, size: .small)
      .keyboardShortcut(.cancelAction)
      .getStartedKeys(.hub(.showList))
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        back
        Spacer(minLength: 0)
        // Krok Connect na prośbę agenta: zdanie o wołającym w wierszu powrotu (ekran kroku ma stałą wysokość).
        if model.selected == .connect, let a = connectAsked {
          let (first, rest) = HubClassicNotice.split(a)
          (Text(first).font(HubClassicFont.ui(13, .semibold)).foregroundColor(HubClassicColor.tx)
            + Text(rest.isEmpty ? "" : " " + rest).font(HubClassicFont.ui(13)).foregroundColor(HubClassicColor.tx2))
            .lineLimit(2).multilineTextAlignment(.trailing).padding(.trailing, 6)
        }
      }
      .padding(.horizontal, 26).padding(.top, 14)
      if let p = model.problem {
        HubClassicNotice(text: p, mark: .warning).padding(.horizontal, 32).padding(.top, 10)
      }
      Group {
        if model.selected == .connect, let c = model.connect {
          ConnectView(screen: c, width: HubClassicView.size.width, horizontalPadding: 32,
                      perform: connectPerform, copy: copy, embedded: true, commandShown: connectCommandShown)
        } else if let s = model.screen {
          HubClassicScreen(screen: s, perform: perform)
        } else {
          Color.clear
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }
}

// MARK: - lista

struct HubChecklistView: View {
  let checklist: HubChecklist
  let perform: (HubAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(checklist.title).font(HubClassicFont.ui(18, .bold)).tracking(-0.2).foregroundStyle(HubClassicColor.tx)
      Text(checklist.sub).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.dim).padding(.top, 2)
      VStack(spacing: 0) {
        ForEach(Array(checklist.rows.enumerated()), id: \.element.id) { i, r in
          HubChecklistRowView(row: r, perform: perform)
          if i < checklist.rows.count - 1 { Rectangle().fill(HubClassicColor.line).frame(height: 1) }
        }
      }
      .padding(.top, 12)
      Rectangle().fill(HubClassicColor.line).frame(height: 1)
      HubWorkWithView(row: HubWorkWith.make(checklist)).padding(.top, 10)
      Rectangle().fill(HubClassicColor.line).frame(height: 1).padding(.top, 10)
      Text(checklist.footer).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.foot).padding(.top, 12)
    }
    .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 16)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

struct HubChecklistRowView: View {
  let row: HubChecklistRow
  let perform: (HubAction) -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      HubChecklistMark(mark: row.mark, next: row.next)
      VStack(alignment: .leading, spacing: 1) {
        Text(row.title).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx)
        Text(row.text).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim)
          .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        if let p = row.progress, p.active { HubInstallBar(fraction: p.fraction).padding(.top, 7) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(row.links) { l in
        Button { perform(l.action) } label: { Text(l.label) }.buttonStyle(HubRowButtonStyle(kind: .link))
          .getStartedKeys(.hub(l.action))
      }
      if let b = row.button {
        Button { perform(b.action) } label: { Text(b.label) }
          .buttonStyle(HubRowButtonStyle(kind: b.role == .primary ? .primary : .outline))
          .disabled(!b.enabled)
          .fullOutline(b.role != .primary)
          .getStartedKeys(.hub(b.action))
      }
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
    .onTapGesture { if row.opens { perform(.goTo(row.id)) } }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(row.title + ", " + row.text)
  }
}

/// Wiersz „Work with someone” pod listą: jedno zdanie i „Invite”. Gotowy, gdy pozycja Tailscale jest zrobiona
/// (zainstalowany i zalogowany); inaczej zdanie odsyła do tej pozycji, a przycisk jest nieaktywny.
struct HubWorkWith: Equatable {
  static let title = "Work with someone"
  static let ready = "Send one person an invite link and ask them questions from the notch."
  static let needsTailscale = "Send one person an invite link and ask them questions from the notch. First you need Tailscale, the item above."
  /// Lista pierwszego okna: Tailscale jest w zwiniętej sekcji „More”.
  static let needsTailscaleMore = "Send one person an invite link and ask them questions from the notch. First you need Tailscale, under More."
  static let button = "Invite"

  var text: String
  var enabled: Bool
  /// Tailscale gotowy: „Invite” zaprasza. Inaczej (lista pierwszego okna) przycisk prowadzi do pozycji Tailscale.
  var canInvite = false

  static func make(_ c: HubChecklist) -> HubWorkWith {
    let ok = c.rows.first { $0.id == .tailscale }?.mark == .done
    return HubWorkWith(text: ok ? ready : needsTailscale, enabled: ok, canInvite: ok)
  }

  /// Wiersz pod trzema krokami: bez Tailscale przycisk aktywny i prowadzi do pozycji Tailscale w „More”.
  static func make(tailscaleReady ok: Bool) -> HubWorkWith {
    HubWorkWith(text: ok ? ready : needsTailscaleMore, enabled: true, canInvite: ok)
  }

  /// „Invite”: Settings › Plugins › Multiplayer na części „Invite someone” (link z zaproszeniem).
  /// Testy podmieniają.
  static var open: () -> Void = {
    MultiplayerClassicView.pendingInvite = true
    _ = SettingsWindow.show(section: .multiplayer)
    MultiplayerClassicView.invite.send()
  }

  /// Klik w „Invite” (ta sama droga co przycisk widoku); nieaktywny nic nie robi, bez Tailscale — `showTailscale`.
  static func click(_ row: HubWorkWith, showTailscale: (() -> Void)? = nil) {
    guard row.enabled else { return }
    if row.canInvite { open() } else { showTailscale?() }
  }
}

struct HubWorkWithView: View {
  let row: HubWorkWith
  /// Lista pierwszego okna: „Invite” bez Tailscale rozwija „More” z pozycją Tailscale.
  var showTailscale: (() -> Void)?

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "person.2").font(.system(size: 11, weight: .semibold)).foregroundStyle(HubClassicColor.dim)
        .frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 1) {
        Text(HubWorkWith.title).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx)
        Text(row.text).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim)
          .lineLimit(3).fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button { HubWorkWith.click(row, showTailscale: showTailscale) } label: { Text(HubWorkWith.button) }
        .buttonStyle(HubRowButtonStyle(kind: .outline))
        .disabled(!row.enabled)
        .fullOutline(true)
        .getStartedKeys(row.canInvite ? .invite : .first(.showTailscale))
    }
    .padding(.vertical, 8)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(HubWorkWith.title + ", " + row.text)
  }
}

/// Znak pozycji: kremowe kółko z ciemnym ptaszkiem = zrobione, pomarańczowa obwódka z poświatą = następny krok, puste kółko =
/// do zrobienia, kreska w kółku = pominięte, łuk = w toku (kremowy, przy następnym kroku pomarańczowy).
struct HubChecklistMark: View {
  let mark: HubMark
  let next: Bool

  var body: some View {
    ZStack {
      switch mark {
      case .done:
        Circle().fill(HubClassicColor.done)
        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(HubClassicColor.tick)
      case .skipped:
        Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.5)
        Rectangle().fill(HubClassicColor.dim).frame(width: 8, height: 1.5)
      default:
        if next {
          Circle().fill(HubClassicColor.orange.opacity(0.18)).frame(width: 26, height: 26)
          Circle().fill(HubClassicColor.bg).frame(width: 20, height: 20)
          Circle().strokeBorder(HubClassicColor.orange, lineWidth: 1.5)
        } else {
          Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.5)
        }
        if mark == .progress {
          // Łuk w kremie jak pasek postępu; pomarańcz tylko przy następnym kroku.
          Circle().trim(from: 0, to: 0.6).stroke(next ? HubClassicColor.orange : HubClassicColor.progress,
                                                 style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .rotationEffect(.degrees(-90)).padding(0.75)
        }
      }
    }
    .frame(width: 20, height: 20)
    .opacity(mark == .off ? 0.5 : 1)
  }
}

/// Pasek postępu instalacji: z wartością przy pobieraniu, bez wartości (przesuwający się odcinek) przy sprawdzaniu podpisu
/// i kopiowaniu, żeby pełny pasek pobierania nie wyglądał jak koniec.
struct HubInstallBar: View {
  let fraction: Double?

  var body: some View {
    Group {
      if let fraction {
        GeometryReader { g in
          ZStack(alignment: .leading) {
            Capsule().fill(HubClassicColor.track)
            Capsule().fill(HubClassicColor.progress).frame(width: g.size.width * CGFloat(min(max(fraction, 0), 1)))
          }
        }
      } else {
        TimelineView(.animation) { t in
          GeometryReader { g in
            let phase = CGFloat(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4)
            let w = g.size.width * 0.3
            ZStack(alignment: .leading) {
              Capsule().fill(HubClassicColor.track)
              Capsule().fill(HubClassicColor.progress).frame(width: w).offset(x: (g.size.width + w) * phase - w)
            }
            .clipShape(Capsule())
          }
        }
      }
    }
    .frame(height: 5)
  }
}

/// Przycisk w wierszu listy: wypełniony kremowy z ciemnym tekstem przy następnym kroku, z obrysem przy pozostałych,
/// sam tekst przy „Skip” i „Cancel”.
struct HubRowButtonStyle: ButtonStyle {
  enum Kind { case primary, outline, link }
  let kind: Kind
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration c: Configuration) -> some View {
    let pressed = c.isPressed
    return c.label
      .font(HubClassicFont.ui(12.5, kind == .link ? .medium : .semibold))
      .foregroundStyle(kind == .primary ? HubClassicColor.primaryLabel : kind == .link ? HubClassicColor.dim : HubClassicColor.tx)
      .padding(.horizontal, kind == .link ? 4 : 13).padding(.vertical, 5)
      .background(Capsule().fill(kind == .primary ? HubClassicColor.primary : Color.clear))
      .overlay(Capsule().strokeBorder(kind == .outline ? HubClassicColor.border : Color.clear, lineWidth: 1))
      .opacity(enabled ? (pressed ? 0.8 : 1) : 0.35)
      .contentShape(Rectangle())
      .fixedSize()
  }
}
