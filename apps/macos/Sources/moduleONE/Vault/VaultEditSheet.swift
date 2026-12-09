// Sejf: dodawanie i edycja sekretu w kolumnie okna „secrets”. Pola tekstowe w wierszach (etykieta w kolumnie 86 pt),
// wartości w SYSTEMOWYM bezpiecznym polu (`NSSecureTextField`: bezpieczne wprowadzanie, bez dyktowania i bez kopiowania
// z pola). Wartość żyje w stanie formularza tylko do „save” / „cancel” (potem czyszczona). Przy edycji pole jest puste:
// „Leave empty to keep the current value”. Po zapisie schowek jest czyszczony, jeśli wciąż zawiera wpisaną wartość
// (wklejenie z `op read`). Rodzaj, agenci, wypisanie i najdłuższy dostęp to wiersze z wartością po prawej.
import AppKit
import MOCore
import SwiftUI

/// `NSSecureTextField` w SwiftUI (pierwszy respondent na żądanie — kursor w polu wartości po „Add a secret” z Glauki).
struct VaultSecureField: NSViewRepresentable {
  let placeholder: String
  @Binding var text: String
  var focus = false

  func makeNSView(context: Context) -> NSSecureTextField {
    let f = NSSecureTextField()
    f.placeholderString = placeholder
    f.delegate = context.coordinator
    f.isAutomaticTextCompletionEnabled = false
    f.isBordered = false
    f.drawsBackground = false
    f.focusRingType = .none
    f.font = SurfaceUI.bodyFont
    f.textColor = NSColor(SurfaceUI.text)
    if focus { DispatchQueue.main.async { f.window?.makeFirstResponder(f) } }
    return f
  }

  func updateNSView(_ v: NSSecureTextField, context: Context) { if v.stringValue != text { v.stringValue = text } }
  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    let parent: VaultSecureField
    init(_ p: VaultSecureField) { parent = p }
    func controlTextDidChange(_ n: Notification) {
      if let f = n.object as? NSSecureTextField { parent.text = f.stringValue }
    }
  }
}

/// Pola formularza nad wierszami (nazwa, wartości, etykiety).
struct VaultEditForm: View {
  @ObservedObject var model: VaultWindowModel

  var body: some View {
    let f = model.form
    VStack(alignment: .leading, spacing: 0) {
      field("name") {
        TextField("", text: Binding(get: { model.form.name }, set: { model.form.name = $0 }),
                  prompt: Text(verbatim: "GITHUB_TOKEN").foregroundStyle(SurfaceUI.muted))
          .textFieldStyle(.plain).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
      }
      ForEach(f.kind.allowedFields, id: \.self) { name in
        field(VaultCopy.fieldLabel(name).lowercased()) {
          if name == "username" || name == "url" {
            TextField("", text: binding(name)).textFieldStyle(.plain).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text)
          } else {
            VaultSecureField(placeholder: f.record == nil ? "paste or type" : VaultCopy.keepValue, text: binding(name),
                             focus: f.focusValue && name == f.kind.requiredFields.last)
          }
        }
      }
      field("labels") {
        TextField("", text: Binding(get: { model.form.labels }, set: { model.form.labels = $0 }),
                  prompt: Text(verbatim: "deploy github").foregroundStyle(SurfaceUI.muted))
          .textFieldStyle(.plain).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text)
      }
      Color.clear.frame(height: SurfaceTokens.partGap)
    }
  }

  private func binding(_ name: String) -> Binding<String> {
    Binding(get: { model.form.values[name] ?? "" }, set: { model.form.values[name] = $0 })
  }

  private func field<V: View>(_ label: String, @ViewBuilder _ content: () -> V) -> some View {
    HStack(spacing: 0) {
      Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
        .frame(width: SurfaceTokens.labelCol - SurfaceTokens.signColumn, alignment: .leading)
      content()
    }
    .frame(height: WindowTokens.rowHeight)
    .padding(.leading, SurfaceTokens.signColumn)
  }

  // MARK: ekran

  static func layout(_ m: VaultWindowModel) -> VaultLayout {
    let f = m.form
    let title = f.record == nil ? VaultCopy.addSecret.lowercased() : "edit"
    let path = f.record == nil ? [VaultScreens.windowName, title] : [VaultScreens.windowName, f.name, title]
    var items: [VaultItem] = []
    if let e = f.error { items += [.part(.sign("!", e, .failed)), .part(.gap)] }
    items.append(.row(VaultRow("f:kind", "kind", value: VaultScreens.kind(f.kind), verb: "change")))
    items.append(.row(VaultRow("f:agents", VaultCopy.agentsToggle.lowercased(), value: f.agents ? "on" : "off", verb: "change")))
    items.append(.row(VaultRow("f:never", VaultCopy.neverPrint.lowercased(), value: f.neverPrint ? "on" : "off", verb: "change")))
    items.append(.row(VaultRow("f:ttl", VaultCopy.longestAccess.lowercased(), value: VaultCopy.duration(f.maxTtl), verb: "change")))
    items.append(.part(.gap))
    items.append(.row(VaultRow("f:save", VaultCopy.save.lowercased(), verb: "save")))
    items.append(.row(VaultRow("f:cancel", VaultCopy.cancel.lowercased(), verb: "cancel")))
    return VaultLayout(header: WindowHeader(path: path), items: items, fallback: "f:save", form: true)
  }

  static func perform(_ id: String, _ m: VaultWindowModel) {
    switch id {
    case "f:kind":
      m.form.kind = VaultScreens.next(VaultKind.allCases, after: m.form.kind)
      m.form.values = m.form.values.filter { m.form.kind.allowedFields.contains($0.key) }
    case "f:agents": m.form.agents.toggle()
    case "f:never": m.form.neverPrint.toggle()
    case "f:ttl": m.form.maxTtl = VaultScreens.next(VaultLimits.durations, after: m.form.maxTtl)
    case "f:save": save(m)
    case "f:cancel": m.form = VaultFormState(); m.back()
    default: break
    }
  }

  static func save(_ m: VaultWindowModel) {
    let f = m.form
    let c = m.controller
    let labs = f.labels.split(whereSeparator: { $0 == " " || $0 == "," }).map { String($0).lowercased() }
    let old = f.record.flatMap { c.store.record($0) }
    let r = VaultNewRecord(name: f.name, kind: f.kind, values: f.values, labels: labs, agents: f.agents,
                           reveal: f.neverPrint ? .never : .ask, maxTtl: f.maxTtl, opRefs: old?.opRefs ?? [],
                           source: old?.source ?? .manual)
    let res = old.map { c.edit($0.id, r, values: f.values) } ?? c.add(r)
    switch res {
    case let .success(rec):
      // Wklejone z `op read … | pbcopy`: schowek czyszczony, jeśli wciąż trzyma tę wartość.
      if let pb = NSPasteboard.general.string(forType: .string), f.values.values.contains(pb) { NSPasteboard.general.clearContents() }
      m.form = VaultFormState()
      m.screen = .record(rec.id)
      m.note = (old == nil ? "Saved." : "Saved changes.", .value)
    case let .failure(e):
      m.form.error = VaultCopy.error(e)
    }
  }
}
