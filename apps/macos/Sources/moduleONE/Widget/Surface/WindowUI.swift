// Części okien aplikacji w języku powierzchni: czarna kolumna okna i nagłówek z `esc` w lewym górnym rogu. Wartości z
// `WindowTokens` i `WindowHeader` (MOCore). Bez obrysów i ramek: jedyne wypełnienie w środku to wiersz z fokusem.
import MOCore
import SwiftUI

extension View {
  /// Czarna kolumna okna: wnętrze 8 / 14 / 10 / 14, szerokość 360, promień 14, bez obrysu, cień 0 / 10 / 28 22%.
  func windowChrome() -> some View {
    padding(EdgeInsets(top: WindowTokens.insetTop, leading: WindowTokens.insetSide,
                       bottom: WindowTokens.insetBottom, trailing: WindowTokens.insetSide))
      .frame(width: WindowTokens.column, alignment: .leading)
      .background(SurfaceUI.shape().fill(SurfaceUI.fill))
      .shadow(color: .black.opacity(WindowTokens.shadowAlpha), radius: WindowTokens.shadowBlur / 2, y: WindowTokens.shadowY)
  }
}

/// Nagłówek okna, 22 pt: `esc` (zamyka albo wraca), droga ekranu (nazwy 600 `text`, `›` `muted`), po prawej wartość
/// (`value`) albo własna treść. `esc` i nazwy nadrzędne są klikalne, ale nie są przyciskami z fokusem klawiatury: Tab,
/// spacja i Enter nigdy ich nie uruchamiają. Klik w nazwę nadrzędną idzie do `path` z jej indeksem (0 = nazwa okna);
/// bez `path` robi to samo co `esc`.
struct WindowHeaderRow<Trailing: View>: View {
  let header: WindowHeader
  let esc: (WindowHeader.Esc) -> Void
  var path: ((Int) -> Void)?
  @ViewBuilder var trailing: Trailing

  init(header: WindowHeader, esc: @escaping (WindowHeader.Esc) -> Void, path: ((Int) -> Void)? = nil,
       @ViewBuilder trailing: () -> Trailing) {
    self.header = header
    self.esc = esc
    self.path = path
    self.trailing = trailing()
  }

  var body: some View {
    HStack(spacing: 0) {
      Text(verbatim: WindowHeader.escKey).font(SurfaceUI.key(.medium)).foregroundStyle(SurfaceUI.text)
        .frame(width: WindowHeader.escHit.width, height: WindowHeader.escHit.height, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { esc(header.esc) }
        .help(header.escWord)
        .accessibilityElement()
        .accessibilityLabel(header.escWord)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { esc(header.esc) }
      // Droga ma pierwszeństwo przed wartością po prawej.
      names.lineLimit(1).truncationMode(.tail).layoutPriority(1)
      Spacer(minLength: SurfaceTokens.dotToName)
      trailing
    }
    .frame(height: WindowTokens.rowHeight)
  }

  private var names: some View {
    HStack(spacing: 0) {
      ForEach(Array(header.path.enumerated()), id: \.offset) { i, name in
        if i > 0 { Text(verbatim: WindowHeader.separator).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted) }
        if i < header.path.count - 1 {
          SurfaceName(text: name)
            .contentShape(Rectangle())
            .onTapGesture { if let path { path(i) } else { esc(.back) } }
            .accessibilityAddTraits(.isButton)
        } else {
          SurfaceName(text: name)
        }
      }
    }
  }
}

extension WindowHeaderRow where Trailing == WindowHeaderValue {
  /// Nagłówek z wartością po prawej (`header.value`).
  init(header: WindowHeader, esc: @escaping (WindowHeader.Esc) -> Void, path: ((Int) -> Void)? = nil) {
    self.init(header: header, esc: esc, path: path) { WindowHeaderValue(text: header.value) }
  }
}

/// Wartość po prawej w nagłówku okna; pusta = nic.
struct WindowHeaderValue: View {
  let text: String
  var body: some View {
    if !text.isEmpty {
      Text(verbatim: text).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).truncationMode(.tail)
    }
  }
}
