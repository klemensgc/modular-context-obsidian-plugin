// Prompt pod „Copy prompt” na ekranie instalacji Claude Code (Connect bez Claude Code i Codexa): osoba wkleja go do
// ChatGPT, Claude albo Codexa, a rozmowa prowadzi ją krok po kroku przez instalację w Terminalu. Polecenie instalacji
// to `OnboardingFlow.claudeInstallHint` (jedno źródło z przyciskiem „Install Claude Code”), więc tekst nie zestarzeje
// się osobno. Bez nazwy modelu, ceny i nazwy planu. Kopiowanie niczego nie zmienia na Macu.
import Foundation

public enum ClaudeInstallPrompt {
  public static let text = """
  I'm on a Mac and I'm not technical. Please help me install Claude Code so I can use it with an app called modularOS. \
  Go one step at a time and wait for me after each step.

  1. Open Terminal: press Command and Space, type Terminal, press Return.
  2. Paste this line into Terminal and press Return:
     \(OnboardingFlow.claudeInstallHint)
  3. When it finishes, type claude and press Return. Answer its questions, then sign in with my Claude account in the \
  browser. I need a paid Claude plan.
  4. When Claude Code greets me, I'm done and I go back to modularOS.

  If I paste an error, explain it in plain words and tell me the one next thing to do. Don't suggest other install \
  methods unless this one fails twice.
  """
}
