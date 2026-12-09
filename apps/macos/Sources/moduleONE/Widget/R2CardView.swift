// Karta pytania i zgody pod wcięciem: nagłówek z kropką, nazwą
// pogrubioną (klik = terminal) i czasem krojem maszynowym; pytanie krojem zwykłym 15 pt do trzech wierszy,
// dłuższe z przyciskiem „Show more”; opcje jako kafle 36 pt z plakietką cyfry, pierwsza z pomarańczową obwódką; zgoda
// „Allow Bash?”, polecenie krojem maszynowym w bloku i dwie pigułki: Allow (kremowa) i Deny (obrys). Allow tylko przy
// całym poleceniu na karcie (`WidgetOpenCard.approveAction`); inaczej w tym miejscu „Open terminal”. Mikrofon tylko
// z dodatkiem dyktowania. Wymiary z `R2CardLayout` (MOCore), wysokość liczy MOCore, widok rysuje w tych ramkach.
// Każda akcja idzie jedną drogą: `OpenLineView.perform`. Etykiety po angielsku.
import MOCore
import SwiftUI

private typealias C = R2CardLayout

/// Kroje karty i listy: zwykły dla treści, maszynowy tylko dla polecenia i liczników.
enum R2UI {
  static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { WidgetUI.sans(size, weight) }
  /// Licznik (czas, „3/5”) i polecenie: krój maszynowy 12 pt.
  static func counter() -> Font { SurfaceUI.body() }
}

struct R2CardView: View {
  let open: WidgetOpenLine
  var recording = false
  var voiceLine: String?
  var animate = true
  let actions: WidgetActions
  /// Wybór wielokrotny (tylko UI do wysłania).
  @Binding var picked: Set<Int>

