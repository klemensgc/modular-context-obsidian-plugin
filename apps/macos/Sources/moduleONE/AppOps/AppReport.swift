// Zgłoszenie agenta (`modularos report`) w wykonawcy `app.do`: usługa składa je i wysyła sama, ale dopiero po tej
// ramce (`about.report`, wartość = numer). Aplikacja sprawdza drugi raz u siebie: wołający to sesja agenta (nie człowiek
// w Terminalu), przełącznik „Let agents change modularOS” (sprawdzony wcześniej w `change`) i raporty użycia włączone
// przez człowieka; potem zapisuje ślad: szara linia przy wcięciu i wpis w dzienniku zmian z numerem. Bez pytania:
// zgodą jest „tak” człowieka w rozmowie, a ślad mówi mu, że zgłoszenie wyszło.
import MOCore

extension AppOpsExecutor {
  /// Raporty użycia włączone przez człowieka (stan aplikacji, nie słowo usługi). Testy podmieniają.
  static var reportsAllowed: () -> Bool = { Telemetry.client?.switchAllows == true }

  /// Paczka to zgłoszenie agenta: jedna pozycja `about.report`.
  static func isReport(_ req: AppOpsDoRequest) -> Bool {
    req.changes.count == 1 && req.changes[0].key == .aboutReport
  }

  /// Kontrola i ślad zgłoszenia; `fail` odpowiada odmową, `done` wynikiem.
  func acceptReport(_ req: AppOpsDoRequest, fail: (AppOpsReason?) -> Void, done: (AppOpsReply) -> Void) {
    let code = req.changes[0].value
    guard req.from.agent != .terminal else {
      log("agent.report no-session")
      return fail(.noSession)
    }
    guard ReportCode.valid(code) else {
      log("agent.report bad-value")
      return fail(.badValue)
    }
    guard Self.reportsAllowed() else {
      log("agent.report reports-off")
      return fail(.applyFailed)
    }
    let c = AppOpsChange(key: .aboutReport, value: code)
    changes.append(AgentChangeStore.entry(at: now(), agent: req.from.agent, key: .aboutReport, value: code, result: .applied))
    trail(AppAskTrailLine(caller: req.from.agent, key: c.key, value: code))
    log("agent.report accepted")
    done(.value(AppOpsWire.doValue(.applied, results: [(key: c.key, result: .applied, undo: nil)])))
  }
}
