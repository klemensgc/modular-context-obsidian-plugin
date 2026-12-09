// Autopilot Glauki, etap 1, pakiet F3-APP (projekt §2 stan 1b, §10 „Treść zrzutu”, „Sekrety na zrzucie”): co wolno
// wysłać po ⌥V i pętla „patrzy i słucha”. Aplikacja zawsze czyta tekst ze zrzutu lokalnie (Vision) i puszcza go przez
// reguły sekretów: trafienie = pytanie „Send text only / Send anyway / Cancel” (domyślnie sam tekst po maskowaniu).
// Menedżery haseł na wierzchu = zdanie bez zrzutu. Usługa w trybie `look:"text"` = zawsze bez obrazu.
// Czyste typy, bez AppKit i Vision. Logi tylko klasami (rodzaj sekretu, liczby), nigdy tekst.
import Foundation

public enum GlaukaLookPolicy {
  /// Programy, na które Glauka nie patrzy (identyfikatory pakietów; porównanie bez wielkości liter, także prefiks).
  public static let passwordManagers: [String] = [
    "com.1password.1password", "com.agilebits.onepassword", "com.bitwarden.desktop", "com.lastpass.lastpass",
    "com.dashlane.dashlane", "com.apple.keychainaccess", "com.apple.passwords", "org.keepassxc.keepassxc",
    "com.callpod.keepermac", "in.sinew.enpass", "com.nordpass.macos", "com.protonmail.pass", "me.proton.pass",
  ]

  public static let refuseSentence = "I don't look at password managers."
  public static let secretQuestion = "This shot seems to show a key."
  /// Z17d: drugi wiersz pytania o sekret.
  public static let secretNote = "Text only hides the key and sends no picture."
  /// Z17d: wybór domyślny (pomarańczowy, Enter).
  public static let secretDefault: GlaukaSecretChoice = .textOnly
  /// Z17b: pusta lista adresatów w karcie.
  public static let noAgents = "No agents to send to. Copy the prompt instead."
  /// Limit tekstu ze zrzutu w żądaniu (§13: `look.text` do 6000 znaków).
  public static let maxText = 6000

  public static func isPasswordManager(_ bundleId: String?) -> Bool {
    guard let b = bundleId?.lowercased(), !b.isEmpty else { return false }
    return passwordManagers.contains { b == $0 || b.hasPrefix($0 + ".") || b.hasPrefix($0) }
  }

  /// Reguła sekretu: wzorzec, szablon zamiany (grupy zostają, np. nazwa zmiennej) i opcjonalny filtr trafienia
  /// (entropia dla `hex`/`base64`). `strong == false` = tylko maskowanie, bez pytania (pełny hash commita).
  public struct Rule: Sendable {
    public let kind: String
    public let pattern: String
    public let template: String
    public let strong: Bool
    public let accept: (@Sendable (String) -> Bool)?
  }

  /// Entropia Shannona (bity na znak), jak `entropy` w `journal-mask.ts`.
  public static func entropy(_ s: String) -> Double {
    guard !s.isEmpty else { return 0 }
    var counts: [Character: Int] = [:]
    for c in s { counts[c, default: 0] += 1 }
    let n = Double(s.count)
    return counts.values.reduce(0) { h, k in let p = Double(k) / n; return h - p * log2(p) }
  }

