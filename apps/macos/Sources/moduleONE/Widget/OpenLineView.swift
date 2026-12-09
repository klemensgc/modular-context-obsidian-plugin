// Rozłożona karta pod wcięciem: karta R2 (`R2CardView`: pytanie z kaflami opcji, zgoda z całym poleceniem i pigułkami
// Allow / Deny, krój zwykły; maszynowy tylko dla polecenia i liczników) i pod nią linia klawiszy, ale tylko przy
// włączonym ustawieniu „Show keyboard hints” (`WidgetLinesBody.hints`). Bez niej skróty działają dalej po cichu.
// `Allow` tylko przy całym poleceniu na karcie; inaczej w jego miejscu `Open terminal`. Zgoda Codexa dla polecenia
// uciętego przez usługę: bez `Allow`, „Open terminal” i `Deny`, a w miejscu polecenia „Command too long to show,
// answer in Codex”. Treść i trasy klawiszy: `MOCore/Widget/WidgetOpenCard.swift`; geometria: `R2CardLayout`.
// Pytanie aplikacji (`appAsk`, „modularOS asks”): `AppAskCardView` z tekstami z `AppAskFace`, bez linii klawiszy;
// jedyna droga odpowiedzi to kliknięcie w przycisk albo „Not now” (`WidgetController.appAskTap`).
import AppKit
import MOCore
import SwiftUI

private typealias L = WidgetLineLayout

struct OpenLineView: View {
  let open: WidgetOpenLine
  var recording = false
  /// Wiersz głosu w trakcie dyktowania: częściowa transkrypcja albo notka mikrofonu (tor głosu).
  var voiceLine: String?
  /// Legendy klawiszy włączone w ustawieniach: pod kartą linia klawiszy.
  var hints = false
  /// Dodatek dyktowania włączony: dyktowanie odpowiedzi w karcie i w linii klawiszy.
  var dictation = false
  /// Karta stoi w liście (najpilniejszy): odstępy 4 pt nad i pod nią, bez linii klawiszy.
  var inList = false
  var animate = true
  let actions: WidgetActions
  /// Wybór wielokrotny (tylko UI do wysłania).
  @State private var picked: Set<Int> = []
  /// Fokus klawiatury skorupy: linia klawiszy jasna tylko przy nim (bez niego jej pozycje dalej są przyciskami).
  @ObservedObject private var keys = WidgetKeyFocus.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if case .appAsk = open.content, let face = open.ask {
        AppAskCardView(face: face, geometry: open.card) { WidgetController.shared.appAskTap(face.id, $0) }
      } else {
        R2CardView(open: open, recording: recording, voiceLine: voiceLine, animate: animate, actions: actions,
                   picked: $picked)
        if hints && !inList { keyLine.padding(.horizontal, SurfaceTokens.rowEdge - R2CardLayout.inset) }
      }
    }
    .padding(.top, inList ? L.inlineCardGap : L.cardPadTop)
    .padding(.bottom, inList ? L.inlineCardGap : L.cardPadBottom)
    .padding(.horizontal, R2CardLayout.inset)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  /// Jedna droga dla klawisza i kliku w pozycję linii klawiszy albo przycisk karty: akcja z `WidgetOpenCard.route` →
  /// te same akcje co dotąd (w kontrolerze z tym samym uzbrojeniem). Pytanie i zgoda niosą id z karty na ekranie.
  static func perform(_ a: WidgetOpenCard.Action, open: WidgetOpenLine, picked: [Int], actions: WidgetActions) {
    // Pytanie aplikacji: żadna akcja klawisza ani linii klawiszy (odpowiedź tylko przyciskiem karty).
    if case .appAsk = open.content { return }
    let row = open.row
    switch (a, open.content) {
    case (.terminal, _): actions.focus(row.id)
    case (.later, _): actions.openHeader()
    case let (.option(i), .question(q)): actions.answerOption(row.id, [i], q.requestId)
    case let (.sendPicked, .question(q)) where !picked.isEmpty: actions.answerOption(row.id, picked, q.requestId)
    // Dyktowanie odpowiedzi tylko z dodatkiem dyktowania (karta bez niego nie ma mikrofonu, klawisz nic nie robi).
    case let (.speak, .question(q)) where open.card.dictation: actions.answerVoice(row.id, q.requestId)
    case let (.allow, .permission(p)): actions.permission(row.id, true, p.requestId)
    case let (.deny, .permission(p)): actions.permission(row.id, false, p.requestId)
    default: break
    }
  }

  /// Polecenie zgody tak, jak stoi na karcie: wiersze z MOCore po pomiarze krojem treści (`WidgetOpenCard.verified`).
  /// Wiersz szerszy od miejsca odbiera `Allow`. Ta sama decyzja dla przycisku, linii klawiszy i klawisza.
  static func shownCommand(_ open: WidgetOpenLine) -> WidgetOpenCard.Command? {
    open.command.map { WidgetOpenCard.verified($0, measure: SurfaceUI.textWidth) }
  }

  /// Linia klawiszy (tylko z legendami): znaki klawiszy tylko przy fokusie klawiatury skorupy.
  private var hintsLine: WidgetOpenCard.Hints {
    var h = WidgetOpenCard.hints(open, command: Self.shownCommand(open), picked: picked.count, recording: recording,
                                 voiceLine: voiceLine, keyed: keys.keyed)
    if !open.card.dictation {
      h.line = GlaukaKeyLine(h.line.left.filter { $0.word != "speak" }, h.line.right.filter { $0.word != "speak" })
    }
    return h
  }

  private func run(_ k: GlaukaSurface.Key) {
    let h = hintsLine
    let a = WidgetOpenCard.route(h.name(k), open: open, command: Self.shownCommand(open), picked: picked.count)
    Self.perform(a, open: open, picked: picked.sorted(), actions: actions)
  }

  private var keyLine: some View {
    SurfaceKeyLine(line: hintsLine.line, focused: keys.keyed) { run($0) }
      .padding(.top, SurfaceTokens.keyLineTop)
  }
}

