// Klocki ekranów kroków okna „Get started”: ekran kroku z `HubScreen` (tytuł, zdanie, bloki, stopka z prawdziwymi
// przyciskami), znak stanu oraz elementy, których potrzebuje `ConnectView` (wiersz `OnbRow`, stan po prawej, przycisk
// w wierszu, pudełko polecenia z „Copy”, komunikat ze znakiem, arkusz „Show changes”). Wygląd listy kroków i Ustawień:
// kolory z `WindowTokens.Classic` (paleta wcięcia, czerń okna, karty jak pola Ustawień), krój systemowy (pismo
// maszynowe tylko w pudełku polecenia i w podglądzie zmian), kremowy znak „zrobione”, przełącznik jak w Ustawieniach,
// bez kafelków ikon, bez zieleni i bez legendy klawiszy. Bez stanu poza chwilowym „Copied”; przyciski z `MOButtonStyle`.
// Żaden przycisk okna nie jest domyślny (Enter niczego nie uruchamia); przycisk zgody albo zmiany na Macu nie bierze
// fokusu klawiatury (`getStartedKeys`, decyzja: `GetStartedKeys.takesKeyboardFocus`).
import MOCore
import SwiftUI

/// Obsługa klawiatury przycisku okna „Get started”: przycisk zgody albo zmiany na Macu nie bierze fokusu (Tab do niego
/// nie prowadzi, więc spacja go nie uruchomi); czytnik ekranu naciska go jak zwykły przycisk. Decyzja wyłącznie w
/// `GetStartedKeys.takesKeyboardFocus`; woła ją każdy przycisk i przełącznik okna.
struct GetStartedKeysModifier: ViewModifier {
  let press: GetStartedPress

  @ViewBuilder func body(content: Content) -> some View {
    if GetStartedKeys.takesKeyboardFocus(press) { content } else { content.focusable(false) }
  }
}

extension View {
  func getStartedKeys(_ press: GetStartedPress) -> some View { modifier(GetStartedKeysModifier(press: press)) }
}

/// Ikona odświeżenia z notki (`M20 12a8 8 0 1 1-2.4-5.7` + `M20 4.5v4h-4`).
struct OnbReload: Shape {
  func path(in r: CGRect) -> Path {
    let k = min(r.width, r.height) / 24
    var p = Path()
    p.addArc(center: CGPoint(x: r.minX + 12 * k, y: r.minY + 12 * k), radius: 8 * k, startAngle: .degrees(0),
             endAngle: .degrees(-45), clockwise: false)
    p.move(to: CGPoint(x: r.minX + 20 * k, y: r.minY + 4.5 * k))
    p.addLine(to: CGPoint(x: r.minX + 20 * k, y: r.minY + 8.5 * k))
    p.addLine(to: CGPoint(x: r.minX + 16 * k, y: r.minY + 8.5 * k))
    return p
  }
}

/// Przycisk w wierszu (`.btn.pri` / `.btn.sec`): wspólny `MOButtonStyle`, rozmiar mały (30 pt).
struct OnbSmallButton: View {
  let button: OnbButton
  let perform: (OnbAction) -> Void
  var labelOverride: String?

  var body: some View {
    Button { perform(button.action) } label: { Text(labelOverride ?? button.label) }
      .moButton(button.style == .primary ? .primary : .secondary, size: .small)
      .disabled(!button.enabled)
      .fullOutline(button.style != .primary)
      .getStartedKeys(.onb(button.action))
  }
}

/// Stan po prawej: kropka 7 pt + tekst 12 pt. Gotowe = krem (jak znak „zrobione” listy), czeka = bursztyn, błąd =
/// czerwień, reszta przygaszona.
struct OnbStatus: View {
  let text: String
  let tone: OnbTone
  let dot: Bool

  var body: some View {
    HStack(spacing: 6) {
      if dot { Circle().fill(HubClassicColor.tone(tone)).frame(width: 7, height: 7) }
      Text(text).font(HubClassicFont.ui(12, .medium)).foregroundStyle(tone == .ok ? HubClassicColor.tx : HubClassicColor.tone(tone))
    }
    .fixedSize()
  }
}

