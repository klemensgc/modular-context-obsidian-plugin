// Koordynator transportu obrazu (D3 v2 §8.1–8.5, §3.7, K0-35, K0-35c, K0-35d; WP2-11 → WP2-20, kolejka pliku zamknięta).
// Jeden właściciel urządzenia: automat `MOCore/Display/CoordinatorPolicy` + wykonawca `CoordinatorRunner` (skrzynka
// zdarzeń, przełączenie dopiero po potwierdzeniu `close`), tu wpięcie prawdziwych transportów i wejść aplikacji:
//   · zarejestrowane oba backendy: `UsbDisplayCompat` i `DirectUSBTransport` (WP2-19); backend z flagi
//     `display.backend` (`Flags.standard.displayBackend`, domyślnie `Flags.defaultBackend` = `compat` do PASS HW-14);
//   · obecność USB (`ModuleDevice.observePresence`) → ponowna enumeracja właściciela;
//   · uśpienie/wybudzenie (`NSWorkspace.willSleep/didWake`) → D3 §3.7;
//   · status właściciela → tablica modułu: Compat = `ModuleBoardController.syncScreen()` przy każdym statusie (panel
//     stoi na ekranie modułu dokładnie wtedy, gdy jest ten ekran); DirectUSB = `WebSnapshotSource` (okno 720 × 720
//     poza ekranami, `FrameScheduler`, `JPEGEncoder`) tworzone, gdy DirectUSB widzi urządzenie (od `detected` —
//     strona ładuje się równolegle z sesją USB), `Touch.board` wskazuje wtedy na ten widok; panel Compat i uchwyt
//     Pulpitu schowane; widok DirectUSB zostaje przy chwilowej utracie łącza (odłączenie, odzysk, `retry`) i znika,
//     gdy właścicielem zostaje Compat albo przy `stop`;
//   · powrót do Compat (D3 §8.4 pkt 7, K0-35d): `DirectUSBTransport.onFallback` (każdy `fault` i `busy` inne niż stary
//     Ekranik) oraz nieudane `open` DirectUSB → `select(.compat)` NA TĘ SESJĘ (flaga `display.backend` bez zmian;
//     po restarcie aplikacji DirectUSB próbuje znów), powód i czas w `lastFallback` dla Stanu (WP2-16: wiersz
//     z powodem + przycisk „Spróbuj DirectUSB ponownie” = `retryDirect()`);
//   · zamknięcie DirectUSB asynchronicznie (K0-35c/35d): `DirectUSBTransport.close()` czeka na operację USB w toku
//     (≤ 1 s; uwierzytelnienie w toku do 5 s), więc idzie z kolejki tła, a potwierdzenie `close` (i completion
//     `stop`) przychodzi na wątek główny po zwolnieniu urządzenia. Na czas zamykania: pętla klatek wstrzymana (żadnego
//     `sendFrame`), dostawy statusów z kolejki sesji DirectUSB wstrzymane bramką (`DirectUSBDeliveryGate`) i wypuszczone
//     po zamknięciu — wątek główny nie dotyka stanu transportu, gdy kolejka tła go zamyka;
//   · obserwatorzy migawki (menu statusu, Stan WP2-16, `ViewerLease` WP2-08); `moduleBoardShown` = „tablica pokazana
//     na module” dla lease widza (K0-31a; DirectUSB: okno offscreen istnieje — wpięcie w `ViewerLease` w dzienniku
//     WP2-20, bo `Board/*` jest poza tym pakietem).
// Tylko wątek główny (poza zamykaniem DirectUSB na kolejce tła).
import Cocoa
import MOCore

final class DisplayCoordinator {
  static let shared: DisplayCoordinator = {
    let gate = DirectUSBDeliveryGate()
    return DisplayCoordinator(transports: [UsbDisplayCompat(), DirectUSBTransport(executor: gate)], directGate: gate)
  }()

  /// Powrót z DirectUSB do Compat w tej sesji (Stan, WP2-16).
  struct DirectFallback: Equatable {
    let reason: DisplayFault
    let at: Date
  }

