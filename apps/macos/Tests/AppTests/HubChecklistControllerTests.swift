// Lista „Get started” przez prawdziwy kontroler z atrapą usługi (`DaemonPoster`) i atrapą instalatora:
// sama lista okna klasycznego niczego nie otwiera (bez `learn-preview`, `learn-seen` i zapisu „Learn otwarty”);
// „Install” uruchamia instalator, wiersz pokazuje procent, potem sprawdzanie i instalację, „Cancel” nie czeka na
// sprzątanie, a pozycja jest zrobiona dopiero po wykryciu programu; „Skip” zostawia pozycję jako pominiętą; wiersz
// Obsidian idzie za dodatkiem; wyłączony dodatek Secrets nie dotyka sejfu; Tailscale jest sprawdzany tylko wtedy,
// gdy okno listy o to prosi. W zestawie `HubAddFolderTests`: podmienia statyczne `HubController.sources`.
import AppKit
import Combine
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Flags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class World: @unchecked Sendable {
  var obsidian = false
  var tailscale = TailscaleState.none
  var probes = 0
  var opened: [URL] = []
  var tailscaleOpened = 0
  var plugins: Set<PluginID> = [.obsidian]
  var vaultReads = 0
  var pluginsOpened = 0
}

/// Usługa w pamięci: `/api/onboarding` odpowiada stanem Learn; `learn-seen` zapisuje obejrzenie notatek.
private final class Service: DaemonPoster, @unchecked Sendable {
  var learn: [String: Any] = ["phase": "idle", "consented": false]
  var ops: [String] = []

  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    let op = b["op"] as? String ?? ""
    var out: [String: Any] = ["ok": true]
    var status = 200
    if path == OnboardingClient.path {
      ops.append(op)
      if op == "learn-seen", var l = learn["learned"] as? [String: Any] { l["seen"] = true; learn["learned"] = l }
      out["learn"] = learn
      out["claude"] = ["available": true]
      if op == "learn-preview" { out["preview"] = ["empty": true, "sources": [], "projects": []] }
    } else {
      status = 404
    }
    let data = (try? JSONSerialization.data(withJSONObject: out)) ?? Data()
    DispatchQueue.main.async { completion(.response(status: status, body: data)) }
  }
}

@MainActor private final class FakeInstaller: ObservableObject, HubAppInstalling {
  @Published var state: AppInstallState = .idle
  var installs = 0
  var cancelledOffMain: Bool?

  func install() { installs += 1; state = .downloading(percent: 0) }
  func discardWorkDir() { if !state.isActive { state = .idle } }
  func observeState(_ f: @escaping () -> Void) -> AnyCancellable { $state.sink { _ in f() } }
  /// Sprzątanie trwa (jak odmontowanie obrazu): pół sekundy poza wątkiem głównym.
  func cancelInBackground(done: @escaping () -> Void) {
    DispatchQueue.global().async {
      Thread.sleep(forTimeInterval: 0.5)
      let off = !Thread.isMainThread
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.cancelledOffMain = off; self.state = .idle }
        done()
      }
    }
  }
}

private func waitFor(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await MainActor.run(body: ok)
}

@MainActor private func row(_ c: HubController, _ id: HubStepID) -> HubChecklistRow? { c.checklist.rows.first { $0.id == id } }

@MainActor private func controller(_ w: World, _ svc: Service, _ flags: Flags, installers: [HubStepID: FakeInstaller] = [:]) -> HubController {
  HubController.sources = HubController.Sources(
    poster: { _ in svc },
    get: { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } },
    remoteOn: { false }, secretsOn: { w.vaultReads += 1; return true },
    pluginOn: { w.plugins.contains($0) }, installer: { s in MainActor.assumeIsolated { installers[s] } },
    hooks: { .current }, noticeNeeded: { false }, acknowledgeNotice: {}, chooseItem: { nil },
    obsidianOn: { false }, obsidianVault: { nil }, loadObsidianVault: {}, obsidianVaultChecking: { false },
    observeSetup: { _ in UUID() }, unobserveSetup: { _ in },
    obsidianFound: { w.obsidian }, tailscale: { w.probes += 1; return w.tailscale },
    openPlugins: { w.pluginsOpened += 1 },
    openURL: { w.opened.append($0) }, openTailscale: { w.tailscaleOpened += 1 })
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  return c
}