/// Szary znacznik obok tytułu (wersja `claude`): jak znaczek „beta” Ustawień, krój systemowy.
struct OnbChip: View {
  let text: String
  var body: some View {
    Text(text)
      .font(HubClassicFont.ui(11, .medium).monospacedDigit())
      .foregroundStyle(HubClassicColor.tx2)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .overlay(Capsule().strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
  }
}

/// Notka z ikoną (`.note`, 13 pt): odświeżenie przy „macOS may ask to quit and reopen”, znak informacji przy
/// zwykłej informacji (ekran bez wcięcia).
struct OnbNote: View {
  let text: String
  var info = false
  var body: some View {
    HStack(spacing: 8) {
      if info {
        Image(systemName: "info.circle").font(.system(size: 13, weight: .regular)).frame(width: 14, height: 14)
      } else {
        OnbReload().stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)).frame(width: 14, height: 14)
      }
      Text(text).font(HubClassicFont.ui(12)).lineSpacing(2)
    }
    .foregroundStyle(HubClassicColor.dim)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - wiersz

/// Wiersz jak na liście kroków: ikona 20 pt bez kafelka (przygaszona), tytuł 13 pt półgruby, opis 12 pt, prawa strona;
/// kreska u góry (i u dołu ostatniego).
struct OnbRowView: View {
  let row: OnbRow
  let perform: (OnbAction) -> Void

  var body: some View {
    HStack(spacing: 12) {
      OnbGlyph(icon: row.icon, size: 16, color: HubClassicColor.dim).frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text(row.title).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx)
          if let chip = row.chip { OnbChip(text: chip) }
        }
        Text(row.subtitle)
          .font(HubClassicFont.ui(12))
          .foregroundStyle(row.hint ? HubClassicColor.tx : HubClassicColor.dim)
          .lineSpacing(1)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      trailing
    }
    .padding(.vertical, 8)
    .opacity(row.look == .locked ? 0.4 : row.look == .skipped ? 0.55 : 1)
  }

  @ViewBuilder private var trailing: some View {
    switch row.trailing {
    case .none: EmptyView()
    case let .status(text, tone, dot): OnbStatus(text: text, tone: tone, dot: dot)
    case let .button(b): OnbSmallButton(button: b, perform: perform)
    }
  }
}

/// Lista wierszy z kreskami (`.rows`).
struct OnbRows: View {
  let rows: [OnbRow]
  let perform: (OnbAction) -> Void

  var body: some View {
    VStack(spacing: 0) {
      ForEach(rows) { r in
        HubClassicLine()
        OnbRowView(row: r, perform: perform)
      }
      if !rows.isEmpty { HubClassicLine() }
    }
  }
}

/// Przycisk „Copy”, który na chwilę mówi „Copied”.
struct OnbCopyButton: View {
  let text: String
  let perform: (OnbAction) -> Void
  @State private var copied = false

  var body: some View {
    OnbSmallButton(button: OnbButton("Copy", style: .secondary, action: .copy(text)), perform: { a in
      perform(a)
      copied = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }, labelOverride: copied ? "Copied" : nil)
  }
}

/// Pudełko polecenia: jedyne miejsce ekranu z pismem maszynowym (jak `ClassicCommandBox` okien klasycznych), z „Copy”.
struct HooksCommandBox: View {
  let command: String
  let perform: (OnbAction) -> Void

  var body: some View {
    HStack(spacing: 10) {
      Text(command)
        .font(HubClassicFont.command(12))
        .foregroundStyle(HubClassicColor.tx)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      // Obrys pigułki rysowany w całości (bez ucięcia przy krawędzi warstwy).
      OnbCopyButton(text: command, perform: perform)
    }
    .padding(.leading, 12)
    .padding([.trailing, .vertical], 8)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HubClassicColor.card))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
  }
}

/// Komunikat w karcie (jak `HubClassicNotice`): znak stanu wiersza okien klasycznych (krem = gotowe, bursztyn = czeka,
/// czerwień = błąd), pierwsze zdanie półgrube, reszta przygaszona.
struct HooksMessage: View {
  let message: OnbMessage
  let perform: (OnbAction) -> Void
  /// Stopień pisma (okno Get started: 13 pt — ostrzeżenie nie większe niż instrukcje nad nim).
  var size: CGFloat = 13

  private var mark: ClassicMark {
    switch message.tone {
    case .ok: return .done
    case .waiting: return .attention
    case .bad: return .error
    case .neutral: return .todo
    }
  }

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      ClassicMarkView(mark: mark)
      (Text(message.bold).font(HubClassicFont.ui(size, .semibold)).foregroundColor(HubClassicColor.tx)
        + Text(" " + message.text).font(HubClassicFont.ui(size)).foregroundColor(HubClassicColor.tx2))
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let b = message.button { OnbSmallButton(button: b, perform: perform) }
    }
    .padding(.vertical, 12).padding(.horizontal, 14)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HubClassicColor.card))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
  }
}

