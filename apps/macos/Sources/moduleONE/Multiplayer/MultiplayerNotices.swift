// Powiadomienia systemowe Multiplayera (pytanie od osoby, prośba do agenta i prośba o parę z własnego linku tego Maca;
// zaproszenie kodem ich nie daje) przez centrum powiadomień macOS. Treść bez treści pytania, loginu, linku i kodu
// (ekran blokady). Klik otwiera kartę pod wcięciem (pytanie albo People z kartą zgody), a gdy ta nie może stać, okno
// Ustawień. Wynik dodania wraca do strażnika skrzynki: wpis o powiadomieniu powstaje dopiero po udanym dodaniu.
// Delegatem centrum jest `GitUpdater` (jeden na aplikację); on oddaje tu odpowiedzi
// z kategorii Multiplayera. Bez zgody na powiadomienia zostaje sam znak w pasie. Log tylko klasami.
// Powiadomienie o pytaniu, które przestało czekać, i każde przy wyłączonym Multiplayerze znika z Centrum powiadomień
// (`withdraw`, `withdrawAll`); powiadomienia z poprzedniego uruchomienia przejmuje strażnik skrzynki (`delivered`).
import AppKit
import MOCore
import UserNotifications

final class MultiplayerNotices: NSObject, MultiplayerNotifying {
  static let shared = MultiplayerNotices()
  static let category = "modularos.multiplayer"
  static let prefix = "multiplayer."
  /// Pytania już wycofane (wątek główny): spóźnione dodanie po zgodzie systemu ich nie pokaże.
  private var withdrawn: Set<String> = []

  func deliver(_ n: MultiplayerNotice, done: @escaping (Bool) -> Void) {
    // Poza pakietem `.app` (testy, uprząż) centrum powiadomień nie ma tożsamości aplikacji.
    guard Bundle.main.bundleURL.pathExtension == "app" else { return done(false) }
    let c = UNUserNotificationCenter.current()
    if c.delegate == nil { c.delegate = GitUpdater.shared }
    withdrawn.remove(n.id)
    c.requestAuthorization(options: [.alert]) { granted, _ in
      DispatchQueue.main.async {
        guard granted else { return done(false) }
        self.add(n, to: c, done: done)
      }
    }
  }

  /// Dodanie do centrum; wynik dopiero z odpowiedzi systemu. Wycofane w międzyczasie nie wychodzi (i liczy się jako
  /// dodane: strażnik nie ma po co go ponawiać).
  private func add(_ n: MultiplayerNotice, to c: UNUserNotificationCenter, done: @escaping (Bool) -> Void) {
    guard !withdrawn.contains(n.id) else { return done(true) }
    let content = UNMutableNotificationContent()
    content.title = n.title
    content.body = n.body
    content.categoryIdentifier = MultiplayerNotices.category
    switch n.target {
    case let .question(id): content.userInfo = ["question": id]
    case let .pair(peerId): content.userInfo = ["pair": peerId]
    }
    c.add(UNNotificationRequest(identifier: Self.prefix + n.id, content: content, trigger: nil)) { error in
      DispatchQueue.main.async { done(error == nil) }
    }
  }

  /// Zgoda systemu na powiadomienia jest (odczyt ustawień; okna zgody nie pokazuje).
  func allowedNow(_ done: @escaping (Bool) -> Void) {
    guard Bundle.main.bundleURL.pathExtension == "app" else { return done(false) }
    UNUserNotificationCenter.current().getNotificationSettings { s in
      let ok = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
      DispatchQueue.main.async { done(ok) }
    }
  }

  /// Pytanie przestało czekać albo przyjmowanie (Multiplayer) jest wyłączone: powiadomienie znika z Centrum
  /// powiadomień, a jeszcze niepokazane nie wyjdzie.
  func withdraw(ids: [String]) {
    guard Bundle.main.bundleURL.pathExtension == "app", !ids.isEmpty else { return }
    withdrawn.formUnion(ids)
    let c = UNUserNotificationCenter.current()
    let names = ids.map { Self.prefix + $0 }
    c.removePendingNotificationRequests(withIdentifiers: names)
    c.removeDeliveredNotifications(withIdentifiers: names)
  }

  /// Pytania z powiadomień Multiplayera, które wiszą w Centrum powiadomień (także z poprzedniego uruchomienia).
  func delivered(_ done: @escaping ([String]) -> Void) {
    guard Bundle.main.bundleURL.pathExtension == "app" else { done([]); return }
    UNUserNotificationCenter.current().getDeliveredNotifications { list in
      let ids = list.map(\.request.identifier).filter { $0.hasPrefix(Self.prefix) }.map { String($0.dropFirst(Self.prefix.count)) }
      DispatchQueue.main.async { done(ids) }
    }
  }

  /// Multiplayer wyłączony na starcie aplikacji: żadne powiadomienie Multiplayera nie zostaje.
  func withdrawAll() {
    delivered { [weak self] ids in self?.withdraw(ids: ids) }
  }

  /// Użytkownik odmówił powiadomień (wtedy pod `people` stoi jedna linia); nieustalona zgoda to nie odmowa.
  func deniedNow(_ done: @escaping (Bool) -> Void) {
    guard Bundle.main.bundleURL.pathExtension == "app" else { done(false); return }
    UNUserNotificationCenter.current().getNotificationSettings { s in
      DispatchQueue.main.async { done(s.authorizationStatus == .denied) }
    }
  }

  /// Klik w powiadomienie Multiplayera (wołane przez delegata centrum na wątku głównym).
  func open(_ response: UNNotificationResponse) {
    let info = response.notification.request.content.userInfo
    if let id = info["question"] as? String { MultiplayerWiring.shared.openQuestion(id) }
    if let peerId = info["pair"] as? String { MultiplayerWiring.shared.openPair(peerId) }
  }
}
