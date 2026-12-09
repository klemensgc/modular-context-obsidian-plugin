// „Detect” (WP-REMOTE PLAN §11 wiersz 3): wyłącznie `tailscale status --json`, limit 3 s, adres z `Self.DNSName`.
// Tylko atrapa uruchamiania — test nigdy nie woła prawdziwego tailscale.
import Foundation
import Testing
@testable import MOCore

final class FakeTailscale: TailscaleRunner, @unchecked Sendable {
  var calls: [(String, [String], TimeInterval)] = []
  var envs: [[String: String]] = []
  var result: (status: Int32, out: Data)?
  init(_ r: (status: Int32, out: Data)?) { result = r }
  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    calls.append((path, args, timeout))
    envs.append(env)
    return result
  }
}

@Suite struct RemoteTailscaleProbeTests {
  let json = Data(#"{"BackendState":"Running","Self":{"HostName":"studio-mac","DNSName":"studio-mac.tail1234.ts.net."}}"#.utf8)

  @Test func poprawnyJSON() {
    let f = FakeTailscale((0, json))
    let p = TailscaleProbe(runner: f, pathEnv: nil, isExecutable: { $0 == TailscaleProbe.appBinary })
    #expect(p.detect() == .found("https://studio-mac.tail1234.ts.net"))
    #expect(f.calls.count == 1)
    #expect(f.calls[0].0 == "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
    #expect(f.calls[0].1 == ["status", "--json"])
    #expect(f.calls[0].2 == 3)
    #expect(TailscaleProbe.args == ["status", "--json"])
  }

  @Test func binarkaZPathPowlokiLogowania() {
    let f = FakeTailscale((0, json))
    let p = TailscaleProbe(runner: f, pathEnv: "/usr/bin:/opt/homebrew/bin", isExecutable: { $0 == "/opt/homebrew/bin/tailscale" })
    #expect(p.detect() == .found("https://studio-mac.tail1234.ts.net"))
    #expect(f.calls.map(\.0) == ["/opt/homebrew/bin/tailscale"])
    #expect(f.calls.allSatisfy { $0.1 == ["status", "--json"] })
  }

  @Test func brakBinarkiLimitZlyJSON() {
    let none = FakeTailscale((0, json))
    #expect(TailscaleProbe(runner: none, pathEnv: "/usr/bin", isExecutable: { _ in false }).detect() == .noBinary)
    #expect(none.calls.isEmpty)
    let timeout = FakeTailscale(nil)
    #expect(TailscaleProbe(runner: timeout, pathEnv: nil, isExecutable: { _ in true }).detect() == .failed)
    let exit1 = FakeTailscale((1, json))
    #expect(TailscaleProbe(runner: exit1, pathEnv: nil, isExecutable: { _ in true }).detect() == .failed)
    for bad in ["nie json", #"{"Self":{}}"#, #"{"Self":{"DNSName":"."}}"#, #"{"Self":{"DNSName":"a b.ts.net."}}"#, "[]"] {
      let f = FakeTailscale((0, Data(bad.utf8)))
      #expect(TailscaleProbe(runner: f, pathEnv: nil, isExecutable: { _ in true }).detect() == .badOutput, "\(bad)")
      #expect(f.calls.allSatisfy { $0.1 == ["status", "--json"] })
    }
  }

  @Test func srodowiskoZTrybemCLI() {
    let f = FakeTailscale((0, json))
    let p = TailscaleProbe(runner: f, pathEnv: nil, baseEnv: ["HOME": "/x", "TAILSCALE_BE_CLI": "0"],
                           isExecutable: { $0 == TailscaleProbe.appBinary })
    #expect(p.detect() == .found("https://studio-mac.tail1234.ts.net"))
    #expect(f.envs == [["HOME": "/x", "TAILSCALE_BE_CLI": "1"]])
    #expect(TailscaleProbe.environment(base: ["A": "b"]) == ["A": "b", "TAILSCALE_BE_CLI": "1"])
  }

  /// Binarka aplikacji bez trybu CLI: kod 0, ~100 bajtów nie-JSON → `.badOutput`, nie `.failed`.
  @Test func wyjscieNieJSONZKodem0() {
    let f = FakeTailscale((0, Data(String(repeating: "x", count: 105).utf8)))
    #expect(TailscaleProbe(runner: f, pathEnv: nil, isExecutable: { _ in true }).detect() == .badOutput)
  }

  @Test func instalacjaIPolecenie() {
    let app = TailscaleProbe.appBinary
    #expect(TailscaleProbe.install(pathEnv: "/usr/bin:/opt/homebrew/bin", isExecutable: { $0 == "/opt/homebrew/bin/tailscale" || $0 == app }) == .cli)
    #expect(TailscaleProbe.install(pathEnv: "/usr/bin", isExecutable: { $0 == app }) == .app)
    #expect(TailscaleProbe.install(pathEnv: nil, isExecutable: { _ in false }) == .none)
    #expect(RemotePane.serveCommand(port: 47824, tailscale: .cli) == "tailscale serve --bg --https=443 http://127.0.0.1:47824")
    #expect(RemotePane.serveCommand(port: 47824, tailscale: .app)
            == "/Applications/Tailscale.app/Contents/MacOS/Tailscale serve --bg --https=443 http://127.0.0.1:47824")
    #expect(RemotePane.serveCommand(port: 47824, tailscale: .none) == "tailscale serve --bg --https=443 http://127.0.0.1:47824")
    #expect(RemotePane.commandNote(.app)
            == "Run this once in Terminal. To close the door later: /Applications/Tailscale.app/Contents/MacOS/Tailscale serve --https=443 off.")
    #expect(RemotePane.commandNote(.cli) == "Run this once in Terminal. To close the door later: tailscale serve --https=443 off.")
    #expect(RemotePane.commandNote(.none).hasPrefix("Tailscale is not installed on this Mac. Get it at tailscale.com/download. Run this once"))
  }
}

