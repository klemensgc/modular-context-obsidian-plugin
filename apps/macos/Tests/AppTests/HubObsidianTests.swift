// Set Up › Obsidian in the Hub shows the vault chosen in the Set Up window and the plugin connection from the same
// source the Set Up checklist uses, instead of a fixed "off" and no vault. Unplugging Obsidian turns the badge off but
// keeps the chosen vault. Lives in the `HubAddFolderTests` suite: both replace the static `HubController.sources`, so
// they must not run at the same time.
import AppKit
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

private final class Setup: @unchecked Sendable {
  var on = true
  var vault: String? = NSHomeDirectory() + "/Vaults/Studio"
  var loads = 0
  var checking = false
  var observers: [() -> Void] = []
}

/// Waits off the main thread while the main queue runs the controller's callbacks.
private func waitFor(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 20_000_000)
  }
  return await MainActor.run(body: ok)
}

@MainActor private func vaultItem(_ c: HubController) -> HubItem? {
  for b in c.model.screen?.blocks ?? [] {
    if case let .items(_, items) = b, let r = items.first(where: { $0.title == HubCopy.obsidianVault }) { return r }
  }
  return nil
}

@MainActor private func stepLabel(_ c: HubController) -> String? { c.model.rows.first { $0.id == .obsidian }?.label }

extension HubAddFolderTests {
  @Test func obsidianStepShowsTheChosenVaultAndTheRealConnection() async throws {
    let setup = Setup()
    let controller = await MainActor.run { () -> HubController in
      HubController.sources = HubController.Sources(
        get: { _, _, done in DispatchQueue.main.async { done(.response(status: 200, body: Data("{\"ok\":true}".utf8))) } },
        remoteOn: { false }, secretsOn: { false }, pluginOn: { _ in true }, hooks: { nil }, noticeNeeded: { false }, acknowledgeNotice: {},
        obsidianOn: { setup.on }, obsidianVault: { setup.vault }, loadObsidianVault: { setup.loads += 1 },
        obsidianVaultChecking: { false }, observeSetup: { _ in UUID() }, unobserveSetup: { _ in })
      let c = HubController(start: .obsidian, storage: Flags())
      c.select(.obsidian)
      return c
    }
    #expect(setup.loads >= 1, "opening the step reads the vault chosen in Set Up")
    #expect(await MainActor.run { controller.model.screen?.badge } == HubCopy.on, "configured Obsidian shows as off")
    let item = await MainActor.run { vaultItem(controller) }
    #expect(item?.text == "~/Vaults/Studio" && item?.mark == .done, "vault step: \(item?.text ?? "-") \(String(describing: item?.mark))")
    #expect(item?.trailing == "~/Vaults/Studio", "the row shows the chosen vault, not only „choose…”")
    #expect(await MainActor.run { stepLabel(controller) } == HubCopy.on)

    // Obsidian quits (plugin disconnects): the badge goes off, the chosen vault stays.
    setup.on = false
    await MainActor.run { controller.poll() }
    #expect(await waitFor { controller.model.screen?.badge == HubCopy.off })
    let after = await MainActor.run { vaultItem(controller) }
    #expect(after?.text == "~/Vaults/Studio" && after?.mark == .done, "vault choice lost after disconnect")
    #expect(await MainActor.run { controller.model.screen?.primary?.enabled } == true, "Add to vault is offered again")

    // No vault chosen yet: the step asks to choose one.
    setup.vault = nil
    await MainActor.run { controller.select(.obsidian) }
    let none = await MainActor.run { vaultItem(controller) }
    #expect(none?.text == HubCopy.obsidianVaultText && none?.mark == .todo)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// Set Up window never opened: the first entry into the step reads the vault in the background. Until that read
  /// answers, the step says „Checking…” instead of asking to choose a vault that is already configured; the answer
  /// redraws the step without waiting for the next poll.
  @Test func obsidianStepChecksTheVaultBeforeAskingToChooseOne() async throws {
    let setup = Setup()
    setup.vault = nil
    let controller = await MainActor.run { () -> HubController in
      HubController.sources = HubController.Sources(
        get: { _, _, done in DispatchQueue.main.async { done(.response(status: 200, body: Data("{\"ok\":true}".utf8))) } },
        remoteOn: { false }, secretsOn: { false }, pluginOn: { _ in true }, hooks: { nil }, noticeNeeded: { false }, acknowledgeNotice: {},
        obsidianOn: { setup.on }, obsidianVault: { setup.vault },
        loadObsidianVault: { setup.loads += 1; setup.checking = true },
        obsidianVaultChecking: { setup.checking },
        observeSetup: { f in setup.observers.append(f); return UUID() }, unobserveSetup: { _ in })
      let c = HubController(start: .connect, storage: Flags())
      c.select(.obsidian)
      return c
    }
    let first = await MainActor.run { vaultItem(controller) }
    #expect(setup.loads == 1)
    #expect(first?.text == HubCopy.obsidianVaultChecking && first?.mark == .progress,
            "first entry asks to choose a configured vault: \(first?.text ?? "-") \(String(describing: first?.mark))")

    // The read answers: the step shows the configured vault at once.
    await MainActor.run {
      setup.vault = NSHomeDirectory() + "/Vaults/Studio"
      setup.checking = false
      setup.observers.forEach { $0() }
    }
    let after = await MainActor.run { vaultItem(controller) }
    #expect(after?.text == "~/Vaults/Studio" && after?.mark == .done, "after the read: \(after?.text ?? "-")")
    #expect(setup.observers.count == 1, "one subscription per controller")
    await MainActor.run { HubController.sources = HubController.Sources() }
  }
}