  private var row: WidgetListRow { open.row }
  private var g: WidgetCardGeometry { open.card }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      VStack(alignment: .leading, spacing: 0) {
        switch open.content {
        case let .question(q): question(q)
        case let .permission(p): permission(p)
        // Pytanie aplikacji rysuje `AppAskCardView` (`OpenLineView`); tu nie trafia.
        case .appAsk: EmptyView()
        }
      }
      .frame(height: g.body, alignment: .top)
      .padding(.horizontal, C.pad)
      .padding(.bottom, C.pad)
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: C.radius, style: .continuous).fill(WidgetUI.card))
    .overlay(RoundedRectangle(cornerRadius: C.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
    // Cała karta: prawy klik w tło karty daje to samo menu co nagłówek („Hide” na początku). Osobny klucz: ramki
    // wierszy (najechanie) widzą tylko nagłówek.
    .background(GeometryReader { geo in
      Color.clear.preference(key: WidgetCardFramesKey.self, value: [row.id: geo.frame(in: .named(WidgetView.space))])
    })
  }

  // MARK: nagłówek

  private var header: some View {
    HStack(spacing: 8) {
      WidgetDotView(hue: open.line.hue, dimmed: open.line.dimDot).frame(width: 9)
      Button { act(.terminal) } label: {
        Text(verbatim: open.line.name).font(R2UI.text(14, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1)
      }
      .buttonStyle(.plain)
      .layoutPriority(1)
      .help("Open terminal")
      .accessibilityLabel(open.line.name)
      if open.line.pin == .on { PinMark(animate: animate) }
      Spacer(minLength: 6)
      // Pinezka w nagłówku karty: ta sama akcja co pinezka wiersza (przypnij / odepnij).
      if open.line.kind == .agent, !open.line.gone, let id = open.line.agentId {
        RowPinToggle(pin: open.line.pin, animate: animate) { actions.pin(id) }
      }
      if case let .question(q) = open.content, q.inTerminal, q.steps > 1 {
        Text(verbatim: "1 of \(q.steps)").font(R2UI.counter()).foregroundStyle(WidgetUI.dim).fixedSize()
      } else if let c = row.corner {
        Text(verbatim: c).font(R2UI.counter()).foregroundStyle(WidgetUI.dim).fixedSize()
      }
    }
    .padding(.horizontal, C.pad)
    .frame(height: C.header)
    .contentShape(Rectangle())
    // Klik w resztę nagłówka = z powrotem do listy.
    .onTapGesture { actions.openHeader() }
    .background(GeometryReader { geo in
      Color.clear.preference(key: WidgetRowFramesKey.self, value: [row.id: geo.frame(in: .named(WidgetView.space))])
    })
  }

  private func act(_ a: WidgetOpenCard.Action) {
    OpenLineView.perform(a, open: open, picked: picked.sorted(), actions: actions)
  }

  // MARK: pytanie

  private var sentOption: Int? {
    switch row.send {
    case let .sending(o), let .sent(o): return o
    default: return nil
    }
  }

  private var busy: Bool {
    if case .sending = row.send { return true }
    if case .sent = row.send { return true }
    return false
  }

  @ViewBuilder private func question(_ q: WidgetAgentQuestion) -> some View {
    Text(verbatim: q.text).font(R2UI.text(15, .medium)).foregroundStyle(WidgetUI.tx)
      .lineLimit(g.questionLines).truncationMode(.tail)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .frame(height: C.questionLine * CGFloat(g.questionLines), alignment: .topLeading)
      .help(q.text)
    if g.questionMore {
      Button { actions.showMore(row.id) } label: {
        Text("Show more").font(R2UI.text(13, .medium)).foregroundStyle(WidgetUI.tx2)
          .frame(height: C.showMore).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Show the whole question")
    }
    if !q.options.isEmpty {
      Color.clear.frame(height: C.gap)
      if g.scrolls {
        ScrollView(.vertical) { tiles(q) }.scrollIndicators(.visible).frame(height: g.optionsHeight)
      } else {
        tiles(q)
      }
    }
    if g.footer {
      Color.clear.frame(height: C.gap)
      footer(q)
    }
  }

  private func tiles(_ q: WidgetAgentQuestion) -> some View {
    VStack(spacing: C.optionGap) {
      ForEach(Array(q.options.enumerated()), id: \.offset) { i, o in
        let lines = i < g.optionLines.count ? g.optionLines[i] : WidgetOptionLines(label: 1, desc: o.description.isEmpty ? 0 : 1)
        let h = i < g.options.count ? g.options[i] : C.option
        if q.inTerminal {
          // Pytanie do przeczytania: odpowiedź z karty nie trafiłaby do agenta, więc kafle bez akcji.
          OptionTile(index: i, option: o, lines: lines, height: h, focused: false, chosen: false, sent: false)
            .opacity(0.8)
        } else {
          Button {
            if q.multi {
              if picked.contains(i) { picked.remove(i) } else { picked.insert(i) }
            } else {
              act(.option(i))
            }
          } label: {
            OptionTile(index: i, option: o, lines: lines, height: h,
                       focused: i == 0 && row.send == nil && picked.isEmpty && q.answerable && !q.multi,
                       chosen: sentOption == i || picked.contains(i), sent: sentOption == i && busy)
          }
          .buttonStyle(.plain)
          .disabled(!q.answerable || busy)
          .opacity(busy && sentOption != nil && sentOption != i ? 0.3 : 1)
          .help(o.description.isEmpty ? o.label : "\(o.label) — \(o.description)")
          .accessibilityLabel("Option \(i + 1): \(o.label)")
        }
      }
    }
    .animation(animate ? .easeOut(duration: 0.06) : nil, value: row.send)
  }

  @ViewBuilder private func footer(_ q: WidgetAgentQuestion) -> some View {
    HStack(spacing: 10) {
      if case let .failed(t) = row.send {
        Text(verbatim: t).font(R2UI.text(13)).foregroundStyle(WidgetUI.dim).lineLimit(1)
      } else if case .sent = row.send {
        HStack(spacing: 6) {
          CheckGlyph().stroke(WidgetUI.green, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: 14, height: 14)
          Text("Answer sent").font(R2UI.text(13)).foregroundStyle(WidgetUI.tx2)
        }
      } else if case .sending = row.send {
        Text("Sending…").font(R2UI.text(13)).foregroundStyle(WidgetUI.dim)
      } else if q.inTerminal || q.steps > 1 {
        Button("Answer in terminal") { act(.terminal) }
          .moButton(.secondary, size: .small)
      } else if g.dictation {
        R2MicButton(recording: recording) { act(.speak) }
        Text(verbatim: recording ? (voiceLine.flatMap { $0.isEmpty ? nil : $0 } ?? "Listening… click to send")
                                 : "Say your answer")
          .font(R2UI.text(13)).foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.head)
      }
      Spacer(minLength: 0)
      if q.multi, !picked.isEmpty, !busy {
        Button("Send \(picked.count)") { act(.sendPicked) }
          .moButton(.secondary, size: .small)
      }
    }
    .frame(height: C.footer)
  }

  // MARK: zgoda

  @ViewBuilder private func permission(_ p: WidgetPermission) -> some View {
    let cmd = OpenLineView.shownCommand(open) ?? {
      var c = WidgetOpenCard.command(p, chars: 40)
      c.fullyShown = false
      return c
    }()
    Text(verbatim: p.tool.isEmpty ? "Allow this?" : "Allow \(p.tool)?")
      .font(R2UI.text(15, .medium)).foregroundStyle(WidgetUI.tx).lineLimit(1)
      .frame(height: C.titleLine, alignment: .leading)
      .help(p.description ?? "")
    Color.clear.frame(height: C.gap)
    VStack(alignment: .leading, spacing: 0) {
      if cmd.answerInCodex {
        // Zamiast polecenia zdanie (krój zwykły): Codex pokazuje całość u siebie.
        Text(verbatim: WidgetPermission.tooLongCodexText).font(R2UI.text(13)).foregroundStyle(WidgetUI.dim)
          .lineLimit(1).frame(height: C.commandLine, alignment: .leading)
      } else {
        ForEach(Array(cmd.lines.prefix(g.commandLines).enumerated()), id: \.offset) { _, l in
          // Całe polecenie: wiersz w swojej szerokości, bez ściskania i bez cięcia (zmierzony, mieści się).
          Text(verbatim: l).font(R2UI.counter()).foregroundStyle(WidgetUI.tx2)
            .lineLimit(1).truncationMode(.tail)
            .fixedSize(horizontal: cmd.fullyShown, vertical: false)
            .frame(height: C.commandLine, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, C.commandPadH).padding(.vertical, C.commandPadV)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: C.commandRadius, style: .continuous).fill(WidgetUI.command))
    .overlay(RoundedRectangle(cornerRadius: C.commandRadius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
    .help(cmd.full)
    Color.clear.frame(height: C.gap)
    decision(cmd)
  }

  @ViewBuilder private func decision(_ cmd: WidgetOpenCard.Command) -> some View {
    HStack(spacing: 8) {
      if case let .failed(t) = row.send {
        Text(verbatim: t).font(R2UI.text(13)).foregroundStyle(WidgetUI.dim).lineLimit(1)
      } else if case let .sent(o) = row.send {
        CheckGlyph().stroke(o == 1 ? WidgetUI.green : WidgetUI.dim,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
          .frame(width: 14, height: 14)
        Text(o == 1 ? "Allowed" : "Denied").font(R2UI.text(13)).foregroundStyle(WidgetUI.tx2)
      } else {
        if let approve = WidgetOpenCard.approveAction(cmd), let title = WidgetOpenCard.approveTitle(cmd) {
          if approve == .allow {
            Button(title) { act(approve) }
              .moButton(.primary, size: .small, arrow: false)
              .accessibilityLabel(title)
          } else {
            Button(title) { act(approve) }
              .moButton(.secondary, size: .small)
              .accessibilityLabel(title)
          }
        } else {
          // Zgoda Codexa dla polecenia uciętego przez usługę: bez Allow; odpowiedź w terminalu Codexa.
          Button("Open terminal") { act(.terminal) }
            .moButton(.secondary, size: .small)
        }
        Button("Deny") { act(.deny) }
          .moButton(.secondary, size: .small)
          .accessibilityLabel("Deny")
      }
      Spacer(minLength: 0)
    }
    .disabled(busy)
    .frame(height: C.action)
  }
}

/// Kafel opcji: plakietka cyfry (albo ✓ wybranej), tytuł, szary opis pod nim; pierwsza opcja z pomarańczową obwódką.
struct OptionTile: View {
  let index: Int
  let option: WidgetQuestionOption
  let lines: WidgetOptionLines
  let height: CGFloat
  var focused = false
  var chosen = false
  var sent = false

  var body: some View {
    HStack(alignment: .center, spacing: C.badgeGap) {
      ZStack {
        RoundedRectangle(cornerRadius: C.badgeRadius, style: .continuous).fill(WidgetUI.badge)
        if chosen {
          CheckGlyph().stroke(WidgetUI.green, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            .frame(width: 14, height: 14)
        } else {
          Text("\(index + 1)").font(R2UI.counter().weight(.medium)).foregroundStyle(WidgetUI.badgeText)
        }
      }
      .frame(width: C.badge, height: C.badge)
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: option.label).font(R2UI.text(14)).foregroundStyle(WidgetUI.tx)
          .lineLimit(max(1, lines.label)).truncationMode(.tail)
          .frame(height: C.optionLabelLine * CGFloat(max(1, lines.label)), alignment: .leading)
        if lines.desc > 0 {
          Text(verbatim: option.description).font(R2UI.text(13)).foregroundStyle(WidgetUI.dim)
            .lineLimit(lines.desc).truncationMode(.tail)
            .frame(height: C.optionDescLine * CGFloat(lines.desc), alignment: .leading)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.leading, C.optionLead)
    .padding(.trailing, C.optionTrail)
    .frame(height: height)
    .background(RoundedRectangle(cornerRadius: C.optionRadius, style: .continuous)
      .fill(chosen && sent ? WidgetUI.chosen : WidgetUI.option))
    .overlay(RoundedRectangle(cornerRadius: C.optionRadius, style: .continuous)
      .strokeBorder(WidgetUI.cu.opacity(focused ? 0.75 : 0), lineWidth: 1.5))
    .contentShape(Rectangle())
  }
}

/// Mikrofon w karcie (28 pt, tylko z dodatkiem dyktowania): obrys, bez wypełnienia; nagrywa = kwadrat stopu.
struct R2MicButton: View {
  var recording = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        Circle().fill(recording ? WidgetUI.cu.opacity(0.12) : WidgetUI.micFill)
        Circle().strokeBorder(recording ? WidgetUI.cu : WidgetUI.micRing, lineWidth: recording ? 1.5 : 1)
        if recording {
          RoundedRectangle(cornerRadius: 2).fill(WidgetUI.cu).frame(width: 9, height: 9)
        } else {
          WidgetMicGlyph().stroke(WidgetUI.tx2, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 11, height: 13)
        }
      }
      .frame(width: 28, height: 28)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(recording ? "Stop and send answer" : "Answer by voice")
  }
}
