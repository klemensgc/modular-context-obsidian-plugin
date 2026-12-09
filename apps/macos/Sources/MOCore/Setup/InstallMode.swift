// Tryb tej kopii aplikacji i decyzja startu (pierwsze uruchomienie gotowej aplikacji z obrazu .dmg). Czyste funkcje bez
// procesów i bez AppKit.
//
// Tryb wynika WYŁĄCZNIE z paczki: `.readyApp`, gdy aplikacja leży w bundlu `.app`, a jej `BUILDINFO.json` niesie
// odcisk drzewa eksportu (`exportTree`, tylko `make-app.sh --przenosny` z `zbuduj-dmg.sh`). Obecność katalogu źródeł
// na dysku nie zmienia trybu: kopia z obrazu na Macu z klonem źródeł nadal jest gotową aplikacją, a kopia zbudowana ze
// źródeł bez klonu nadal jest budową ze źródeł.
//
// Start gotowej aplikacji (`ReadyAppStart.decide`): przy samym uruchomieniu nic się nie zakłada. Usługa (proces
// potomny aplikacji, jak w budowie ze źródeł) startuje dopiero po geście „Start modularOS” w oknie „Get started” albo
// „Start” w oknie Set Up (`ReadyAppGate.accepted`);
// przy instalacji ze źródeł na tym Macu najpierw jeden wybór („use this app” / „keep the source build”), a do tego czasu
// ta kopia nie startuje usługi i niczego nie przepina.
import Foundation

public enum InstallMode: String, Equatable, Sendable {
  /// Gotowa aplikacja z obrazu .dmg: bez kroków budowy, aktualizacje tylko przez Sparkle.
  case readyApp
  /// Aplikacja zbudowana na tym Macu ze źródeł (`start.sh`, `scripts/zbuduj.sh`) albo uruchomiona spoza bundla.
  case sourceBuild

  /// `isAppBundle`: rozszerzenie bundla to `.app`. `buildInfo`: odczyt `Contents/Resources/BUILDINFO.json`.
  public static func detect(isAppBundle: Bool, buildInfo: BuildInfoLoad) -> InstallMode {
    guard isAppBundle, let b = buildInfo.info, b.exportTree != nil else { return .sourceBuild }
    return .readyApp
  }

  /// Wartość `MO_SETUP_MODE` dla silnika Set Up (nil = tryb domyślny silnika, czyli budowa ze źródeł).
  public var engineMode: String? { self == .readyApp ? "app" : nil }
}

/// Gest w oknie Set Up, po którym gotowa aplikacja zakłada usługę (klucz w ustawieniach aplikacji).
public enum ReadyAppGate {
  public static let acceptedKey = "readyApp.setupAccepted"

  public static func accepted(storage: FlagStorage) -> Bool { storage.object(forKey: acceptedKey) as? Bool ?? false }

  public static func markAccepted(storage: FlagStorage) { storage.set(true, forKey: acceptedKey) }
}

/// Co aplikacja robi przy starcie.
public enum ReadyAppStart: Equatable, Sendable {
  /// Jak dotąd: nadzorca usługi startuje od razu (budowa ze źródeł albo gotowa aplikacja po geście).
  case normal
  /// Gotowa aplikacja przed gestem: nadzorca powstaje, ale usługa czeka na „Start modularOS” w oknie „Get started”.
  case waitForSetUp
  /// Instalacja ze źródeł na tym Macu, bez wyboru: usługa nie startuje, okno Set Up pokazuje wiersz wyboru.
  case chooseFirst
  /// Wybrano „keep the source build”: usługa nie startuje, okno mówi jednym zdaniem, czego używać.
  case keepSource

  /// Czy nadzorca może od razu uruchomić usługę.
  public var startsService: Bool { self == .normal }

  /// Czy zamknięcie okna Set Up kończy tę kopię (bez usługi trzymałaby blokadę jednej instancji i blokowała
  /// otwarcie budowy ze źródeł).
  public var quitsWithWindow: Bool { self == .chooseFirst || self == .keepSource }

  public static func decide(mode: InstallMode, accepted: Bool, collision: SourceInstallCollision,
                            choice: SourceInstallChoice?) -> ReadyAppStart {
    guard mode == .readyApp else { return .normal }
    if collision.isPresent {
      switch choice {
      case .useThisApp?: return accepted ? .normal : .waitForSetUp
      case .keepSource?: return .keepSource
      case nil: return .chooseFirst
      }
    }
    return accepted ? .normal : .waitForSetUp
  }

  /// Co zrobić z prośbą o start usługi. Gestem zgody jest wyłącznie przycisk „Start modularOS” w oknie „Get started”
  /// albo „Start” w oknie Set Up (ta sama droga); przed gestem każde inne miejsce (menu paska, Settings, menu główne)
  /// otwiera okno „Get started” z tym przyciskiem. Okno Set Up nie otwiera się z tej drogi samo.
  public func onStartRequest(from source: ServiceStartSource) -> ServiceStartAction {
    switch self {
    case .normal: return .start
    case .waitForSetUp: return source.isGesture ? .allowByGesture : .openGetStarted
    case .chooseFirst, .keepSource: return .ignore
    }
  }

  /// Czy główny przycisk okna Set Up bierze Enter: przed gestem nie (usługę uruchamia tylko kliknięcie).
  public var mainButtonTakesEnter: Bool { self != .waitForSetUp }
}

/// Skąd przyszła prośba o start usługi.
public enum ServiceStartSource: Equatable, Sendable {
  /// „Start” albo „Fix everything” w oknie Set Up.
  case setUpWindow
  /// „Start modularOS” (i „Try again” po błędzie) w kroku 1 okna „Get started”.
  case getStartedWindow
  /// Menu paska („Restart service”), Settings, menu główne, Health Check.
  case elsewhere

  /// Świadomy gest człowieka przy przycisku, który mówi, co uruchamia.
  public var isGesture: Bool { self == .setUpWindow || self == .getStartedWindow }
}

public enum ServiceStartAction: Equatable, Sendable {
  case start, allowByGesture, openGetStarted, ignore
}
