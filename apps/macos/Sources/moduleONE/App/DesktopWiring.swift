// Wpięcie WP-DESKTOP (DT-22, integrator; K0-29: jeden pisarz `AppDelegate`): widget przy wcięciu (DT-4…DT-7, DT-13),
// tor głosu (DT-8…DT-11), ustawienia widgetu (DT-19) i onboarding (DT-17/DT-18) spięte w jednym miejscu, żeby
// `AppDelegate` wołał tylko `install()`, `previewWidget()` i `onboardingFinished()`.
//   · ustawienia (`WidgetSettingsStore.app`) → `WidgetSettingsApplier` → start/stop widgetu i czytanie na głos; widget
//     startuje, gdy usługa żyje i hooki są założone (`WidgetGate`, z obserwatora `HooksMonitor` i stanu
//     nadzorcy), niezależnie od przewodnika; kto ukończył przewodnik albo minął jego kroki konfiguracji, ma widget od
//     razu jak dotąd (`OnboardingFlow.widgetAllowed`); raz włączony zostaje (`widget.unlocked`); wyłączony
//     w Ustawieniach nie startuje;
//   · „Answer” / „Show log” → terminal agenta (UX1 P1, `WidgetController.focusAgent`); „Open board” →
//     `AppActions.openBoard` (duże okno tablicy, K0-86) tylko w trybie z tablicą testową (UX1 P2, `AppModeWiring`);
//   · mikrofon widgetu = `MicButton` toru głosu z żywym stanem; dyktowanie zastępuje wiersz Glauki (`WidgetDictation`,
//     makieta `Notch-dyktowanie`) i trzyma widget rozwinięty do końca nagrania;
//   · odpowiedź Glauki, cofnięcie i szkice nie wiszą pod skorupą: stoją na lewej powierzchni przy postaci
//     (`GlaukaReplySurface`, rysowana przez `GlaukaPetController`);
//   · twarze Glauki (medalion w dymku, dyktowaniu i kroku 4 onboardingu) = dane w kodzie (`GlaukaMedallion`).
//   · R3 W2: Glauka-pet (`GlaukaPetController`: pływająca sowa przy lewym skrzydle, kapsuła ołówek/fala, rozmowa
//     z personą Glauki) i UI superagenta (wiersz „Superagent”, przełącznik auto, obwódka taba, odliczanie trzymające
//     widget) — spięte z W1 wyłącznie przez `WidgetR3Bridge`; nagranie z fali kapsuły nie pokazuje wiersza
//     dyktowania w widgecie (kapsuła ma własną falę).
// Log tylko klasami (K0-32). Wątek główny.
import AppKit
import Combine
import MOCore
import SwiftUI

extension WidgetController: WidgetSwitching {
  func startWidget() { start(port: { AppConfig.paths.port }) }
  func stopWidget() { stop() }
}

extension SpeechCoordinator: SpeechSwitching {}

/// Mikrofon widgetu z żywym stanem toru głosu (klik = start / stop i wysyłka, K0-82).
struct WidgetMicLive: View {
  @ObservedObject var voice: WidgetVoice = .shared

  var body: some View {
    MicButton(state: voice.mic.state) { voice.micClicked() }
  }
}

final class DesktopWiring {
  static let shared = DesktopWiring()

  private(set) var applier: WidgetSettingsApplier?
  private var subscriptions = Set<AnyCancellable>()
  private var settingsObserver: UUID?
  private var hooksObserver: UUID?
  private var installed = false
  /// Nadzorca w `running` (ustawia `AppDelegate.daemonStateChanged`).
  var daemonRunning = false { didSet { if daemonRunning != oldValue { reevaluateWidget() } } }

