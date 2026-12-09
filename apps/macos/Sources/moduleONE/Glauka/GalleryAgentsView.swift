// Agent Gallery, pakiet 2A (projekt §4, makieta 05): zakładka Agents. Po lewej kto może mówić (Glauka, potem
// doradcy z przełącznikami — przełącznik = miejsce w bębnie, licznik „3 of 5 on”), po prawej jeden agent: pierwszy
// prompt (Edit, Copy path), źródła kontekstu (Your vault, Recent prompts, ścieżki z liczbą znaków, „Add path…”,
// ostrzeżenie o obcięciu), wygląd. Szczegóły Glauki to dotychczasowe warstwy promptu (wstrzyknięty widok).
// Stany ochronne: „changed outside the Gallery”, „Prompt not read yet”, „new paths wait for you” — każdy z jednym
// wyjściem. Pismo ≥ 12 pt, bez lewych pasków akcentu.
import AppKit
import MOCore
import SwiftUI

struct GalleryActions {
  var select: (String) -> Void = { _ in }
  var toggle: (String, Bool) -> Void = { _, _ in }
  var startEdit: () -> Void = {}
  var change: ((inout AdvisorEdit) -> Void) -> Void = { _ in }
  var save: () -> Void = {}
  var cancel: () -> Void = {}
  var confirm: (String, String) -> Void = { _, _ in }
  var duplicate: (String) -> Void = { _ in }
  var copyPath: (String) -> Void = { _ in }
  var addPath: () -> Void = {}
  var removePath: (String) -> Void = { _ in }
  var newAgent: () -> Void = {}
  var changeNew: ((inout AdvisorEdit) -> Void) -> Void = { _ in }
  var createNew: () -> Void = {}
  var cancelNew: () -> Void = {}
  /// „Install Claude Code” przy stanie „Needs Claude”: Set Up na kroku „Connect your agents”.
  var installClaude: () -> Void = { HubWindow.show(.connect) }
}

struct GalleryAgentsView<Host: View>: View {
  let model: GalleryModel
  let actions: GalleryActions
  var home: String = NSHomeDirectory()
  var now: Double = Date().timeIntervalSince1970 * 1000
  @ViewBuilder var hostDetail: () -> Host

  /// Runda 3 (K6): najpierw siatka 6 kolumn; klik w kafel otwiera dzisiejsze szczegóły, „‹ All agents” wraca.
  @State private var grid = true

  var body: some View {
    if grid && model.newAgent == nil { gridView } else { split }
  }

  // MARK: siatka (K6)

