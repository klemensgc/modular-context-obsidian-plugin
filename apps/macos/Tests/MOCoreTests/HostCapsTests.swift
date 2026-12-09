// Pola D1 w `window.__mo` i `window.__moCaps(e)` (D1 v2 §7.7, D3 v2 §3.5, K0-29; WP2-24): host składa je z `VoiceInfo`
// (`voice`, `voiceInfo`), `ShotInfo` (`shot`, `shotInfo`) i `pick` (`moduleONE/Board/BoardWebConfig.swift` → `BoardCaps`)
// i wstrzykuje przez `MoHostInfo.script(extra:)` — tu ten sam skład wykonany w JavaScriptCore: dokładne klucze i typy,
// `null` dla braku silnika/powodu, pola K0-29 nie do nadpisania; bez mostu głosu (przed WP2-25) `voice:false` z powodem
// `no-engine`; wywołania z menu paska stanu `__moOpenTask({voice})` i `__moCaps` jako poprawne literały JS.
import Foundation
import JavaScriptCore
import MOCore
import Testing

/// Skład `BoardCaps.fields` (moduleONE) na typach MOCore.
private func capsFields(voice: VoiceInfo, shot: ShotInfo, shotAvailable: Bool, pick: Bool = true) -> [String: Any] {
  var f = voice.fields
  for (k, v) in shot.fields(available: shotAvailable) { f[k] = v }
  f["pick"] = pick
  return f
}

/// `window.__mo` po wykonaniu skryptu hosta w czystym JavaScriptCore.
private func moObject(_ script: String) -> [String: Any]? {
  guard let c = JSContext() else { return nil }
  c.evaluateScript("var window = {};")
  c.evaluateScript(script)
  guard c.exception == nil, let s = c.evaluateScript("JSON.stringify(window.__mo)")?.toString() else { return nil }
  return try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]
}

private let env26 = VoiceEnv(osMajor: 26, dictationAsset: .installed, sfOnDevice: false, sfAvailable: true,
                             whisperOnDaemon: false, serverConsent: false, backend: .auto)

@Suite struct HostCapsTests {
  @Test func moZPolamiD1JakD1_7_7() throws {
    let voice = VoiceInfo.make(env26, mic: .undetermined, speech: .undetermined)
    let shot = ShotInfo(permission: .unknown, mainIsModule: true, relaunchNeeded: false)
    let f = capsFields(voice: voice, shot: shot, shotAvailable: true)
    let mo = try #require(moObject(MoHostInfo(surface: .module, lang: "pl", build: "1.0.0.42").script(extra: f)))
    #expect(Set(mo.keys) == ["surface", "lang", "build", "voice", "voiceInfo", "shot", "shotInfo", "pick"])
    #expect(mo["surface"] as? String == "module" && mo["lang"] as? String == "pl" && mo["build"] as? String == "1.0.0.42")
    #expect(mo["voice"] as? Bool == true && mo["shot"] as? Bool == true && mo["pick"] as? Bool == true)
    let vi = try #require(mo["voiceInfo"] as? [String: Any])
    #expect(Set(vi.keys) == ["backend", "engine", "reason", "maxMs", "partial"])
    #expect(vi["backend"] as? String == "auto" && vi["engine"] as? String == "dictation" && vi["reason"] is NSNull)
    #expect(vi["maxMs"] as? Int == 60_000 && vi["partial"] as? Bool == true)
    let si = try #require(mo["shotInfo"] as? [String: Any])
    #expect(Set(si.keys) == ["permission", "mainIsModule", "relaunchNeeded"])
    #expect(si["permission"] as? String == "unknown" && si["mainIsModule"] as? Bool == true && si["relaunchNeeded"] as? Bool == false)
  }

  /// Bez mostu głosu host nie umie nagrywać: `voice:false`, silnik `null`, powód `no-engine` — mikrofon wygaszony.
  @Test func bezMostuGlosuMikrofonWygaszony() throws {
    let full = VoiceInfo.make(env26, mic: .undetermined, speech: .undetermined)
    let none = VoiceInfo(backend: full.backend, engine: nil, reason: .noEngine)
    #expect(!none.usable && !none.partial && none.maxMs == 60_000)
    let mo = try #require(moObject(MoHostInfo(surface: .window, lang: "en", build: "0.0.0.0").script(
      extra: capsFields(voice: none, shot: ShotInfo(permission: .denied, mainIsModule: false, relaunchNeeded: true), shotAvailable: false))))
    #expect(mo["voice"] as? Bool == false && mo["shot"] as? Bool == false)
    let vi = try #require(mo["voiceInfo"] as? [String: Any])
    #expect(vi["engine"] is NSNull && vi["reason"] as? String == "no-engine" && vi["partial"] as? Bool == false)
    #expect((mo["shotInfo"] as? [String: Any])?["relaunchNeeded"] as? Bool == true)
    #expect(mo["surface"] as? String == "window" && mo["lang"] as? String == "en")
  }

  /// Pola D1 nie nadpisują K0-29, nawet gdyby zawierały te klucze.
  @Test func polaK0_29WygrywajaZPolamiD1() throws {
    var f = capsFields(voice: VoiceInfo.make(env26, mic: .denied, speech: .undetermined),
                       shot: ShotInfo(permission: .unknown, mainIsModule: false, relaunchNeeded: false), shotAvailable: true)
    f["surface"] = "window"
    f["build"] = "9.9.9.9"
    let mo = try #require(moObject(MoHostInfo(surface: .module, lang: "pl", build: "1.0.0.1").script(extra: f)))
    #expect(mo["surface"] as? String == "module" && mo["build"] as? String == "1.0.0.1")
    #expect(mo["voice"] as? Bool == false && (mo["voiceInfo"] as? [String: Any])?["reason"] as? String == "mic-denied")
  }

  @Test func wywolaniaMenuICaps() throws {
    for v in [false, true] {
      let o = try #require(pageArgument(HostScript.call(.moOpenTask, ["voice": v]), function: "__moOpenTask"))
      #expect(o.count == 1 && o["voice"] as? Bool == v)
    }
    let caps = capsFields(voice: VoiceInfo.make(env26, mic: .undetermined, speech: .undetermined),
                          shot: ShotInfo(permission: .unknown, mainIsModule: false, relaunchNeeded: false), shotAvailable: false)
    let e = try #require(pageArgument(HostScript.call(.moCaps, caps), function: "__moCaps"))
    #expect(Set(e.keys) == ["voice", "voiceInfo", "shot", "shotInfo", "pick"])
    // Strona bez funkcji (stara wersja) nie dostaje wyjątku.
    let c = try #require(JSContext())
    c.evaluateScript("var window = {};")
    // Skrypt związany przed wywołaniem: `#require` wprost w argumencie typu `String!` widzi `String??` i ostrzega,
    // że nigdy nie jest nil (K0-32c, WP2-21a).
    let script = try #require(HostScript.call(.moCaps, caps))
    c.evaluateScript(script)
    #expect(c.exception == nil)
  }
}
