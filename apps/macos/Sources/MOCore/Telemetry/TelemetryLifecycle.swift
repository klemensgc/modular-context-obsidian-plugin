// Cykl życia telemetrii w aplikacji (bez AppKit, testowany w `TelemetryLifecycleTests`): start aplikacji, odpowiedź
// usługi po każdym `remote.hello`, martwa usługa i odczyt stanu usługi w tle. Spięcie z AppKit (zegar pętli głównej,
// ekrany, katalog raportów awarii) robi `TelemetryWiring` w aplikacji i podaje tu wyłącznie zależności.
//
// Dwie reguły, które tu mieszkają:
//   · raport awarii z katalogu raportów systemu jest otwierany dopiero po odpowiedzi usługi, że ta budowa zbiera,
//     i tylko przy włączonych raportach (`TelemetryClient.mayReadCrashReports`). Do tego czasu `app_launched` czeka;
//     gdy usługa nie wstaje, wychodzi bez zaglądania do raportów;
//   · stan usługi jest czytany zegarem co `TelemetryClient.statusInterval` od chwili spięcia z nadzorcą, niezależnie
//     od otwartych Ustawień: wyłączenie widziane tylko przez usługę trafia do pęku kluczy także wtedy, gdy nikt nie
//     otworzy Settings › About.
// Wątek: jeden (główny w aplikacji). Odczyt raportu idzie przez `crashes.read` (w aplikacji poza wątkiem głównym)
// i wraca przez `crashes.deliver`.
import Foundation

public final class TelemetryLifecycle {
  /// Czy ta budowa zbierała przy ostatniej odpowiedzi usługi (decyduje o kolejce, gdy usługa nie wstaje).
  public static let buildActiveKey = "telemetry.buildActive"
  /// Chwila poprzedniego startu aplikacji (raporty awarii nowsze niż ona).
  public static let lastLaunchKey = "telemetry.lastLaunchAt"

  /// Skąd i jak czytać raporty awarii. `read` wykonuje pracę (w aplikacji: kolejka w tle), `deliver` wraca na wątek
  /// klienta (w aplikacji: wątek główny).
  public struct Crashes {
    public var directory: String
    public var binaryName: String
    public var read: (@escaping () -> Void) -> Void
    public var deliver: (@escaping () -> Void) -> Void
    public init(directory: String, binaryName: String, read: @escaping (@escaping () -> Void) -> Void = { $0() },
                deliver: @escaping (@escaping () -> Void) -> Void = { $0() }) {
      self.directory = directory
      self.binaryName = binaryName
      self.read = read
      self.deliver = deliver
    }
  }

  /// Zegar powtarzany co `interval`; zwracany obiekt trzyma zegar przy życiu.
  public typealias Schedule = (_ interval: TimeInterval, _ tick: @escaping () -> Void) -> AnyObject

  public let client: TelemetryClient
  private let defaults: UserDefaults
  private let crashes: Crashes
  private let displays: () -> Int
  private let hasNotch: () -> Bool
  private let now: () -> Date
  private let schedule: Schedule
  private let log: (String) -> Void

  /// Odpowiedź usługi po `remote.hello` (nil = usługa nie odpowiedziała): aplikacja dokłada swoje (informacja,
  /// linia „fixed”).
  public var onAnswer: ((Bool?) -> Void)?

  private var launchNoted = false
  /// Start aplikacji czeka na pierwszą odpowiedź usługi (raport awarii i `app_launched`); chwila poprzedniego startu.
  private var launchPending = false
  private var previousLaunch: Date?
  private var timer: AnyObject?

  public init(client: TelemetryClient, defaults: UserDefaults, crashes: Crashes, displays: @escaping () -> Int,
              hasNotch: @escaping () -> Bool, now: @escaping () -> Date = Date.init, schedule: @escaping Schedule,
              log: @escaping (String) -> Void = { _ in }) {
    self.client = client
    self.defaults = defaults
    self.crashes = crashes
    self.displays = displays
    self.hasNotch = hasNotch
    self.now = now
    self.schedule = schedule
    self.log = log
  }

  /// Czy budowa zbierała przy ostatniej odpowiedzi usługi (także z poprzedniego życia aplikacji).
  public var lastKnownActive: Bool { defaults.bool(forKey: Self.buildActiveKey) }

  /// To uruchomienie jest pierwszym w życiu tej instalacji (nie było zapisanego poprzedniego startu). Przed
  /// spięciem (`attach`) nie wiadomo, więc true.
  public var firstLaunch: Bool { !launchNoted || previousLaunch == nil }

  /// Spięcie z nadzorcą: zapamiętuje chwilę poprzedniego startu i uruchamia odczyt stanu usługi w tle (raz).
  public func attach() {
    noteLaunch()
    guard timer == nil else { return }
    timer = schedule(TelemetryClient.statusInterval) { [weak self] in self?.client.backgroundRefresh() }
  }

  /// Nowe dziecko usługi (zaraz po `remote.hello`).
  public func helloSent() {
    client.helloSent { [weak self] active in
      guard let self else { return }
      if let active { self.defaults.set(active, forKey: Self.buildActiveKey) }
      if active != nil { self.reportLaunch() }
      self.onAnswer?(active)
    }
  }

  /// Usługa nie wstała (błąd nadzorcy, awaria): start aplikacji, który czekał na usługę, idzie bez zaglądania do
  /// raportów awarii (nie wiadomo, czy budowa zbiera), a zdarzenia czekające na usługę trafiają do kolejki.
  public func serviceDown() {
    if launchPending { launch(previous: previousLaunch, readCrashes: false) }
    client.serviceUnavailable(lastKnownActive: lastKnownActive)
  }

  private func noteLaunch() {
    guard !launchNoted else { return }
    launchNoted = true
    previousLaunch = defaults.object(forKey: Self.lastLaunchKey) as? Date
    defaults.set(now(), forKey: Self.lastLaunchKey)
    launchPending = true
  }

  /// Pierwsza odpowiedź usługi: raport awarii nowszy niż poprzedni start (tylko dozwolone pola) i `app_launched`.
  private func reportLaunch() {
    guard launchPending else { return }
    launch(previous: previousLaunch, readCrashes: true)
  }

  private func launch(previous: Date?, readCrashes: Bool) {
    launchPending = false
    let client = self.client
    let shown = displays()
    let notch = hasNotch()
    let launched: (TelemetryCrashSummary?) -> Void = { crash in
      if let crash { client.noteCrash(crash) }
      client.emit(.appLaunched, [.firstLaunch: .bool(previous == nil), .afterCrash: .bool(crash != nil),
                                 .displays: .int(TelemetryMapping.displays(shown)), .hasNotch: .bool(notch)])
    }
    // Do katalogu raportów aplikacja zagląda wyłącznie, gdy budowa zbiera i raporty są włączone.
    guard readCrashes, client.mayReadCrashReports, let previous else { launched(nil); return }
    log("tel.crash read")
    let c = crashes
    c.read {
      let found = TelemetryCrashReport.newest(in: c.directory, binaryName: c.binaryName, since: previous)
      c.deliver { launched(found?.summary) }
    }
  }
}
