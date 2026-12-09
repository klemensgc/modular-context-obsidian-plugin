// Pudełko polecenia i zwijane „Show details” okien klasycznych. Pudełko to jedyne miejsce z pismem maszynowym: polecenia,
// kody wyjścia i wyjście poleceń w całości (zawijane, zaznaczalne), z przyciskiem „Copy”. „Show details” tylko rozwija
// i zwija pudełko: rozwinięcie niczego nie uruchamia i niczego nie kopiuje. Kolory z `WindowTokens.Classic`.
import MOCore
import SwiftUI

/// Pudełko z poleceniem albo szczegółami. `copy` = przycisk „Copy” (nil: bez przycisku).
struct ClassicCommandBox: View {
  let text: String
  var copyLabel = SetupCopy.Classic.copy
  var copy: ((String) -> Void)?

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Text(verbatim: text).font(ClassicUI.command()).foregroundStyle(ClassicUI.text)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let copy {
        Button { copy(text) } label: { Text(verbatim: copyLabel) }
          .moButton(.secondary, size: .small, arrow: false)
          .fixedSize()
          .fullOutline()
          .accessibilityLabel(copyLabel)
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ClassicUI.control))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ClassicUI.controlLine, lineWidth: 1))
  }
}

/// Zwinięte szczegóły: „Show details” rozwija pudełko z tekstem (i „Copy”), „Hide details” zwija.
struct ClassicDetails: View {
  let text: String
  var showLabel = SetupCopy.Classic.showDetails
  var hideLabel = SetupCopy.Classic.hideDetails
  var copy: ((String) -> Void)?
  /// Rozwinięte od razu (uprząż kadrów).
  var initiallyOpen = false
  @State private var open: Bool?

  private var isOpen: Bool { open ?? initiallyOpen }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ClassicDetailsToggle(open: isOpen, showLabel: showLabel, hideLabel: hideLabel) { open = !isOpen }
      if isOpen { ClassicCommandBox(text: text, copy: copy) }
    }
  }
}

/// Sam przełącznik „Show details” / „Hide details” (cichy tekst ze strzałką).
struct ClassicDetailsToggle: View {
  let open: Bool
  var showLabel = SetupCopy.Classic.showDetails
  var hideLabel = SetupCopy.Classic.hideDetails
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 4) {
        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
        Text(verbatim: open ? hideLabel : showLabel)
      }
    }
    .moButton(.quiet, size: .small, arrow: false)
    .fixedSize()
    .accessibilityLabel(open ? hideLabel : showLabel)
  }
}
