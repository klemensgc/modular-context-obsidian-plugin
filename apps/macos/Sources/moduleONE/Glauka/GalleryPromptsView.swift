// Agent Gallery, integracja (korekta bramki 2; projekt §6–§8): zakładki „Your prompts” i „Vault”.
// Your prompts: zgoda (5 wierszy z liczbami z usługi) → postęp → Recent Off / 10 / 50 / 100 z grupami projekt · agent
// i licznikiem „N of M fit” → szukaj + filtr źródła + „Copy path” do folderu zbioru. Vault: stan, plan z liczbą wywołań,
// Build / Refresh / Apply, pliki z „Copy path”. Tokeny okna Ustawień; bez lewych pasków akcentu; pismo ≥ 12 pt.
import MOCore
import SwiftUI

struct GalleryPromptsActions {
  /// „Install Claude Code” przy stanie „Needs Claude”: Set Up na kroku „Connect your agents”.
  var installClaude: () -> Void = { HubWindow.show(.connect) }
  /// Zgoda z listą wyłączonych projektów (ścieżki).
  var allow: (Set<String>) -> Void = { _ in }
  var collect: (String) -> Void = { _ in }
  var cancel: () -> Void = {}
  var deleteAll: () -> Void = {}
  var setRecent: (Int) -> Void = { _ in }
  var search: (String, String?) -> Void = { _, _ in }
  var copyPath: (String) -> Void = { _ in }
  /// Szlif 14: „Preview 20” (op preview, nic nie zapisuje) i „Not now”.
  var preview: () -> Void = {}
  var notNow: () -> Void = {}
  /// Szlif 15: zakres planu, podgląd pliku, pauza budowy.
  var planVault: () -> Void = {}
  var setScope: (String) -> Void = { _ in }
  var openFile: (String) -> Void = { _ in }
  var closeFile: () -> Void = {}
  var pause: () -> Void = {}
  var build: (String) -> Void = { _ in }
  var apply: () -> Void = {}
  var notes: (NotesAction) -> Void = { _ in }
}

struct GalleryPromptsView: View {
  let model: GalleryPromptsModel
  let actions: GalleryPromptsActions
  var now: Double = Date().timeIntervalSince1970 * 1000
  @State private var query = ""
  /// Wybór na ekranie zgody; `nil` = jeszcze nie ruszany → domyślne `defaultExcluded`.
  @State private var excluded: Set<String>?

