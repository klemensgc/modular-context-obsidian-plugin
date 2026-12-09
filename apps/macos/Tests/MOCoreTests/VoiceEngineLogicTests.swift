// Głos — logika silników mostu w aplikacji (D1 v2 §3.2–3.5, §11; K0-13, K0-14, K0-22; WP2-25): ustawienia z demona
// (`/api/config` + `/api/capabilities`, zapasy i wartość poprzednia), druga bramka K0-22 w chwili startu (`sf-server`
// tylko za zgodą — dla każdej kombinacji; `sf-device` nigdy na serwer; whisper tylko lokalnie; `dictation` tylko z silnikiem),
// odpowiedź `POST /api/commander/transcribe` → wejście automatu, limit próbek nagrywarki (whisper ≤ 30 s demona),
// klasy błędów `SFSpeechRecognizer` i log bez opisu błędu. WP2-26: tekst nagrania `DictationTranscriber`
// (`DictationTranscript`), procent pobierania modelu, łańcuch `auto` na macOS 26 przed i po pobraniu modelu (przykład:
// whisper → dictation), H-D1-15 i wpięcie `DictationEngine` / „Pobierz model mowy” w kodzie aplikacji.
import Foundation
import MOCore
import Testing

private func config(_ json: String) throws -> DaemonConfigView { try DaemonConfigView.decode(Data(json.utf8)) }
private func caps(_ json: String) throws -> APICapabilities { try APICapabilities.decode(Data(json.utf8)) }

private let capsWav = #"{"ok":true,"commander":{"transcriptionWav":true,"voice":{"backend":"whisper","language":"pl"}}}"#
private let capsNoWav = #"{"ok":true,"commander":{"transcriptionWav":false,"voice":{"backend":"speech-server"}}}"#

@Suite struct VoiceEngineLogicTests {
  // MARK: ustawienia

  @Test func ustawieniaZConfigICapabilities() throws {
    let c = try config(#"{"language":"pl","voice":{"backend":"speech-server","appleServerConsent":true}}"#)
    let s = VoiceDaemonSettings.from(config: c, capabilities: try caps(capsWav))
    #expect(s == VoiceDaemonSettings(backend: .speechServer, serverConsent: true, whisperOnDaemon: true))
  }

  @Test func zgodaTylkoJakoJsonTrue() throws {
    // Brak pola i `false` → brak zgody; liczba albo napis to błąd odczytu ciała (cały `/api/config` nieczytelny).
    let none = try config(#"{"voice":{"backend":"auto"}}"#)
    #expect(VoiceDaemonSettings.from(config: none, capabilities: nil).serverConsent == false)
    let no = try config(#"{"voice":{"appleServerConsent":false}}"#)
    #expect(VoiceDaemonSettings.from(config: no, capabilities: nil,
                                     previous: .init(backend: .auto, serverConsent: true, whisperOnDaemon: false)).serverConsent == false)
    #expect(throws: (any Error).self) { try config(#"{"voice":{"appleServerConsent":1}}"#) }
    #expect(throws: (any Error).self) { try config(#"{"voice":{"appleServerConsent":"true"}}"#) }
  }

  @Test func bezConfigBackendZCapabilitiesZgodaFailClosed() throws {
    let prev = VoiceDaemonSettings(backend: .off, serverConsent: true, whisperOnDaemon: true)
    let s = VoiceDaemonSettings.from(config: nil, capabilities: try caps(capsNoWav), previous: prev)
    #expect(s.backend == .speechServer)          // `commander.voice.backend` — to samo ustawienie, trasa bez peer guard
    #expect(s.serverConsent == false)            // nieudany odczyt `/api/config` = brak zgody (K0-14), nie zgoda poprzednia
    #expect(s.whisperOnDaemon == false)
    // Na starcie (domyślne) bez `/api/config` zgody nie ma.
    #expect(VoiceDaemonSettings.from(config: nil, capabilities: try caps(capsWav)).serverConsent == false)
  }

  @Test func zgodaCofnietaPrzyOdmowiePeerGuardNieWysylaDoApple() throws {
    // Przegląd WP2-25: zgoda była, `/api/config` odpowiada 403 (peer guard), `/api/capabilities` 200 — druga bramka
    // K0-22 nie dostaje starej zgody, `sf-server` nie rusza, `auto` przechodzi do whispera.
    let prev = VoiceDaemonSettings(backend: .auto, serverConsent: true, whisperOnDaemon: true)
    let s = VoiceDaemonSettings.from(config: nil, capabilities: try caps(capsWav), previous: prev)
    #expect(s.serverConsent == false)
    #expect(VoiceEnginePlan.make(.sfServer, serverConsent: s.serverConsent, dictationReady: true, localDaemon: true)
              == .refused(.serverConsentMissing))
    let env = VoiceEnv(osMajor: 26, dictationAsset: .supported, sfOnDevice: false, sfAvailable: true,
                       whisperOnDaemon: s.whisperOnDaemon, serverConsent: s.serverConsent, backend: .auto)
    #expect(VoiceLogic.chooseEngine(env).engine == .whisper)
    // Brak demona też gasi zgodę.
    #expect(VoiceDaemonSettings.from(config: nil, capabilities: nil, previous: prev).serverConsent == false)
  }

