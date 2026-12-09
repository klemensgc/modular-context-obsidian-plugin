// An off variable seen only by the app (process environment; in the fallback mode the login probe carries no profile
// variables, so the service environment does not have it) must reach the service too: the app shows "off", so the
// `telemetry.state` frame says `enabled: false`. The variable is not written to the keychain, so once it is gone the
// frame carries the keychain record again.
import Foundation
import Testing
@testable import MOCore

@Suite struct TelemetryEnvOffFrameTests {
  private func client(env: [String: String], store: FakeSecretStore, sink: LinesSink) -> TelemetryClient {
    let files = TelemetryFiles(dir: FileManager.default.temporaryDirectory
      .appendingPathComponent("mo-envoff-\(UUID().uuidString)/telemetry").path)
    return TelemetryClient(vault: TelemetryVault(store: store, random: { Data(repeating: 7, count: $0) }),
                           files: files, transport: FakeTelemetryTransport(), sink: sink, env: { env },
                           common: [:], now: { Date(timeIntervalSince1970: 1_800_000_000) }, log: { _ in })
  }

  private func lastState(_ sink: LinesSink) -> [String: Any]? { sink.lines.last { $0["t"] as? String == "telemetry.state" } }

  @Test func envOffSeenByTheAppReachesTheService() {
    let store = FakeSecretStore()
    let sink = LinesSink()
    let fallbackLogin: [String: String] = ["HOME": "/Users/t", "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8"]
    let frozen = TelemetryEnv.merged(process: ["DO_NOT_TRACK": "1"], login: fallbackLogin)
    let c = client(env: frozen, store: store, sink: sink)
    _ = c.vault.markNoticeShown()                 // reports on by default after the notice
    c.refreshStatus()
    c.sendState()
    #expect(c.switchAllows == false, "app: off (DO_NOT_TRACK)")
    let child = DaemonSupervisor.childEnvironment(loginEnv: fallbackLogin, extraEnv: [:])
    let serviceSeesOff = TelemetryEnv.off(child) != nil
    let frameSaysOff = (lastState(sink)?["enabled"] as? Bool) == false
    #expect(serviceSeesOff || frameSaysOff,
            "app says off, service gets enabled:\(String(describing: lastState(sink)?["enabled"])) and no DO_NOT_TRACK")
    #expect(c.vault.load().record?.enabled == true, "the variable is a switch for now, not a saved choice")
  }

  @Test func withoutTheVariableTheFrameCarriesTheKeychainRecord() {
    let store = FakeSecretStore()
    let sink = LinesSink()
    let c = client(env: ["HOME": "/Users/t"], store: store, sink: sink)
    _ = c.vault.markNoticeShown()
    c.sendState()
    #expect((lastState(sink)?["enabled"] as? Bool) == true)
  }
}