/// Lista „Get started”: stan Tailscale z faktów (brak programu, zainstalowany, czeka na logowanie, połączony), z tego
/// samego jedynego wywołania `status --json`. Tylko atrapa uruchamiania.
@Suite struct TailscaleStateTests {
  private func probe(_ r: (status: Int32, out: Data)?, present: Set<String> = [TailscaleProbe.appBinary],
                     fake: FakeTailscale? = nil) -> (TailscaleProbe, FakeTailscale) {
    let f = fake ?? FakeTailscale(r)
    return (TailscaleProbe(runner: f, pathEnv: nil, home: "/Users/test", isExecutable: { present.contains($0) }), f)
  }
  private func backend(_ s: String) -> Data { Data(#"{"BackendState":"\#(s)","Self":{"DNSName":"mac.tail1.ts.net."}}"#.utf8) }

  @Test func brakProgramuToNoneBezUruchamiania() {
    let (p, f) = probe((0, Data()), present: [])
    #expect(p.state() == .none)
    #expect(f.calls.isEmpty, "bez programu nic nie jest uruchamiane")
  }

  @Test func stanyZBackendState() {
    #expect(probe((0, backend("Running"))).0.state() == .connected)
    #expect(probe((1, backend("NeedsLogin"))).0.state() == .needsLogin, "wylogowany status z kodem 1 nadal ma stan")
    #expect(probe((0, backend("NeedsMachineAuth"))).0.state() == .needsLogin)
    #expect(probe((0, backend("Stopped"))).0.state() == .installed)
    #expect(probe(nil).0.state() == .installed, "program jest, ale nie odpowiada (nie działa, czeka na zgodę)")
    #expect(probe((1, Data("not json".utf8))).0.state() == .installed)
  }

  @Test func jedynieStatusJsonIAplikacjaWKataloguDomowym() {
    let user = TailscaleProbe.userAppBinary(home: "/Users/test")
    let (p, f) = probe((0, backend("Running")), present: [user])
    #expect(p.binary() == user)
    #expect(p.state() == .connected)
    #expect(f.calls.map(\.0) == [user] && f.calls.allSatisfy { $0.1 == ["status", "--json"] })
  }
}
