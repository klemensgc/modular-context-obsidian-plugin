// Stan „Needs Claude or Codex” poza oknem Set Up: Glauka przy postaci, jej karta, Agent Gallery, doradcy i menu paska.
// Glauka, doradcy, notatki i karty agentów myślą przez `claude -p`, a bez Claude Code przez `codex exec`; bez obu na Macu
// każda z tych powierzchni pokazuje spokojny stan z jednym zdaniem i (tam, gdzie jest miejsce) „Install Claude Code”,
// zamiast błędu albo pustego ekranu. Źródło faktu: `claude.engine` w `/api/onboarding` (`HubFacts.needsClaude`) — usługa
// ma czym myśleć albo nie; w `GET /api/capabilities` to `commander.plannerAvailable`, które widget i galeria już czytają.
// Usługa oddaje ten sam kształt `plannerAvailable:false` także wtedy, gdy komendanta jeszcze nie ma (start usługi przed
// zbudowaniem komendanta) albo gdy jest zatrzymany; wtedy `directAvailable` też jest false. Brak Claude Code to wyłącznie
// działający komendant (`directAvailable == true`) bez planera — każdy inny kształt nie rozstrzyga i daje nil.
// Bez AppKit; teksty dosłownie z projektu tekstów ścieżki „tylko Codex” (testy przypinają je w `CodexStanyTests`).
import Foundation

public enum NeedsClaude {
  /// `plannerAvailable == true` → Claude Code jest (false). `plannerAvailable == false` przy `directAvailable == true`
  /// (komendant działa, planera brak) → brak Claude Code (true). Każdy inny kształt — komendant jeszcze nie wstał,
  /// zatrzymany, pole nieobecne, stara usługa, odpowiedź nieczytelna — → nil: wywołujący zostawia poprzedni stan.
  public static func fromCapabilities(_ data: Data) -> Bool? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let c = o["commander"] as? [String: Any], let p = c["plannerAvailable"] as? Bool else { return nil }
    if p { return false }
    return (c["directAvailable"] as? Bool) == true ? true : nil
  }

  /// Kod błędu usługi, gdy żądanie mimo wszystko wyszło bez Claude Code (503 `{error:"no-claude"}`).
  public static let errorCode = "no-claude"

  // MARK: krótkie etykiety (małe litery, bez kropki)

  /// Pigułka przy postaci, pole rozmowy i pole pytania do doradcy.
  public static let label = "needs Claude or Codex"
  /// Podpis doradcy w bębnie: „The Physicist · needs Claude”.
  public static func advisorName(_ name: String) -> String { "\(name) · \(label)" }
  /// Podpis stanu kafla doradcy w galerii: włączony doradca mówi „needs Claude or Codex” (bez „in menu ·”, które nie
  /// mieści się pod kaflem; przełącznik obok pokazuje włączenie); „off” zostaje.
  public static func tileState(_ state: String) -> String { state == "in menu" ? label : state }

  // MARK: zdania

  /// Dymek po kliknięciu postaci albo po ⌥V; zrzut ekranu nie powstaje, nic nie wychodzi do usługi.
  public static let glaukaBubble = "Glauka needs Claude Code or Codex. Your sessions still show at the notch."
  public static let install = "Install Claude Code"
  /// Odpowiedź usługi `no-claude` na szkic albo rozmowę, gdy żądanie jednak wyszło.
  public static let glaukaNothingSent = "Glauka needs Claude Code or Codex. Nothing was sent."
  /// Settings › Glauka, zdanie na górze panelu.
  public static let glaukaSettings = "Glauka needs Claude Code or Codex. These settings apply once one is installed."
  /// Agent Gallery › Agents: pliki doradców da się czytać, edytować i przełączać.
  public static let advisors = "Advisors need Claude Code or Codex. You can still read and edit their prompts."
  /// Opinia doradcy, gdy żądanie jednak wyszło.
  public static let advisorsShort = "Advisors need Claude Code or Codex."
  /// Agent Gallery › Vault: zamiast przycisków budowy notatek.
  public static let notes = "Notes need Claude Code or Codex. Your prompts are read and stay on this Mac."
  /// Agent Gallery › Sent, stan pusty.
  public static let emptySent = "Nothing sent. Glauka needs Claude Code or Codex."
  /// Karta agenta Codexa (`Glauka › <agent>`), gdy usługa nie ma ani Claude Code, ani Codexa: nie czyta i nie ma `⌘R`.
  public static let codexCard = "Glauka needs Claude Code or Codex to read Codex sessions."
  /// Agent Gallery › Your prompts: wiersz źródła, którego nie ma na tym Macu.
  public static let noSessions = "no sessions on this Mac"

  /// Podpowiedź pola: bez Claude Code pole jest nieaktywne i mówi dlaczego.
  public static func fieldHint(_ base: String, needsClaude: Bool) -> String { needsClaude ? label : base }
}