  private var gridView: some View {
    let byId = Dictionary(model.rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let cols = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: GalleryGrid.columns)
    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 14) {
        if model.needsClaude { needsClaudeLine }
        ForEach(GalleryGrid.sections(model), id: \.title) { sec in
          section(sec.title)
          LazyVGrid(columns: cols, alignment: .leading, spacing: 12) {
            ForEach(sec.ids, id: \.self) { id in if let a = byId[id] { tile(a) } }
            if sec.title.hasPrefix("ADVISORS") { newTile }
          }
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 18)
    }
  }

  /// Bez Claude Code: jedno zdanie nad listą i odnośnik; pliki doradców dalej da się czytać, edytować i przełączać.
  private var needsClaudeLine: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(NeedsClaude.advisors).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2).fixedSize(horizontal: false, vertical: true)
      Button(NeedsClaude.install) { actions.installClaude() }.buttonStyle(GalleryPillStyle())
    }
  }

  private func tile(_ a: Advisor) -> some View {
    let block = model.toggleBlock(a)
    return VStack(alignment: .center, spacing: 6) {
      GlaukaAdvisorHead(advisor: a, size: CGFloat(GalleryGrid.figure.width))
        .frame(width: CGFloat(GalleryGrid.figure.width), height: CGFloat(GalleryGrid.figure.height))
      Text(a.name).font(OnbFont.ui(13, .semibold)).foregroundStyle(OnbColor.tx).lineLimit(1)
      Text(a.perspective).font(OnbFont.ui(12)).foregroundStyle(OnbColor.tx2).lineLimit(2).lineSpacing(3)
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .top)
      HStack(spacing: 6) {
        if !a.isHost {
          Toggle("", isOn: Binding(get: { a.enabled }, set: { actions.toggle(a.id, $0) }))
            .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(OnbColor.cu)
            .disabled(block != nil)
            .help(block ?? (a.enabled ? "In the menu. Turn off to free a place." : "Put in the menu"))
            .accessibilityLabel("\(a.name) in the menu")
        }
        if !(model.needsClaude && a.enabled && !a.isHost) {
          Text(GalleryGrid.toggleLabel(a)).font(OnbFont.mono(11)).foregroundStyle(a.enabled || a.isHost ? OnbColor.green : OnbColor.dim)
        }
      }
      if model.needsClaude && a.enabled && !a.isHost {
        // Bez Claude Code podpis w jednej linii pod przełącznikiem, przygaszony: doradca jest w menu, ale nie odpowie.
        Text(GalleryGrid.toggleLabel(a, needsClaude: true)).font(OnbFont.mono(11)).foregroundStyle(OnbColor.dim)
          .lineLimit(1).minimumScaleFactor(0.75)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
    .contentShape(Rectangle())
    .onTapGesture { actions.select(a.id); grid = false }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(.isButton)
  }

  private var newTile: some View {
    Button { actions.newAgent(); grid = false } label: {
      VStack(spacing: 6) {
        Text("+").font(OnbFont.ui(28)).foregroundStyle(OnbColor.tx2)
          .frame(width: CGFloat(GalleryGrid.figure.width), height: CGFloat(GalleryGrid.figure.height))
        Text("New agent").font(OnbFont.ui(13, .semibold)).foregroundStyle(OnbColor.tx2)
      }
      .frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  // MARK: szczegóły obok listy

  private var split: some View {
    HStack(alignment: .top, spacing: 0) {
      list.frame(width: 232)
      Rectangle().fill(OnbColor.line).frame(width: 1)
      Group {
        if model.newAgent != nil { newAgentForm }
        else if let a = model.current, a.isHost { hostDetail() }
        else if let a = model.current { ScrollView(.vertical) { detail(a).padding(.horizontal, 24).padding(.vertical, 18) } }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  // MARK: lista

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button { grid = true } label: {
        Text("‹ All agents").font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx2)
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain).padding(.horizontal, 20).frame(height: 36)
      OnbLine()
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 2) {
          section("HOST")
          if let h = model.rows.first { row(h) }
          section("ADVISORS · \(model.enabledCount) OF \(model.list.maxEnabled) IN THE MENU").padding(.top, 10)
          ForEach(model.rows.dropFirst()) { a in row(a) }
        }
        .padding(.horizontal, 12).padding(.vertical, 14)
      }
      OnbLine()
      Button { actions.newAgent() } label: {
        Text("+ New agent").font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx2)
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain).padding(.horizontal, 20).frame(height: 40)
    }
  }

  private func section(_ t: String) -> some View {
    Text(t).font(OnbFont.mono(11, .medium)).tracking(1.1).foregroundStyle(OnbColor.dim)
      .padding(.horizontal, 8).padding(.bottom, 4)
  }

  private func row(_ a: Advisor) -> some View {
    let on = model.selected == a.id
    let block = model.toggleBlock(a)
    return HStack(spacing: 10) {
      GlaukaAdvisorHead(advisor: a, size: 36)
      VStack(alignment: .leading, spacing: 1) {
        Text(a.name).font(OnbFont.ui(13, .semibold)).foregroundStyle(OnbColor.tx).lineLimit(1)
        Text(GalleryModel.subtitle(a)).font(OnbFont.ui(12))
          .foregroundStyle(a.state == .ready ? OnbColor.dim : OnbColor.amber).lineLimit(1)
      }
      Spacer(minLength: 4)
      if !a.isHost {
        Toggle("", isOn: Binding(get: { a.enabled }, set: { actions.toggle(a.id, $0) }))
          .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(OnbColor.cu)
          .disabled(block != nil)
          .help(block ?? (a.enabled ? "In the menu. Turn off to free a place." : "Put in the menu"))
          .accessibilityLabel("\(a.name) in the menu")
      }
    }
    .padding(.horizontal, 8).frame(height: 50)
    .background(RoundedRectangle(cornerRadius: 8).fill(on ? OnbColor.card : Color.clear))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? OnbColor.secBorder : Color.clear, lineWidth: 1))
    .contentShape(Rectangle())
    .onTapGesture { actions.select(a.id) }
    .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
  }

  // MARK: szczegóły doradcy

  @ViewBuilder private func detail(_ a: Advisor) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .center, spacing: 14) {
        GlaukaAdvisorHead(advisor: a, size: 96)
        VStack(alignment: .leading, spacing: 3) {
          Text(a.name).font(OnbFont.ui(20, .semibold)).foregroundStyle(OnbColor.tx)
          Text(a.perspective).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2).lineLimit(2)
          Text(a.enabled ? "In the menu" : "Not in the menu").font(OnbFont.ui(12))
            .foregroundStyle(a.enabled ? OnbColor.green : OnbColor.dim)
        }
        Spacer()
        Button("Duplicate") { actions.duplicate(a.id) }.buttonStyle(GalleryPillStyle())
      }
      guardBanner(a)
      promptBlock(a)
      contextBlock(a)
      if !a.unknownFields.isEmpty {
        Text("\(a.unknownFields.count) unknown field\(a.unknownFields.count == 1 ? "" : "s") in persona.md: "
             + a.unknownFields.joined(separator: ", "))
          .font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
      }
      if let n = model.notice { Text(n).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2) }
    }
  }

  @ViewBuilder private func guardBanner(_ a: Advisor) -> some View {
    if let badge = a.state.badge {
      let waiting = GalleryModel.waiting(a)
      VStack(alignment: .leading, spacing: 8) {
        Text(guardSentence(a, badge: badge, waiting: waiting.count))
          .font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.amber).fixedSize(horizontal: false, vertical: true)
        if a.state == .pausedPaths {
          ForEach(waiting, id: \.path) { p in pathLine(p, chars: nil) }
        }
        if let c = a.state.confirm {
          Button(c.label) { actions.confirm(a.id, c.what) }.moButton(.secondary, size: .small)
        }
      }
      .padding(12)
      .background(RoundedRectangle(cornerRadius: 10).fill(OnbColor.amber.opacity(0.08)))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(OnbColor.amber.opacity(0.45), lineWidth: 1))
    }
  }

  private func guardSentence(_ a: Advisor, badge: String, waiting: Int) -> String {
    switch a.state {
    case .pausedChanged: return "Changed outside the Gallery. Paused until you look."
    case .pausedUnread: return "Prompt not read yet. Read it below, then turn this agent on."
    case .pausedPaths: return "\(waiting) new path\(waiting == 1 ? "" : "s") wait for you. This advisor does not read them yet."
    case .broken: return "Can't read this agent's file. Check persona.md."
    case .ready: return badge
    }
  }

  private func promptBlock(_ a: Advisor) -> some View {
    let editing = model.edit != nil
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Text("First prompt").font(OnbFont.ui(14, .semibold)).foregroundStyle(OnbColor.tx).lineLimit(1).fixedSize().layoutPriority(2)
        Text("persona.md · \(GlaukaDeskText.grouped(a.promptBytes)) of \(GlaukaDeskText.grouped(a.promptMax)) B")
          .font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 6)
        if let p = a.promptPath { copyButton(p) }
        if !editing { Button("Edit") { actions.startEdit() }.buttonStyle(GalleryPillStyle()) }
      }
      if let e = model.edit {
        labeled("Perspective") {
          TextField("One sentence", text: Binding(get: { e.perspective }, set: { v in actions.change { $0.perspective = v } }))
            .textFieldStyle(.plain).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx)
        }
        TextEditor(text: Binding(get: { e.prompt }, set: { v in actions.change { $0.prompt = v } }))
          .font(OnbFont.mono(12)).scrollContentBackground(.hidden).foregroundStyle(OnbColor.tx)
          .padding(8).frame(minHeight: 140, maxHeight: 240)
          .background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(OnbColor.secBorder, lineWidth: 1))
        HStack(spacing: 10) {
          Button(model.saving ? "Saving…" : "Save") { actions.save() }.moButton(.primary, size: .small).disabled(model.saving)
          Button("Cancel") { actions.cancel() }.moButton(.quiet, size: .small)
          Text(model.editProblem ?? "\(GlaukaDeskText.grouped(GlaukaDeskText.bytes(e.prompt))) of 8,192 bytes")
            .font(OnbFont.ui(12)).foregroundStyle(model.editProblem == nil ? OnbColor.dim : OnbColor.red)
        }
      } else {
        Text(a.promptText.isEmpty ? "Empty." : a.promptText)
          .font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx2).lineSpacing(4)
          .lineLimit(a.state == .pausedUnread ? 40 : 6)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 10).fill(OnbColor.card))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(editing ? OnbColor.cu.opacity(0.7) : OnbColor.line, lineWidth: 1))
  }

  private func contextBlock(_ a: Advisor) -> some View {
    let report = model.reports[a.id]
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text("Context").font(OnbFont.ui(14, .semibold)).foregroundStyle(OnbColor.tx)
        Text("what this advisor reads before answering").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
      }
      sourceToggle("Your vault", "What you tend to decide, built from your prompts.", on: a.vault) { v in
        actions.change { $0.vault = v }
      }
      sourceToggle("Recent prompts", "Your last prompts across every Claude Code and Codex session.", on: a.recent) { v in
        actions.change { $0.recent = v }
      }
      ForEach(a.paths, id: \.path) { p in
        pathLine(p, chars: report?.under(p.path).map { u in ContextReport.filesLine(files: u.files, chars: u.chars) })
      }
      HStack(spacing: 10) {
        Text(report?.summary ?? "\(a.paths.count) path\(a.paths.count == 1 ? "" : "s")").font(OnbFont.mono(12))
          .foregroundStyle(OnbColor.tx2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Add path…") { actions.addPath() }.buttonStyle(GalleryPillStyle())
          .disabled(a.paths.count >= AdvisorEdit.maxPaths)
      }
      if let w = model.clipWarning(a.id) {
        Text(w).font(OnbFont.ui(12)).foregroundStyle(OnbColor.amber).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(14)
    .background(RoundedRectangle(cornerRadius: 10).fill(OnbColor.card))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(OnbColor.line, lineWidth: 1))
  }

  private func sourceToggle(_ title: String, _ sub: String, on: Bool, set: @escaping (Bool) -> Void) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx)
        Text(sub).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      Toggle("", isOn: Binding(get: { model.edit.map { title == "Your vault" ? $0.vault : $0.recent } ?? on },
                               set: { v in if model.edit == nil { actions.startEdit() }; set(v) }))
        .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(OnbColor.cu).accessibilityLabel(title)
    }
  }

  private func pathLine(_ p: AdvisorPath, chars: String?) -> some View {
    let bad = p.kind == "denied" || p.kind == "missing"
    return HStack(spacing: 10) {
      Text(GlaukaDeskText.shortPath(p.path, home: home, max: 46)).font(OnbFont.mono(12))
        .foregroundStyle(bad ? OnbColor.dim : OnbColor.tx).lineLimit(1).truncationMode(.middle).help(p.path)
      Spacer(minLength: 6)
      if p.kind == "denied" {
        Text("never read").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.red)
      } else if p.kind == "missing" {
        Text("missing").font(OnbFont.ui(12)).foregroundStyle(OnbColor.amber)
      } else if !p.confirmed {
        Text("waiting").font(OnbFont.ui(12)).foregroundStyle(OnbColor.amber)
      } else if let chars {
        Text(chars).font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).lineLimit(1)
      }
      copyButton(p.path)
    }
    .frame(height: 24)
  }

  private func copyButton(_ path: String) -> some View {
    let label = model.copyLabel(path, now: now)
    return Button(label) { actions.copyPath(path) }.buttonStyle(GalleryPillStyle(copied: label == "Copied"))
  }

  private func labeled<C: View>(_ t: String, @ViewBuilder _ c: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(t).font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
      c().padding(.horizontal, 10).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7).fill(OnbColor.stage))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(OnbColor.secBorder, lineWidth: 1))
    }
  }

  // MARK: New agent

  @ViewBuilder private var newAgentForm: some View {
    if let e = model.newAgent {
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 14) {
          Text("New agent").font(OnbFont.ui(20, .semibold)).foregroundStyle(OnbColor.tx)
          Text("An advisor gives you a second opinion. It never sends anything; Glauka writes and you send.")
            .font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2)
          labeled("Name") {
            TextField("e.g. Skeptic", text: Binding(get: { e.name }, set: { v in actions.changeNew { $0.name = v } }))
              .textFieldStyle(.plain).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx)
          }
          labeled("Perspective") {
            TextField("One sentence", text: Binding(get: { e.perspective }, set: { v in actions.changeNew { $0.perspective = v } }))
              .textFieldStyle(.plain).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx)
          }
          VStack(alignment: .leading, spacing: 4) {
            Text("First prompt").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
            TextEditor(text: Binding(get: { e.prompt }, set: { v in actions.changeNew { $0.prompt = v } }))
              .font(OnbFont.mono(12)).scrollContentBackground(.hidden).foregroundStyle(OnbColor.tx)
              .padding(8).frame(minHeight: 120, maxHeight: 200)
              .background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
              .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(OnbColor.secBorder, lineWidth: 1))
          }
          VStack(alignment: .leading, spacing: 6) {
            Text("Color").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
            HStack(spacing: 10) {
              ForEach(AdvisorColor.allCases, id: \.rawValue) { c in
                Circle().fill(c.color).frame(width: 22, height: 22)
                  .overlay(Circle().strokeBorder(OnbColor.tx, lineWidth: e.color == c ? 2 : 0).padding(-3))
                  .onTapGesture { actions.changeNew { $0.color = c } }
                  .accessibilityLabel(c.rawValue).accessibilityAddTraits(e.color == c ? .isSelected : [])
              }
            }
          }
          HStack(spacing: 10) {
            Button("Create") { actions.createNew() }.moButton(.primary, size: .small).disabled(e.problem != nil || model.saving)
            Button("Cancel") { actions.cancelNew() }.moButton(.quiet, size: .small)
            Text(e.problem ?? "Starts off. Turn it on to put it in the menu.").font(OnbFont.ui(12))
              .foregroundStyle(e.problem == nil ? OnbColor.dim : OnbColor.amber)
          }
          if let p = model.editProblem { Text(p).font(OnbFont.ui(12)).foregroundStyle(OnbColor.red) }
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
      }
    }
  }
}


/// Szlif 9: przyciski galerii jako pigułki z obrysem 1 pt bieli 16 %; „Copied” z zielonym obrysem.
struct GalleryPillStyle: ButtonStyle {
  var copied = false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(OnbFont.ui(12, .medium))
      .foregroundStyle(copied ? OnbColor.green : (enabled ? OnbColor.tx : OnbColor.dim))
      .lineLimit(1).fixedSize()
      .padding(.horizontal, 10).frame(height: 24)
      .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.10 : 0.04)))
      .overlay(Capsule().strokeBorder(copied ? OnbColor.green : Color.white.opacity(0.16), lineWidth: 1))
      .contentShape(Capsule())
  }
}
