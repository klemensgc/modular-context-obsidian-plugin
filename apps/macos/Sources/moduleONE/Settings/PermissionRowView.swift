// Wspólny wzór prośby o uprawnienie macOS w wyglądzie okien klasycznych (jak Ustawienia): wiersz z nazwą, jednym
// zdaniem celu i przyciskiem po prawej („Allow”, „Open Settings” albo „Reopen modularOS”); nadane uprawnienie szarzeje
// do „Allowed” bez przycisku. Arkusz: nagłówek, zdanie „macOS asks once for each…”, wiersze rozdzielone linią, na dole
// „Not now” (cichy) i „Done” (główny, zawsze aktywny). Model i teksty: `PermissionSheetModel`, `PermissionCopy` (MOCore).
import MOCore
import SwiftUI

/// Co robią przyciski wiersza i stopki; wykonawca należy do okna, które pokazuje arkusz.
struct PermissionRowActions {
  var allow: (String) -> Void = { _ in }
  var openSettings: (String) -> Void = { _ in }
  var reopen: (String) -> Void = { _ in }

  func run(_ action: PermissionRowAction, id: String) {
    switch action {
    case .allow: allow(id)
    case .openSettings: openSettings(id)
    case .reopen: reopen(id)
    }
  }
}

/// Jeden wiersz prośby o uprawnienie.
struct PermissionRowView: View {
  let row: PermissionRowModel
  let actions: PermissionRowActions
  typealias UI = SettingsClassicUI

  var body: some View {
    HStack(alignment: .center, spacing: WindowTokens.Classic.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: row.title).font(UI.body(.semibold))
          .foregroundStyle(row.state == .allowed ? UI.muted : UI.text)
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: row.why).font(UI.help()).foregroundStyle(UI.muted)
          .fixedSize(horizontal: false, vertical: true)
        if let l = row.stateLine {
          Text(verbatim: l).font(UI.help()).foregroundStyle(row.state == .denied ? SurfaceUI.waiting : UI.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let a = row.action, let t = row.actionTitle {
        Button { actions.run(a, id: row.id) } label: { Text(verbatim: t) }
          .moButton(a == .allow ? .primary : .secondary, size: .small, arrow: false)
          .fixedSize()
          .fullOutline(a != .allow)
          .accessibilityLabel("\(t): \(row.title)")
      } else if let t = row.trailingText {
        Text(verbatim: t).font(UI.body()).foregroundStyle(UI.muted)
      }
    }
    .padding(.vertical, WindowTokens.Classic.rowPad + 2)
    .accessibilityElement(children: .contain)
  }
}

/// Wiersze rozdzielone linią (bez linii nad pierwszym i pod ostatnim), jak strona Ustawień.
struct PermissionRowsView: View {
  let rows: [PermissionRowModel]
  let actions: PermissionRowActions

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
        if i > 0 { Rectangle().fill(SettingsClassicUI.rowLine).frame(height: 1) }
        PermissionRowView(row: r, actions: actions)
      }
    }
  }
}

/// Cały arkusz prośby: treść okna klasycznego z paskiem tytułu.
struct PermissionSheetView: View {
  let sheet: PermissionSheetModel
  let actions: PermissionRowActions
  var notNow: () -> Void = {}
  var done: () -> Void = {}
  typealias UI = SettingsClassicUI
  static let width: CGFloat = 520

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: sheet.title).font(UI.title()).foregroundStyle(UI.text)
        .fixedSize(horizontal: false, vertical: true)
      Text(verbatim: sheet.lead).font(UI.body()).foregroundStyle(UI.muted)
        .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
      PermissionRowsView(rows: sheet.rows, actions: actions).padding(.top, 12)
      if let n = sheet.note {
        Text(verbatim: n).font(UI.help()).foregroundStyle(UI.muted)
          .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
      }
      HStack(spacing: 12) {
        Spacer()
        Button(PermissionCopy.notNow, action: notNow).moButton(.quiet, size: .small, arrow: false).fixedSize()
        Button(PermissionCopy.done, action: done).moButton(.primary, size: .small, arrow: false).fixedSize()
          .keyboardShortcut(.defaultAction)
      }
      .padding(.top, 18)
    }
    .padding(.top, WindowTokens.Classic.pageTop)
    .padding(.horizontal, WindowTokens.Classic.pageSide)
    .padding(.bottom, WindowTokens.Classic.pageSide)
    .frame(width: PermissionSheetView.width, alignment: .topLeading)
    .fixedSize(horizontal: false, vertical: true)
    .background(UI.fill)
  }
}
