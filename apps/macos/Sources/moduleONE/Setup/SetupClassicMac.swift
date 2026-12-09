// Strona This Mac w nowym wyglądzie: werdykt jako tytuł strony, zdanie, „Fix everything” (główny wyglądem, bez roli
// domyślnej) i „Check again”, wiersze kroków (znak stanu, nazwa, opis zawsze widoczny, przycisk przy wierszu), pod
// wierszem szuflada: podgląd poleceń („modularOS will run:”, pudełko, „Run” / „Cancel”), przebieg („Working…”,
// pasek, „Stop”), Terminal, błąd (zdanie, „Try again”, „Show details”, „Copy details”). Wybór wobec budowy ze źródeł
// i błąd sprawdzania w tym samym układzie. Dane: `SetupClassicMacModel`.
import MOCore
import SwiftUI

struct SetupClassicMacView: View {
  let page: SetupClassicMacPage
  let perform: (SetupAction) -> Void
  var detailsOpen = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SetupClassicHeader(title: page.title, lead: page.lead)
      if let f = page.failureDetails {
        ClassicDetails(text: f, copy: { perform(.copy($0)) }, initiallyOpen: detailsOpen).padding(.top, 10)
      }
      if !page.buttons.isEmpty {
        SetupClassicButtons(buttons: page.buttons, perform: perform).padding(.top, 12)
      }
      if !page.buttonHelp.isEmpty { ClassicLines(lines: page.buttonHelp).padding(.top, 6) }
      if !page.steps.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(page.steps.enumerated()), id: \.element.id) { i, s in
            if i > 0 { ClassicDivider() }
            SetupClassicStepView(step: s, perform: perform, detailsOpen: detailsOpen)
          }
        }
        .padding(.top, 14)
      }
      if let g = page.group {
        ClassicDivider()
        ClassicRow(mark: nil, title: g.title, lines: [ClassicLine(g.summary)]) {
          SetupClassicButtonView(button: g.toggle, perform: perform)
        }
        ForEach(g.steps) { s in
          ClassicDivider()
          SetupClassicStepView(step: s, perform: perform, detailsOpen: detailsOpen)
        }
      }
      if let d = page.drawer {
        SetupClassicDrawerView(drawer: d, perform: perform, detailsOpen: detailsOpen).padding(.top, 10)
      }
      if let n = page.notice { SetupClassicNoticeView(notice: n, perform: perform).padding(.top, 10) }
      if let on = page.showFirst {
        ClassicDivider().padding(.top, page.steps.isEmpty ? 14 : 0)
        ClassicRow(title: SetupCopy.Classic.showEachStep, lines: [ClassicLine(SetupCopy.Classic.showEachStepBody)]) {
          Toggle(isOn: Binding(get: { on }, set: { perform(.showMeFirst($0)) })) {
            Text(verbatim: SetupCopy.Classic.showEachStep)
          }
          .toggleStyle(SettingsSwitchStyle())
          .accessibilityLabel(SetupCopy.Classic.showEachStep)
        }
      }
    }
  }
}

struct SetupClassicStepView: View {
  let step: SetupClassicStep
  let perform: (SetupAction) -> Void
  var detailsOpen = false

  var body: some View {
    ClassicRow(mark: step.mark, title: step.title, lines: step.lines, dimmed: step.dimmed, stateLabel: step.stateLabel) {
      if !step.buttonsBelow { SetupClassicButtons(buttons: step.buttons, perform: perform) }
    } below: {
      VStack(alignment: .leading, spacing: 0) {
        if step.buttonsBelow { SetupClassicButtons(buttons: step.buttons, perform: perform).padding(.top, 10) }
        if let d = step.drawer {
          SetupClassicDrawerView(drawer: d, perform: perform, detailsOpen: detailsOpen).padding(.top, 10)
        }
        if let n = step.notice { SetupClassicNoticeView(notice: n, perform: perform).padding(.top, 10) }
      }
      .padding(.leading, 32)
    }
  }
}

/// Szuflada kroku: zdania, pudełko polecenia, pasek, przyciski, „Show details”.
struct SetupClassicDrawerView: View {
  let drawer: SetupClassicDrawer
  let perform: (SetupAction) -> Void
  var detailsOpen = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !drawer.lead.isEmpty { ClassicLines(lines: drawer.lead, font: ClassicUI.body()) }
      if drawer.progress { ClassicProgressBar().frame(maxWidth: 260) }
      if let box = drawer.box { ClassicCommandBox(text: box) }
      if !drawer.notes.isEmpty { ClassicLines(lines: drawer.notes) }
      HStack(spacing: 10) {
        ForEach(drawer.buttons.filter { $0.action != .hideDrawer }) { b in SetupClassicButtonView(button: b, perform: perform) }
        Spacer(minLength: 0)
        ForEach(drawer.buttons.filter { $0.action == .hideDrawer }) { b in SetupClassicButtonView(button: b, perform: perform) }
      }
      if let d = drawer.details {
        ClassicDetails(text: d, copy: nil, initiallyOpen: detailsOpen)
      }
    }
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ClassicUI.side))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ClassicUI.line, lineWidth: 1))
  }
}

/// Ramka „Your turn · one click in Obsidian”.
struct SetupClassicNoticeView: View {
  let notice: SetupClassicNotice
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        ClassicMarkView(mark: .attention)
        Text(verbatim: notice.title).font(ClassicUI.body(.semibold)).foregroundStyle(ClassicUI.text)
          .fixedSize(horizontal: false, vertical: true)
      }
      ClassicLines(lines: notice.lines)
      SetupClassicButtons(buttons: notice.buttons, perform: perform)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ClassicUI.side))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(ClassicUI.line, lineWidth: 1))
  }
}