  var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 16) {
        if let f = model.failure { note(f, OnbColor.amber) }
        if let s = model.status {
          if !s.consented { if model.consentDeferred { deferred } else { consent(s) } } else { collected(s) }
        } else {
          note("Loading…", OnbColor.dim)
        }
      }
      .padding(20)
    }
  }

  // MARK: zgoda

  private func consent(_ s: PromptsStatus) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Collect your prompts?").font(OnbFont.ui(18, .semibold)).foregroundStyle(OnbColor.tx)
      Text("Glauka and your advisors can learn how you decide, and see what you are doing right now in every session.")
        .font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2)
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(s.consentRows(needsClaude: model.needsClaude).enumerated()), id: \.offset) { _, r in
          HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(r.0).font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim).frame(width: 110, alignment: .leading)
            Text(r.1).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
      sources(s)
      if !s.projectList.isEmpty { projects(s) }
      HStack(spacing: 10) {
        Button("Allow and collect") { actions.allow(excluded ?? s.defaultExcluded) }.moButton(.primary, size: .small)
        Button("Preview 20") { actions.preview() }.buttonStyle(GalleryPillStyle())
        Button("Not now") { actions.notNow() }.buttonStyle(GalleryPillStyle())
        Spacer(minLength: 6)
        Text("You can delete everything later.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).lineLimit(1)
      }
      if let pv = model.preview {
        VStack(alignment: .leading, spacing: 6) {
          Text("Preview · \(pv.count) latest, masked · nothing saved").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
          ForEach(pv) { p in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              Text(GalleryPromptsModel.ago(p.at, now: now)).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).lineLimit(1).frame(width: 80, alignment: .leading)
              Text(p.project).font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.tx2).frame(width: 110, alignment: .leading).lineLimit(1)
              Text(p.text).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).lineLimit(1)
            }
          }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
      }
    }
  }

  /// Szlif 14: źródła z polami wyboru i „Copy path” (pełna ścieżka do schowka).
  private func sources(_ s: PromptsStatus) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Sources").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
      ForEach(s.sources, id: \.id) { src in
        if src.showsAbsent(needsClaude: model.needsClaude) {
          // Bez Claude Code źródło bez sesji: nazwa i jedno słowo stanu zamiast ścieżki i zer.
          HStack(spacing: 10) {
            Text(src.title).font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx2)
            Text(NeedsClaude.noSessions).font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).lineLimit(1)
            Spacer(minLength: 6)
          }
        } else {
          HStack(spacing: 10) {
            Toggle(isOn: .constant(true)) {
              Text(src.title).font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx)
            }.toggleStyle(.checkbox).disabled(true)
            Text(GlaukaCopyPath.tilde(src.path)).font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx2).lineLimit(1).truncationMode(.middle)
            Text("\(GalleryPromptsModel.count(src.files)) files · \(GalleryPromptsModel.size(src.bytes))").font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).lineLimit(1)
            Spacer(minLength: 6)
            let label = model.copyLabel(src.path, now: now)
            Button(label) { actions.copyPath(src.path) }.buttonStyle(GalleryPillStyle(copied: label == "Copied"))
          }
        }
      }
    }
    .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
  }

  /// „Not now”: nic nie zebrane; jedno zdanie i droga powrotu.
  private var deferred: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Not collecting.").font(OnbFont.ui(18, .semibold)).foregroundStyle(OnbColor.tx)
      Text("Your prompts stay where they are. Glauka and advisors work without them.").font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2)
      Button("Review again") { actions.notNow() }.buttonStyle(GalleryPillStyle())
    }
  }

  /// Wiersz „Projects”: pola wyboru; prywatne domyślnie odznaczone z dopiskiem „looks private · off”.
  private func projects(_ s: PromptsStatus) -> some View {
    let off = excluded ?? s.defaultExcluded
    return VStack(alignment: .leading, spacing: 6) {
      Text("Projects").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
      ForEach(s.projectList.prefix(40)) { p in
        Toggle(isOn: Binding(
          get: { !off.contains(p.path) },
          set: { on in var x = excluded ?? s.defaultExcluded; if on { x.remove(p.path) } else { x.insert(p.path) }; excluded = x }
        )) {
          HStack(spacing: 8) {
            Text(p.name).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).lineLimit(1).truncationMode(.middle)
            Text(GalleryPromptsModel.count(p.count)).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
            if p.privateHint { Text("looks private · off").font(OnbFont.ui(12)).foregroundStyle(OnbColor.amber) }
          }
        }
        .toggleStyle(.checkbox)
      }
      if s.projectList.count > 40 {
        Text("\(s.projectList.count - 40) more projects are included.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
      }
    }
    .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
  }

  // MARK: po zgodzie

  @ViewBuilder private func collected(_ s: PromptsStatus) -> some View {
    if s.job.running {
      HStack(spacing: 10) {
        ProgressView(value: Double(s.job.done), total: Double(max(1, s.job.total))).frame(width: 220)
        Text("Collecting… \(s.job.done) of \(s.job.total) files").font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2)
        Button("Stop") { actions.cancel() }.moButton(.quiet, size: .small)
      }
    }
    if let c = s.collection {
      HStack(spacing: 10) {
        Text("\(GalleryPromptsModel.count(c.prompts)) prompts · \(GalleryPromptsModel.count(c.projects)) projects · \(GalleryPromptsModel.size(c.bytes))")
          .font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx)
        Spacer()
        Button("Collect new") { actions.collect("new") }.buttonStyle(GalleryPillStyle()).disabled(s.job.running)
        Button(model.copyLabel(c.dir, now: now)) { actions.copyPath(c.dir) }.buttonStyle(GalleryPillStyle(copied: model.copyLabel(c.dir, now: now) == "Copied"))
        Button("Delete…") { actions.deleteAll() }.buttonStyle(GalleryPillStyle())
      }
    } else if !s.job.running {
      Button("Collect now") { actions.collect("all") }.moButton(.primary, size: .small)
    }
    recent
    OnbLine()
    searchBlock
  }

  private var recent: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Text("Recent").font(OnbFont.ui(15, .semibold)).foregroundStyle(OnbColor.tx)
        Picker("", selection: Binding(get: { model.recent?.n ?? 0 }, set: { actions.setRecent($0) })) {
          ForEach(GalleryPromptsModel.recentSizes, id: \.self) { n in Text(n == 0 ? "Off" : "\(n)").tag(n) }
        }
        .pickerStyle(.segmented).frame(width: 220).labelsHidden()
        Spacer()
        if let r = model.recent { Text(r.fitLine).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim) }
      }
      Text("Your last prompts across every Claude Code and Codex session, so Glauka and advisors know what is being done where. Read on demand, no model, nothing saved.")
        .font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).fixedSize(horizontal: false, vertical: true)
      if let r = model.recent, r.n > 0, !r.latest.isEmpty {
        Text("Latest").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim).padding(.top, 2)
        ForEach(r.latest) { e in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(GalleryPromptsModel.ago(e.at, now: now)).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).lineLimit(1).frame(width: 80, alignment: .leading)
            Text(e.srcLabel).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).frame(width: 82, alignment: .leading)
            Text(e.project).font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.tx2).frame(width: 96, alignment: .leading).lineLimit(1)
            Text(e.firstLine).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).lineLimit(1)
          }
        }
        Text("By project").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim).padding(.top, 6)
      }
      if let r = model.recent, r.n > 0 {
        ForEach(r.groups) { g in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(g.title).font(OnbFont.ui(13, .medium)).foregroundStyle(OnbColor.tx).frame(width: 230, alignment: .leading).lineLimit(1)
            Text("\(g.count)").font(OnbFont.mono(12)).foregroundStyle(OnbColor.dim).frame(width: 28, alignment: .trailing)
            Text(g.last).font(OnbFont.ui(12)).foregroundStyle(OnbColor.tx2).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            Text(GalleryPromptsModel.ago(g.lastAt, now: now)).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
          }
        }
      }
    }
  }

  private var searchBlock: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        TextField("Search your prompts", text: $query).textFieldStyle(.plain).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx)
          .padding(.horizontal, 10).frame(height: 30)
          .background(RoundedRectangle(cornerRadius: 7).fill(OnbColor.stage))
          .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(OnbColor.secBorder, lineWidth: 1))
          .onSubmit { actions.search(query, model.source) }
        Picker("", selection: Binding(get: { model.source ?? "all" }, set: { actions.search(query, $0 == "all" ? nil : $0) })) {
          Text("All").tag("all"); Text("Claude Code").tag("claude"); Text("Codex").tag("codex")
        }
        .pickerStyle(.segmented).frame(width: 240).labelsHidden()
      }
      if model.total > 0 {
        Text("\(model.total) found").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
      }
      ForEach(model.results) { p in
        VStack(alignment: .leading, spacing: 3) {
          Text("\(p.project) · \(p.agent ?? p.srcLabel) · \(GalleryPromptsModel.ago(p.at, now: now))\(p.count > 1 ? " · ×\(p.count)" : "")")
            .font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
          Text(p.text).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).lineLimit(4).textSelection(.enabled)
        }
        .padding(.vertical, 4)
      }
    }
  }

  private func note(_ t: String, _ c: Color) -> some View {
    Text(t).font(OnbFont.ui(13)).foregroundStyle(c).fixedSize(horizontal: false, vertical: true)
  }
}

