// Czysta decyzja „czy wolno wysłać usłudze klucz instalacji” z faktów o własnym bundlu. Fakty zbiera aplikacja
// (`moduleONE/Multiplayer/BundleCheck.swift`, wywołania `Sec*` poza wątkiem głównym, przy każdym starcie dziecka);
// tu tylko reguła, testowana na atrapach. Trzy warunki, wszystkie muszą być spełnione:
//   1. proces działa z bundla `.app` (binarka z `.build/` nigdy nie dostaje klucza);
//   2. podpis działającego procesu nie jest ad hoc (ani brak podpisu);
//   3. bundel na dysku, z zasobami i kodem zagnieżdżonym (`Contents/Helpers/node`, `Resources/daemon/dockd.cjs`),
//      przechodzi sprawdzenie z wymaganiem wyznaczonym działającego procesu.
// Niezgodność = brak ramki klucza i `enabled:false` (panel: „This copy of modularOS can’t be verified.”).
import Foundation

/// Podpis działającego procesu (jak `CodeSignature` w aktualizacjach, bez Team ID, którego tu nie potrzeba).
public enum BundleSignatureKind: Equatable, Sendable {
  case unsigned
  case adhoc
  /// Prawdziwy podpis (lokalna tożsamość albo Team ID).
  case signed
}

public struct BundleFacts: Equatable, Sendable {
  /// Proces działa z bundla `.app`.
  public var runningFromAppBundle: Bool
  public var signature: BundleSignatureKind
  /// Wynik `SecStaticCodeCheckValidity` bundla na dysku z wymaganiem wyznaczonym działającego procesu;
  /// nil = nie sprawdzano (bo wcześniejszy warunek już odmówił) albo nie dało się wyznaczyć wymagania.
  public var satisfiesDesignatedRequirement: Bool?

  public init(runningFromAppBundle: Bool, signature: BundleSignatureKind, satisfiesDesignatedRequirement: Bool?) {
    self.runningFromAppBundle = runningFromAppBundle
    self.signature = signature
    self.satisfiesDesignatedRequirement = satisfiesDesignatedRequirement
  }
}

public enum KeyGateDecision: Equatable, Sendable {
  case allow
  case deny(String)

  public var allowed: Bool { self == .allow }
}

public enum MultiplayerKeyGate {
  public static func decide(_ f: BundleFacts) -> KeyGateDecision {
    guard f.runningFromAppBundle else { return .deny("not-bundle") }
    switch f.signature {
    case .unsigned: return .deny("unsigned")
    case .adhoc: return .deny("adhoc")
    case .signed: break
    }
    guard f.satisfiesDesignatedRequirement == true else { return .deny("requirement") }
    return .allow
  }
}

/// Zbieracz faktów o bundlu (w aplikacji `Sec*`, w testach atrapa). Woła się poza wątkiem głównym.
public protocol BundleChecking: AnyObject {
  func facts() -> BundleFacts
}
