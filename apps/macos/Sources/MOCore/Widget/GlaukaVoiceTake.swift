// Nagranie kapsuły Glauki związane z rozmową, w której wystartowało: `rid` nagrania i wątek (`conversationId`).
// Tekst rozpoznany z innego nagrania albo po zmianie wątku („New chat”) nie trafia do bieżącej rozmowy.
import Foundation

public struct GlaukaVoiceTake: Equatable, Sendable {
  public private(set) var rid: String?
  public private(set) var conversationId: String?

  public init() {}

  /// Nagranie `rid` naprawdę wystartowało w wątku `conversationId`.
  public mutating func started(rid: String?, conversationId: String) {
    self.rid = rid
    self.conversationId = conversationId
  }

  /// Nagranie anulowane albo skończone bez tekstu.
  public mutating func clear() {
    rid = nil
    conversationId = nil
  }

  /// Tekst nagrania `rid`, gdy bieżący wątek to `conversationId`: przyjęty tylko z nagrania, które wystartowało w tym
  /// wątku. Jeden tekst na nagranie: tekst tego nagrania zdejmuje wiązanie; spóźniony tekst innego nagrania odpada
  /// i nie zdejmuje wiązania trwającego.
  public mutating func accept(rid: String?, conversationId: String) -> Bool {
    guard let r = self.rid, let c = self.conversationId, r == rid else { return false }
    clear()
    return c == conversationId
  }
}