/// „Show changes”: treść z podglądu `hooks … --dry-run` i `agent-link install --dry-run` (tylko do przeczytania).
/// Tytuł zależy od treści: jeden plik = „Changes to <~ścieżka>”, kilka plików (np. polecenie i notka) = „Changes to
/// this Mac”.
struct DiffSheet: View {
  let diff: String
  let close: () -> Void

  /// Pliki z nagłówków treści: `=== <ścieżka> (…)` (agent-link, hooks) i `--- <ścieżka> · …` (diff hooków).
  static func title(for diff: String, home: String = NSHomeDirectory()) -> String {
    var paths: [String] = []
    for line in diff.split(separator: "\n", omittingEmptySubsequences: true) {
      var p: Substring
      if line.hasPrefix("=== ") { p = line.dropFirst(4); if let r = p.range(of: " (") { p = p[..<r.lowerBound] } }
      else if line.hasPrefix("--- ") { p = line.dropFirst(4); if let r = p.range(of: " · ") { p = p[..<r.lowerBound] } }
      else { continue }
      let path = String(p).trimmingCharacters(in: .whitespaces)
      if path.hasPrefix("/") || path.hasPrefix("~"), !paths.contains(path) { paths.append(path) }
    }
    return paths.count == 1 ? "Changes to " + ConnectPreview.tilde(paths[0], home: home) : "Changes to this Mac"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(verbatim: Self.title(for: diff)).font(HubClassicFont.ui(15, .semibold)).foregroundStyle(HubClassicColor.tx)
      ScrollView {
        Text(diff.isEmpty ? "No changes." : diff)
          .font(HubClassicFont.command(12))
          .foregroundStyle(HubClassicColor.tx2)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
      }
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(HubClassicColor.card))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
      HStack {
        Spacer()
        OnbSmallButton(button: OnbButton("Close", style: .secondary, action: .showChanges), perform: { _ in close() })
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding(24)
    .frame(width: 640, height: 420)
    .background(HubClassicColor.bg)
  }
}

// MARK: - ekran kroku

/// Znak stanu ekranu kroku, jak znak listy: kremowe kółko z ptaszkiem = zrobione, pierścień = do zrobienia, łuk = w toku,
/// kreska = pominięte, bursztyn = czeka na człowieka, pomarańczowa kropka = nowe („tu teraz”).
struct HubClassicMark: View {
  let mark: HubMark
  var small = false

  var body: some View {
    ZStack {
      switch mark {
      case .todo:
        Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.5).frame(width: 16, height: 16)
      case .progress:
        Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.5).frame(width: 16, height: 16)
        Circle().trim(from: 0, to: 0.6).stroke(HubClassicColor.progress, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
          .rotationEffect(.degrees(-90)).frame(width: 14.5, height: 14.5)
      case .done:
        Circle().fill(HubClassicColor.done).frame(width: 16, height: 16)
        Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(HubClassicColor.tick)
      case .skipped:
        Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.5).frame(width: 16, height: 16)
        Rectangle().fill(HubClassicColor.dim).frame(width: 7, height: 1.5)
      case .attention:
        Circle().fill(HubClassicColor.amber).frame(width: 7, height: 7)
      case .off:
        Circle().fill(HubClassicColor.ring).frame(width: 5, height: 5)
      case .new:
        Circle().fill(HubClassicColor.orange).frame(width: 6, height: 6)
      }
    }
    .frame(width: 20, height: 20)
  }
}

// MARK: - ekran kroku

