// Autopilot Glauki, etap 1, pakiet F4-APP (projekt §7; makieta 06, lewy kadr): widok okna „Glauka's desk” v0.
// Zakładka Prompt: 1 · Rules (do wglądu), 2 · Character i 3 · Your style (Edit w miejscu, Save, licznik bajtów do
// limitu, znak „fallback”, „Copy path” pliku warstwy), Versions z Restore. Zakładka Sent: czas, adresat, skąd, via,
// wynik, pierwsza linia; klik rozwija cały tekst (zaznaczalny, przewijany przy bardzo długim wpisie). Stopka: licznik
// wywołań modelu (godzina i doba) i pełna ścieżka katalogu z „Copy path” (do schowka, bez Findera).
// Tokeny jak okno Ustawień (`OnbColor`, `OnbFont`): jeden pomarańcz, ciepła czerń, bez błękitów i lewych pasków.
import MOCore
import SwiftUI

struct GlaukaDeskActions {
  var tab: (GlaukaDeskTab) -> Void = { _ in }
  var startEdit: (String) -> Void = { _ in }
  var change: (String, String) -> Void = { _, _ in }
  var save: (String) -> Void = { _ in }
  var cancel: (String) -> Void = { _ in }
  var keepMine: (String) -> Void = { _ in }
  var useDisk: (String) -> Void = { _ in }
  var restore: (GlaukaPromptVersion) -> Void = { _ in }
  var accept: (String) -> Void = { _ in }
  var restorePrevious: (String) -> Void = { _ in }
  var copyPath: () -> Void = {}
  /// Szlif 10: „Copy path” pliku warstwy (Character, Your style).
  var copyLayerPath: (String) -> Void = { _ in }
  var toggleSent: (Int) -> Void = { _ in }
  var retry: () -> Void = {}
}

struct GlaukaDeskView: View {
  let model: GlaukaDeskModel
  let actions: GlaukaDeskActions
  /// Galeria 2A: lista doradców (nil = usługa bez `gallery` — zakładka Agents pokazuje same warstwy Glauki).
  var gallery: GalleryModel? = nil
  var galleryActions = GalleryActions()
  /// Integracja: zakładki Your prompts i Vault (nil = usługa bez tras 2B).
  var prompts: GalleryPromptsModel? = nil
  var promptsActions = GalleryPromptsActions()
  /// Zakładka Work (nil = usługa bez `/api/glauka/work`).
  var work: GalleryWorkModel? = nil
  var workActions = GalleryWorkActions()
  var now: Double = Date().timeIntervalSince1970 * 1000
  static let size = CGSize(width: 760, height: 640)
  /// Okno warstw: doradcy i Work są w oknie galerii (`GalleryWindow`); tu zostają warstwy Glauki, Your prompts,
  /// Vault i Sent. Zakładka `.agents` pokazuje warstwy Glauki pod nazwą „Glauka”.
  static let title = "Glauka's desk"
  static let tabs: [GlaukaDeskTab] = [.agents, .prompts, .vault, .sent]
  static func tabTitle(_ t: GlaukaDeskTab) -> String { t == .agents ? "Glauka" : t.title }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      OnbLine()
      Group {
        switch model.availability {
        case .ready:
          switch model.tab {
          case .agents: AnyView(prompt)
          case .sent: AnyView(sent)
          case .prompts:
            if let p = prompts { AnyView(GalleryPromptsView(model: p, actions: promptsActions, now: now)) }
            else { AnyView(center(model.tab.emptyNote ?? "", button: false)) }
          case .vault:
            if let p = prompts { AnyView(GalleryVaultView(model: p, actions: promptsActions, now: now)) }
            else { AnyView(center(model.tab.emptyNote ?? "", button: false)) }
          case .work:
            if let w = work { AnyView(GalleryWorkView(model: w, actions: workActions, now: now)) }
            else { AnyView(center(model.tab.emptyNote ?? "", button: false)) }
          }
        case .loading: AnyView(center("Loading…", button: false))
        case .oldService: AnyView(center(GlaukaDeskText.oldService, button: false))
        case .unreachable: AnyView(center(GlaukaDeskFailure.unreachable.sentence, button: true))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      OnbLine()
      footer
    }
    .frame(minWidth: 560, minHeight: 420)
    .background(OnbColor.bg)
  }

  // MARK: nagłówek i stopka

