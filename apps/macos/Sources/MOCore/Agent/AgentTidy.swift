// `modularos do list.clear-finished` od agenta: chowa skończone i bezczynne wiersze listy przy wcięciu, ale nigdy
// wiersza z wynikiem, którego człowiek jeszcze nie obejrzał (`unseen`). Gest człowieka („Clear finished”) idzie dalej
// przez `POST /api/tidy` i chowa także nieobejrzane; ten typ liczy wyłącznie drogę agenta (każdy wiersz osobno przez
// `POST /api/dismiss`). Pracujący, czekający, przypięci i śledzeni zostają.
import Foundation

public enum AgentTidy {
  /// Identyfikatory wierszy do schowania, w kolejności listy (główna, potem „Others”). Demon bez pola `unseen`
  /// (`unseenKnown == false`): każdy `done` liczy się jako nieobejrzany i zostaje.
  public static func targets(mine: WidgetMine, rows: [String: WidgetAgent], followed: Set<String>) -> [String] {
    let unseen = Set(mine.unseen)
    var seen = Set<String>()
    return (mine.visible + mine.others).filter { id in
      guard seen.insert(id).inserted, let a = rows[id] else { return false }
      guard !mine.pin(id).pinned, !followed.contains(id) else { return false }
      switch a.group {
      case "idle": return true
      case "done": return mine.unseenKnown && !unseen.contains(id)
      default: return false
      }
    }
  }
}
