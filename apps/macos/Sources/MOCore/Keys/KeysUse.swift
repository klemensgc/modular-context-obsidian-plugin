// `keys.use` — superagent (komendant w demonie) prosi aplikację o wywołanie z kluczem w jego imieniu (GLOS, 14.11).
// Superagent NIGDY nie dostaje surowego klucza: ramka niesie dostawcę, operację i dane operacji, aplikacja sama czyta
// klucz z `KeyVault` (`for: .superagent`) i sama wykonuje wywołanie. Dziś jedyna operacja to synteza mowy (`speak`):
// aplikacja mówi tekst głosem dostawcy przez głośniki Maca; do demona wraca tylko „zaczęłam mówić” albo odmowa.
//
// Ramka (host.sock, NDJSON; pozostałe pola jak `osa` w `HostWire.swift`):
//   demon → host  {t:"cmd", reqId, op:"keys.use", args:{provider:"elevenlabs", op:"speak", text:"…", language?:"pl"|"en"}}
//   host → demon  {t:"result", reqId, ok:true, value:{ok:true, provider, op, chars}}                  — mówi
//                 {t:"result", reqId, ok:true, value:{ok:false, error:"not-allowed"|"no-key"|…}}      — odmowa
//                 {t:"result", reqId, ok:false, error:"bad-args:<shape|provider|op|text|language>"} — złe argumenty
//                 {t:"result", reqId, ok:false, error:"unsupported"} — aplikacja bez obsługi `keys.use`
// Odmowy (`KeysUseDenial`), w kolejności sprawdzania: `no-key`, `key-unavailable`, `not-allowed` (przełącznik
// „Allow superagent to use this key” wyłączony — DOMYŚLNIE), `cloud-voice-off` (w Ustawieniach wybrany głos Maca —
// tekst nie wychodzi do chmury), `speech-off` (czytanie na głos wyłączone), `recording` (mikrofon nagrywa, R4).
// Demon (TS) tej ramki jeszcze nie wysyła — kontrakt dla `core/packages/shared/src/dock/host-protocol.ts` (dziennik GLOS).
import Foundation

public enum KeysUseOp: String, Equatable, Sendable, CaseIterable {
  case speak
}

public struct KeysUseRequest: Equatable, Sendable {
  public static let maxTextChars = 1000

  public var provider: KeyProvider
  public var op: KeysUseOp
  public var text: String
  /// `pl` | `en`; nil = język czytania aplikacji.
  public var language: String?

  public init(provider: KeyProvider, op: KeysUseOp, text: String, language: String? = nil) {
    self.provider = provider
    self.op = op
    self.text = text
    self.language = language
  }
}

public enum KeysArgsProblem: String, Error, Equatable, Sendable, CaseIterable {
  case shape, provider, op, text, language
}

public enum KeysUseDenial: String, Equatable, Sendable {
  case noKey = "no-key"
  case unreadable = "key-unavailable"
  case notAllowed = "not-allowed"
  case cloudVoiceOff = "cloud-voice-off"
  case speechOff = "speech-off"
  case recording
}

/// Co aplikacja wie w chwili prośby.
public struct KeysUseContext: Equatable, Sendable {
  public var access: KeyAccess
  /// Ustawienia › Voice: głos z chmury (a nie Maca).
  public var cloudVoice: Bool
  /// Czytanie na głos włączone.
  public var speechEnabled: Bool
  /// Mikrofon nagrywa.
  public var recording: Bool

  public init(access: KeyAccess, cloudVoice: Bool, speechEnabled: Bool, recording: Bool) {
    self.access = access
    self.cloudVoice = cloudVoice
    self.speechEnabled = speechEnabled
    self.recording = recording
  }
}

public enum KeysUse {
  public static let wireOp = "keys.use"

  /// Argumenty ramki → prośba albo powód odrzucenia.
  public static func parse(args: Any?) -> Result<KeysUseRequest, KeysArgsProblem> {
    guard let a = args as? [String: Any] else { return .failure(.shape) }
    guard let ps = a["provider"] as? String, let p = KeyProvider(rawValue: ps) else { return .failure(.provider) }
    guard let os = a["op"] as? String, let op = KeysUseOp(rawValue: os) else { return .failure(.op) }
    guard let t = a["text"] as? String, !t.utf8.contains(0) else { return .failure(.text) }
    let text = t.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= KeysUseRequest.maxTextChars else { return .failure(.text) }
    var lang: String?
    if let l = a["language"], !(l is NSNull) {
      guard let s = l as? String, s == "pl" || s == "en" else { return .failure(.language) }
      lang = s
    }
    return .success(KeysUseRequest(provider: p, op: op, text: text, language: lang))
  }

  /// Decyzja: nil = wykonaj, inaczej odmowa (kolejność z nagłówka pliku).
  public static func check(_ r: KeysUseRequest, _ c: KeysUseContext) -> KeysUseDenial? {
    switch c.access {
    case .denied(.noKey): return .noKey
    case .denied(.unreadable): return .unreadable
    case .denied(.notAllowed): return .notAllowed
    case .allowed: break
    }
    switch r.op {
    case .speak:
      if !c.cloudVoice { return .cloudVoiceOff }
      if !c.speechEnabled { return .speechOff }
      if c.recording { return .recording }
    }
    return nil
  }

  /// `value` wyniku: wykonane.
  public static func doneValue(_ r: KeysUseRequest, chars: Int) -> [String: Any] {
    ["ok": true, "provider": r.provider.rawValue, "op": r.op.rawValue, "chars": chars]
  }

  /// `value` wyniku: odmowa.
  public static func deniedValue(_ d: KeysUseDenial) -> [String: Any] {
    ["ok": false, "error": d.rawValue]
  }
}