struct HubClassicScreen: View {
  let screen: HubScreen
  let perform: (HubAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(alignment: screen.owl ? .center : .firstTextBaseline, spacing: screen.owl ? 14 : 10) {
            if screen.owl { GlaukaAdvisorHead(advisor: .host, size: 44, ring: 1.5) }
            Text(screen.title).font(HubClassicFont.ui(24, .semibold)).tracking(-0.3).foregroundStyle(HubClassicColor.tx)
              .fixedSize(horizontal: false, vertical: true)
            if let b = screen.badge {
              Text(b).font(HubClassicFont.ui(12, .medium)).foregroundStyle(screen.badgeAmber ? HubClassicColor.amber : HubClassicColor.dim)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .overlay(Capsule().strokeBorder(screen.badgeAmber ? HubClassicColor.amber.opacity(0.6) : HubClassicColor.cardLine, lineWidth: 1))
            }
          }
          if let l = screen.lead {
            Text(l).font(HubClassicFont.ui(15)).foregroundStyle(HubClassicColor.tx2).lineSpacing(3)
              .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
          }
          ForEach(Array(screen.blocks.enumerated()), id: \.offset) { _, b in
            HubClassicBlock(block: b, perform: perform).padding(.top, 16)
          }
        }
        .padding(.horizontal, 32).padding(.top, 40).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      footer.padding(.horizontal, 32).padding(.bottom, 24).padding(.top, 8)
    }
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        if let p = screen.primary {
          Button { perform(p.action) } label: { Text(p.label) }
            .moButton(.primary, arrow: p.arrow).disabled(!p.enabled).getStartedKeys(.hub(p.action))
        }
        ForEach(screen.secondary) { s in
          Button { perform(s.action) } label: { Text(s.label) }.moButton(.secondary, arrow: false).disabled(!s.enabled)
            .fullOutline().getStartedKeys(.hub(s.action))
        }
        Spacer(minLength: 0)
        ForEach(screen.links) { l in
          Button { perform(l.action) } label: { Text(l.label) }.moButton(.quiet, size: .small).disabled(!l.enabled)
            .getStartedKeys(.hub(l.action))
        }
      }
      if let s = screen.small {
        Text(s).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim)
      }
    }
  }
}

struct HubClassicBlock: View {
  let block: HubBlock
  let perform: (HubAction) -> Void

  var body: some View {
    switch block {
    case let .table(rows):
      VStack(alignment: .leading, spacing: 10) {
        ForEach(rows) { r in
          HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(r.label).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.dim).frame(width: 122, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(r.value).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx).fixedSize(horizontal: false, vertical: true)
                if let l = r.link {
                  Button { perform(l.action) } label: { Text(l.label).underline() }
                    .buttonStyle(.plain).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx2)
                    .getStartedKeys(.hub(l.action))
                }
              }
              if let s = r.sub { Text(s).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.tx2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
      .padding(14)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HubClassicColor.card))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
    case let .items(header, items):
      VStack(alignment: .leading, spacing: 0) {
        if let h = header {
          Text(h).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx2).padding(.bottom, 6)
        }
        ForEach(Array(items.enumerated()), id: \.offset) { i, it in
          if i > 0 { HubClassicLine() }
          HubClassicItem(item: it, perform: perform)
        }
      }
    case let .progress(label, done, total):
      VStack(alignment: .leading, spacing: 8) {
        GeometryReader { g in
          ZStack(alignment: .leading) {
            Capsule().fill(HubClassicColor.track)
            Capsule().fill(HubClassicColor.progress)
              .frame(width: total > 0 ? g.size.width * CGFloat(min(done, total)) / CGFloat(total) : 0)
          }
        }
        .frame(height: 5)
        Text(label).font(HubClassicFont.ui(13).monospacedDigit()).foregroundStyle(HubClassicColor.tx)
      }
    case let .note(t):
      Text(t).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    case let .message(t):
      HubClassicNotice(text: t, mark: .warning)
    case let .notice(t, m):
      HubClassicNotice(text: t, mark: m)
    case let .drum(list, item):
      HubClassicItem(item: item, perform: perform).accessibilityHint(list.map(\.name).joined(separator: ", "))
    case let .box(title, text, choices):
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(HubClassicFont.ui(15, .semibold)).foregroundStyle(HubClassicColor.tx)
        Text(text).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx2).fixedSize(horizontal: false, vertical: true)
        ForEach(choices) { c in
          Button { perform(c.action) } label: {
            // opis wyboru pod nazwą, w jednej linii.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              ZStack {
                Circle().stroke(c.selected ? HubClassicColor.tx : HubClassicColor.ring, lineWidth: 1.4).frame(width: 14, height: 14)
                if c.selected { Circle().fill(HubClassicColor.tx).frame(width: 7, height: 7) }
              }
              .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
              VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(HubClassicFont.ui(13, .medium)).foregroundStyle(HubClassicColor.tx)
                Text(c.text).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx2).lineLimit(1).fixedSize()
              }
              Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain).padding(.top, 2)
          .getStartedKeys(.hub(c.action))
        }
      }
      .padding(14)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HubClassicColor.card))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
    case let .example(label, text):
      HStack(spacing: 10) {
        Text(label).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx2)
        Text(text).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx)
          .padding(.horizontal, 8).padding(.vertical, 4)
          .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(HubClassicColor.card))
          .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
      }
    }
  }
}

