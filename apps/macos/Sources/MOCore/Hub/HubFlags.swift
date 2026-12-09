// Onboarding 2, pakiet A: jedyne zapisane stany okna „Set Up” (projekt.md §1 reguła 2) — „pominięto”, „nie dla mnie”,
// „widziano” i poziom obejrzanych nowości. Wszystko inne liczy się z faktów (`HubSteps`).
import Foundation

public struct HubFlagSet: Equatable, Sendable {
  public var skipped: Set<HubStepID>
  public var notForMe: Set<HubStepID>
  public var trySeen: Bool
  public var learnOpened: Bool
  public init(skipped: Set<HubStepID> = [], notForMe: Set<HubStepID> = [], trySeen: Bool = false, learnOpened: Bool = false) {
    self.skipped = skipped; self.notForMe = notForMe; self.trySeen = trySeen; self.learnOpened = learnOpened
  }
}

public enum HubFlags {
  public static func skippedKey(_ id: HubStepID) -> String { "hub.skipped.\(id.rawValue)" }
  public static func notForMeKey(_ id: HubStepID) -> String { "hub.notForMe.\(id.rawValue)" }
  public static let trySeen = "hub.trySeen"
  public static let learnOpened = "hub.learnOpened"
  public static let whatsNewLevel = "whatsNew.level"
  /// Glauka: osobne „arkusz pokazano” dla Talk i Look (projekt §4.2).
  public static let talkSheetShown = "glauka.consentShown.talk"
  public static let lookSheetShown = "glauka.consentShown.look"

  public static func load(_ s: FlagStorage) -> HubFlagSet {
    var f = HubFlagSet()
    for id in HubStepID.allCases {
      if s.object(forKey: skippedKey(id)) as? Bool == true { f.skipped.insert(id) }
      if s.object(forKey: notForMeKey(id)) as? Bool == true { f.notForMe.insert(id) }
    }
    f.trySeen = s.object(forKey: trySeen) as? Bool ?? false
    f.learnOpened = s.object(forKey: learnOpened) as? Bool ?? false
    return f
  }

  public static func skip(_ id: HubStepID, _ s: FlagStorage) { s.set(true, forKey: skippedKey(id)) }
  /// Wejście w krok, który był pominięty („Start now”) — znika „Skipped”.
  public static func unskip(_ id: HubStepID, _ s: FlagStorage) { s.removeObject(forKey: skippedKey(id)) }
  public static func notForMe(_ id: HubStepID, _ s: FlagStorage) { s.set(true, forKey: notForMeKey(id)) }
  public static func markTrySeen(_ s: FlagStorage) { s.set(true, forKey: trySeen) }
  public static func markLearnOpened(_ s: FlagStorage) { s.set(true, forKey: learnOpened) }

  public static func seenLevel(_ s: FlagStorage) -> Int { (s.object(forKey: whatsNewLevel) as? Int) ?? 0 }
  public static func saveSeenLevel(_ level: Int, _ s: FlagStorage) { s.set(level, forKey: whatsNewLevel) }
}
