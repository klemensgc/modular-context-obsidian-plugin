// Prompt „Copy prompt” z ekranu instalacji Claude Code: zawiera dokładnie polecenie instalacji z aplikacji, adres
// instalatora jest ten sam co w silniku instalacji ze źródeł (enabler/bin/modularos-setup, `MO_CLAUDE_INSTALL_URL`),
// a tekst nie wymienia modelu, ceny ani nazwy planu.
import Foundation
import MOCore
import Testing

@Suite struct ClaudeInstallPromptTests {
  private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  @Test func zawieraPolecenieInstalacjiZAplikacji() {
    let t = ClaudeInstallPrompt.text
    #expect(t.contains("\n   " + OnboardingFlow.claudeInstallHint + "\n"))
    #expect(t.components(separatedBy: OnboardingFlow.claudeInstallHint).count == 2, "dokładnie raz")
    #expect(t.contains("modularOS") && t.contains("one step at a time"))
  }

  @Test func adresTakiSamJakWSilniku() throws {
    let setup = try String(contentsOf: Self.repo.appendingPathComponent("enabler/bin/modularos-setup"), encoding: .utf8)
    let line = try #require(setup.split(separator: "\n").first { $0.hasPrefix("MO_CLAUDE_INSTALL_URL=") })
    let url = line.dropFirst("MO_CLAUDE_INSTALL_URL=".count).split(separator: " ").first.map(String.init) ?? ""
    let engine = url.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    #expect(engine.hasPrefix("https://"))
    #expect(OnboardingFlow.claudeInstallHint == "curl -fsSL \(engine) | bash")
    #expect(ClaudeInstallPrompt.text.contains(engine))
  }

  @Test func bezModeluCenyINazwyPlanu() {
    let t = ClaudeInstallPrompt.text.lowercased()
    for banned in ["opus", "sonnet", "haiku", "fable", "gpt", "$", "€", "zł", "usd", "per month", "/month", "pro plan",
                   "max plan", "team plan", "enterprise"] {
      #expect(!t.contains(banned), "\(banned)")
    }
  }

  @Test func ekranInstalacjiMaPromptAInneNie() {
    var none = ConnectFlow(hasNotch: true)
    _ = none.handle(.claude(.missing))
    #expect(ConnectScreen.make(none).helpPrompt == ClaudeInstallPrompt.text)
    #expect(ConnectCopy.promptHelp == "Stuck? Copy this prompt into ChatGPT, Claude or Codex. It walks you through the install.")
    #expect(ConnectCopy.copyPrompt == "Copy prompt")
    var found = ConnectFlow(hasNotch: true)
    _ = found.handle(.claude(.found(version: "2.1.330", minOk: true)))
    #expect(ConnectScreen.make(found).helpPrompt == nil)
  }
}