  private var header: some View {
    HStack(spacing: 18) {
      Text(Self.title).font(OnbFont.ui(20, .semibold)).tracking(-0.3).foregroundStyle(OnbColor.tx)
      if model.availability == .ready {
        // Runda 3 (poprawka 10): zakładki jako cichy tekst; wybrana jasna i podkreślona 1 pt.
        HStack(spacing: 16) {
          Button { GalleryWindow.show() } label: {
            Text("Agents ›").font(OnbFont.ui(13)).foregroundStyle(OnbColor.dim).padding(.bottom, 4).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          ForEach(Self.tabs, id: \.rawValue) { t in
            let on = model.tab == t
            Button { actions.tab(t) } label: {
              Text(Self.tabTitle(t)).font(OnbFont.ui(13, on ? .semibold : .regular))
                .foregroundStyle(on ? OnbColor.tx : OnbColor.dim)
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) { Rectangle().fill(on ? OnbColor.tx : Color.clear).frame(height: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
          }
        }
      }
      Spacer()
    }
    .padding(.top, 40).padding(.bottom, 14).padding(.horizontal, 28)
  }

  private var footer: some View {
    // Szlif 10: pełna ścieżka „~/.modular-context/autopilot” bez wycinania środka. Licznik wywołań żyje w Settings › Models
    // (`models › calls`), więc stopka niesie już tylko ścieżkę.
    HStack(spacing: 10) { path; Spacer(minLength: 0) }
      .padding(.horizontal, 28).frame(minHeight: 46)
  }

  @ViewBuilder private var path: some View {
    if let s = model.snapshot, !s.dir.isEmpty {
      Text(s.dirDisplay).font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).lineLimit(1).fixedSize().help(s.dir)
      // Galeria 1A: ścieżka do schowka zamiast otwierania Findera; „Copied” przez 1,2 s.
      TimelineView(.periodic(from: .now, by: 0.3)) { ctx in
        let label = model.copyLabel(path: nil, now: ctx.date.timeIntervalSince1970 * 1000)
        Button(label) { actions.copyPath() }.buttonStyle(GalleryPillStyle(copied: label == "Copied"))
      }.fixedSize()
    }
  }

  private func center(_ text: String, button: Bool) -> some View {
    VStack(spacing: 14) {
      Spacer()
      Text(text).font(OnbFont.ui(15)).foregroundStyle(OnbColor.tx2).multilineTextAlignment(.center)
      if button { Button("Try again") { actions.retry() }.moButton(.secondary, size: .small) }
      Spacer()
    }
    .frame(maxWidth: .infinity)
  }

  // MARK: Prompt

  private var prompt: some View {
    ScrollView(.vertical, showsIndicators: true) {
      // Z18: makieta 06 — warstwy po lewej, wersje w bocznej kolumnie po prawej.
      // Szlif #4: w wąskim panelu galerii (527 pt) kolumna Versions schodzi pod warstwy — bez przesunięcia w poziomie.
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: 20) {
          layersColumn.frame(minWidth: 380, maxWidth: .infinity, alignment: .leading)
          versions.frame(width: 220)
        }
        VStack(alignment: .leading, spacing: 20) {
          layersColumn.frame(maxWidth: .infinity, alignment: .leading)
          versions.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(.horizontal, 28).padding(.vertical, 18)
    }
  }

  private var layersColumn: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(model.snapshot?.layers ?? [], id: \.id) { l in layerCard(l) }
      if let n = model.notice {
        Text(n).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2).padding(.top, 4)
      }
    }
  }

  @ViewBuilder private func layerTitle(_ l: GlaukaPromptLayer) -> some View {
    Text(l.title).font(OnbFont.ui(14, .semibold)).foregroundStyle(OnbColor.tx).lineLimit(1).fixedSize()
    Text(l.note).font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).lineLimit(1).fixedSize()
    if l.fallback {
      Text(GlaukaDeskText.fallback).font(OnbFont.mono(11, .medium)).foregroundStyle(OnbColor.amber)
        .padding(.horizontal, 6).frame(height: 18)
        .overlay(RoundedRectangle(cornerRadius: 9, style: .circular).strokeBorder(OnbColor.amber.opacity(0.6), lineWidth: 1))
        .help(GlaukaDeskText.fallbackHelp).fixedSize()
    }
  }

  @ViewBuilder private func layerTools(_ l: GlaukaPromptLayer, e: GlaukaLayerEditor?, editing: Bool, counter: Bool = true) -> some View {
    if let e, l.editable {
      if counter { Text(e.counter).font(OnbFont.mono(11)).foregroundStyle(e.over ? OnbColor.red : OnbColor.dim).lineLimit(1).fixedSize() }
      if !editing { Button("Edit") { actions.startEdit(l.id) }.buttonStyle(GalleryPillStyle()) }
    }
    if let path = l.path, !path.isEmpty, l.editable {
      TimelineView(.periodic(from: .now, by: 0.3)) { ctx in
        let label = model.copyLabel(path: path, now: ctx.date.timeIntervalSince1970 * 1000)
        Button(label) { actions.copyLayerPath(path) }.buttonStyle(GalleryPillStyle(copied: label == "Copied")).help(path)
      }.fixedSize()
    }
  }

  private func layerCard(_ l: GlaukaPromptLayer) -> some View {
    let e = model.editors[l.id]
    let editing = model.editing == l.id
    return VStack(alignment: .leading, spacing: 8) {
      // Szlif 10: z „Copy path” nagłówek nie mieści się w wąskim panelu — wtedy tytuł i notka w pierwszym wierszu,
      // licznik i przyciski w drugim (bez łamania „persona.md” i ucinania licznika).
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) { layerTitle(l); Spacer(minLength: 8); layerTools(l, e: e, editing: editing) }
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 10) { layerTitle(l); Spacer(minLength: 0) }
          HStack(spacing: 10) { Spacer(minLength: 0); layerTools(l, e: e, editing: editing) }
        }
        VStack(alignment: .leading, spacing: 6) {
          layerTitle(l)
          if let e, l.editable { Text(e.counter).font(OnbFont.mono(11)).foregroundStyle(e.over ? OnbColor.red : OnbColor.dim).lineLimit(1) }
          HStack(spacing: 10) { layerTools(l, e: e, editing: editing, counter: false) }
        }
      }
      // Z7: plik zmieniony w innym edytorze — bursztynowa plakietka (jak „fallback”) w osobnym wierszu.
      if l.changedOutside {
        Text(GlaukaDeskText.changedOutside).font(OnbFont.mono(11, .medium)).foregroundStyle(OnbColor.amber)
          .padding(.horizontal, 7).frame(height: 18)
          .overlay(RoundedRectangle(cornerRadius: 9, style: .circular).strokeBorder(OnbColor.amber.opacity(0.6), lineWidth: 1))
          .help(GlaukaDeskText.changedOutsideHelp).fixedSize()
      }
      if editing, let e {
        TextEditor(text: Binding(get: { e.text }, set: { actions.change(l.id, $0) }))
          .font(OnbFont.mono(12))
          .scrollContentBackground(.hidden)
          .foregroundStyle(OnbColor.tx)
          .padding(8)
          .frame(minHeight: 120, maxHeight: 220)
          .background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(e.over ? OnbColor.red : OnbColor.secBorder, lineWidth: 1))
        editorFooter(e)
      } else {
        // Z18a: to pliki — mono 12 pt, wiersz 18 pt jak w makiecie 06 (`.layer p`); Rules przygaszone.
        Text(l.text.isEmpty ? "Empty." : l.text)
          .font(OnbFont.mono(12)).foregroundStyle(l.editable ? OnbColor.tx2 : OnbColor.dim).lineSpacing(4)
          .lineLimit(6).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if l.changedOutside, model.editing != l.id {
          HStack(spacing: 10) {
            Button(GlaukaDeskText.keepIt) { actions.accept(l.id) }.moButton(.secondary, size: .small)
            Button(GlaukaDeskText.restorePrevious) { actions.restorePrevious(l.id) }.moButton(.quiet, size: .small)
              .disabled(model.latestVersion(l.id) == nil)
          }
        }
        if let e, case .saved = e.state {
          Text("Saved. The previous text is in Versions.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.green)
        }
      }
    }
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 10).fill(OnbColor.card))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(editing ? OnbColor.cu.opacity(0.7) : OnbColor.line, lineWidth: 1))
  }

  @ViewBuilder private func editorFooter(_ e: GlaukaLayerEditor) -> some View {
    if case let .conflict(disk) = e.state {
      VStack(alignment: .leading, spacing: 8) {
        Text("This file changed on disk while you were editing.").font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.amber)
        Text("On disk: " + firstLine(disk)).font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx2).lineLimit(2)
        HStack(spacing: 10) {
          Button("Keep my version") { actions.keepMine(e.id) }.moButton(.primary, size: .small)
          Button("Use the disk version") { actions.useDisk(e.id) }.moButton(.secondary, size: .small)
        }
      }
    } else {
      HStack(spacing: 10) {
        Button(e.state == .saving ? "Saving…" : "Save") { actions.save(e.id) }
          .moButton(.primary, size: .small).disabled(!e.canSave)
        Button("Cancel") { actions.cancel(e.id) }.moButton(.quiet, size: .small)
        if case let .rejected(why) = e.state {
          Text(why).font(OnbFont.ui(12)).foregroundStyle(OnbColor.red).fixedSize(horizontal: false, vertical: true)
        } else {
          Text("Changes how Glauka talks, never her rules or who she writes to.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
        }
      }
    }
  }

  private var versions: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("VERSIONS").font(OnbFont.mono(11, .medium)).tracking(1.2).foregroundStyle(OnbColor.dim).padding(.bottom, 8)
      if model.versions.isEmpty {
        Text("No earlier versions yet. Every save keeps one here.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
          .fixedSize(horizontal: false, vertical: true)
      }
      // Z18b: numer liczony osobno dla warstwy, tekst na dysku na górze z „now”.
      ForEach(Array(model.versionRows.prefix(12))) { r in
        OnbLine()
        GlaukaDeskVersionRow(row: r, restore: { if let v = r.version { actions.restore(v) } })
      }
      if model.versionRows.count > 12 {
        OnbLine()
        Text("\(model.versionRows.count - 12) older in versions/").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).padding(.top, 6)
      }
    }
  }

  // MARK: Sent

  private var sent: some View {
    Group {
      if let items = model.sent, !items.isEmpty {
        ScrollView(.vertical, showsIndicators: true) {
          VStack(spacing: 0) {
            ForEach(items) { it in sentRow(it); OnbLine() }
          }
          .padding(.horizontal, 28).padding(.vertical, 12)
        }
      } else if model.sentFailed {
        center(GlaukaDeskFailure.unreachable.sentence, button: true)
      } else if model.sent == nil {
        center("Loading…", button: false)
      } else {
        center(model.emptySentText, button: false)
      }
    }
  }

  private func sentRow(_ it: GlaukaSentItem) -> some View {
    let open = model.expanded.contains(it.id)
    return VStack(alignment: .leading, spacing: 6) {
      Button { actions.toggleSent(it.id) } label: {
        HStack(spacing: 12) {
          Text(GlaukaDeskText.time(it.at)).font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx2).frame(width: 96, alignment: .leading)
          Text(it.to).font(OnbFont.ui(13, .semibold)).foregroundStyle(OnbColor.tx).lineLimit(1).frame(width: 90, alignment: .leading)
          Text(it.originLabel).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).frame(width: 44, alignment: .leading)
          Text(it.viaLabel).font(OnbFont.ui(12)).foregroundStyle(OnbColor.tx2).lineLimit(1).frame(width: 118, alignment: .leading)
          Text(it.outcomeLabel).font(OnbFont.ui(12, .medium)).foregroundStyle(it.sent ? OnbColor.green : OnbColor.amber)
            .lineLimit(1).frame(width: 120, alignment: .leading)
          Text(it.firstLine(max: 64)).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2).lineLimit(1)
          Spacer(minLength: 0)
          Text(open ? "▾" : "▸").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        ScrollView(.vertical) {
          Text(it.text).font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx).lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .frame(maxHeight: 220)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
      }
    }
    .padding(.vertical, 9)
  }

  private func firstLine(_ s: String) -> String {
    let l = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    return l.count > 100 ? String(l.prefix(99)) + "…" : l
  }
}

/// Z18b: wiersz wersji jak w makiecie 06 („Your style v3 · Nov 16”); po najechaniu data ustępuje „Restore”.
private struct GlaukaDeskVersionRow: View {
  let row: GlaukaVersionRow
  let restore: () -> Void
  @State private var hover = false

  var body: some View {
    HStack(spacing: 8) {
      Text(row.label).font(OnbFont.ui(12)).foregroundStyle(row.version == nil ? OnbColor.tx : OnbColor.tx2)
        .lineLimit(1).fixedSize()
      Spacer(minLength: 4)
      if row.version != nil, hover {
        Button(action: restore) { Text("Restore").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.cu) }
          .buttonStyle(.plain)
      } else {
        Text(row.when()).font(OnbFont.mono(11)).foregroundStyle(OnbColor.dim).lineLimit(1).fixedSize()
      }
    }
    .frame(height: 30)
    .contentShape(Rectangle())
    .onHover { hover = $0 }
    .help(row.version == nil ? "The text Glauka uses now" : "Restore this version")
  }
}