  let transports: [DisplayTransportKind: DisplayTransport]
  private var runner: CoordinatorRunner!
  private var started = false
  private var presenceToken: UUID?
  private var workspaceObservers: [NSObjectProtocol] = []
  private var listeners: [UUID: (CoordinatorSnapshot) -> Void] = [:]
  /// Bramka dostaw kolejki sesji DirectUSB (wykonawca transportu); nil = transport bez bramki (np. testy ręczne).
  private let directGate: DirectUSBDeliveryGate?
  private let closeQueue = DispatchQueue(label: "com.receptionos.moduleone.display.close", qos: .userInitiated)
  /// Tor klatek DirectUSB (okno offscreen + pętla); nil = Compat albo brak powierzchni od startu.
  private var directSource: WebSnapshotSource?
  private var lastSendError: String?
  /// Ostatni powrót do Compat w tej sesji (nil = brak albo zdjęty przez `retryDirect()`).
  private(set) var lastFallback: DirectFallback?

  init(transports: [DisplayTransport], directGate: DirectUSBDeliveryGate? = nil) {
    var map: [DisplayTransportKind: DisplayTransport] = [:]
    for t in transports { map[t.kind] = t }
    self.transports = map
    self.directGate = directGate
    runner = CoordinatorRunner(available: Set(map.keys), port: makePort())
    runner.onChange = { [weak self] snap in self?.listeners.values.forEach { $0(snap) } }
    for t in transports {
      let k = t.kind
      t.onStateChange = { [weak self] s in self?.runner.send(.status(k, s)) }
    }
    if let direct = map[.directUSB] as? DirectUSBTransport {
      direct.onFallback = { [weak self] f in self?.fallBack(f) }
    }
  }

  // MARK: sterowanie

