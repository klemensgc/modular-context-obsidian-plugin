// Szkic odpowiedzi agenta właściciela na wiadomość z Multiplayera, jako dane (bez widoku).
// Człowiek klika „Draft with agent” na karcie; usługa czyta to, co już wie o agentach tego Maca, i lokalnie pisze szkic
// (`inbox/{id}/draft*`, tylko proces aplikacji). Nic nie wychodzi z Maca, dopóki człowiek nie wyśle tekstu istniejącą
// drogą odpowiedzi. Model trzyma stan szkicu (drafting, ready, failed, stopped), tekst do poprawienia przez człowieka i
// odpytuje usługę, dopóki szkic się pisze. Tekst szkicu nie trafia do opisu modelu ani do dziennika.
import Foundation

/// Szkic, jak go podaje usługa.
public struct MPAnswerDraft: Equatable, Sendable, Decodable {
  public enum State: String, Equatable, Sendable, Decodable { case drafting, ready, failed, stopped }
  /// Klasa błędu (zamknięta lista usługi); nieznana = `other`.
  public enum Failure: String, Equatable, Sendable {
    case noAgents = "no-agents", runnerMissing = "runner-missing", timeout, tooLong = "too-long", other
  }

  public var taskId: String
  public var state: State
  /// Tekst po maskowaniu, przycięty do limitu odpowiedzi; nil, dopóki szkic nie jest gotowy.
  public var text: String?
  /// Wykonawca napisał więcej niż limit odpowiedzi: tekst przycięto.
  public var truncated: Bool
  /// Ile wartości zamaskowano w szkicu.
  public var masked: Int
  /// Szkic bez ostatnich poleceń agentów: człowiek nie zgodził się na ich czytanie.
  public var limited: Bool
  /// Ilu agentów przeczytał szkic.
  public var agentsRead: Int
  public var error: String?
  public var startedAt: Int64
  public var endedAt: Int64?

  public var failure: Failure? {
    guard state == .failed else { return nil }
    return error.flatMap(Failure.init(rawValue:)) ?? .other
  }

  private struct Body: Decodable { var ok: Bool; var draft: MPAnswerDraft }
  static func decodeBody(_ d: Data) throws -> MPAnswerDraft { try JSONDecoder().decode(Body.self, from: d).draft }
}

/// Stan szkicu jednej wiadomości, gotowy do podpięcia pod widok karty.
public final class MultiplayerAnswerDraftModel: CustomStringConvertible {
  public enum Phase: Equatable, Sendable {
    /// Nic nie kliknięto (albo szkic odrzucono).
    case none
    /// Start wysłany, usługa jeszcze nie odpowiedziała.
    case starting
    case drafting
    case ready
    case failed(MPAnswerDraft.Failure)
    case stopped
    /// Szkicu już nie ma: prośba dostała odpowiedź, odmowę, wygasła albo usługa wystartowała od nowa.
    case gone
    /// Usługa odmówiła (kod z ciała, np. `content-changed`, `busy`, `expired`).
    case refused(String?)
    /// Usługa nie odpowiedziała.
    case unreachable
  }

  public let taskId: String
  public private(set) var phase: Phase = .none { didSet { if phase != oldValue { onChange?() } } }
  public private(set) var draft: MPAnswerDraft?
  /// Tekst, który człowiek wyśle: szkic, może poprawiony. Pusty, dopóki szkic nie jest gotowy.
  public var text: String = "" { didSet { if text != oldValue { onChange?() } } }
  public var onChange: (() -> Void)?

  private let client: MultiplayerClient
  private let pollMs: Int
  private let after: (Int, @escaping () -> Void) -> Void
  /// Odpowiedzi sprzed odrzucenia albo ponownego startu nie zmieniają stanu.
  private var generation = 0
  /// Odczyty bez odpowiedzi usługi pod rząd w czasie pisania szkicu.
  private var misses = 0
  /// Ile odczytów bez odpowiedzi usługi w czasie pisania przechodzi bez błędu (kolejny odczyt po `pollMs`).
  public static let missesAllowed = 3

  public init(client: MultiplayerClient, taskId: String, pollMs: Int = 700,
              after: @escaping (Int, @escaping () -> Void) -> Void = { ms, f in DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: f) }) {
    self.client = client
    self.taskId = taskId
    self.pollMs = pollMs
    self.after = after
  }

  /// Szkic bez poleceń agentów (brak zgody na ich czytanie).
  public var limited: Bool { draft?.limited ?? false }
  /// Gotowy tekst, który da się wysłać.
  public var canSend: Bool { phase == .ready && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  public var isDrafting: Bool { phase == .starting || phase == .drafting }

  /// Kliknięcie „Draft with agent” (także „Draft again”): `contentHash` karty, którą człowiek widział.
  public func start(contentHash: String) {
    guard !isDrafting else { return }
    generation += 1
    misses = 0
    let g = generation
    phase = .starting
    client.startDraft(taskId: taskId, contentHash: contentHash) { [weak self] r in
      guard let self, g == self.generation else { return }
      self.apply(r, g)
    }
  }

  /// Odczyt stanu (wołany sam, dopóki szkic się pisze).
  public func refresh() {
    let g = generation
    client.draft(taskId: taskId) { [weak self] r in
      guard let self, g == self.generation else { return }
      self.apply(r, g)
    }
  }

  /// „Stop”: wykonawca kończy pracę, szkic czyta `stopped`.
  public func stop() {
    guard isDrafting else { return }
    generation += 1
    let g = generation
    client.stopDraft(taskId: taskId) { [weak self] r in
      guard let self, g == self.generation else { return }
      self.apply(r, g)
    }
  }

  /// „Discard”: szkic znika (w usłudze i tutaj).
  public func discard() {
    generation += 1
    client.discardDraft(taskId: taskId) { _ in }
    draft = nil
    text = ""
    phase = .none
  }

  /// Odpowiedź wysłano istniejącą drogą: usługa zapomniała szkic, model też.
  public func sent() {
    generation += 1
    draft = nil
    phase = .gone
  }

  private func apply(_ r: Result<MPAnswerDraft, MultiplayerCallError>, _ g: Int) {
    if case .success = r { misses = 0 }
    switch r {
    case let .success(d):
      draft = d
      switch d.state {
      case .drafting:
        phase = .drafting
        after(pollMs) { [weak self] in
          guard let self, g == self.generation, self.phase == .drafting else { return }
          self.refresh()
        }
      case .ready:
        text = d.text ?? ""
        phase = .ready
      case .failed:
        phase = .failed(d.failure ?? .other)
      case .stopped:
        phase = .stopped
      }
    case .failure(.refused(404, "no-draft"?)):
      draft = nil
      phase = .gone
    case let .failure(.refused(_, code)):
      phase = .refused(code)
    case .failure(.unreachable) where phase == .drafting && misses < Self.missesAllowed:
      // Szkic się pisze, a usługa chwilowo nie odpowiada: kolejny odczyt po `pollMs`, błąd dopiero po kilku próbach.
      misses += 1
      after(pollMs) { [weak self] in
        guard let self, g == self.generation, self.phase == .drafting else { return }
        self.refresh()
      }
    case .failure(.unreachable), .failure(.badShape):
      misses = 0
      phase = .unreachable
    }
  }

  /// Opis bez treści szkicu (tekst nigdy nie trafia do dziennika).
  public var description: String {
    "MultiplayerAnswerDraftModel(phase: \(phase), agents: \(draft?.agentsRead ?? 0), limited: \(limited), chars: \(text.count))"
  }
}