struct HubClassicItem: View {
  let item: HubItem
  let perform: (HubAction) -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      if let n = item.number {
        Text("\(n)").font(HubClassicFont.ui(11, .semibold).monospacedDigit()).foregroundStyle(HubClassicColor.tx2)
          .frame(width: 20, height: 20).overlay(Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.5))
      } else if let a = item.advisor {
        GlaukaAdvisorHead(advisor: a, size: 28, ring: 1.5)
      } else if let m = item.mark { HubClassicMark(mark: m) }
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(item.title).font(HubClassicFont.ui(14, item.weight == .regular ? .regular : item.weight == .semibold ? .semibold : .medium)).foregroundStyle(HubClassicColor.tx).fixedSize(horizontal: false, vertical: true)
          if let t = item.tag {
            Text(t).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.dim)
          }
        }
        if let t = item.text {
          Text(t).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.tx2).fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let t = item.trailing {
        Text(t).font(HubClassicFont.ui(12, item.trailingOK ? .medium : .regular))
          .foregroundStyle(item.trailingOK ? HubClassicColor.tx : HubClassicColor.dim)
          .multilineTextAlignment(.trailing).fixedSize()
      }
      if let on = item.toggle {
        HubClassicSwitch(on: on, press: item.toggleAction.map { .hub($0) } ?? .view) {
          if let a = item.toggleAction { perform(a) }
        }
      }
      if let b = item.button {
        Button { perform(b.action) } label: { Text(b.label) }
          .moButton(b.role == .primary ? .primary : b.role == .quiet ? .quiet : .secondary, size: .small, arrow: false)
          .disabled(!b.enabled)
          .fullOutline(b.role == .secondary)
          .getStartedKeys(.hub(b.action))
      }
    }
    .padding(.vertical, 10)
    .opacity(item.dimmed ? 0.5 : 1)
  }
}

/// Komunikat w karcie: tło i obrys pola Ustawień, promień 8, odstęp 12/14; pierwsze zdanie półgrube, reszta 13 pt.
/// Bursztynowa kropka tylko przy błędzie albo ostrzeżeniu, puste kółko przy „Nothing to read yet” i „Skipped”.
struct HubClassicNotice: View {
  let text: String
  let mark: HubNoticeMark

  static func split(_ t: String) -> (String, String) {
    guard let r = t.range(of: ". ") else { return (t, "") }
    return (String(t[..<r.upperBound]).trimmingCharacters(in: .whitespaces), String(t[r.upperBound...]))
  }

  var body: some View {
    let (first, rest) = HubClassicNotice.split(text)
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      switch mark {
      case .warning: Circle().fill(HubClassicColor.amber).frame(width: 7, height: 7)
      case .empty: Circle().strokeBorder(HubClassicColor.ring, lineWidth: 1.2).frame(width: 8, height: 8)
      case .none: EmptyView()
      }
      (Text(first).font(HubClassicFont.ui(13, .semibold)).foregroundColor(HubClassicColor.tx)
        + Text(rest.isEmpty ? "" : " " + rest).font(HubClassicFont.ui(13)).foregroundColor(HubClassicColor.tx2))
        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.vertical, 12).padding(.horizontal, 14)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(HubClassicColor.card))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(HubClassicColor.cardLine, lineWidth: 1))
  }
}

/// Linia między wierszami (jak na liście kroków).
struct HubClassicLine: View {
  var body: some View { Rectangle().fill(HubClassicColor.line).frame(height: 1) }
}

/// Przełącznik jak w Ustawieniach (`SettingsSwitchStyle`): jeden klik zmienia, stan podaje model; przełącznik zmiany
/// bez fokusu klawiatury (`press`).
struct HubClassicSwitch: View {
  let on: Bool
  var enabled = true
  let press: GetStartedPress
  let toggle: () -> Void

  var body: some View {
    Toggle("", isOn: Binding(get: { on }, set: { _ in toggle() }))
      .labelsHidden()
      .toggleStyle(SettingsSwitchStyle())
      .disabled(!enabled)
      .getStartedKeys(press)
  }
}
