// Głos (D1 v2 §3.2–3.3, §7.7, §9.2, §11; K0-13, K0-22, K0-29c; WP2-23): kompletna macierz `chooseEngine`
// (5 wartości `voice.backend` × dostępność silników × `appleServerConsent`) sprawdzana własnościami K0-22 niezależnymi od
// implementacji; `VoiceInfo` (pola `__mo.voice`/`voiceInfo`); `VoiceCapability.describe` — pięć wariantów kroku 3
// i zgodność z `chooseEngine`; zdarzenia `__moVoice` z kontraktem K0-29c (kodowanie, literał JS, ścisły odczyt);
// automat jednego nagrania (`busy`, `nothing-heard`, limit 60 s z wynikiem, `cancel` i zniknięcie widoku bez wyniku,
// odłączenie modułu → `disconnected` do okna Maca).
import Foundation
import MOCore
import Testing

private let oses = [14, 15, 25, 26, 27]

/// Automat w klasie: makro `#expect` nie przyjmuje wywołań `mutating` na wartości.
private final class VoiceRig {
  private var s: VoiceSession
  init(_ now: @escaping @Sendable () -> Double) { s = VoiceSession(now: now) }
  func handle(_ i: VoiceInput) -> [VoiceEffect] { s.handle(i) }
  var phase: VoicePhase { s.phase }
}


/// Wszystkie środowiska macierzy (5 systemów × 4 stany zasobu × SF na urządzeniu × SF dostępny × whisper × zgoda).
private func allEnvs(_ backend: VoiceBackend) -> [VoiceEnv] {
  var out: [VoiceEnv] = []
  for os in oses {
    for asset in AssetState.allCases {
      for sfOn in [false, true] {
        for sfAv in [false, true] {
          for wh in [false, true] {
            for consent in [false, true] {
              out.append(VoiceEnv(osMajor: os, dictationAsset: asset, sfOnDevice: sfOn, sfAvailable: sfAv,
                                  whisperOnDaemon: wh, serverConsent: consent, backend: backend))
            }
          }
        }
      }
    }
  }
  return out
}

private func env(os: Int = 26, asset: AssetState = .unsupported, sfOn: Bool = false, sfAv: Bool = false, whisper: Bool = false,
                 consent: Bool = false, _ b: VoiceBackend = .auto) -> VoiceEnv {
  VoiceEnv(osMajor: os, dictationAsset: asset, sfOnDevice: sfOn, sfAvailable: sfAv, whisperOnDaemon: whisper,
           serverConsent: consent, backend: b)
}

private func use(_ e: VoiceEngineKind) -> VoiceChoice { VoiceChoice(engine: e, reason: nil) }
private func none(_ r: VoiceReason) -> VoiceChoice { VoiceChoice(engine: nil, reason: r) }

/// Łańcuch K0-22 przy `auto`, zapisany wprost z tekstu K0-22 (kolejność członów), bez kodu `chooseEngine`.
private func k0_22Chain(_ e: VoiceEnv) -> [VoiceEngineKind] {
  var c: [VoiceEngineKind] = []
  if e.osMajor >= 26 && e.dictationAsset == .installed { c.append(.dictation) }   // macOS 26 DictationTranscriber
  if e.sfOnDevice { c.append(.sfDevice) }                                           // SF on-device
  if e.serverConsent && e.sfAvailable { c.append(.sfServer) }                       // serwer Apple tylko przy zgodzie
  if e.whisperOnDaemon { c.append(.whisper) }                                       // whisper
  return c
}

@Suite struct VoiceLogicTests {
  // MARK: wartości kontraktu

