// Autopilot Glauki, szlif Z13–Z15 (makiety 03, 03·2, 03·3): czyste funkcje wyglądu karty szkicu — tekst statusu
// i krótki powód wiersza agenta, kolor kropki z grupy (ta sama funkcja co pas widgetu), nagłówek lewej strony
// oraz geometria łamanej z zaokrąglonymi narożnikami (`GlaukaElbow`). Widok (`GlaukaDraftCardView`) tylko to rysuje.
import CoreGraphics
import Foundation

public enum GlaukaRowPresent {
  /// Status przy prawej krawędzi wiersza (mono 12 pt); `minutes` dokleja czas („working 4m”), gdy wiersz go niesie.
  public static func status(_ r: GlaukaDraft.Row, minutes: Int? = nil) -> String {
    let base: String
    switch r.reach {
    case "working": base = "working"
    case "pending": base = "waiting"
    case "has-draft": base = "typed"
    case "terminal-app": base = "Terminal"
    case "other-terminal": base = "iTerm"
    case "codex": base = "codex"
    case "background": base = "background"
    default:
      switch r.group {
      case "working": base = "working"
      case "needs": base = "waiting"
      case "done": base = "idle"
      default: base = r.group.isEmpty ? "idle" : r.group
      }
    }
    guard let m = minutes, m > 0 else { return base }
    return "\(base) \(m)m"
  }

  /// Kolor kropki: grupa agenta jak na pasie widgetu; nieosiągalny albo zniknięty — przygaszony.
  public static func hue(_ r: GlaukaDraft.Row, light: GlaukaSendLight) -> WidgetHue {
    switch light {
    case .unreachable, .gone: return .dim
    default: return WidgetViewState.groupHue(r.group)
    }
  }

  /// Krótki powód pod nazwą nieosiągalnego adresata, jedna linia bez ucinania. Pełne `reachText` stoi raz, w notce.
  public static func shortReason(_ r: GlaukaDraft.Row) -> String {
    switch r.reach {
    case "terminal-app":
      // Zdanie usługi o wyłączonym wpisywaniu do Terminal.app (glauka-draft.ts `reachOf`) zaczyna się od tych słów.
      return r.reachText.contains("Sending to Terminal is off") ? "Terminal · off in " + AgentCopy.settingsPath(.agents)
        : "Terminal · copy only"
    case "other-terminal": return "iTerm · copy only"
    case "codex": return "Codex · copy only"
    case "background": return "Background · copy only"
    default: return "copy only"
    }
  }

  /// Notka pod listą: zdanie karty, a bez niego pełny powód nieosiągalnego adresata (dokładnie raz).
  public static func note(card: GlaukaDraftCard) -> String? {
    if let n = card.note, !n.isEmpty { return n }
    guard let t = card.target, card.light(t) == .unreachable, !t.reachText.isEmpty else { return nil }
    return t.reachText
  }

  /// Miniatura zrzutu przy nagłówku tylko dla szkicu z Look.
  public static func showsThumb(_ d: GlaukaDraft?) -> Bool { d?.origin == "look" }

  /// Zdanie o podkreśleniach tylko przy niepustych `marks` i bez zdania ostrzegawczego.
  public static func marksHint(_ d: GlaukaDraft?) -> String? {
    guard let d, d.flagSentence == nil, !d.marks.isEmpty else { return nil }
    return "Underlined parts look like commands or links."
  }
}

/// Niebieska linia jako łamana: poziomo z wypustki do pionu `midX`, pionowo do wysokości kropki, poziomo do kropki;
/// narożniki zaokrąglone promieniem `radius` (przycinanym, gdy odcinki są krótsze). Układ y w dół.
public enum GlaukaElbow {
  public static let radius: CGFloat = 6

  /// Pion w połowie odstępu między wypustką a prawą stroną karty.
  public static func midX(plugX: CGFloat, sideX: CGFloat) -> CGFloat { (plugX + sideX) / 2 }

  /// Punkty łamanej z łukami spróbkowanymi co `arcSteps` (ta sama geometria dla rysunku i jasnego punktu).
  public static func polyline(from a: CGPoint, to b: CGPoint, midX: CGFloat, radius: CGFloat = radius,
                              arcSteps: Int = 8) -> [CGPoint] {
    let dy = b.y - a.y
    let mx = min(max(midX, min(a.x, b.x)), max(a.x, b.x))
    if abs(dy) < 0.5 { return [a, b] }
    let sx1: CGFloat = mx >= a.x ? 1 : -1, sx2: CGFloat = b.x >= mx ? 1 : -1, sy: CGFloat = dy > 0 ? 1 : -1
    let r = max(0, min(radius, abs(mx - a.x), abs(b.x - mx), abs(dy) / 2))
    var pts: [CGPoint] = [a]
    // Narożnik 1: z poziomu (kierunek sx1) w pion (sy). Środek łuku przesunięty o r w obu osiach.
    func arc(center c: CGPoint, from s: CGFloat, to e: CGFloat) {
      var d = e - s
      if d > .pi { d -= 2 * .pi }
      if d < -.pi { d += 2 * .pi }
      for i in 1...arcSteps {
        let t = s + d * CGFloat(i) / CGFloat(arcSteps)
        pts.append(CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)))
      }
    }
    if r > 0 {
      pts.append(CGPoint(x: mx - sx1 * r, y: a.y))
      let c1 = CGPoint(x: mx - sx1 * r, y: a.y + sy * r)
      arc(center: c1, from: atan2(-sy, 0), to: atan2(0, sx1))
      pts.append(CGPoint(x: mx, y: b.y - sy * r))
      let c2 = CGPoint(x: mx + sx2 * r, y: b.y - sy * r)
      arc(center: c2, from: atan2(0, -sx2), to: atan2(sy, 0))
    } else {
      pts.append(CGPoint(x: mx, y: a.y))
      pts.append(CGPoint(x: mx, y: b.y))
    }
    pts.append(b)
    return pts
  }

  public static func length(_ pts: [CGPoint]) -> CGFloat {
    zip(pts, pts.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
  }

  /// Punkt w ułamku `t` długości łamanej (jasny punkt wysyłki).
  public static func point(on pts: [CGPoint], t: Double) -> CGPoint {
    guard let first = pts.first else { return .zero }
    let total = length(pts)
    guard total > 0 else { return first }
    var left = CGFloat(min(max(t, 0), 1)) * total
    for (p, q) in zip(pts, pts.dropFirst()) {
      let seg = hypot(q.x - p.x, q.y - p.y)
      if left <= seg, seg > 0 {
        let k = left / seg
        return CGPoint(x: p.x + (q.x - p.x) * k, y: p.y + (q.y - p.y) * k)
      }
      left -= seg
    }
    return pts.last ?? first
  }
}