extension HubAddFolderTests {
  /// Lista bez wskazanego kroku (pierwsze uruchomienie, menu, „Got it”) nie wchodzi w Learn: przy aktualnych hookach
  /// następnym krokiem jest Learn, a mimo to nic nie czyta dawnych promptów i nic nie zapisuje.
  @Test func listaNieOtwieraLearnBezKlikniecia() async throws {
    let w = World(), svc = Service(), flags = Flags()
    let c = await MainActor.run { controller(w, svc, flags) }
    await MainActor.run { c.show(nil); c.poll() }
    #expect(await waitFor { row(c, .learn)?.next == true }, "Learn jest następnym krokiem listy")
    await MainActor.run { c.show(nil) }                                    // menu przy otwartym oknie
    await MainActor.run { c.perform(.goTo(.whatsNew)); c.perform(.gotIt) }  // „Got it” po What's new
    await MainActor.run { c.poll() }
    try await Task.sleep(nanoseconds: 300_000_000)
    #expect(await MainActor.run { c.listShown })
    #expect(!svc.ops.contains("learn-preview") && !svc.ops.contains("learn-seen"), "ops: \(svc.ops)")
    #expect(flags.d[HubFlags.learnOpened] == nil)

    // Klik w Learn otwiera krok: dopiero teraz podgląd.
    await MainActor.run { c.perform(.goTo(.learn)) }
    #expect(await waitFor { svc.ops.contains("learn-preview") })
    #expect(flags.d[HubFlags.learnOpened] as? Bool == true)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// Notatki gotowe, nieobejrzane: lista nie oznacza ich jako obejrzanych.
  @Test func listaNieOznaczaReviewJakoObejrzane() async throws {
    let w = World(), svc = Service(), flags = Flags()
    svc.learn = ["phase": "learned", "consented": true, "learned": ["prompts": 12, "projects": 2, "seen": false]]
    let c = await MainActor.run { controller(w, svc, flags) }
    await MainActor.run { c.show(nil); c.poll() }
    #expect(await waitFor { row(c, .review)?.next == true })
    await MainActor.run { c.show(nil); c.poll() }
    try await Task.sleep(nanoseconds: 300_000_000)
    #expect(await MainActor.run { row(c, .review)?.mark } != .done)
    #expect(!svc.ops.contains("learn-seen"), "ops: \(svc.ops)")

    // Ekran Review przed człowiekiem: obejrzane.
    await MainActor.run { c.perform(.goTo(.review)); c.poll() }
    #expect(await waitFor { svc.ops.contains("learn-seen") })
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  @Test func getStartedInstallSkipAndDetection() async throws {
    let w = World(), svc = Service(), flags = Flags()
    let obs = await MainActor.run { FakeInstaller() }
    let c = await MainActor.run { () -> HubController in
      let c = controller(w, svc, flags, installers: [.obsidian: obs])
      c.show(nil)
      return c
    }
    #expect(await MainActor.run { c.listShown }, "bez wskazanego kroku okno pokazuje listę")
    #expect(await MainActor.run { row(c, .obsidian)?.mark } == .todo)

    // „Install”: instalator rusza, wiersz pokazuje procent, potem sprawdzanie i instalację; nic nie jest zrobione.
    let install = try #require(await MainActor.run { row(c, .obsidian)?.button })
    #expect(install.action == .installObsidian && install.label == "Install")
    await MainActor.run { c.perform(install.action) }
    #expect(await MainActor.run { obs.installs } == 1 && w.opened.isEmpty)
    await MainActor.run { obs.state = .downloading(percent: 42) }
    #expect(await waitFor { row(c, .obsidian)?.text == HubCopy.downloading(42) && row(c, .obsidian)?.progress?.fraction == 0.42 })
    await MainActor.run { obs.state = .verifying }
    #expect(await waitFor { row(c, .obsidian)?.text == HubCopy.verifying && row(c, .obsidian)?.progress?.fraction == nil })
    await MainActor.run { obs.state = .installing }
    #expect(await waitFor { row(c, .obsidian)?.text == HubCopy.installingNow })
    #expect(await MainActor.run { row(c, .obsidian)?.mark } == .todo)

    // „Cancel”: wraca od razu (sprzątanie poza wątkiem głównym), wiersz mówi „Cancelling…”, potem znów „Install”.
    let cancel = try #require(await MainActor.run { row(c, .obsidian)?.links.first })
    #expect(cancel.action == .cancelInstall(.obsidian))
    let t0 = Date()
    await MainActor.run { c.perform(cancel.action) }
    #expect(Date().timeIntervalSince(t0) < 0.3, "Cancel nie czeka na sprzątanie")
    #expect(await MainActor.run { row(c, .obsidian)?.text } == HubCopy.cancelling)
    #expect(await waitFor { row(c, .obsidian)?.button?.action == .installObsidian })
    #expect(await MainActor.run { obs.cancelledOffMain } == true)

    // Błąd instalatora: zapasem strona pobierania.
    await MainActor.run { c.perform(.installObsidian); obs.state = .failed(.network) }
    #expect(await waitFor { row(c, .obsidian)?.button?.action == .downloadPage(.obsidian) })
    await MainActor.run { c.perform(.downloadPage(.obsidian)) }
    #expect(w.opened == [HubController.obsidianDownload])

    // Skopiowany, ale jeszcze niewykryty: nie zrobione; program na Macu — zrobione.
    await MainActor.run { c.perform(.installObsidian); obs.state = .done(.installed("/Applications/Obsidian.app")) }
    #expect(await waitFor { row(c, .obsidian)?.text == HubCopy.installingNow })
    #expect(await MainActor.run { row(c, .obsidian)?.mark } == .todo)
    w.obsidian = true
    await MainActor.run { c.poll() }
    #expect(await waitFor { row(c, .obsidian)?.mark == .done })
    #expect(await waitFor { obs.state == .idle }, "po wykryciu instalator wraca do spoczynku")

    // „Skip” przy Tailscale: pozycja zostaje, pominięta, nie zrobiona; „Install” nadal dostępny.
    let skip = try #require(await MainActor.run { row(c, .tailscale)?.links.first })
    #expect(skip.action == .skipItem(.tailscale))
    await MainActor.run { c.perform(skip.action) }
    let skipped = await MainActor.run { row(c, .tailscale) }
    #expect(skipped?.mark == .skipped && skipped?.button?.action == .installTailscale)
    #expect(await MainActor.run { c.checklist.done } == 2, "Connect i Obsidian; pominięty Tailscale się nie liczy")

    // Tailscale bez instalatora w atrapie: zapasem strona pobierania.
    await MainActor.run { c.perform(.installTailscale) }
    #expect(w.opened.last == HubController.tailscaleDownload)

    // Bez okna listy Tailscale nie jest sprawdzany; z oknem — tak, a stan przychodzi z faktów.
    #expect(w.probes == 0)
    w.tailscale = .needsLogin
    await MainActor.run { c.probesOn = true; c.poll() }
    #expect(await waitFor { row(c, .tailscale)?.button?.action == .openTailscale })
    await MainActor.run { c.perform(.openTailscale) }
    #expect(w.tailscaleOpened == 1 && w.probes >= 1)

    // Krok Review z listy: ekran w tym samym oknie, „‹ Get started” wraca do listy.
    await MainActor.run { c.perform(.goTo(.review)) }
    #expect(await MainActor.run { !c.listShown && c.model.screen?.title == HubCopy.reviewTitle })
    await MainActor.run { c.perform(.showList) }
    #expect(await MainActor.run { c.listShown })
    await MainActor.run { c.probesOn = false; HubController.sources = HubController.Sources() }
  }

  /// Dodatki: Obsidian wyłączony tylko odsyła do Settings › Plugins; Secrets wyłączony nie czyta sejfu.
  @Test func dodatkiWylaczoneNaLiscie() async throws {
    let w = World(), svc = Service(), flags = Flags()
    w.plugins = []
    let c = await MainActor.run { () -> HubController in
      let c = controller(w, svc, flags)
      c.show(nil)
      return c
    }
    #expect(w.vaultReads == 0, "wyłączony dodatek Secrets nie dotyka sejfu")
    let o = await MainActor.run { row(c, .obsidian) }
    #expect(o?.mark == .off && o?.button?.action == .openPlugins && o?.links.isEmpty == true)
    await MainActor.run { c.perform(.openPlugins) }
    #expect(w.pluginsOpened == 1)
    #expect(await MainActor.run { c.facts.secretsOn } == false)

    w.plugins = [.secrets, .obsidian]
    await MainActor.run { c.perform(.showList) }
    let secretsNow = await MainActor.run { c.facts.secretsOn }
    #expect(w.vaultReads > 0 && secretsNow)
    #expect(await MainActor.run { row(c, .obsidian)?.button?.action } == .installObsidian)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// „Cancel” prawdziwego instalatora przerywa jego zadanie poza wątkiem głównym: pole zadania musi być czytelne.
  @Test @MainActor func prawdziwyInstalatorMaZadanieDoPrzerwania() {
    let i = AppInstaller(product: AppInstallAddresses.obsidian)
    #expect(Mirror(reflecting: i).children.contains { $0.label == "job" }, "AppInstaller bez pola job: Cancel zablokowałby okno")
    #expect(AppInstaller.runningJob(i) == nil)
  }
}
