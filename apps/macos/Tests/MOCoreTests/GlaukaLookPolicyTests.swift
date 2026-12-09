// Autopilot Glauki, etap 1, pakiet F3-APP (projekt §2 stan 1b, §10): sekrety w tekście zrzutu, lista programów,
// tryb bez obrazu, pętla „patrzy i słucha” (3 s ciszy = sam zrzut, ⌥V/Enter wysyła wcześniej, × wyrzuca, Esc kasuje).
// Klucze w testach są zmyślone i niedziałające (wzorce, nie sekrety).
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaLookPolicyTests {
  @Test func secretsFound() {
    let fakeAws = "AKIA" + String(repeating: "Z", count: 16)
    let fakeGh = "ghp_" + String(repeating: "a1", count: 18)
    let fakeSk = "sk-ant-" + String(repeating: "x", count: 24)
    #expect(GlaukaLookPolicy.secrets(in: "export AWS=\(fakeAws)") == ["aws"])
    #expect(GlaukaLookPolicy.secrets(in: "token \(fakeGh) and \(fakeSk)") == ["api-key", "github"])
    #expect(GlaukaLookPolicy.secrets(in: "-----BEGIN OPENSSH PRIVATE" + " KEY-----") == ["private-key"])
    #expect(GlaukaLookPolicy.secrets(in: "password = hunter2hunter2") == ["assignment", "phrase"])
    #expect(GlaukaLookPolicy.secrets(in: "× totals.test.ts expected 42 received 41").isEmpty)
    #expect(GlaukaLookPolicy.secrets(in: "send the token to Docs").isEmpty)
    let masked = GlaukaLookPolicy.mask("key \(fakeAws) end")
    #expect(masked == "key [hidden] end")
  }

  /// Odbiór 2 (17.11) #1, #2, #7: decyzja przed wysyłką = pytanie, tekst po maskowaniu bez wartości.
  @Test func secretsAcceptance2() {
    let pw = "Zq9x" + "TT77aa"
    #expect(GlaukaLookDecision.decide(frontBundle: "com.apple.Terminal", text: "mysql -uroot -p\(pw) prod", serviceLook: "image")
      == .ask(kinds: ["db-password"]))
    #expect(GlaukaLookPolicy.mask("mysql -uroot -p\(pw) prod") == "mysql -uroot -p[hidden] prod")
    #expect(GlaukaLookPolicy.mask("REDIS_URL=redis://:\(pw)@cache:6379/0") == "REDIS_URL=redis://[hidden]@cache:6379/0")
    #expect(GlaukaLookPolicy.mask("DATABASE_PASSWORD=\\\n  \(pw)") == "DATABASE_PASSWORD=[hidden]")
    #expect(GlaukaLookPolicy.mask("echo a \\\n  && ls") == "echo a \\\n  && ls")
    #expect(GlaukaLookPolicy.secrets(in: "author: Jan Kowalski").isEmpty)
  }

  /// Przegląd po szlifie (17.11), bloker 1: te postaci dawały pustą listę, czyli obraz bez pytania. Ten sam zestaw
  /// sprawdza `glauka-look.test.ts` w usłudze (port 1:1).
  @Test func secretsReviewForms() {
    let cases = [
      "Authorization: Basic dXNlcjpwYXNzd29yZDEy", "PASS=Zq9xTT77aa", "DB_PWD=Zq9xTT77aa", "Cookie: session=Zq9xTT77aaZq9x",
      "credentials: Zq9xTT77aa", "auth: Zq9xTT77aa", "glpat-" + String(repeating: "Z", count: 20),
      "hf_" + String(repeating: "Z", count: 32), "npm_" + String(repeating: "Z", count: 36),
      "-----BEGIN RSA PRIVATE" + " KEY-----",
    ]
    for t in cases { #expect(!GlaukaLookPolicy.secrets(in: t).isEmpty, "\(t)") }
    #expect(GlaukaLookDecision.decide(frontBundle: "com.apple.Terminal", text: "auth: Zq9xTT77aa", serviceLook: "image")
      == .ask(kinds: ["assignment"]))
  }

  @Test func passwordManagers() {
    #expect(GlaukaLookPolicy.isPasswordManager("com.1password.1password"))
    #expect(GlaukaLookPolicy.isPasswordManager("com.bitwarden.desktop"))
    #expect(GlaukaLookPolicy.isPasswordManager("com.apple.Passwords"))
    #expect(!GlaukaLookPolicy.isPasswordManager("md.obsidian"))
    #expect(!GlaukaLookPolicy.isPasswordManager(nil))
    #expect(GlaukaLookDecision.decide(frontBundle: "com.agilebits.onepassword7", text: "", serviceLook: "image")
      == .refuse("I don't look at password managers."))
  }

  @Test func noImageMode() {
    #expect(GlaukaLookDecision.decide(frontBundle: "md.obsidian", text: "FAIL", serviceLook: "text") == .send(noImage: true))
    #expect(GlaukaLookDecision.decide(frontBundle: "md.obsidian", text: "FAIL", serviceLook: "image") == .send(noImage: false))
    let p = GlaukaLookPayload.make(shot: "s1", text: "FAIL", frontApp: nil, noImage: true)
    #expect(p?.shot == nil && p?.noImage == true)
    let long = GlaukaLookPayload.make(shot: "s1", text: String(repeating: "x", count: 7000), frontApp: nil, noImage: false)
    #expect(long?.text.count == 6000 && long?.shot == "s1")
  }

  @Test func silenceSendsShotOnly() {
    var s = GlaukaLookSession()
    #expect(s.trigger(now: 0, serviceLook: "image") == [.startListening])
    #expect(s.shotReady(name: "n1", text: "FAIL src/a.test.ts", frontApp: "md.obsidian", now: 100).isEmpty)
    #expect(s.tick(now: 3_099).isEmpty)
    let fx = s.tick(now: 3_100)
    #expect(fx == [.stopListening, .submit(message: "", look: GlaukaLookPayload(shot: "n1", text: "FAIL src/a.test.ts",
                                                                                 frontApp: "md.obsidian", noImage: false))])
    #expect(s.phase == .sent)
  }

  @Test func wordsThenSecondShortcut() {
    var s = GlaukaLookSession()
    _ = s.trigger(now: 0, serviceLook: "image")
    _ = s.shotReady(name: "n1", text: "ok", frontApp: nil, now: 0)
    s.heard("fix this", now: 1_000)
    #expect(s.tick(now: 9_000).isEmpty)                    // były słowa: cisza nie wysyła
    let fx = s.trigger(now: 9_100, serviceLook: "image")   // drugie ⌥V = wyślij
    #expect(fx.last == .submit(message: "fix this", look: GlaukaLookPayload(shot: "n1", text: "ok", frontApp: nil, noImage: false)))
    // ⌥V w trakcie zrzutu = nic.
    var t = GlaukaLookSession()
    _ = t.trigger(now: 0, serviceLook: nil)
    #expect(t.trigger(now: 10, serviceLook: nil).isEmpty)
  }

  @Test func secretAsks() {
    var s = GlaukaLookSession()
    _ = s.trigger(now: 0, serviceLook: "image")
    let fake = "AKIA" + String(repeating: "Q", count: 16)
    _ = s.shotReady(name: "n1", text: "env \(fake)", frontApp: "com.googlecode.iterm2", now: 0)
    #expect(s.submit(now: 10) == [.stopListening] && s.phase == .askingSecret(kinds: ["aws"]))
    let fx = s.answerSecret(.textOnly)
    #expect(fx == [.deleteShot, .submit(message: "", look: GlaukaLookPayload(shot: nil, text: "env [hidden]",
                                                                             frontApp: "com.googlecode.iterm2", noImage: true))])
    var a = GlaukaLookSession()
    _ = a.trigger(now: 0, serviceLook: "image")
    _ = a.shotReady(name: "n2", text: fake, frontApp: nil, now: 0)
    _ = a.submit(now: 1)
    #expect(a.answerSecret(.anyway).last == .submit(message: "", look: GlaukaLookPayload(shot: "n2", text: fake, frontApp: nil, noImage: false, secretOk: true)))
    var c = GlaukaLookSession()
    _ = c.trigger(now: 0, serviceLook: "image")
    _ = c.shotReady(name: "n3", text: fake, frontApp: nil, now: 0)
    _ = c.submit(now: 1)
    #expect(c.answerSecret(.cancel) == [.deleteShot] && c.phase == .idle)
  }

  @Test func dropEscAndPasswordManager() {
    var s = GlaukaLookSession()
    _ = s.trigger(now: 0, serviceLook: "image")
    _ = s.shotReady(name: "n1", text: "x", frontApp: nil, now: 0)
    #expect(s.dropShot() == [.deleteShot])
    #expect(s.tick(now: 5_000).isEmpty)                    // po × cisza nie wysyła pustego
    s.heard("what is new", now: 5_100)
    #expect(s.submit(now: 5_200).last == .submit(message: "what is new", look: GlaukaLookPayload(shot: nil, text: "", frontApp: nil, noImage: true)))
    var e = GlaukaLookSession()
    _ = e.trigger(now: 0, serviceLook: "image")
    _ = e.shotReady(name: "n1", text: "x", frontApp: nil, now: 0)
    #expect(e.cancel() == [.stopListening, .deleteShot] && e.phase == .idle)
    var p = GlaukaLookSession()
    _ = p.trigger(now: 0, serviceLook: "image")
    #expect(p.shotReady(name: "n1", text: "", frontApp: "com.bitwarden.desktop", now: 0)
      == [.deleteShot, .stopListening, .say("I don't look at password managers.")])
    var f = GlaukaLookSession()
    _ = f.trigger(now: 0, serviceLook: "image")
    #expect(f.shotFailed("Glauka needs Screen Recording.") == [.stopListening, .say("Glauka needs Screen Recording.")])
  }

  // Z1 (17.11): wspólny plik przypadków z usługą (`core/packages/daemon/src/core/fixtures/glauka-secrets.json`).
  private static func sharedRows() throws -> [(text: String, secret: Bool)] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let f = root.appendingPathComponent("core/packages/daemon/src/core/fixtures/glauka-secrets.json")
    // Znacznik „⟪⟫” rozcina atrapy sekretów (skan H3 eksportu publicznego); usuwany przed parsowaniem.
    let raw = try String(contentsOf: f, encoding: .utf8).replacingOccurrences(of: "⟪⟫", with: "")
    let o = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
    let rows = (o?["rows"] as? [[String: Any]]) ?? []
    return rows.compactMap { r in
      guard let t = r["text"] as? String, let s = r["secret"] as? Bool else { return nil }
      return (t, s)
    }
  }

  @Test func sharedSecretRows() throws {
    let rows = try Self.sharedRows()
    #expect(rows.count >= 20)
    for r in rows {
      let d = GlaukaLookDecision.decide(frontBundle: "md.obsidian", text: r.text, serviceLook: "image")
      if r.secret {
        guard case .ask = d else { Issue.record("brak pytania: \(r.text.prefix(20))"); continue }
        #expect(GlaukaLookPolicy.mask(r.text) != r.text)
      } else {
        #expect(d == .send(noImage: false), "fałszywe pytanie: \(r.text.prefix(20))")
      }
    }
  }

  @Test func fullCommitHashMaskedButNotAsked() {
    let hash = "3f9a2c1b7d4e5f60718293a4b5c6d7e8f9012345"
    #expect(GlaukaLookPolicy.secrets(in: "commit \(hash)").isEmpty)
    #expect(GlaukaLookPolicy.mask("commit \(hash)") == "commit [hidden]")
    #expect(GlaukaLookPolicy.mask("DB_PASSWORD=Fake-pass-2030") == "DB_PASSWORD=[hidden]")
  }

  @Test func secretOkOnlyForSendAnyway() {
    let any = GlaukaLookPayload.make(shot: "s1", text: "DB_PASSWORD=x123", frontApp: nil, noImage: false, choice: .anyway)
    #expect(any?.secretOk == true && any?.json["secretOk"] as? Bool == true)
    let plain = GlaukaLookPayload.make(shot: "s1", text: "FAIL", frontApp: nil, noImage: false)
    #expect(plain?.secretOk == false && plain?.json["secretOk"] == nil)
    let only = GlaukaLookPayload.make(shot: "s1", text: "DB_PASSWORD=x123", frontApp: nil, noImage: false, choice: .textOnly)
    #expect(only?.secretOk == false && only?.shot == nil)
  }

}