  /// Start z backendem z flagi (AppDelegate krok 9). Idempotentne.
  func start(flags: Flags = .standard) {
    guard !started else { return }
    started = true
    ModuleScreen.startCache()
    presenceToken = ModuleDevice.observePresence { [weak self] in self?.runner.send(.presenceChanged) }
    let nc = NSWorkspace.shared.notificationCenter
    workspaceObservers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
      [weak self] _ in self?.runner.send(.willSleep)
    })
    workspaceObservers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
      [weak self] _ in self?.runner.send(.didWake)
    })
    let backend = flags.displayBackend
    log("display.coordinator start: display.backend=\(backend.rawValue), zarejestrowane: "
        + transports.keys.map(\.logName).sorted().joined(separator: ","))
    runner.send(.start(DisplayTransportKind(backend)))
  }

  /// Zwolnienie urządzenia (zamknięcie aplikacji, D3 §3.1: przed `TouchInput.release` i demonem). `completion` po
  /// potwierdzeniu `close` i publikacji migawki: Compat zwalnia synchronicznie, DirectUSB z kolejki tła (≤ 1 s,
  /// K0-35c) — `beginStop` czeka na completion (wpięcie w AppDelegate: dziennik WP2-20).
  func stop(completion: (() -> Void)? = nil) {
    guard started else { completion?(); return }
    started = false
    if let t = presenceToken { ModuleDevice.removePresenceObserver(t) }
    presenceToken = nil
    workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    workspaceObservers = []
    runner.stop { [weak self] in
      self?.tearDownDirect()
      completion?()
    }
  }

  /// `stop` z limitem dla zamykania aplikacji: `completion(true)` po zwolnieniu urządzenia, `completion(false)` po
  /// `deadlineMs` bez potwierdzenia (zamykanie trwa dalej; wyjście procesu i tak zwalnia uchwyt USB). Raz.
  func stop(deadlineMs: Int, completion: @escaping (_ released: Bool) -> Void) {
    var fired = false
    let fire: (Bool) -> Void = { released in
      guard !fired else { return }
      fired = true
      completion(released)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(deadlineMs)) {
      if !fired { log("display.coordinator stop: brak potwierdzenia zwolnienia w \(deadlineMs) ms") }
      fire(false)
    }
    stop { fire(true) }
  }

  /// Jawne ponowienie — tylko z `fault`/`busy` (D3 §8.2). Zwraca, czy przyjęto.
  @discardableResult
  func retry() -> Bool { runner.send(.retry) == .accepted }

  /// Zmiana backendu w locie (Ustawienia → Moduł, WP2-17): `close` starego → potwierdzenie → `open` nowego.
  func select(_ backend: DisplayBackend) {
    guard started else { return }
    runner.send(.select(DisplayTransportKind(backend)))
  }

  /// „Spróbuj DirectUSB ponownie” (Stan po powrocie do Compat, K0-35d / D3 §8.4 pkt 7; WP2-16): zdejmuje powód
  /// i wybiera DirectUSB na tę sesję (flaga `display.backend` bez zmian). Zwraca, czy przyjęto.
  @discardableResult
  func retryDirect() -> Bool {
    guard started, transports[.directUSB] != nil else { return false }
    lastFallback = nil
    log("display.backend → direct: ponowna próba z wyboru użytkownika")
    runner.send(.select(.directUSB))
    notify()
    return true
  }

  // MARK: odczyt

  var snapshot: CoordinatorSnapshot { runner.snapshot }
  /// Aktywny backend (nie zamykany), nil = brak.
  var activeKind: DisplayTransportKind? { runner.policy.active }
  var status: DisplayTransportStatus { runner.snapshot.status }

  /// Ekran modułu wg koordynatora: tylko Compat w `streaming` (powierzchnia `.screen`).
  var moduleScreen: NSScreen? {
    let s = status
    guard s.state == .streaming else { return nil }
    return s.surface.nsScreen
  }

  /// „Tablica pokazana na module” dla lease widza (K0-31a, `ModuleViewerInput.boardShown`): poza kalibracją dotyku;
  /// DirectUSB — okno offscreen istnieje (WP2-08 → WP2-20); inaczej panel Compat widoczny (jak dotąd w `ViewerLease`).
  var moduleBoardShown: Bool {
    guard !ModuleBoardController.shared.calibrating else { return false }
    if runner.policy.active == .directUSB { return directSource != nil }
    return ModuleBoardController.shared.board?.panel.isVisible == true
  }

  /// Wiersz modułu menu statusu; `imageProof` = dowód obrazu (K0-31).
  func indicator(imageProof: Bool) -> DisplayIndicator { runner.snapshot.indicator(imageProof: imageProof) }

  @discardableResult
  func observe(_ f: @escaping (CoordinatorSnapshot) -> Void) -> UUID {
    let id = UUID()
    listeners[id] = f
    return id
  }

  func removeObserver(_ id: UUID) { listeners[id] = nil }

  private func notify() {
    let snap = runner.snapshot
    listeners.values.forEach { $0(snap) }
  }

  // MARK: powrót do Compat (D3 §8.4 pkt 7, K0-35d)

  /// Prośba transportu (`onFallback`, raz na `open`) albo nieudane `open` DirectUSB: Compat na tę sesję + powód dla
  /// Stanu. Spóźniona prośba (DirectUSB już nie jest aktywny, koordynator zatrzymany) — bez skutku.
  private func fallBack(_ reason: DisplayFault) {
    guard started, runner.policy.active == .directUSB, transports[.usbDisplayCompat] != nil else { return }
    lastFallback = DirectFallback(reason: reason, at: Date())
    log("display.backend direct → compat: powrót po \(reason) (na tę sesję; flaga display.backend bez zmian)")
    runner.send(.select(.usbDisplayCompat))
    notify()
  }

  // MARK: port wykonawcy

  private func makePort() -> CoordinatorRunner.Port {
    CoordinatorRunner.Port(
      enumerate: { [weak self] k in self?.transports[k]?.enumerate() ?? [] },
      open: { [weak self] k, d in
        guard let t = self?.transports[k] else { throw DisplayTransportError.unavailable(k) }
        do {
          try t.open(d)
          try t.authenticate()
        } catch {
          if k == .directUSB {
            let f = (error as? DisplayTransportError)?.fault ?? .unknown(String(describing: type(of: error)))
            DispatchQueue.main.async { self?.fallBack(f) }  // po obsłudze `openFailed` przez automat
          }
          throw error
        }
      },
      close: { [weak self] k, done in
        guard let self, let t = self.transports[k] else { return done() }
        if k == .directUSB {
          self.closeDirect(t, done: done)
        } else {
          t.close()  // K0-35: po powrocie urządzenie jest zwolnione
          done()
        }
      },
      surface: { [weak self] k, s in self?.present(k, s) },
      log: { log($0) })
  }

  /// K0-35c/35d: `DirectUSBTransport.close()` z kolejki tła, potwierdzenie na wątku głównym po zwolnieniu urządzenia.
  private func closeDirect(_ t: DisplayTransport, done: @escaping () -> Void) {
    directSource?.suspend()  // żadnego `sendFrame` w trakcie zamykania
    directGate?.hold()
    let t0 = DispatchTime.now().uptimeNanoseconds
    closeQueue.async { [weak self] in
      t.close()
      DispatchQueue.main.async {
        let ms = Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
        log("display.direct zamknięte z kolejki tła w \(ms) ms" + (ms > 1000 ? " (dłużej niż 1 s: operacja USB w toku)" : ""))
        self?.directGate?.release()
        done()
      }
    }
  }

  /// Tablica modułu za statusem właściciela.
  private func present(_ kind: DisplayTransportKind?, _ s: DisplayTransportStatus) {
    switch kind {
    case .usbDisplayCompat?:
      tearDownDirect()
      ModuleBoardController.shared.syncScreen()
    case .directUSB?:
      ModuleBoardController.shared.board?.panel.orderOut(nil)  // panel Compat nigdy razem z DirectUSB
      // Widok powstaje, gdy urządzenie jest (od `detected`): strona ładuje się równolegle z sesją USB (zatrzymanie
      // UsbDisplay trwa do 10 s), więc pierwsza klatka po `authenticated` nie jest pustą stroną.
      switch s.state {
      case .detected, .claimed, .authenticated, .streaming, .recovering: ensureDirectSource()
      case .absent, .busy, .fault: break
      }
      if case let .offscreen(px) = s.surface, px != DeviceProfile.moduleONE.panelPixels {
        log("display.direct powierzchnia \(px.width)×\(px.height) ≠ profil panelu — render i tak 720×720")
      }
      directSource?.update(s)
    case nil:
      ModuleBoardController.shared.board?.panel.orderOut(nil)
      directSource?.update(s)  // wstrzymanie; widok zostaje do Compat albo `stop`
    }
  }

  // MARK: tor klatek DirectUSB

  private func ensureDirectSource() {
    guard directSource == nil else { return }
    // Ekran modułu Compat znika (DirectUSB zatrzymuje UsbDisplay): Pulpit wraca do trybu tablicy i chowa uchwyt —
    // jak przy odłączeniu modułu w Compat (`ModuleBoardController.syncScreen`).
    Pulpit.modulZniknal()
    let src = WebSnapshotSource(profile: .moduleONE) { [weak self] f in self?.sendDirect(f) }
    directSource = src
    Touch.board = src.board  // dotyk HID modułu do widoku offscreen (Compat: ModuleBoardController)
  }

  private func tearDownDirect() {
    guard let src = directSource else { return }
    directSource = nil
    src.tearDown()
    if let b = Touch.board, b === src.board { Touch.board = ModuleBoardController.shared.board }
  }

  /// Klatka z `WebSnapshotSource` → transport (tylko gdy DirectUSB jest aktywnym właścicielem).
  private func sendDirect(_ f: EncodedFrame) {
    guard runner.policy.active == .directUSB, let t = transports[.directUSB] else { return }
    do {
      try t.sendFrame(f)
      lastSendError = nil
    } catch {
      let e = "\(error)"
      if e != lastSendError {
        lastSendError = e
        Telemetry.noteError(site: .displaySend, class: Telemetry.errorClass(error))
        log("display.direct sendFrame odrzucone: \(e)")
      }
    }
  }
}

/// Wykonawca sesji DirectUSB z bramką dostaw na wątek główny (K0-35c/35d). Kolejka sesji jak
/// `DispatchDirectUSBExecutor`; `hold()` na czas zamykania transportu z kolejki tła odkłada dostawy (statusy, prośby
/// o powrót, logi), `release()` wykonuje je po kolei — spóźnione po `close` odrzuca sam transport (epoka sesji).
/// `hold`/`release` i dostawy wyłącznie na wątku głównym.
final class DirectUSBDeliveryGate: DirectUSBExecutor {
  private let inner = DispatchDirectUSBExecutor()
  private var held: [() -> Void]?

  func async(_ work: @escaping () -> Void) { inner.async(work) }
  func asyncAfter(ms: Int, _ work: @escaping () -> Void) { inner.asyncAfter(ms: ms, work) }
  func sync(_ work: () -> Void) { inner.sync(work) }

  func deliver(_ work: @escaping () -> Void) {
    inner.deliver { [weak self] in
      guard let self, self.held != nil else { return work() }
      self.held?.append(work)
    }
  }

  func hold() {
    if held == nil { held = [] }
  }

  func release() {
    let w = held ?? []
    held = nil
    w.forEach { $0() }
  }
}
