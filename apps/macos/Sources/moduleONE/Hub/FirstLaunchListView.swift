// Lista okna „Get started” dla pierwszego uruchomienia: trzy kroki w stałej kolejności z licznikiem „N of 3 done.”
// („Start modularOS”, „Connect your agents”, „Start your first agent”), pod nimi wiersz „Work with someone”, niżej
// zwinięta sekcja „More” (Learn, Review, Obsidian, Tailscale, naprawa). Przed końcem sprawdzania tego Maca okno pokazuje
// „Checking this Mac…” z paskiem bez wartości. Wygląd okna klasycznego (tokeny `WindowTokens.Classic`, przyciski
// wiersza jak na dawnej liście): kremowy znak = zrobione, pomarańczowa obwódka = następny krok, bursztyn = błąd.
// Widok bez własnego stanu; akcje wracają jako `FirstLaunchAction`. „Start” (usługa) i inne przyciski zmiany na Macu
// nie biorą fokusu klawiatury (`GetStartedKeys.takesKeyboardFocus`); żaden przycisk listy nie jest domyślny. Na dole
// linia informacji o raportach z odnośnikiem do Settings › About (gdy budowa zbiera i informacji nie pokazano).
import MOCore
import SwiftUI

struct FirstLaunchListView: View {
  let list: FirstLaunchList
  let perform: (FirstLaunchAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(list.title).font(HubClassicFont.ui(18, .bold)).tracking(-0.2).foregroundStyle(HubClassicColor.tx)
      if list.checking {
        checking
      } else {
        content
      }
    }
    .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 16)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private var checking: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(HubCopy.checking).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.dim).padding(.top, 2)
      HubInstallBar(fraction: nil).padding(.top, 14).padding(.bottom, 8)
    }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(list.sub).font(HubClassicFont.ui(13)).foregroundStyle(HubClassicColor.dim)
        Spacer(minLength: 0)
        Button { perform(.howItWorks) } label: {
          HStack(spacing: 4) {
            Image(systemName: "play.circle").font(.system(size: 11, weight: .semibold))
            Text(HowItWorksCopy.link)
          }
        }
        .buttonStyle(HubRowButtonStyle(kind: .link))
        .getStartedKeys(.first(.howItWorks))
        .accessibilityLabel(HowItWorksCopy.link)
      }
      .padding(.top, 2)
      if let r = list.requirement {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Image(systemName: "info.circle").font(.system(size: 11, weight: .semibold))
          Text(r).fixedSize(horizontal: false, vertical: true)
        }
        .font(HubClassicFont.ui(12.5)).foregroundStyle(HubClassicColor.tx).padding(.top, 8)
      }
      VStack(spacing: 0) {
        ForEach(Array(list.steps.enumerated()), id: \.element.id) { i, r in
          FirstLaunchRowView(row: r, perform: perform)
          if i < list.steps.count - 1 { Rectangle().fill(HubClassicColor.line).frame(height: 1) }
        }
      }
      .padding(.top, 12)
      Rectangle().fill(HubClassicColor.line).frame(height: 1)
      HubWorkWithView(row: HubWorkWith.make(tailscaleReady: list.tailscaleReady),
                      showTailscale: { perform(.showTailscale) }).padding(.top, 10)
      Rectangle().fill(HubClassicColor.line).frame(height: 1).padding(.top, 10)
      moreHeader.padding(.top, 4)
      if list.moreOpen {
        VStack(spacing: 0) {
          ForEach(Array(list.more.enumerated()), id: \.element.id) { i, r in
            FirstLaunchRowView(row: r, perform: perform)
            if i < list.more.count - 1 { Rectangle().fill(HubClassicColor.line).frame(height: 1) }
          }
        }
        .padding(.leading, 4)
      }
      Rectangle().fill(HubClassicColor.line).frame(height: 1).padding(.top, 4)
      Text(list.footer).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.foot).padding(.top, 12)
      if let r = list.reports { reportsLine(r).padding(.top, 6) }
    }
  }

  /// Linia informacji o raportach: jedno zdanie i odnośnik do przełącznika w Settings › About.
  private func reportsLine(_ r: FirstLaunchReportsLine) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(r.text).font(HubClassicFont.ui(12)).foregroundStyle(HubClassicColor.foot)
        .fixedSize(horizontal: false, vertical: true)
      Button { perform(r.link.action) } label: { Text(r.link.label) }
        .buttonStyle(HubRowButtonStyle(kind: .link))
        .padding(.leading, -4)                                   // tekst odnośnika w linii ze zdaniem nad nim
        .getStartedKeys(.first(r.link.action))
        .accessibilityLabel(r.link.label)
    }
  }

  /// „More” z daszkiem: klik rozwija i zwija sekcję.
  private var moreHeader: some View {
    Button { perform(.toggleMore) } label: {
      HStack(spacing: 6) {
        Text(HubCopy.more).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx)
        Image(systemName: list.moreOpen ? "chevron.up" : "chevron.down")
          .font(.system(size: 10, weight: .semibold)).foregroundStyle(HubClassicColor.dim)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .getStartedKeys(.first(.toggleMore))
    .accessibilityLabel(HubCopy.more)
  }
}

struct FirstLaunchRowView: View {
  let row: FirstLaunchRow
  let perform: (FirstLaunchAction) -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      if let icon = row.icon {
        Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(HubClassicColor.dim)
          .frame(width: 20, height: 20)
      } else if row.error || row.mark == .attention {
        FirstLaunchAlertMark()
      } else {
        HubChecklistMark(mark: row.mark, next: row.next)
      }
      VStack(alignment: .leading, spacing: 1) {
        Text(row.title).font(HubClassicFont.ui(13, .semibold)).foregroundStyle(HubClassicColor.tx)
          .opacity(row.mark == .off && row.icon == nil ? 0.6 : 1)
        Text(row.text).font(HubClassicFont.ui(12)).foregroundStyle(row.error ? HubClassicColor.tx : HubClassicColor.dim)
          .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        if let p = row.progress, p.active { HubInstallBar(fraction: p.fraction).padding(.top, 7) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(row.links) { l in
        Button { perform(l.action) } label: { Text(l.label) }.buttonStyle(HubRowButtonStyle(kind: .link))
          .getStartedKeys(.first(l.action))
      }
      if let b = row.button {
        Button { perform(b.action) } label: { Text(b.label) }
          .buttonStyle(HubRowButtonStyle(kind: b.primary ? .primary : .outline))
          .disabled(!b.enabled)
          .fullOutline(!b.primary)
          .getStartedKeys(.first(b.action))
      }
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
    .onTapGesture { if let a = row.opens { perform(a) } }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(row.title + ", " + row.text)
  }
}

/// Bursztynowy znak przy wierszu, który czeka na człowieka albo nie wyszedł.
struct FirstLaunchAlertMark: View {
  var body: some View {
    ZStack {
      Circle().strokeBorder(WidgetTokens.amber.color, lineWidth: 1.5)
      Text("!").font(.system(size: 11, weight: .bold)).foregroundStyle(WidgetTokens.amber.color)
    }
    .frame(width: 20, height: 20)
  }
}