struct GalleryVaultView: View {
  let model: GalleryPromptsModel
  let actions: GalleryPromptsActions
  var now: Double = Date().timeIntervalSince1970 * 1000

  private var notesLine: String {
    switch model.notesNote {
    case .opened?: return HubCopy.notesOpened
    case .copied?: return HubCopy.notesCopied
    case .failed?: return HubCopy.notesFailed
    case .needsConnect?: return HubCopy.notesNeedConnect
    case .oldService?: return HubCopy.mismatch
    case nil: return GalleryPromptsModel.notesInTerminalText
    }
  }

  var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 14) {
        if let f = model.failure { Text(f).font(OnbFont.ui(13)).foregroundStyle(OnbColor.amber) }
        if model.status?.consented != true {
          Text("The vault is built from your prompts. Allow collecting in Your prompts first.")
            .font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2)
        } else if let v = model.vault {
          HStack(spacing: 10) {
            Text(v.exists ? "\(v.topics) topics · \(v.preferences) preferences · \(v.decisions) decisions" : "No vault yet")
              .font(OnbFont.ui(15, .semibold)).foregroundStyle(OnbColor.tx)
            Spacer()
            Button(model.copyLabel(v.dir, now: now)) { actions.copyPath(v.dir) }.buttonStyle(GalleryPillStyle(copied: model.copyLabel(v.dir, now: now) == "Copied"))
          }
          if let n = v.newSince, n > 0 {
            Text("\(n) new prompts since the last build.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
          }
          if v.job.running {
            HStack(spacing: 10) {
              ProgressView(value: Double(v.job.done), total: Double(max(1, v.job.total))).frame(width: 220)
              Text("Building… batch \(v.job.done) of \(v.job.total)").font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2)
              Button("Pause") { actions.pause() }.buttonStyle(GalleryPillStyle())
            }
          } else if model.needsClaude {
            // Notatki piszą się w sesji Claude Code: bez niego jedno zdanie i odnośnik; istniejące notatki niżej.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              Text(NeedsClaude.notes).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx2).fixedSize(horizontal: false, vertical: true)
              Button(NeedsClaude.install) { actions.installClaude() }.buttonStyle(GalleryPillStyle())
            }
          } else {
            // Learn w Terminalu: główna akcja to notatki razem z właścicielem; automat jest drugorzędny.
            HStack(spacing: 10) {
              Button(GalleryPromptsModel.writeNotesInTerminal) { actions.notes(.open) }.moButton(.primary, size: .small)
                .disabled(model.notesPaths == nil)
              Button("Copy command") { actions.notes(.copy) }.buttonStyle(GalleryPillStyle()).disabled(model.notesPaths == nil)
            }
            Text(notesLine).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
              Picker("", selection: Binding(get: { model.vaultScope }, set: { actions.setScope($0) })) {
                Text("Last 30 days").tag("30d"); Text("Everything").tag("all")
              }
              .pickerStyle(.segmented).frame(width: 220).labelsHidden()
              if model.plan == nil {
                Button(v.exists ? GalleryPromptsModel.refreshAutomatically : GalleryPromptsModel.buildAutomatically) { actions.planVault() }
                  .buttonStyle(GalleryPillStyle())
              }
            }
            if let p = model.plan {
              HStack(spacing: 18) {
                ForEach(Array(p.numbers.enumerated()), id: \.offset) { _, x in
                  VStack(alignment: .leading, spacing: 2) {
                    Text(x.0).font(OnbFont.ui(20, .semibold)).foregroundStyle(OnbColor.tx)
                    Text(x.1).font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
                  }
                }
              }
              .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
              HStack(spacing: 10) {
                Button(v.exists ? "Refresh" : GalleryPromptsModel.buildAutomaticallyLine(p.calls)) { actions.build(v.exists ? "refresh" : "build") }
                  .moButton(.secondary, size: .small)
                Text("Sends your masked prompts to the model in batches of 120, on your Claude account.").font(OnbFont.ui(12)).foregroundStyle(OnbColor.dim)
              }
            }
            if v.pending {
              HStack(spacing: 10) {
                Text("A new version is ready. Nothing changes until you apply it.").font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx)
                Button("Apply") { actions.apply() }.moButton(.primary, size: .small)
              }
            }
          }
          OnbLine()
          HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
              ForEach(VaultTree.groups(model.files), id: \.type) { g in
                Text(g.type == "start" ? "START" : g.type.capitalized + "s").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim).padding(.top, 6)
                ForEach(g.files) { f in
                  Button { actions.openFile(f.rel) } label: {
                    HStack(spacing: 8) {
                      Circle().fill(dotColor(f.dot)).frame(width: 7, height: 7)
                      Text(f.title.isEmpty ? f.rel : f.title).font(OnbFont.ui(13))
                        .foregroundStyle(model.openFile?.rel == f.rel ? OnbColor.cu : OnbColor.tx).lineLimit(1)
                      Spacer(minLength: 4)
                    }.contentShape(Rectangle())
                  }.buttonStyle(.plain)
                }
              }
            }
            .frame(width: 220, alignment: .leading)
            if let o = model.openFile {
              VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                  Text(o.rel).font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx2).lineLimit(1).truncationMode(.middle)
                  Spacer(minLength: 4)
                  let path = (v.dir as NSString).appendingPathComponent(o.rel)
                  let label = model.copyLabel(path, now: now)
                  Button(label) { actions.copyPath(path) }.buttonStyle(GalleryPillStyle(copied: label == "Copied"))
                  Button("Close") { actions.closeFile() }.buttonStyle(GalleryPillStyle())
                }
                Text("State").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
                Text(o.state.isEmpty ? "Empty." : o.state).font(OnbFont.ui(13)).foregroundStyle(OnbColor.tx).textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
                if !o.log.isEmpty {
                  Text("Log").font(OnbFont.ui(12, .medium)).foregroundStyle(OnbColor.dim)
                  Text(o.log).font(OnbFont.mono(12)).foregroundStyle(OnbColor.tx2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
              }
              .padding(12).frame(maxWidth: .infinity, alignment: .leading)
              .background(RoundedRectangle(cornerRadius: 8).fill(OnbColor.stage))
            }
          }
        } else {
          Text("Loading…").font(OnbFont.ui(13)).foregroundStyle(OnbColor.dim)
        }
      }
      .padding(20)
    }
  }

  private func dotColor(_ d: VaultFileItem.Dot) -> Color {
    switch d { case .high: return OnbColor.green; case .medium: return OnbColor.amber; case .low: return OnbColor.dim }
  }
}