  @Test func przedPierwszymOdczytemBezPowoduZWartosciDomyslnych() {
    // Start aplikacji, demon jeszcze nie odpowiada: domyślne K0-13 dałyby `server-consent-missing` (pl-PL bez SF na
    // urządzeniu) — do pierwszego odczytu `no-engine`, nie odesłanie do ustawienia zgody.
    let env = VoiceEnv(osMajor: 26, dictationAsset: .unknown, sfOnDevice: false, sfAvailable: true,
                       whisperOnDaemon: false, serverConsent: false, backend: .auto)
    let info = VoiceInfo.make(env, mic: .granted, speech: .granted)
    #expect(info.reason == .serverConsentMissing)
    #expect(info.settingsUnread() == VoiceInfo(backend: .auto, engine: nil, reason: .noEngine))
    #expect(VoiceInfo(backend: .whisper, engine: nil, reason: .whisperUnavailable).settingsUnread().reason == .noEngine)
    // Silnik bez demona i powody z tego Maca zostają.
    let dict = VoiceInfo(backend: .auto, engine: .dictation, reason: nil)
    #expect(dict.settingsUnread() == dict)
    for r in [VoiceReason.micDenied, .noMic, .speechDenied, .modelMissing, .off, .noEngine] {
      let i = VoiceInfo(backend: .auto, engine: nil, reason: r)
      #expect(i.settingsUnread() == i)
    }
  }

  @Test func demonNieosiagalnyToBezWhispera() throws {
    let prev = VoiceDaemonSettings(backend: .whisper, serverConsent: false, whisperOnDaemon: true)
    let s = VoiceDaemonSettings.from(config: nil, capabilities: nil, previous: prev)
    #expect(s == VoiceDaemonSettings(backend: .whisper, serverConsent: false, whisperOnDaemon: false))
    #expect(VoiceDaemonSettings.from(config: nil, capabilities: nil) == .defaults)
  }