  /// Port 1:1 `RULES` z `core/packages/daemon/src/core/journal-mask.ts` (Z1, 17.11) plus to, co aplikacja ma ponad
  /// usługę: sam nagłówek klucza prywatnego (zrzut ucina blok), ASIA, goły `bearer`. Kolejność jak w usłudze.
  public static let rules: [Rule] = [
    Rule(kind: "private-key", pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----)?"#,
         template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "api-key", pattern: #"\bsk-ant-[A-Za-z0-9_\-]{8,}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "api-key", pattern: #"\bsk-(?:proj-)?[A-Za-z0-9_\-]{20,}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "github", pattern: #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{16,}|\bgithub_pat_[A-Za-z0-9_]{20,}"#,
         template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "gitlab", pattern: #"\bglpat-[A-Za-z0-9_\-]{20}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "huggingface", pattern: #"\bhf_[A-Za-z0-9]{30,}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "npm", pattern: #"\bnpm_[A-Za-z0-9]{36}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "slack", pattern: #"\bxox[abprs]-[A-Za-z0-9\-]{8,}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "aws", pattern: #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "google", pattern: #"\bAIza[0-9A-Za-z_\-]{35}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "jwt", pattern: #"\beyJ[A-Za-z0-9_\-]{4,}\.eyJ[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]{4,}"#,
         template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "slack-webhook", pattern: #"hooks\.slack\.com/services/[^\s"'<>]+"#, template: "hooks.slack.com/services/[hidden]",
         strong: true, accept: nil),
    Rule(kind: "sendgrid-key", pattern: #"\bSG\.[A-Za-z0-9_\-]{16,}\.[A-Za-z0-9_\-]{16,}"#, template: "[hidden]", strong: true, accept: nil),
    Rule(kind: "digitalocean-token", pattern: #"\bdo[por]_v1_[A-Za-z0-9]{20,}"#, template: "[hidden]", strong: true, accept: nil),
    // Runda 4: webhook Discorda, token bota Telegrama (`123456:AA…`), sekret webhooka Stripe `whsec_`
    Rule(kind: "discord-webhook", pattern: #"discord(?:app)?\.com/api/webhooks/[^\s"'<>]+"#,
         template: "discord.com/api/webhooks/[hidden]", strong: true, accept: nil),
    Rule(kind: "telegram-token", pattern: #"(?<![A-Za-z0-9_])(?:bot)?\d{6,}:AA[A-Za-z0-9_\-]{30,}"#, template: "[hidden]",
         strong: true, accept: nil),
    Rule(kind: "secret-key", pattern: #"\bwhsec_[A-Za-z0-9]{24,}"#, template: "[hidden]", strong: true, accept: nil),
    // Odbiór 2 #2: pusta nazwa użytkownika (`redis://:hasło@host`)
    Rule(kind: "url-credentials", pattern: #"://[^\s/:@]*:[^\s/@]+@"#, template: "://[hidden]@", strong: true, accept: nil),
    // Runda 4: sam token jako nazwa użytkownika (`https://TOKEN@github.com/…`), od 20 znaków
    Rule(kind: "url-credentials", pattern: #"://(?!\[hidden\])[A-Za-z0-9_\-]{20,}@"#, template: "://[hidden]@", strong: true,
         accept: nil),
    Rule(kind: "bearer", pattern: #"(?i)\b(Authorization\s*:\s*(?:Basic|Bearer|Token|Digest))\s+\S+"#, template: "$1 [hidden]", strong: true, accept: nil),
    Rule(kind: "bearer", pattern: #"(?i)\b(bearer)\s+(?!\[hidden\])[A-Za-z0-9._\-]{20,}"#, template: "$1 [hidden]", strong: true,
         accept: nil),
    // Odbiór 2 #1: `mysql -uroot -pHASŁO prod`
    Rule(kind: "db-password", pattern: #"((?<![\w\-])(?:mysql|mysqldump|mysqladmin|mariadb)\b[^\n]*?\s-p)(?!\[hidden\])([^\s\-]\S{2,})"#,
         template: "$1[hidden]", strong: true, accept: nil),
    // Odbiór 2 #4: `docker login -u me -p HASŁO registry`
    Rule(kind: "docker-password", pattern: #"(?i)(\bdocker\s+login\b[^\n]*?\s(?:-p|--password)(?:\s+|=))(?!\[hidden\])([^\s\-]\S*)"#,
         template: "$1[hidden]", strong: true, accept: nil),
    // Runda 4: `sshpass -p HASŁO`, `mongosh -u a -p HASŁO`, `redis-cli -a HASŁO`
    Rule(kind: "cli-password",
         pattern: #"((?<![\w\-])(?:sshpass\s+-p\s*|(?:mongo|mongosh|mongodump|mongorestore)\b[^\n]*?\s(?:-p|--password)(?:\s+|=)|redis-cli\b[^\n]*?\s(?:-a|--pass)(?:\s+|=)))(?!\[hidden\])([^\s\-]\S{2,})"#,
         template: "$1[hidden]", strong: true, accept: nil),
    // Runda 4: `curl -u user:HASŁO`
    Rule(kind: "curl-password", pattern: #"(\bcurl\b[^\n]*?\s(?:-u|--user)(?:\s+|=)["']?[^\s:"']+:)(?!\[hidden\])([^\s"']{3,})"#,
         template: "$1[hidden]", strong: true, accept: nil),
    // Odbiór 2 #5: wpis ~/.netrc
    Rule(kind: "netrc", pattern: #"(?im)(^[ \t]*(?:machine[ \t]+\S+|default)\b[^\n]*(?:\n(?![ \t]*(?:machine|default)\b)[^\n]*){0,3}?\bpassword[ \t]+)(?!\[hidden\])(\S+)"#,
         template: "$1[hidden]", strong: true, accept: nil),
    // Odbiór 2 #3: `OPENAI_KEY=…`, `STRIPE_KEY=…` (WIELKIE litery)
    Rule(kind: "assignment", pattern: #"(?<![A-Za-z0-9_])([A-Z][A-Z0-9_]*_KEY)(["']?\s*[:=]\s*["']?)(?!\[hidden\])(?=[^\s"',;}]*[A-Za-z0-9])([^\s"',;}]{3,})"#,
         template: "$1$2[hidden]", strong: true, accept: nil),
    Rule(kind: "secret-key", pattern: #"(?<![A-Za-z0-9])(?:sk|rk|pk)_(?:live_|test_)?[A-Za-z0-9]{20,}"#, template: "[hidden]",
         strong: true, accept: nil),
    Rule(kind: "assignment",
         pattern: #"(?i)(?<![A-Za-z0-9])([A-Za-z0-9_.\-]*?(?:password|passwd|passphrase|pass|pwd|secret|token|api[ _\-]?key|access[_\-]?key|private[_\-]?key|account[_\-]?key|credentials?|auth(?!or)|cookie|session(?:id)?|hasło|haslo|klucz)[A-Za-z0-9_\-]*)(?<!type)(?<!name)(["']?\s*[:=]\s*["']?|\t+)(?!\[hidden\])(?=[^\s"',;}]*[A-Za-z0-9])([^\s"',;}]{3,})"#,
         template: "$1$2[hidden]", strong: true, accept: nil),
    Rule(kind: "phrase",
         pattern: #"(?i)(?<![\p{L}\p{N}_])((?:password|passphrase|hasło|haslo|api[ \-]?key|klucz(?: api| do [\p{L}\p{N}_.\-]+)?)\s+(?:is|was|to|jest|=)\s+)(?!\[hidden\])([^\s"',;]{3,})"#,
         template: "$1[hidden]", strong: true, accept: nil),
    Rule(kind: "hex", pattern: #"(?<![0-9a-fA-F])[0-9a-fA-F]{40,}(?![0-9a-fA-F])"#, template: "[hidden]", strong: false,
         accept: { entropy($0.lowercased()) >= 3 }),
    Rule(kind: "base64", pattern: #"[A-Za-z0-9+/_\-]{40,}={0,2}"#, template: "[hidden]", strong: false,
         accept: { m in
           if m.contains("/") && m.rangeOfCharacter(from: CharacterSet(charactersIn: "+=")) == nil { return false }
           return entropy(m) >= 4.2 && m.rangeOfCharacter(from: .decimalDigits) != nil
             && m.rangeOfCharacter(from: .uppercaseLetters) != nil && m.rangeOfCharacter(from: .lowercaseLetters) != nil
         }),
  ]

  private static let compiled: [(rule: Rule, re: NSRegularExpression)] = rules.compactMap { r in
    (try? NSRegularExpression(pattern: r.pattern)).map { (r, $0) }
  }

  private static func hits(_ c: (rule: Rule, re: NSRegularExpression), in text: String) -> [NSTextCheckingResult] {
    let ns = text as NSString
    return c.re.matches(in: text, range: NSRange(location: 0, length: ns.length)).filter { m in
      c.rule.accept.map { $0(ns.substring(with: m.range)) } ?? true
    }
  }

  /// Odbiór 2 #7: wiersz złamany ukośnikiem wstecznym skleja się przed regułami (jak `joinContinued` w usłudze).
  static func joinContinued(_ s: String) -> String {
    s.replacingOccurrences(of: #"\\\r?\n[ \t]*"#, with: "", options: .regularExpression)
  }

  /// Rodzaje sekretów, o które pytamy (bez `hex`/`base64`, bez powtórzeń, w kolejności reguł).
  public static func secrets(in raw: String) -> [String] {
    let text = joinContinued(raw)
    var out: [String] = []
    for c in compiled where c.rule.strong && !out.contains(c.rule.kind) {
      if !hits(c, in: text).isEmpty { out.append(c.rule.kind) }
    }
    return out
  }

  /// Tekst po maskowaniu wszystkimi regułami: trafienie → `[hidden]` (nazwa zmiennej i separator zostają).
  public static func mask(_ text: String) -> String {
    let joined = joinContinued(text)
    var s = joined
    for c in compiled {
      let ms = hits(c, in: s)
      guard !ms.isEmpty else { continue }
      let out = NSMutableString(string: s)
      for m in ms.reversed() {
        out.replaceCharacters(in: m.range, with: c.re.replacementString(for: m, in: s, offset: 0, template: c.rule.template))
      }
      s = out as String
    }
    return s == joined ? text : s
  }

  public static func clipText(_ s: String) -> String { s.count <= maxText ? s : String(s.prefix(maxText)) }
}

/// Decyzja przed wysłaniem zrzutu do usługi.
public enum GlaukaLookDecision: Equatable, Sendable {
  /// Menedżer haseł na wierzchu: zdanie, bez zrzutu.
  case refuse(String)
  /// Sekret w tekście: pytanie (domyślnie sam tekst po maskowaniu).
  case ask(kinds: [String])
  /// Wysyłka; `noImage` = sam tekst (usługa w trybie tekstowym albo wybór „Send text only”).
  case send(noImage: Bool)

  public static func decide(frontBundle: String?, text: String, serviceLook: String?) -> GlaukaLookDecision {
    if GlaukaLookPolicy.isPasswordManager(frontBundle) { return .refuse(GlaukaLookPolicy.refuseSentence) }
    let kinds = GlaukaLookPolicy.secrets(in: text)
    if !kinds.isEmpty { return .ask(kinds: kinds) }
    return .send(noImage: serviceLook == "text")
  }
}

/// Odpowiedź na pytanie o sekret.
public enum GlaukaSecretChoice: String, Equatable, Sendable { case textOnly, anyway, cancel }

/// `look` w ciele `POST /api/glauka/draft`.
public struct GlaukaLookPayload: Equatable, Sendable {
  public var shot: String?
  public var text: String
  public var frontApp: String?
  public var noImage: Bool
  /// Z1: `true` tylko po „Send anyway” — bez tego usługa przy sekrecie w tekście wymusza tryb tekstowy.
  public var secretOk: Bool

  public init(shot: String?, text: String, frontApp: String?, noImage: Bool, secretOk: Bool = false) {
    self.shot = shot; self.text = text; self.frontApp = frontApp; self.noImage = noImage; self.secretOk = secretOk
  }

  /// Sekret: „Send text only” (domyślne) = bez obrazu i tekst maskowany; „Send anyway” = jak jest.
  public static func make(shot: String?, text: String, frontApp: String?, noImage: Bool,
                          choice: GlaukaSecretChoice? = nil) -> GlaukaLookPayload? {
    switch choice {
    case .cancel?: return nil
    case .textOnly?:
      return GlaukaLookPayload(shot: nil, text: GlaukaLookPolicy.clipText(GlaukaLookPolicy.mask(text)), frontApp: frontApp,
                               noImage: true)
    default:
      return GlaukaLookPayload(shot: noImage ? nil : shot, text: GlaukaLookPolicy.clipText(text), frontApp: frontApp,
                               noImage: noImage || shot == nil, secretOk: choice == .anyway)
    }
  }

  public var json: [String: Any] {
    var o: [String: Any] = ["text": text, "noImage": noImage]
    if secretOk { o["secretOk"] = true }
    if let s = shot { o["shot"] = s }
    if let f = frontApp { o["frontApp"] = f }
    return o
  }
}

// MARK: - pętla „patrzy i słucha” (stan 1b)

public enum GlaukaLookPhase: Equatable, Sendable {
  case idle
  /// Zrzut w toku (rogi, miniatura jeszcze pusta).
  case shooting
  /// Linia pod wcięciem: miniatura z ×, fala, słowa.
  case listening
  /// Sekret na zrzucie: pytanie przed wysłaniem.
  case askingSecret(kinds: [String])
  /// Galeria 1A: nagranie zakończone, czekamy na tekst silnika bez wyników częściowych („Transcribing…”).
  case transcribing
  /// Wysłane do usługi („Looking…”).
  case sent
}

public enum GlaukaLookEffect: Equatable, Sendable {
  case startListening
  case stopListening
  /// Galeria 1A: zakończ nagranie i przepisz je (nie kasuj) — tekst wraca przez `finalText(_:now:)`.
  case finishListening
  case deleteShot
  case submit(message: String, look: GlaukaLookPayload)
  case say(String)
}

public struct GlaukaLookSession: Equatable, Sendable {
  public static let silenceMs: Double = 3_000
  /// Galeria 1A (projekt §1.1): stałe pętli bez wyników częściowych.
  public static let noVoiceMs: Double = 3_000
  public static let endSilenceMs: Double = 1_500
  public static let transcribeTimeoutMs: Double = 12_000
  public static let maxListenMs: Double = 60_000
  public static let noTextSentence = "I couldn't turn that into text. Sent the shot only."

  public private(set) var phase: GlaukaLookPhase = .idle
  public private(set) var shot: String?
  public private(set) var text = ""
  public private(set) var frontApp: String?
  public private(set) var heard = ""
  public private(set) var startedAt: Double = 0
  public private(set) var lastWordAt: Double?
  /// Galeria 1A: ostatnia próbka poziomu ponad próg mowy (głos bez słów, np. whisper).
  public private(set) var lastVoiceAt: Double?
  /// Silnik daje wyniki częściowe (dictation, sf). false = whisper: koniec mowy liczony z ciszy.
  public private(set) var livePartials = true
  public private(set) var transcribingSince: Double?
  public private(set) var serviceLook: String?
  /// Właściciel wyrzucił zrzut (×): idzie sama wiadomość.
  public private(set) var shotDropped = false

  public init() {}

  public var active: Bool { phase != .idle && phase != .sent }

  /// Był głos albo słowa — nagrania nie wolno skasować bez przepisania.
  public var spoke: Bool { lastVoiceAt != nil || !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// Liczba słów usłyszanych (do logu: liczba, nigdy treść).
  public var words: Int { heard.split(whereSeparator: { $0.isWhitespace }).count }

  /// Silnik znany dopiero po starcie nagrania.
  public mutating func setEngine(livePartials: Bool) { self.livePartials = livePartials }

  /// Poziom dźwięku ponad próg mowy (`AutoEndpoint.speechLevel`).
  public mutating func voice(now: Double) {
    guard phase == .listening || phase == .shooting else { return }
    lastVoiceAt = now
  }

  /// Końcowy tekst nagrania (nil = silnik nic nie oddał). Po nim idzie wysyłka.
  public mutating func finalText(_ t: String?, now: Double) -> [GlaukaLookEffect] {
    guard phase == .transcribing || phase == .listening else { return [] }
    if let t, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { heard = t; lastWordAt = now }
    let empty = heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    phase = .listening
    transcribingSince = nil
    var fx = submit(now: now, force: true)
    if empty, spokeWithoutText, fx.contains(where: { if case .submit = $0 { return true }; return false }) {
      fx.append(.say(GlaukaLookSession.noTextSentence))
    }
    return fx
  }

  private var spokeWithoutText: Bool { lastVoiceAt != nil }

  /// Ręczne wysłanie (⌥V, Enter, klik w sowę, „Send” w linii): po głosie najpierw przepisanie, potem wysyłka.
  public mutating func requestSend(now: Double) -> [GlaukaLookEffect] {
    // `submit` sam kieruje do przepisania, gdy był głos, a tekstu brak (whisper; spóźniony silnik z wynikami).
    submit(now: now)
  }

  private mutating func beginTranscribing(now: Double) -> [GlaukaLookEffect] {
    phase = .transcribing
    transcribingSince = now
    return [.finishListening]
  }

  /// ⌥V w spoczynku: zrzut rusza, mikrofon od razu.
  public mutating func trigger(now: Double, serviceLook: String?, livePartials: Bool = true) -> [GlaukaLookEffect] {
    switch phase {
    case .idle, .sent:
      self = GlaukaLookSession()
      phase = .shooting
      startedAt = now
      self.serviceLook = serviceLook
      self.livePartials = livePartials
      return [.startListening]
    case .listening:
      // Drugie ⌥V = wyślij wcześniej (po głosie: najpierw przepisanie).
      return requestSend(now: now)
    case .shooting, .askingSecret, .transcribing:
      return []
    }
  }

  public mutating func shotReady(name: String?, text: String, frontApp: String?, now: Double) -> [GlaukaLookEffect] {
    guard phase == .shooting else { return name == nil ? [] : [.deleteShot] }
    if GlaukaLookPolicy.isPasswordManager(frontApp) {
      phase = .idle
      return (name == nil ? [] : [.deleteShot]) + [.stopListening, .say(GlaukaLookPolicy.refuseSentence)]
    }
    shot = name
    self.text = text
    self.frontApp = frontApp
    phase = .listening
    startedAt = now
    return []
  }

  /// Zrzut się nie udał (brak zgody, błąd): zdanie, koniec pętli.
  public mutating func shotFailed(_ sentence: String) -> [GlaukaLookEffect] {
    guard active else { return [] }
    phase = .idle
    return [.stopListening, .say(sentence)]
  }

  public mutating func heard(_ partial: String, now: Double) {
    guard phase == .listening || phase == .shooting else { return }
    let t = partial.trimmingCharacters(in: .whitespacesAndNewlines)
    if t != heard.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { lastWordAt = now }
    heard = partial
  }

  /// × na miniaturze.
  public mutating func dropShot() -> [GlaukaLookEffect] {
    guard phase == .listening, shot != nil || !text.isEmpty else { return [] }
    shotDropped = true
    shot = nil
    text = ""
    return [.deleteShot]
  }

  /// Takt: 3 s od startu bez słowa i bez głosu = idzie sam zrzut (kasowanie nagrania niczego nie gubi).
  /// Bez wyników częściowych: 1,5 s ciszy po głosie = koniec nagrania i przepisanie. Przepisanie > 12 s = sam zrzut.
  public mutating func tick(now: Double) -> [GlaukaLookEffect] {
    if phase == .transcribing, let t0 = transcribingSince, now - t0 >= GlaukaLookSession.transcribeTimeoutMs {
      return finalText(nil, now: now)
    }
    guard phase == .listening else { return [] }
    if lastWordAt == nil, lastVoiceAt == nil, !shotDropped, now - startedAt >= GlaukaLookSession.noVoiceMs {
      return submit(now: now)
    }
    if !livePartials, let v = lastVoiceAt, now - v >= GlaukaLookSession.endSilenceMs { return beginTranscribing(now: now) }
    if spoke, now - startedAt >= GlaukaLookSession.maxListenMs { return beginTranscribing(now: now) }
    return []
  }

  /// Wysyłka z tym, co już usłyszane. Po głosie bez tekstu kieruje do przepisania (chyba że `force`).
  public mutating func submit(now: Double, force: Bool = false) -> [GlaukaLookEffect] {
    guard phase == .listening else { return [] }
    if !force, spoke, heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return beginTranscribing(now: now) }
    let message = heard.trimmingCharacters(in: .whitespacesAndNewlines)
    if shotDropped && message.isEmpty {
      phase = .idle
      return [.stopListening]
    }
    switch GlaukaLookDecision.decide(frontBundle: frontApp, text: text, serviceLook: serviceLook) {
    case let .refuse(s):
      phase = .idle
      return [.stopListening, .deleteShot, .say(s)]
    case let .ask(kinds):
      phase = .askingSecret(kinds: kinds)
      return [.stopListening]
    case let .send(noImage):
      guard let look = GlaukaLookPayload.make(shot: shot, text: text, frontApp: frontApp, noImage: noImage) else { return [] }
      phase = .sent
      var fx: [GlaukaLookEffect] = [.stopListening]
      if noImage, shot != nil { fx.append(.deleteShot) }
      fx.append(.submit(message: message, look: look))
      return fx
    }
  }

  public mutating func answerSecret(_ c: GlaukaSecretChoice) -> [GlaukaLookEffect] {
    guard case .askingSecret = phase else { return [] }
    let message = heard.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let look = GlaukaLookPayload.make(shot: shot, text: text, frontApp: frontApp, noImage: serviceLook == "text",
                                            choice: c) else {
      phase = .idle
      return [.deleteShot]
    }
    phase = .sent
    return (look.shot == nil && shot != nil ? [.deleteShot] : []) + [.submit(message: message, look: look)]
  }

  /// Z17d: Enter przy pytaniu o sekret wybiera domyślne „Send text only”; w nasłuchu = wyślij (jak ⌥V).
  /// Powtórzenie klawisza (przytrzymany Enter, który zadał pytanie) nie odpowiada.
  public mutating func enter(isRepeat: Bool, now: Double) -> [GlaukaLookEffect] {
    switch phase {
    case .askingSecret: return isRepeat ? [] : answerSecret(GlaukaLookPolicy.secretDefault)
    case .listening: return requestSend(now: now)
    default: return []
    }
  }

  /// Z10b: blokada ekranu albo zmiana sesji — pętla gaśnie bez wysyłki, zrzut kasowany.
  public mutating func lock() -> [GlaukaLookEffect] {
    guard active else { return shot == nil ? [] : [.deleteShot] }
    phase = .idle
    let fx: [GlaukaLookEffect] = [.stopListening] + (shot == nil ? [] : [.deleteShot])
    shot = nil
    return fx
  }

  /// Esc: anuluje wszystko (nagranie i zrzut).
  public mutating func cancel() -> [GlaukaLookEffect] {
    guard active else { return [] }
    phase = .idle
    return [.stopListening] + (shot == nil ? [] : [.deleteShot])
  }

  public mutating func finish() { phase = .idle }
}

// MARK: - Galeria 1A: zdania linii Look (projekt §1.1, „Co widać”)

public enum GlaukaLookLineText {
  public static let listeningNoPartials = "Listening… your words show up when you stop"
  public static let transcribing = "Transcribing…"
  public static let idleHint = "Say something, or nothing"

  /// Tekst w linii pod wcięciem; `nil` heard = nic jeszcze nie usłyszano.
  public static func line(phase: GlaukaLookPhase, heard: String, livePartials: Bool, spoke: Bool) -> String {
    let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
    switch phase {
    case .shooting: return h.isEmpty ? "Looking…" : h
    case .transcribing: return transcribing
    default:
      if !h.isEmpty { return h }
      if !livePartials && spoke { return listeningNoPartials }
      return idleHint
    }
  }

  /// Linia „Looking…” po wysyłce: usłyszane słowa w cudzysłowie, żeby było widać, że weszły do promptu.
  public static func looking(words: String) -> String {
    let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
    return w.isEmpty ? "Looking…" : "Looking… \u{201C}\(w)\u{201D}"
  }
}