/// Karta pytania aplikacji: nagłówek (kropka, nazwa wiersza, „modularOS asks”, odliczanie), zdanie o wołającym, treść
/// karty z listy operacji w całości, szary wiersz folderu (stała etykieta „Folder”, nazwa krojem maszynowym) i rząd
/// z cichym zdaniem o czekających agentach po lewej, „Not now” i jednym przyciskiem (karta aplikacji może mieć drugi,
/// np. „Set up with Claude”, z tą samą przerwą). Przyciski nie biorą fokusu i nie
/// mają skrótów; przed przerwą przygaszony jest tylko przycisk zgody („Not now” działa od razu), a kliknięcie i tak
/// sprawdza `AppAskDesk`.
struct AppAskCardView: View {
  let face: AppAskFace
  let geometry: WidgetCardGeometry
  let tap: (AppAskChoice) -> Void

  private typealias C = R2CardLayout

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        WidgetDotView(hue: face.hue, dimmed: false).frame(width: 9)
        Text(verbatim: face.name).font(R2UI.text(14, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1)
          .layoutPriority(1)
        Text(verbatim: AppAskFace.stateWord).font(R2UI.text(13, .medium)).foregroundStyle(WidgetUI.amber).lineLimit(1)
        Spacer(minLength: 6)
        Text(verbatim: face.expires).font(R2UI.counter())
          .foregroundStyle(face.expiresAmber ? WidgetUI.amber : WidgetUI.dim).fixedSize()
      }
      .padding(.horizontal, C.pad)
      .frame(height: C.header)
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: face.sentence).font(R2UI.text(15, .medium)).foregroundStyle(WidgetUI.tx)
          .fixedSize(horizontal: false, vertical: true)
          .frame(height: C.questionLine * CGFloat(max(1, geometry.questionLines)), alignment: .topLeading)
        // Karta bez treści (np. „Choose folder…”): samo zdanie, bez pustego wiersza treści.
        if !face.card.isEmpty {
          Color.clear.frame(height: C.askSentenceGap)
          Text(verbatim: face.card).font(R2UI.text(13)).foregroundStyle(WidgetUI.tx2)
            .lineSpacing(C.askCardLine - 15.5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: C.askCardLine * CGFloat(max(1, geometry.commandLines)), alignment: .topLeading)
        }
        if let f = face.folder {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: face.folderLabel).font(R2UI.text(13)).foregroundStyle(WidgetUI.dim)
            Text(verbatim: f).font(R2UI.counter()).foregroundStyle(WidgetUI.dim)
          }
          .lineLimit(1)
          .frame(height: C.askFolderLine, alignment: .bottomLeading)
        }
        Color.clear.frame(height: C.gap)
        HStack(spacing: 12) {
          // Trzy przyciski karty aplikacji zajmują cały rząd: bez cichego zdania o czekających (nie zmieściłoby się).
          if let w = face.waiting, face.second == nil {
            Text(verbatim: w).font(R2UI.text(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
          }
          Spacer(minLength: 0)
          Button { tap(.notNow) } label: {
            Text(verbatim: face.notNow).font(R2UI.text(13)).foregroundStyle(WidgetUI.dim).fixedSize()
          }
          .buttonStyle(.plain)
          .focusable(false)
          .accessibilityLabel(face.notNow)
          if let second = face.second {
            Button(second) { tap(.second) }
              .moButton(.secondary, size: .small, arrow: false)
              .focusable(false)
              .opacity(face.armed ? 1 : 0.45)
              .accessibilityLabel(second)
          }
          Button(face.button) { tap(.button) }
            .moButton(.primary, size: .small, arrow: false)
            .focusable(false)
            .opacity(face.armed ? 1 : 0.45)
            .accessibilityLabel(face.button)
        }
        .frame(height: C.action)
      }
      .frame(height: geometry.body, alignment: .top)
      .padding(.horizontal, C.pad)
      .padding(.bottom, C.pad)
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: C.radius, style: .continuous).fill(WidgetUI.card))
    .overlay(RoundedRectangle(cornerRadius: C.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
  }
}