  /// Po `VoiceBridge.install()` (krok 9) i przed `AppUpdater.start` (krok 12). Idempotentne.
  func install() {
    guard !installed else { return }
    installed = true
    GlaukaFace.image = GlaukaMedallion.calm
    GlaukaFace.failureImage = GlaukaMedallion.failure
    OnbArt.glaukaFace = GlaukaMedallion.calm

    let voice = WidgetVoice.shared
    voice.install(port: AppConfig.paths.port)

    let w = WidgetController.shared
    w.onOpenBoard = { _ in AppActions.shared.openBoard?() }
    w.boardAvailable = AppModeWiring.shared.current.showsBoardWindow
    w.onMic = { WidgetVoice.shared.micClicked() }
    // Kierunek A: wiersz głosu rozłożonego pytania = dyktowanie odpowiedzi do agenta.
    w.onAnswerMic = { id, rid in WidgetVoice.shared.micClicked(answerTo: id, requestId: rid) }
    voice.onAnswerText = { id, rid, text in WidgetController.shared.answerText(id, requestId: rid, text) }
    w.micAvailable = true
    w.setMicSlot(AnyView(WidgetMicLive()))
    w.onHidden = {
      WidgetVoice.shared.widgetHidden()
      GlaukaPetController.shared.widgetHidden()
    }
    GlaukaPetController.shared.install()

    // Ramka skorupy mówi pecie, czy widget stoi na ekranie (nil = schowany) — decyduje W1, nie migawka.
    w.onShellFrame = { r in GlaukaPetController.shared.widgetShell(r) }
    // Prawa powierzchnia (lista agentów Twojego Maca) stoi za skorupą; okno powstaje dopiero przy włączonym Multiplayerze.
    RightSurfaceController.shared.install(widget: w)
    voice.$mic
      .sink { m in DispatchQueue.main.async { DesktopWiring.dictationChanged(m) } }
      .store(in: &subscriptions)
    voice.$mic
      .sink { m in
        DispatchQueue.main.async {
          WidgetController.shared.setVoiceTarget(m.state.busy ? WidgetVoice.shared.answerTarget : nil)
        }
      }
      .store(in: &subscriptions)

    let a = WidgetSettingsApplier(widget: w, speech: voice.speech,
                                  widgetAllowed: WidgetGate.allowed(storage: UserDefaults.standard, hooks: nil,
                                                                    daemonRunning: false))
    applier = a
    a.apply(WidgetSettingsStore.app.value)
    settingsObserver = WidgetSettingsStore.app.observe { [weak a] s in a?.apply(s) }
    hooksObserver = HooksMonitor.shared.observe { [weak self] _ in self?.reevaluateWidget() }
    log("widget.wiring gotowy allowed=\(a.widgetAllowed ? 1 : 0) enabled=\(WidgetSettingsStore.app.value.widgetEnabled ? 1 : 0)")
  }

  /// „Show me in the notch” w kroku 4 onboardingu: widget na chwilę rozwinięty (także przed końcem onboardingu).
  func previewWidget() {
    WidgetController.shared.start(port: { AppConfig.paths.port })
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { WidgetController.shared.previewExpand() }
  }

  /// „Got it” w onboardingu: od teraz widget wolno pokazać (start, jeśli nie jest wyłączony w Ustawieniach).
  func onboardingFinished() {
    applier?.widgetAllowed = true
  }

  /// warunek techniczny (usługa żyje, hooki założone) — przy każdym werdykcie hooków i zmianie stanu nadzorcy.
  /// Raz włączony widget zostaje włączony (restart demona nie gasi go na chwilę) i zapisuje `widget.unlocked`.
  func reevaluateWidget() {
    guard let a = applier, !a.widgetAllowed else { return }
    let s = HooksMonitor.shared.snapshot
    let hooks = s.phase == .done ? s.verdict?.state : nil
    guard WidgetGate.allowed(storage: UserDefaults.standard, hooks: hooks, daemonRunning: daemonRunning) else { return }
    WidgetGate.markUnlocked(storage: UserDefaults.standard)
    a.widgetAllowed = true
    log("widget.allowed hooks=\(hooks?.rawValue ?? "-") daemon=\(daemonRunning ? 1 : 0)")
  }

  /// Dyktowanie. Odpowiedź agentowi (kierunek A, WP-MINIMAL-A §4.5 pkt 4): stan mikrofonu w wierszu głosu
  /// rozłożonego pytania (częściowa transkrypcja albo notka mikrofonu w tej samej linii, bez dodatkowej wysokości).
  /// Komendant (tylko treść sprzed R2): wiersz dyktowania zastępuje wiersz Glauki, druga linia powiększa skorupę.
  private static func dictationChanged(_ m: WidgetVoiceModel) {
    let w = WidgetController.shared
    guard !WidgetVoice.shared.capsuleTarget else {
      w.setDictation(nil)
      w.setVoiceLine(nil, busy: false)
      return
    }
    if w.model.isMine {
      w.setDictation(nil)
      let text = m.partial.flatMap { $0.isEmpty ? nil : $0 } ?? (m.state == .idle ? m.notice?.text : nil)
      w.setVoiceLine(text, busy: m.state.busy && WidgetVoice.shared.answerTarget != nil)
      return
    }
    guard m.state.busy || m.notice != nil else {
      w.setDictation(nil)
      return
    }
    var extra: CGFloat = 0
    if let p = m.partial, !p.isEmpty {
      extra = 28
    } else if let n = m.notice, m.state == .idle {
      extra = n.text.count > 46 ? 46 : 28
    }
    w.setDictation(AnyView(WidgetDictation()), extraHeight: extra)
  }
}