  @Test func wartosciJakK0_13ID1() throws {
    #expect(VoiceBackend.allCases.map(\.rawValue) == ["auto", "speech-device", "speech-server", "whisper", "off"])
    #expect(VoiceEngineKind.allCases.map(\.rawValue) == ["dictation", "sf-device", "sf-server", "whisper"])
    let reasons = ["no-mic", "mic-denied", "speech-denied", "model-missing", "server-consent-missing", "whisper-unavailable", "off", "no-engine"]
    #expect(VoiceReason.allCases.map(\.rawValue) == reasons)
    #expect(VoiceBackend(setting: nil) == .auto)
    #expect(VoiceBackend(setting: "whisper") == .whisper)
    #expect(VoiceBackend(setting: "speech-server") == .speechServer)
    #expect(VoiceBackend(setting: "WHISPER") == .auto)
    #expect(VoiceBackend(setting: 3) == .auto)
    #expect(VoiceLogic.serverConsent(setting: true))
    #expect(VoiceLogic.serverConsent(setting: js("true")))
    for v: Any? in [nil, false, NSNumber(value: 1), "true", 1, NSNull()] { #expect(!VoiceLogic.serverConsent(setting: v), "\(String(describing: v))") }
    // Te same powody co strona (`VOICE_REASONS` w dock-page.ts), gdy repo core jest w górę drzewa.
    if let page = coreFile("packages/daemon/src/core/dock-page.ts") {
      let line = "var VOICE_REASONS = [" + reasons.map { "\"\($0)\"" }.joined(separator: ", ") + "];"
      #expect(page.contains(line))
    }
  }

  // MARK: macierz chooseEngine (akceptacja WP2-23)

  @Test func macierzChooseEngineKompletna() {
    var seen: [VoiceBackend: Set<String>] = [:]
    var count = 0
    for b in VoiceBackend.allCases {
      for e in allEnvs(b) {
        count += 1
        let c = VoiceLogic.chooseEngine(e)
        seen[b, default: []].insert(c.engine?.rawValue ?? "reason:" + (c.reason?.rawValue ?? "?"))
        // Dokładnie jedno: silnik albo powód.
        #expect((c.engine == nil) != (c.reason == nil), "\(e)")
        // Dźwięk opuszcza Maca wyłącznie za zgodą (K0-22), przy każdej wartości backend.
        if c.engine?.leavesMac == true { #expect(e.serverConsent && e.sfAvailable, "\(e)") }
        // Silnik zawsze faktycznie dostępny.
        switch c.engine {
        case .dictation?: #expect(e.osMajor >= 26 && e.dictationAsset == .installed)
        case .sfDevice?: #expect(e.sfOnDevice)
        case .sfServer?: #expect(e.serverConsent && e.sfAvailable)
        case .whisper?: #expect(e.whisperOnDaemon)
        case nil: break
        }
        let chain = k0_22Chain(e)
        let downloadable = e.osMajor >= 26 && e.dictationAsset == .supported
        switch b {
        case .off:
          #expect(c == none(.off))
        case .whisper:
          // Wartość jawna = jeden człon, bez przejścia na Apple (D1-04).
          #expect(c == (e.whisperOnDaemon ? use(.whisper) : none(.whisperUnavailable)))
        case .speechDevice:
          let dev = chain.filter { $0 == .dictation || $0 == .sfDevice }
          #expect(c == (dev.first.map(use) ?? none(downloadable ? .modelMissing : .noEngine)), "\(e)")
        case .speechServer:
          #expect(c == (chain.contains(.sfServer) ? use(.sfServer) : none(e.serverConsent ? .noEngine : .serverConsentMissing)), "\(e)")
        case .auto:
          if let first = chain.first {
            #expect(c == use(first), "\(e)")
          } else if downloadable {
            #expect(c == none(.modelMissing), "\(e)")
          } else {
            #expect(c == none(e.sfAvailable && !e.serverConsent ? .serverConsentMissing : .noEngine), "\(e)")
          }
          // `auto` nigdy gorsze od wartości jawnej: jeśli któraś daje silnik, `auto` też.
          let explicit = [VoiceBackend.speechDevice, .speechServer, .whisper].contains { x in
            var y = e
            y.backend = x
            return VoiceLogic.chooseEngine(y).engine != nil
          }
          if explicit { #expect(c.engine != nil, "\(e)") }
        }
      }
    }
    #expect(count == 5 * oses.count * AssetState.allCases.count * 2 * 2 * 2 * 2)   // 1600
    // Każdy wynik osiągalny dla danej wartości backend wystąpił (macierz nie omija gałęzi).
    #expect(seen[.off] == ["reason:off"])
    #expect(seen[.whisper] == ["whisper", "reason:whisper-unavailable"])
    #expect(seen[.speechDevice] == ["dictation", "sf-device", "reason:model-missing", "reason:no-engine"])
    #expect(seen[.speechServer] == ["sf-server", "reason:server-consent-missing", "reason:no-engine"])
    #expect(seen[.auto] == ["dictation", "sf-device", "sf-server", "whisper", "reason:model-missing", "reason:server-consent-missing", "reason:no-engine"])
  }

  @Test func kolejnoscK0_22PrzyAuto() {
    // Wszystko dostępne → pierwszy człon.
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .installed, sfOn: true, sfAv: true, whisper: true, consent: true)) == use(.dictation))
    // Zasób niezainstalowany → SF na urządzeniu.
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .supported, sfOn: true, sfAv: true, whisper: true, consent: true)) == use(.sfDevice))
    // Przykładowy Mac (macOS 26.5): SF pl-PL bez rozpoznawania na urządzeniu, zasób do pobrania.
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .supported, sfAv: true)) == none(.modelMissing))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .supported, sfAv: true, consent: true)) == use(.sfServer))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .supported, sfAv: true, whisper: true)) == use(.whisper))
    // macOS 14–25 (Q1): serwer Apple tylko po zgodzie, przed whisperem; bez zgody whisper albo prośba o zgodę.
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: true)) == none(.serverConsentMissing))
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: true, consent: true)) == use(.sfServer))
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: true, whisper: true)) == use(.whisper))
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: true, whisper: true, consent: true)) == use(.sfServer))
    // Zasób „supported” na macOS < 26 nic nie znaczy.
    #expect(VoiceLogic.chooseEngine(env(os: 15, asset: .supported)) == none(.noEngine))
    #expect(VoiceLogic.chooseEngine(env(os: 25, asset: .installed)) == none(.noEngine))
    // Nic → sam tekst.
    #expect(VoiceLogic.chooseEngine(env(os: 14)) == none(.noEngine))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .unknown, consent: true)) == none(.noEngine))
  }

  @Test func wartosciJawne() {
    // speech-server bez zgody → server-consent-missing (D1 §9.2); ze zgodą, ale bez SF → no-engine.
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: true, .speechServer)) == none(.serverConsentMissing))
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: false, consent: true, .speechServer)) == none(.noEngine))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .installed, sfOn: true, sfAv: true, consent: true, .speechServer)) == use(.sfServer))
    // speech-device nigdy nie wysyła do Apple, nawet ze zgodą.
    #expect(VoiceLogic.chooseEngine(env(os: 14, sfAv: true, whisper: true, consent: true, .speechDevice)) == none(.noEngine))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .supported, sfAv: true, consent: true, .speechDevice)) == none(.modelMissing))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .installed, .speechDevice)) == use(.dictation))
    // whisper bez whispera → whisper-unavailable, bez przejścia na Apple (D1-04).
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .installed, sfOn: true, .whisper)) == none(.whisperUnavailable))
    #expect(VoiceLogic.chooseEngine(env(os: 26, asset: .installed, sfOn: true, whisper: true, .off)) == none(.off))
  }

  @Test func limityISilniki() {
    #expect(VoiceEngineKind.whisper.maxMs == 29_000)
    for k in [VoiceEngineKind.dictation, .sfDevice, .sfServer] { #expect(k.maxMs == 60_000 && k.partialResults) }
    #expect(!VoiceEngineKind.whisper.partialResults)
    #expect(VoiceEngineKind.allCases.filter(\.leavesMac) == [.sfServer])
    #expect(VoiceEngineKind.sfServer.finishLimitMs == 20_000 && VoiceEngineKind.whisper.finishLimitMs == 120_000)
  }

  // MARK: VoiceInfo (`__mo.voice`, `__mo.voiceInfo`)

  @Test func voiceInfoZgodyIPowody() throws {
    let dict = env(os: 26, asset: .installed)
    let ok = VoiceInfo.make(dict, mic: .granted, speech: .undetermined)
    #expect(ok.usable && ok.engine == .dictation && ok.reason == nil && ok.maxMs == 60_000 && ok.partial)
    #expect(VoiceInfo.make(dict, mic: .undetermined, speech: .undetermined).usable)        // prośba przy pierwszym nagraniu
    #expect(VoiceInfo.make(dict, mic: .denied, speech: .granted).reason == .micDenied)
    #expect(VoiceInfo.make(dict, mic: .absent, speech: .granted).reason == .noMic)
    #expect(!VoiceInfo.make(dict, mic: .denied, speech: .granted).usable)
    // `off` wygrywa z mikrofonem.
    #expect(VoiceInfo.make(env(os: 26, asset: .installed, .off), mic: .absent, speech: .denied) == VoiceInfo(backend: .off, engine: nil, reason: .off))
    // Odmowa Rozpoznawania mowy: SF odpada, łańcuch szuka dalej (D1 §10), dyktowanie macOS 26 bez zmian (H-D1-15).
    #expect(VoiceInfo.make(env(os: 14, sfOn: true, whisper: true), mic: .granted, speech: .denied).engine == .whisper)
    #expect(VoiceInfo.make(env(os: 14, sfOn: true), mic: .granted, speech: .denied).reason == .speechDenied)
    #expect(VoiceInfo.make(env(os: 14, sfAv: true, consent: true, .speechServer), mic: .granted, speech: .denied).reason == .speechDenied)
    #expect(VoiceInfo.make(env(os: 26, asset: .installed, sfOn: true), mic: .granted, speech: .denied).engine == .dictation)
    #expect(!VoiceLogic.dictationNeedsSpeechAccess)
    // Bez silnika i bez związku ze zgodą — powód sprzed odmowy zostaje.
    #expect(VoiceInfo.make(env(os: 14, sfAv: true), mic: .granted, speech: .denied).reason == .serverConsentMissing)
    #expect(VoiceInfo.make(env(os: 26, asset: .supported), mic: .granted, speech: .denied).reason == .modelMissing)
    // Whisper: 29 s, bez wyników częściowych.
    let w = VoiceInfo.make(env(os: 14, whisper: true), mic: .granted, speech: .denied)
    #expect(w.engine == .whisper && w.maxMs == 29_000 && !w.partial && w.usable)
  }

  @Test func voiceInfoPolaDoStrony() throws {
    let info = VoiceInfo.make(env(os: 14, sfAv: true), mic: .granted, speech: .granted)
    let mo = try #require(pageArgument(HostScript.call(.moCaps, info.fields), function: "__moCaps"))
    #expect(mo["voice"] as? Bool == false)
    let vi = try #require(mo["voiceInfo"] as? [String: Any])
    #expect(vi["backend"] as? String == "auto" && vi["engine"] is NSNull && vi["reason"] as? String == "server-consent-missing")
    #expect((vi["maxMs"] as? NSNumber)?.intValue == 60_000 && vi["partial"] as? Bool == false)
    let on = VoiceInfo.make(env(os: 26, asset: .installed), mic: .granted, speech: .granted).fields
    let vo = try #require(on["voiceInfo"] as? [String: Any])
    #expect(on["voice"] as? Bool == true && vo["engine"] as? String == "dictation" && vo["reason"] is NSNull)
    // Pola D1 wchodzą do `window.__mo` przez `extra` (klucze K0-29 wygrywają).
    #expect(MoHostInfo(surface: .window, lang: "pl", build: "1.0.0.1").script(extra: on).contains(#""voice":true"#))
  }

  // MARK: VoiceCapability.describe (krok 3 kreatora, jedno źródło tekstów)

  @Test func describePiecWariantow() {
    let cases: [(VoiceEnv, VoiceVariant, VoiceSummaryAction?, String)] = [
      (env(os: 26, asset: .installed), .deviceReady, nil, "Głos działa na tym Macu bez wysyłania nagrań."),
      (env(os: 26, asset: .supported, sfAv: true), .deviceDownload, .download, "Pobierz model mowy (polski, jednorazowo). Nagrania zostaną na tym Macu."),
      (env(os: 14, sfAv: true), .serverConsent, .serverConsent(on: false),
       "Na tym Macu polski rozpoznają tylko serwery Apple. Włącz, jeśli zgadzasz się na wysyłanie nagrań do Apple."),
      (env(os: 14, whisper: true), .whisper, nil, "Głos przez whisper na tym Macu (zaawansowane)."),
      (env(os: 14), .textOnly, nil, "Głos jest niedostępny na tym Macu — polecenia wpisujesz."),
    ]
    for (e, variant, action, pl) in cases {
      let s = VoiceCapability.describe(e)
      #expect(s.variant == variant && s.action == action, "\(e)")
      #expect(s.text(language: "pl") == pl)
      let en = s.text(language: "en")
      #expect(!en.isEmpty && en != pl && !en.contains("polski"))
    }
    #expect(Set(cases.map { $0.1 }) == Set(VoiceVariant.allCases))
    #expect(VoiceVariant.allCases.map(\.rawValue) == ["device-ready", "device-download", "server-consent", "whisper", "text-only"])
    #expect(VoiceCapability.describe(env(os: 26, asset: .supported)).actionLabel(language: "pl") == "Pobierz")
    #expect(VoiceCapability.describe(env(os: 14, sfAv: true)).actionLabel(language: "pl") == "Pozwól wysyłać nagrania do Apple")
    #expect(VoiceCapability.describe(env(os: 14, sfAv: true)).actionLabel(language: "en") == "Allow sending recordings to Apple")
    #expect(VoiceCapability.describe(env(os: 14)).actionLabel(language: "pl") == nil)
    // Przełącznik pokazuje obecny stan zgody.
    #expect(VoiceCapability.describe(env(os: 14, sfAv: true, whisper: true, consent: true)).action == .serverConsent(on: true))
    // Zasób do pobrania wygrywa z działającym zapasem (kreator poleca rozpoznawanie na tym Macu).
    #expect(VoiceCapability.describe(env(os: 26, asset: .supported, sfAv: true, whisper: true, consent: true)).variant == .deviceDownload)
  }

  @Test func describeZgodnyZChooseEngineINiezaleznyOdBackend() {
    for e in allEnvs(.auto) {
      let s = VoiceCapability.describe(e)
      let c = VoiceLogic.chooseEngine(e)
      let downloadable = e.osMajor >= 26 && e.dictationAsset == .supported
      switch s.variant {
      case .deviceReady: #expect(c.engine == .dictation || c.engine == .sfDevice, "\(e)")
      case .deviceDownload: #expect(downloadable && c.engine != .dictation && c.engine != .sfDevice, "\(e)")
      case .serverConsent: #expect(c.engine == .sfServer || c.reason == .serverConsentMissing, "\(e)")
      case .whisper: #expect(c.engine == .whisper, "\(e)")
      case .textOnly: #expect(c == none(.noEngine), "\(e)")
      }
      if !downloadable {
        if c.engine == .sfServer || c.reason == .serverConsentMissing { #expect(s.variant == .serverConsent, "\(e)") }
        if c.engine == .whisper { #expect(s.variant == .whisper, "\(e)") }
        if c.reason == .noEngine { #expect(s.variant == .textOnly, "\(e)") }
      }
      if case let .serverConsent(on)? = s.action { #expect(on == e.serverConsent) }
      // Kreator opisuje zdolność Maca, nie bieżące ustawienie.
      for b in VoiceBackend.allCases {
        var x = e
        x.backend = b
        #expect(VoiceCapability.describe(x) == s)
      }
    }
  }

  // MARK: zdarzenia __moVoice i kontrakt K0-29c

  /// Akceptacja WP2-23: wiadomości K0-29c parsują się do właściwych przypadków (i nie mylą `state:"busy"` z `error:"busy"`).
  @Test func k0_29cParsujaSieDoWlasciwychPrzypadkow() throws {
    let finishing = js(#"{"rid":"abcdefgh12345678","which":"task","state":"busy"}"#)
    let micBusy = js(#"{"rid":"abcdefgh12345678","which":"chat","state":"error","error":"busy"}"#)
    let disconnected = js(#"{"rid":"abcdefgh12345678","which":"task","state":"error","error":"disconnected"}"#)
    #expect(VoiceHostEvent.parse(finishing) == VoiceHostEvent(rid: "abcdefgh12345678", which: .task, event: .finishing))
    #expect(VoiceHostEvent.parse(micBusy) == VoiceHostEvent(rid: "abcdefgh12345678", which: .chat, event: .error(.busy)))
    #expect(VoiceHostEvent.parse(disconnected) == VoiceHostEvent(rid: "abcdefgh12345678", which: .task, event: .error(.disconnected)))
    // Kodowanie w drugą stronę: dokładnie te pola.
    let f = VoiceHostEvent(rid: "abcdefgh", which: .task, event: .finishing).payload
    #expect(Set(f.keys) == ["rid", "which", "state"] && f["state"] as? String == "busy")
    let b = VoiceHostEvent(rid: "abcdefgh", which: .task, event: .error(.busy)).payload
    #expect(b["state"] as? String == "error" && b["error"] as? String == "busy")
    let d = VoiceHostEvent(rid: "abcdefgh", which: .task, event: .error(.disconnected)).payload
    #expect(d["state"] as? String == "error" && d["error"] as? String == "disconnected")
    // Strona (WP1-F2) czyta te same pola: `e.state === "busy"` → „Transcribing…”, `error` → komunikat.
    if let page = coreFile("packages/daemon/src/core/dock-page.ts") {
      #expect(page.contains(#"if (e.state === "busy") { if (me === rec) voicePending(me); return; }"#))
      #expect(page.contains(#"if (e.state === "error" || e.state === "idle") {"#))
      #expect(page.contains(#"if (text && e.error === "too-long") toast(voiceErr("too-long"));"#))
      #expect(page.contains(#"var VOICE_SILENT = { "no-gesture": 1, "untrusted-server": 1, "not-author": 1 };"#))
    }
  }

  @Test func zdarzeniaPrzezLiteralJSIOdczyt() throws {
    let text = "Zrób \"raport\"\n</script>\u{2028}😀"
    let events: [VoiceEvent] = [.recording(level: 0.4567, elapsedMs: 1200), .recording(level: nil, elapsedMs: 0), .partial(text),
                                .finishing, .text(text, cutAtLimit: false), .text(text, cutAtLimit: true), .idle] + VoiceErrorCode.allCases.map { .error($0) }
    for ev in events {
      for w in VoiceTarget.allCases {
        let e = VoiceHostEvent(rid: "abcdefgh12345678", which: w, event: ev)
        let got = try #require(pageArgument(e.script, function: "__moVoice"), "\(ev)")
        var want = e
        if case let .recording(l?, ms) = ev { want = VoiceHostEvent(rid: e.rid, which: w, event: .recording(level: (l * 1000).rounded() / 1000, elapsedMs: ms)) }
        #expect(VoiceHostEvent.parse(got) == want, "\(ev)")
      }
    }
    #expect(VoiceHostEvent(rid: "abcdefgh", which: .task, event: .text("x", cutAtLimit: true)).payload["error"] as? String == "too-long")
    #expect(VoiceHostEvent(rid: "abcdefgh", which: .task, event: .recording(level: 7, elapsedMs: -5)).payload["level"] as? Double == 1)
    #expect((VoiceHostEvent(rid: "abcdefgh", which: .task, event: .recording(level: .nan, elapsedMs: -5)).payload["elapsedMs"] as? Int) == 0)
    #expect(VoiceHostEvent(rid: "abcdefgh", which: .task, event: .recording(level: .nan, elapsedMs: 1)).script != nil)
    // Odczyt ścisły: złe rid/which/state, brak kodu, nieznany kod, typy.
    for bad in [#"{"rid":"x","which":"task","state":"busy"}"#, #"{"rid":"abcdefgh","which":"launcher","state":"busy"}"#,
                #"{"rid":"abcdefgh","which":"task","state":"done"}"#, #"{"rid":"abcdefgh","which":"task","state":"error"}"#,
                #"{"rid":"abcdefgh","which":"task","state":"error","error":"kaput"}"#, #"{"rid":"abcdefgh","which":"task","state":"text"}"#,
                #"{"rid":"abcdefgh","which":"task","state":"text","text":"x","error":"busy"}"#, #"{"rid":"abcdefgh","which":"task","state":"rec"}"#,
                #"{"rid":"abcdefgh","which":"task","state":"rec","elapsedMs":true}"#, #"{"rid":"abcdefgh","which":"task","state":"rec","elapsedMs":1,"level":"x"}"#,
                #"{"rid":"abcdefgh","which":"task","state":"partial","text":5}"#, #"{"which":"task","state":"idle"}"#, "[1]"] {
      #expect(VoiceHostEvent.parse(js(bad)) == nil, "\(bad)")
    }
    #expect(VoiceErrorCode(VoiceReason.modelMissing) == .modelMissing)
    for r in VoiceReason.allCases { #expect(VoiceErrorCode(r).rawValue == r.rawValue) }
  }

  // MARK: automat jednego nagrania (D1 §3.3, §9.2)

  private func usable(_ e: VoiceEngineKind = .dictation) -> VoiceInfo { VoiceInfo(backend: .auto, engine: e, reason: nil) }
  private func start(_ rid: String = "abcdefgh12345678", _ w: VoiceTarget = .task) -> VoiceStart {
    VoiceStart(rid: rid, which: w, lang: .plPL, context: ["Raport"])
  }
  private func ev(_ e: VoiceEvent, rid: String = "abcdefgh12345678", _ w: VoiceTarget = .task) -> VoiceHostEvent {
    VoiceHostEvent(rid: rid, which: w, event: e)
  }

  @Test func przebiegNagraniaIKontraktK0_29c() {
    let clock = TestClock(0)
    let s = VoiceRig(clock.now)
    #expect(s.handle(.start(start(), from: .module, info: usable())) == [.engine(.start(.dictation, .plPL, context: ["Raport"])), .log("voice.start engine=dictation")])
    #expect(s.phase.take?.view == .module)
    clock.t = 80
    #expect(s.handle(.engineStarted) == [.send(.module, ev(.recording(level: nil, elapsedMs: 80)))])
    clock.t = 150
    #expect(s.handle(.audio(peakDb: -20, level: 0.5)) == [])                            // < 150 ms od ostatniej aktualizacji
    clock.t = 230
    #expect(s.handle(.audio(peakDb: -30, level: 0.4)) == [.send(.module, ev(.recording(level: 0.4, elapsedMs: 230)))])
    #expect(s.phase.take?.peakDb == -20)
    clock.t = 300
    #expect(s.handle(.partial("Zrób")) == [.send(.module, ev(.partial("Zrób")))])
    clock.t = 400
    #expect(s.handle(.partial("Zrób rap")) == [])
    clock.t = 1_500
    // „stop” → aplikacja kończy i rozpoznaje: state "busy" (K0-29c), nie error.
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .module)) == [.engine(.finish), .send(.module, ev(.finishing))])
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .module)) == [])              // już kończy
    #expect(s.handle(.result("  Zrób raport \n")) == [.send(.module, ev(.text("Zrób raport", cutAtLimit: false))), .log("voice.text")])
    #expect(s.phase == .idle)
  }

  @Test func drugiStartWTrakcieToBusy() {
    let clock = TestClock(0)
    let s = VoiceRig(clock.now)
    _ = s.handle(.start(start(), from: .module, info: usable()))
    let before = s.phase
    // Mikrofon zajęty w drugim widoku → error "busy" do pytającego (K0-29c), nagranie modułu trwa.
    #expect(s.handle(.start(start("zzzzzzzz", .chat), from: .window, info: usable())) == [.send(.window, ev(.error(.busy), rid: "zzzzzzzz", .chat)), .log("voice.error busy")])
    #expect(s.handle(.start(start("yyyyyyyy"), from: .module, info: usable())) == [.send(.module, ev(.error(.busy), rid: "yyyyyyyy")), .log("voice.error busy")])
    // Ten sam rid z tego samego widoku nie kończy własnego nagrania; ten sam rid z innego widoku to cudze nagranie.
    #expect(s.handle(.start(start(), from: .module, info: usable())) == [.log("voice.ignore start")])
    #expect(s.handle(.start(start(), from: .window, info: usable())) == [.send(.window, ev(.error(.busy))), .log("voice.error busy")])
    #expect(s.phase == before)
  }

  @Test func startBezSilnikaToPowod() {
    let s = VoiceRig({ 0 })
    for (info, code) in [(VoiceInfo(backend: .auto, engine: .dictation, reason: .micDenied), VoiceErrorCode.micDenied),
                         (VoiceInfo(backend: .auto, engine: nil, reason: .modelMissing), .modelMissing),
                         (VoiceInfo(backend: .off, engine: nil, reason: .off), .off),
                         (VoiceInfo(backend: .auto, engine: nil, reason: nil), .noEngine)] {
      #expect(s.handle(.start(start(), from: .window, info: info)) == [.send(.window, ev(.error(code))), .log("voice.error \(code.rawValue)")])
      #expect(s.phase == .idle)
    }
  }

  @Test func stopBezMowyToNothingHeard() {
    let clock = TestClock(0)
    // Cisza (szczyt < −45 dBFS).
    let s = VoiceRig(clock.now)
    _ = s.handle(.start(start(), from: .window, info: usable()))
    _ = s.handle(.engineStarted)
    clock.t = 2_000
    _ = s.handle(.audio(peakDb: -60, level: 0.05))
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .window)) == [.engine(.cancel), .send(.window, ev(.error(.nothingHeard))), .log("voice.error nothing-heard")])
    #expect(s.phase == .idle)
    // Za krótko (< 0,3 s), choć głośno.
    clock.t = 10_000
    _ = s.handle(.start(start(), from: .window, info: usable()))
    _ = s.handle(.engineStarted)
    clock.t = 10_200
    _ = s.handle(.audio(peakDb: -10, level: 0.9))
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .window)).contains(.send(.window, ev(.error(.nothingHeard)))))
    // Stop, zanim silnik ruszył.
    _ = s.handle(.start(start(), from: .window, info: usable()))
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .window)).contains(.send(.window, ev(.error(.nothingHeard)))))
    #expect(s.phase == .idle)
    // Pusty tekst silnika → nothing-heard.
    _ = s.handle(.start(start(), from: .window, info: usable()))
    _ = s.handle(.engineStarted)
    _ = s.handle(.audio(peakDb: -10, level: 0.9))
    clock.t = 12_000
    _ = s.handle(.stop(rid: "abcdefgh12345678", from: .window))
    #expect(s.handle(.result("   ")) == [.send(.window, ev(.error(.nothingHeard))), .log("voice.error nothing-heard")])
    // Silnik oddał tekst sam, w trakcie nagrania (koniec wypowiedzi) — ta sama bramka ciszy: tekst z ciszy (halucynacja
    // w rodzaju „Dziękuję.”) nie trafia do strony; z mowy — trafia.
    clock.t = 20_000
    _ = s.handle(.start(start(), from: .window, info: usable()))
    _ = s.handle(.engineStarted)
    clock.t = 22_000
    _ = s.handle(.audio(peakDb: -70, level: 0.01))
    #expect(s.handle(.result("Dziękuję.")) == [.engine(.cancel), .send(.window, ev(.error(.nothingHeard))), .log("voice.error nothing-heard")])
    clock.t = 30_000
    _ = s.handle(.start(start(), from: .window, info: usable()))
    _ = s.handle(.engineStarted)
    clock.t = 32_000
    _ = s.handle(.audio(peakDb: -12, level: 0.8))
    #expect(s.handle(.result("Zrób raport")) == [.send(.window, ev(.text("Zrób raport", cutAtLimit: false))), .log("voice.text")])
    #expect(s.phase == .idle)
  }

  @Test func limit60sZatrzymujeZWynikiem() {
    for (engine, limit) in [(VoiceEngineKind.dictation, 60_000.0), (.sfServer, 60_000), (.whisper, 29_000)] {
      let clock = TestClock(0)
      let s = VoiceRig(clock.now)
      _ = s.handle(.start(start(), from: .module, info: usable(engine)))
      _ = s.handle(.engineStarted)
      clock.t = 1_000
      _ = s.handle(.audio(peakDb: -20, level: 0.5))
      clock.t = limit - 1
      #expect(s.handle(.tick) == [])
      clock.t = limit
      #expect(s.handle(.tick) == [.log("voice.limit"), .engine(.finish), .send(.module, ev(.finishing))])
      let out = s.handle(.result("Długi tekst"))
      #expect(out.first == .send(.module, ev(.text("Długi tekst", cutAtLimit: true))))
      #expect(ev(.text("Długi tekst", cutAtLimit: true)).payload["error"] as? String == "too-long")
      #expect(s.phase == .idle)
    }
    // Limit sprawdzany także przy buforze dźwięku (bez taktu).
    let clock = TestClock(0)
    let s = VoiceRig(clock.now)
    _ = s.handle(.start(start(), from: .module, info: usable()))
    _ = s.handle(.engineStarted)
    clock.t = 60_000
    #expect(s.handle(.audio(peakDb: -15, level: 0.6)).contains(.engine(.finish)))
  }

  @Test func cancelIZnikniecieWidokuBezWyniku() {
    let clock = TestClock(0)
    let s = VoiceRig(clock.now)
    _ = s.handle(.start(start(), from: .window, info: usable()))
    _ = s.handle(.engineStarted)
    #expect(s.handle(.cancel(rid: "abcdefgh12345678", from: .window)) == [.engine(.cancel), .log("voice.cancel")])
    #expect(s.handle(.result("spóźniony")) == [])                                       // bez wyniku
    #expect(s.handle(.partial("spóźniony")) == [] && s.handle(.failed(.engineFailed)) == [])
    // Zamknięcie okna-właściciela → anulowanie bez wyniku i bez komunikatu.
    _ = s.handle(.start(start(), from: .window, info: usable()))
    #expect(s.handle(.viewGone(.module, disconnected: true)) == [])                    // nie właściciel
    #expect(s.handle(.viewGone(.window, disconnected: false)) == [.engine(.cancel), .log("voice.cancel view-gone")])
    #expect(s.phase == .idle)
    // Przeładowanie strony modułu — anulowanie, ale bez „Moduł odłączony”.
    _ = s.handle(.start(start(), from: .module, info: usable()))
    #expect(s.handle(.viewGone(.module, disconnected: false)) == [.engine(.cancel), .log("voice.cancel view-gone")])
  }

  /// K0-29c: moduł odłączony podczas nagrania → `{state:"error", error:"disconnected"}` do okna Maca (D1 §11).
  @Test func odlaczenieModuluToDisconnectedDoOkna() {
    for phaseSetup in 0..<3 {
      let clock = TestClock(0)
      let s = VoiceRig(clock.now)
      _ = s.handle(.start(start(), from: .module, info: usable()))
      if phaseSetup >= 1 { _ = s.handle(.engineStarted); clock.t = 1_000; _ = s.handle(.audio(peakDb: -20, level: 0.5)) }
      if phaseSetup >= 2 { _ = s.handle(.stop(rid: "abcdefgh12345678", from: .module)) }
      #expect(s.handle(.viewGone(.module, disconnected: true))
        == [.engine(.cancel), .log("voice.cancel view-gone"), .send(.window, ev(.error(.disconnected)))], "faza \(phaseSetup)")
      #expect(s.phase == .idle)
      #expect(s.handle(.result("tekst")) == [])
    }
  }

  @Test func obcyStopICancelPomijane() {
    let s = VoiceRig({ 0 })
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .window)) == [])               // nic nie trwa
    _ = s.handle(.start(start(), from: .module, info: usable()))
    let before = s.phase
    #expect(s.handle(.stop(rid: "abcdefgh12345678", from: .window)) == [.log("voice.ignore stop")])
    #expect(s.handle(.cancel(rid: "zzzzzzzz", from: .module)) == [.log("voice.ignore cancel")])
    #expect(s.phase == before)
  }

  @Test func limityCzasuSilnika() {
    // Silnik, który nie ruszył w 5 s.
    let clock = TestClock(0)
    let s = VoiceRig(clock.now)
    _ = s.handle(.start(start(), from: .window, info: usable()))
    clock.t = 4_999
    #expect(s.handle(.tick) == [])
    clock.t = 5_000
    #expect(s.handle(.tick) == [.engine(.cancel), .send(.window, ev(.error(.engineFailed))), .log("voice.error engine-failed arm")])
    // Serwer Apple: 20 s na tekst po „stop”; pozostałe 2 min.
    for (engine, limit) in [(VoiceEngineKind.sfServer, 20_000.0), (.dictation, 120_000), (.whisper, 120_000)] {
      clock.t = 0
      let x = VoiceRig(clock.now)
      _ = x.handle(.start(start(), from: .module, info: usable(engine)))
      _ = x.handle(.engineStarted)
      clock.t = 1_000
      _ = x.handle(.audio(peakDb: -20, level: 0.5))
      _ = x.handle(.stop(rid: "abcdefgh12345678", from: .module))
      clock.t = 1_000 + limit - 1
      #expect(x.handle(.tick) == [], "\(engine)")
      clock.t = 1_000 + limit
      #expect(x.handle(.tick).contains(.send(.module, ev(.error(.engineFailed)))), "\(engine)")
      #expect(x.phase == .idle)
    }
    // Błąd silnika w trakcie → do właściciela.
    clock.t = 0
    let y = VoiceRig(clock.now)
    _ = y.handle(.start(start(), from: .module, info: usable(.whisper)))
    _ = y.handle(.engineStarted)
    #expect(y.handle(.failed(.whisperUnavailable)) == [.send(.module, ev(.error(.whisperUnavailable))), .log("voice.error whisper-unavailable")])
    // Whisper nie daje wyników częściowych — `partial` pominięte.
    _ = y.handle(.start(start(), from: .module, info: usable(.whisper)))
    _ = y.handle(.engineStarted)
    clock.t = 1_000
    #expect(y.handle(.partial("x")) == [])
  }

  @Test func logBezTresciNagrania() {
    let clock = TestClock(0)
    let s = VoiceRig(clock.now)
    var logs: [String] = []
    func run(_ i: VoiceInput) { for e in s.handle(i) { if case let .log(l) = e { logs.append(l) } } }
    run(.start(VoiceStart(rid: "abcdefgh", which: .task, lang: .plPL, context: ["TAJNE hasło"]), from: .module, info: usable()))
    run(.engineStarted)
    clock.t = 1_000
    run(.audio(peakDb: -20, level: 0.5))
    run(.partial("TAJNE słowa"))
    run(.stop(rid: "abcdefgh", from: .module))
    run(.result("TAJNE słowa końcowe"))
    #expect(!logs.isEmpty)
    for l in logs { #expect(!l.contains("TAJNE") && l.hasPrefix("voice."), "\(l)") }
  }
}