/// Przycisk decyzji 28 pt (połowa rzędu): tytuł mono 12 półgruby po lewej, skrót mono 11 po prawej (nil = bez skrótu,
/// gdy klawisze do karty nie trafiają; wymiary te same). Jasny (tło `tx`, tekst czarny) albo ciemny (tło podświetlenia,
/// tekst `tx`), bez obrysów.
struct DecisionButton: View {
  let title: String
  let key: String?
  let filled: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: SurfaceTokens.keyWordGap) {
        Text(verbatim: title).font(SurfaceUI.body(.semibold)).lineLimit(1)
          .foregroundStyle(filled ? SurfaceUI.fill : SurfaceUI.text)
        Spacer(minLength: 0)
        if let key {
          Text(verbatim: key).font(SurfaceUI.key(.medium)).lineLimit(1).fixedSize()
            .foregroundStyle(filled ? SurfaceUI.fill.opacity(SurfaceTokens.buttonKeyAlpha) : SurfaceUI.value)
        }
      }
      .padding(.horizontal, SurfaceTokens.buttonPad)
      .frame(maxWidth: .infinity)
      .frame(height: SurfaceTokens.buttonHeight)
      .background(RoundedRectangle(cornerRadius: SurfaceTokens.buttonRadius, style: .continuous)
        .fill(filled ? SurfaceUI.text : SurfaceUI.highlight))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// Czy skorupa ma teraz fokus klawiatury (ustawia `WidgetController` przy wzięciu i oddaniu). Wątek główny.
final class WidgetKeyFocus: ObservableObject {
  static let shared = WidgetKeyFocus()
  @Published var keyed = false
}

/// Klawisz przy fokusie skorupy → ta sama trasa co klik w linię klawiszy (`WidgetOpenCard.route`) i te same akcje
/// (`OpenLineView.perform`). Powtórzenie przytrzymanego klawisza nic nie robi; bez rozłożonej karty klawisz przepada.
enum OpenLineKeys {
  static func handle(_ e: NSEvent, open: WidgetOpenLine?, actions: WidgetActions) -> Bool {
    guard e.type == .keyDown, let open,
          let name = WidgetOpenCard.keyName(keyCode: e.keyCode, command: e.modifierFlags.contains(.command)) else { return false }
    let a = WidgetOpenCard.route(name, open: open, command: OpenLineView.shownCommand(open), isRepeat: e.isARepeat)
    OpenLineView.perform(a, open: open, picked: [], actions: actions)
    return a != .none
  }
}