  @Test func nieznanyBackendToAuto() throws {
    let c = try config(#"{"voice":{"backend":"chmura"}}"#)
    #expect(VoiceDaemonSettings.from(config: c, capabilities: nil).backend == .auto)
    let k = try caps(#"{"ok":true,"commander":{"voice":{"backend":"chmura"}}}"#)
    #expect(VoiceDaemonSettings.from(config: nil, capabilities: k,
                                     previous: .init(backend: .off, serverConsent: false, whisperOnDaemon: false)).backend == .auto)
    // Capabilities bez sekcji `commander` (starszy demon) — backend poprzedni, whisper niedostępny.
    let old = try caps(#"{"ok":true}"#)
    let s = VoiceDaemonSettings.from(config: nil, capabilities: old,
                                     previous: .init(backend: .speechDevice, serverConsent: false, whisperOnDaemon: true))
    #expect(s.backend == .speechDevice && s.whisperOnDaemon == false)
  }

  // MARK: druga bramka K0-22

  @Test func serwerAppleTylkoZaZgodaWKazdejKombinacji() {
    for kind in VoiceEngineKind.allCases {
      for consent in [false, true] {
        for dict in [false, true] {
          for local in [false, true] {
            let p = VoiceEnginePlan.make(kind, serverConsent: consent, dictationReady: dict, localDaemon: local)
            // Dźwięk wychodzi poza Maca wyłącznie przez `sf-server` i wyłącznie przy zgodzie.
            #expect(p.leavesMac == (kind == .sfServer && consent))
            if kind == .sfServer && !consent { #expect(p == .refused(.serverConsentMissing)) }
            // `sf-device` nigdy nie spada na serwer.
            if kind == .sfDevice { #expect(p == .speech(onDevice: true)) }
            if kind == .whisper { #expect(p == (local ? .whisperDaemon : .refused(.whisperUnavailable))) }
            if kind == .dictation { #expect(p == (dict ? .dictation : .refused(.noEngine))) }
          }
        }
      }
    }
    #expect(VoiceEnginePlan.make(.sfServer, serverConsent: true, dictationReady: false, localDaemon: false) == .speech(onDevice: false))
  }

  // MARK: whisper w demonie

  @Test func odpowiedzTranskrypcji() {
    let ok = Data(#"{"ok":true,"text":"  Dodaj test  "}"#.utf8)
    #expect(VoiceTranscription.input(status: 200, body: ok) == .result("Dodaj test"))
    #expect(VoiceTranscription.input(status: 200, body: Data(#"{"ok":true,"text":"   "}"#.utf8)) == .failed(.nothingHeard))
    #expect(VoiceTranscription.input(status: 200, body: Data("{}".utf8)) == .failed(.engineFailed))
    #expect(VoiceTranscription.input(status: 503, body: nil) == .failed(.whisperUnavailable))
    #expect(VoiceTranscription.input(status: 422, body: nil) == .failed(.nothingHeard))
    #expect(VoiceTranscription.input(status: 409, body: nil) == .failed(.engineFailed))
    #expect(VoiceTranscription.input(status: 400, body: nil) == .failed(.engineFailed))
    #expect(VoiceTranscription.input(status: 499, body: nil) == nil)
    #expect(VoiceTranscription.input(urlErrorCode: NSURLErrorCannotConnectToHost) == .failed(.whisperUnavailable))
    #expect(VoiceTranscription.input(urlErrorCode: NSURLErrorTimedOut) == .failed(.engineFailed))
    #expect(VoiceTranscription.input(urlErrorCode: NSURLErrorCancelled) == nil)
  }

  @Test func limitProbekNagrywarki() {
    // Whisper: 29 s + 0,5 s zapasu ≤ 30 s, czego wymaga demon (`commanderPcmToWav`); Apple: 60 s + 0,5 s.
    #expect(VoiceTranscription.maxSamples(.whisper) == 29_500 * 16)
    #expect(VoiceTranscription.maxSamples(.whisper) <= 30 * DYKT_HZ)
    #expect(VoiceTranscription.maxSamples(.whisper) > VoiceEngineKind.whisper.maxMs * DYKT_HZ / 1000)
    #expect(VoiceTranscription.maxSamples(.sfServer) == 60_500 * 16)
    #expect(VoiceTranscription.maxSamples(.whisper, hz: 8_000) == 29_500 * 8)
  }

  @Test func automatPrzyjmujeWynikWhisperaPoStop() {
    // Ścieżka WhisperDaemonEngine: start → pierwszy bufor → mowa → stop (busy + finish) → odpowiedź demona → tekst.
    let clock = TestClock(0)
    var s = VoiceSession(now: clock.now)
    let info = VoiceInfo(backend: .auto, engine: .whisper, reason: nil)
    let start = VoiceStart(rid: "abcdefgh12", which: .chat, lang: .plPL, context: [])
    #expect(s.handle(.start(start, from: .module, info: info)).contains(.engine(.start(.whisper, .plPL, context: []))))
    _ = s.handle(.engineStarted)
    clock.t = 800
    _ = s.handle(.audio(peakDb: -20, level: 0.6))
    clock.t = 1_500
    #expect(s.handle(.stop(rid: "abcdefgh12", from: .module)).contains(.engine(.finish)))
    let reply = VoiceTranscription.input(status: 200, body: Data(#"{"ok":true,"text":"cześć"}"#.utf8))!
    let out = s.handle(reply)
    #expect(out.contains(.send(.module, VoiceHostEvent(rid: "abcdefgh12", which: .chat, event: .text("cześć", cutAtLimit: false)))))
    #expect(s.phase == .idle)
  }

  // MARK: błędy SFSpeechRecognizer

  @Test func klasyBledowRozpoznawania() {
    #expect(SpeechErrorClass.input(domain: "kAFAssistantErrorDomain", code: 216, finishing: false, lastPartial: nil) == nil)
    #expect(SpeechErrorClass.input(domain: "kLSRErrorDomain", code: 301, finishing: true, lastPartial: "ala") == nil)
    #expect(SpeechErrorClass.input(domain: "kAFAssistantErrorDomain", code: 1110, finishing: false, lastPartial: nil) == .failed(.nothingHeard))
    #expect(SpeechErrorClass.input(domain: "kAFAssistantErrorDomain", code: 203, finishing: true, lastPartial: nil) == .failed(.nothingHeard))
    #expect(SpeechErrorClass.input(domain: "kAFAssistantErrorDomain", code: 1700, finishing: false, lastPartial: "ala") == .failed(.engineFailed))
    #expect(SpeechErrorClass.input(domain: NSURLErrorDomain, code: -1009, finishing: false, lastPartial: nil) == .failed(.engineFailed))
    // Po „stop” rozpoznane słowa są wynikiem, także przy błędzie ciszy na końcu; same białe znaki to nie słowa.
    #expect(SpeechErrorClass.input(domain: "kAFAssistantErrorDomain", code: 1110, finishing: true, lastPartial: "ala ma") == .result("ala ma"))
    #expect(SpeechErrorClass.input(domain: "kAFAssistantErrorDomain", code: 1110, finishing: true, lastPartial: "  ") == .failed(.nothingHeard))
  }

  @Test func klasaBleduDoLoguBezOpisu() {
    #expect(SpeechErrorClass.logClass(domain: "kAFAssistantErrorDomain", code: 1110) == "af#1110")
    #expect(SpeechErrorClass.logClass(domain: "kLSRErrorDomain", code: 301) == "lsr#301")
    #expect(SpeechErrorClass.logClass(domain: "Ala ma kota — treść", code: 7) == "inne#7")
  }

  // MARK: WP2-26 — `DictationTranscriber` i model mowy

  @Test func tekstDyktowaniaOstateczneDopisywaneZmiennyZastepowany() {
    var t = DictationTranscript()
    #expect(t.text == "")
    t.add("Ala", isFinal: false)
    t.add("Ala ma", isFinal: false)
    #expect(t.text == "Ala ma")
    t.add("Ala ma kota.", isFinal: true)
    #expect(t.text == "Ala ma kota." && t.volatile == "")
    t.add(" Kot", isFinal: false)
    #expect(t.text == "Ala ma kota. Kot")
    t.add(" Kot ma Alę.", isFinal: true)
    #expect(t.finalized == "Ala ma kota. Kot ma Alę." && t.text == t.finalized)
    // Ogon zmienny po „stop” (silnik nie zdążył ustalić) jest częścią wyniku.
    t.add(" I psa", isFinal: false)
    #expect(t.text == "Ala ma kota. Kot ma Alę. I psa")
  }

  @Test func procentPobieraniaModelu() {
    #expect(SpeechModelDownload.idle.percent == nil)
    #expect(SpeechModelDownload.failed.percent == nil)
    #expect(SpeechModelDownload.running(fraction: 0).percent == 0)
    #expect(SpeechModelDownload.running(fraction: 0.429).percent == 42)
    #expect(SpeechModelDownload.running(fraction: 0.999).percent == 99)
    #expect(SpeechModelDownload.running(fraction: 1).percent == 100)
    #expect(SpeechModelDownload.running(fraction: 1.7).percent == 100)
    #expect(SpeechModelDownload.running(fraction: -0.2).percent == 0)
    #expect(SpeechModelDownload.running(fraction: .nan).percent == 0)
  }

  /// Przykładowy Mac (macOS 26, język bez rozpoznawania na urządzeniu, demon z whisperem, bez zgody na serwery Apple): przed
  /// pobraniem modelu głos działa whisperem, a kreator poleca pobranie; po pobraniu — `dictation` na urządzeniu.
  /// Bez whispera przed pobraniem — `model-missing` (strona: „Pobierz model mowy (moduleONE → Stan)”).
  @Test func lancuchNaMacOS26PrzedIPoPobraniuModelu() {
    var e = VoiceEnv(osMajor: 26, dictationAsset: .supported, sfOnDevice: false, sfAvailable: true, whisperOnDaemon: true,
                     serverConsent: false, backend: .auto)
    var info = VoiceInfo.make(e, mic: .granted, speech: .undetermined)
    #expect(info.engine == .whisper && info.usable)
    #expect(VoiceCapability.describe(e).action == .download)
    e.whisperOnDaemon = false
    info = VoiceInfo.make(e, mic: .granted, speech: .undetermined)
    #expect(info.reason == .modelMissing && !info.usable)
    e.dictationAsset = .installed
    info = VoiceInfo.make(e, mic: .granted, speech: .undetermined)
    #expect(info.engine == .dictation && info.usable && info.partial && info.maxMs == 60_000)
    #expect(VoiceEnginePlan.make(.dictation, serverConsent: false, dictationReady: true, localDaemon: true) == .dictation)
    #expect(!VoiceEnginePlan.dictation.leavesMac)
    // `speech-device` jawnie: przed pobraniem `model-missing`, nigdy przeskok na whisper ani serwer.
    var d = e
    d.backend = .speechDevice
    d.dictationAsset = .supported
    d.whisperOnDaemon = true
    d.serverConsent = true
    #expect(VoiceLogic.chooseEngine(d) == VoiceChoice(engine: nil, reason: .modelMissing))
  }

  /// H-D1-15 (stała bez sondy zostaje `false`): odmowa Rozpoznawania mowy nie wyłącza `dictation`.
  @Test func odmowaRozpoznawaniaMowyNieWylaczaDyktowania() {
    #expect(VoiceLogic.dictationNeedsSpeechAccess == false)
    let e = VoiceEnv(osMajor: 26, dictationAsset: .installed, sfOnDevice: true, sfAvailable: true, whisperOnDaemon: false,
                     serverConsent: false, backend: .auto)
    let info = VoiceInfo.make(e, mic: .granted, speech: .denied)
    #expect(info.engine == .dictation && info.usable)
  }

  /// Wpięcie w aplikacji (cel wykonywalny poza testami — czytane z repo, jak `StatusWiringTests`).
  @Test func dictationEngineIPobranieModeluWpiete() throws {
    let bridge = try zrodlo("Sources/moduleONE/Voice/VoiceBridge.swift")
    #expect(bridge.contains("if #available(macOS 26, *) { return DictationEngine(sink: sink) }"))
    #expect(bridge.contains("static var dictationReady: Bool { VoiceAssets.supported }"))
    #expect(bridge.contains("(kind == .dictation && VoiceLogic.dictationNeedsSpeechAccess)"))
    let engine = try zrodlo("Sources/moduleONE/Voice/DictationEngine.swift")
    #expect(engine.contains("@available(macOS 26, *)\nfinal class DictationEngine: VoiceEngine"))
    #expect(engine.contains("VoiceAssets.transcriber(locale)"))
    #expect(!engine.contains("localizedDescription"))
    let assets = try zrodlo("Sources/moduleONE/Voice/VoiceAssets.swift")
    #expect(assets.contains("preset: .progressiveLongDictation"))
    #expect(assets.contains("AssetInventory.assetInstallationRequest(supporting: [module])"))
    #expect(!assets.contains("localizedDescription"))
    let perm = try zrodlo("Sources/moduleONE/Permissions/Permissions.swift")
    #expect(perm.contains("preset: .progressiveLongDictation"))         // ten sam zasób w odczycie stanu i w silniku
    // Przegląd WP2-26: język zarezerwowany przed analizatorem (zasób zainstalowany przez system nie wystarczy).
    #expect(assets.contains("try await AssetInventory.reserve(locale: l)"))
    #expect(perm.contains("if state == .installed, let why = await VoiceAssets.reserve(locale)"))
    #expect(engine.contains("state == .installed ? await VoiceAssets.reserve(locale) : nil"))
    #expect(engine.contains("if let refused {"))
    let stan = try zrodlo("Sources/moduleONE/Status/StatusModel.swift")
    #expect(stan.contains("case .downloadSpeechModel: VoiceAssets.shared.install(VoiceLocale(language: BoardWebConfig.language))"))
    #expect(stan.contains("StatusRules.speechModel(osMajor: os, asset: asset, download: download, modelMissing: missing)"))
  }
}

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/VoiceEngineLogicTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}
