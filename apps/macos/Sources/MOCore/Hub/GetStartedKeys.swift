// Okno „Get started”: który przycisk może dostać fokus klawiatury. Twarda linia: przycisk, który wyraża zgodę albo
// zmienia coś na Macu (zapis hooków, Terminal, odczyt dawnych promptów, start usługi, instalacja, cofnięcie, usunięcie,
// przełącznik), uruchamia wyłącznie kliknięcie. Nie jest przyciskiem domyślnym okna, nie ma skrótu i nie bierze fokusu
// (Tab do niego nie prowadzi, więc spacja go nie uruchomi). Przyciski, które tylko prowadzą po oknie („‹ Get started”,
// „Not now”, „Skip”, „Done for now”, „Continue”), zachowują zwykłą obsługę klawiatury, ale żaden nie jest domyślny.
// Jedyne miejsce tej decyzji; woła je każdy przycisk i przełącznik okna (widoki w `moduleONE/Hub` i `Onboarding`).
import Foundation

/// To, co robi przycisk okna „Get started”: akcja ekranu kroku, zdarzenie ekranu Connect, akcja listy pierwszego
/// okna, „Invite” albo przycisk widoku, który niczego nie zmienia (powrót, „Show command”, „Copy”, „More”, „Close”).
public enum GetStartedPress: Equatable, Sendable {
  case hub(HubAction)
  case connect(ConnectEvent)
  case first(FirstLaunchAction)
  /// „Invite” w wierszu „Work with someone” (Settings › Plugins › Multiplayer z linkiem zaproszenia).
  case invite
  /// Przycisk w wierszu ekranu Connect (`OnbButton`): „Copy” i „Show changes” niczego nie zmieniają, reszta tylko klikiem.
  case onb(OnbAction)
  /// Przycisk samego widoku: powrót do listy, „Show command”, „Copy”, „More”, „Close” arkusza, odnośnik pokazu.
  case view
}

public enum GetStartedKeys {
  /// Czy przycisk wyraża zgodę albo zmienia coś na Macu (wtedy wyłącznie kliknięcie). W razie wątpliwości: tak.
  public static func changesMac(_ p: GetStartedPress) -> Bool {
    switch p {
    case let .hub(a): return changesMac(a)
    case let .connect(e): return changesMac(e)
    case let .first(a):
      switch a {
      // „Show Terminal” wysuwa okno innego programu: wyłącznie kliknięcie.
      case .startService, .quitCopy, .showTerminal: return true
      case let .hub(h): return changesMac(h)
      case .chooseSource, .connect, .showMe, .meetGuide, .toggleMore, .repair, .showTailscale, .howItWorks: return false
      }
    case .invite: return true
    case let .onb(a):
      switch a {
      case .copy, .showChanges: return false
      default: return true
      }
    case .view: return false
    }
  }

  /// Czy przycisk może dostać fokus klawiatury (Tab, potem spacja). Przycisk zgody albo zmiany na Macu nigdy.
  public static func takesKeyboardFocus(_ p: GetStartedPress) -> Bool { !changesMac(p) }

  static func changesMac(_ a: HubAction) -> Bool {
    switch a {
    // Zgoda na odczyt i wszystko, co zmienia jej zakres albo uruchamia odczyt, budowę, usunięcie.
    case .allowRead, .learnStart, .continueReading, .checkAgain, .tryAgain, .build, .stop, .deleteRead, .deleteAll,
         .toggleProject, .allProjectsOff, .chooseScope:
      return true
    // Terminal, usługa, aplikacja, instalacje, Tailscale, przeglądarka, aktualizacje.
    case .openTerminal, .openNotesTerminal, .restartService, .restartApp, .installClaude, .installObsidian,
         .installTailscale, .cancelInstall, .downloadPage, .openTailscale, .checkUpdates:
      return true
    // Hooki, odinstalowanie, vault Obsidiana, doradcy, foldery.
    case .undoHooks, .uninstall, .chooseObsidianVault, .addToObsidian, .startVaultFromMaterial, .toggleAdvisor,
         .addFolder:
      return true
    case .next, .doneForNow, .skip, .notNow, .close, .goTo, .showGlauka, .changeShortcuts, .glaukaSettings,
         .openProjects, .projectsDone, .openVault, .seePrompts, .copyNotesCommand, .showDrum, .openGallery, .notForMe,
         .openRemote, .openSecrets, .details, .copyReport, .checkThisMac, .gotIt, .telemetrySettings, .skipItem,
         .showList, .openPlugins:
      return false
    }
  }

  static func changesMac(_ e: ConnectEvent) -> Bool {
    switch e {
    case .connect, .toggleCodex, .installClaude, .startSession, .startCodexSession, .undo, .openSetup:
      return true
    case .notNow, .done, .continueSetup, .tour, .meetGuide, .backToStart, .closed:
      return false
    // Zdarzenia automatu, nie przyciski: gdyby kiedyś stanęły na przycisku, wyłącznie kliknięcie.
    case .start, .claude, .daemon, .sessions, .hookEvents, .codexDetected, .previewOutput, .installOutput,
         .undoPreviewOutput, .undoOutput, .terminal:
      return true
    }
  }
}
