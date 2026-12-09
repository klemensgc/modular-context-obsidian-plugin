// Ekran otwarty na prośbę agenta (`modularos show SCREEN`, `app.show`): znacznik, dzięki któremu okno pokazuje zdanie
// o wołającym („Claude asked to show this.”, „Codex asked to show this.”, „A command on this Mac asked to show this.”,
// potem „Only you decide here.”) i nie bierze otwarcia za zgodę. Znacznik żyje do zamknięcia okna.
import Foundation

public struct AgentShowRequest: Equatable, Sendable {
  public var screen: String
  public var caller: AgentCaller
  public var at: Date

  public init(screen: String, caller: AgentCaller, at: Date = Date()) {
    self.screen = screen
    self.caller = caller
    self.at = at
  }

  /// Zdanie nad treścią okna.
  public var sentence: String { AgentCopy.shownOnRequest(caller) }
}

/// Bieżące prośby o ekran (jedna na ekran). Wykonawca `app.show` stawia, okno zdejmuje przy zamknięciu.
public final class AgentShowRequests {
  public static let shared = AgentShowRequests()
  private var byScreen: [String: AgentShowRequest] = [:]
  private let lock = NSLock()

  public init() {}

  public func mark(_ r: AgentShowRequest) { lock.lock(); byScreen[r.screen] = r; lock.unlock() }
  public func request(for screen: String) -> AgentShowRequest? { lock.lock(); defer { lock.unlock() }; return byScreen[screen] }
  public func clear(_ screen: String) { lock.lock(); byScreen[screen] = nil; lock.unlock() }
}
