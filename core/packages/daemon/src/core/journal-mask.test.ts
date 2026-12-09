/** WP-GLAUKA-ROZMOWA §2.5 (wzorce R3-kontrakt §8.4): każdy wzorzec maskowany, hashe commitów i ścieżki nie.
 *  Wartości „sekretów” poniżej są sztuczne (składane w locie, żeby skaner publikacji nie widział całych kluczy). */
import test from "node:test";
import assert from "node:assert/strict";
import { maskText } from "./journal-mask";

const rep = (n: number, s = "Ab3") => s.repeat(n);
const CASES: [string, string, string][] = [
  ["anthropic", "key " + "sk-" + "ant-" + "api03-" + rep(10), "[redacted:anthropic-key]"],
  ["openai", "sk-" + "proj-" + rep(10), "[redacted:openai-key]"],
  ["github", "gh" + "p_" + rep(12), "[redacted:github-token]"],
  ["github pat", "github" + "_pat_" + rep(12), "[redacted:github-token]"],
  ["slack", "xo" + "xb-" + "1234-" + rep(5), "[redacted:slack-token]"],
  ["aws", "AK" + "IA" + "ABCDEFGHIJKLMNOP", "[redacted:aws-key]"],
  ["google", "AI" + "za" + "Sy" + "A".repeat(33), "[redacted:google-key]"],
  ["jwt", "ey" + "JhbGciOiJIUzI1NiJ9." + "ey" + "JzdWIiOiIxMjM0NTY3ODkwIn0." + "abcDEF123_-xyz", "[redacted:jwt]"],
  ["private key", "-----BEGIN " + "RSA PRIVATE KEY-----\nMIIabc\n-----END RSA PRIVATE KEY-----", "[redacted:private-key]"],
  ["url creds", "https://demo:" + "hunter2pass@example.invalid/x", "://[redacted:url-credentials]@"],
  ["assignment", "password = " + "s3cr3tvalue", "password = [redacted:assignment]"],
  ["hasło", "hasło: " + "tajne123", "hasło: [redacted:assignment]"],
  ["api key", "api_key=" + "zzz999", "api_key=[redacted:assignment]"],
  ["bearer", "Authorization: Bearer " + "abc.def.ghi", "Authorization: Bearer [redacted:bearer]"],
  ["posthog osobisty", "ph" + "x_" + rep(14), "[redacted:posthog-key]"],
  ["posthog projekt", "ph" + "c_" + rep(14), "[redacted:posthog-key]"],
  ["hex 40", "f3a9" + "c2b17e5d40a8b9c1d2e3f4a5b6c7d8e9f0a1b2c3", "[redacted:hex]"],
  ["base64", "Q2xh" + "dWRlU2VjcmV0VG9rZW5WYWx1ZTEyMzQ1Njc4OTBhYmNkZWZn", "[redacted:base64]"],
];

for (const [name, input, want] of CASES) {
  test(`maskowanie: ${name}`, () => {
    const out = maskText(input);
    assert.ok(out.includes(want), `${name}: ${out}`);
  });
}

test("bez fałszywych trafień: hashe commitów 7–12 hex, ścieżki, zwykły tekst, zwykłe słowo token", () => {
  for (const s of ["a1b2c3d", "Commit a1b2c3d4e5f6 Fix: VAT rounding", "src/core/dock-page.ts", "/demo/billing/src/totals.test.ts",
    "deck/wave12.html", "Fix VAT rounding in invoice totals.", "The token budget is fine", "PR #7 merged by the owner",
    "packages/daemon/src/core/glauka-context.test.ts"]) {
    assert.equal(maskText(s), s, s);
  }
});

test("maskowanie (rewizja 17.11): klucz ElevenLabs sk_+hex, przypisania z przedrostkiem, JSON, zdania", () => {
  const hex48 = "3f9a" + "0b7c".repeat(11);
  const cases: [string, string][] = [
    [`use sk_${hex48} for voice`, hex48], [`ELEVENLABS_API_KEY=sk_${hex48}`, hex48], ["ELEVENLABS_API_KEY=abcDEF123ghi", "abcDEF123ghi"],
    ["DB_PASSWORD=Kot123!xyz", "Kot123"], ["GITHUB_TOKEN=abc123def456", "abc123def456"], ['{"apiKey":"zz9K' + 'k2Lq8w"}', "zz9Kk2Lq8w"],
    ["api key: zz9Kk2Lq8w", "zz9Kk2Lq8w"], ["s" + "k_live_51Hxyzabcdefghijklmnop", "51Hxyz"], ["my password is Kot123!", "Kot123"],
    ["hasło to Kot123!", "Kot123"], ["the api key is zz9Kk2Lq8w", "zz9Kk2Lq8w"],
  ];
  for (const [text, secret] of cases) { const m = maskText(text); assert.ok(!m.includes(secret), `${text} → ${m}`); assert.match(m, /\[redacted:/); }
  for (const ok of ["commit a1b2c3d Fix VAT", "src/core/journal.ts", "Fix VAT rounding in invoice totals.", "token count went up"]) assert.equal(maskText(ok), ok);
});

test("telefon krok 1: tskey, Cookie/Set-Cookie, `--password X`, Basic/Token bez nagłówka, PEM z samym nagłówkiem", async () => {
  const { maskWithRules } = await import("./journal-mask");
  const S = "Zq7xWv3Kp9Lm2Rt8Yb4N";
  const cases = [`tailscale up --authkey tskey-auth-${S}`, `Cookie: theme=dark; sid=${S}`, `Set-Cookie: s=${S}; HttpOnly`,
    `vault login --token ${S}`, `--password ${S}`, `Basic ${S}abc`, `Token ${S}`, `-----BEGIN OPENSSH PRIVATE ${"KEY"}-----\n${S}${S}`];
  for (const c of cases) {
    assert.ok(!maskText(c).includes(S), c.replace(S, "<S>"));
    assert.ok(!maskWithRules(c, { weak: false }).text.includes(S), `weak:false ${c.replace(S, "<S>")}`);
  }
});

test("telefon krok 1: bez fałszywych trafień i czas liniowy; maskWithRules liczy silne/słabe", async () => {
  const { maskWithRules } = await import("./journal-mask");
  for (const t of ["max_tokens=4096", "const token = getToken();", "const password = readPassword(opts);", "let secret = await loadSecret()",
    "bypass: true", "docker login --password-stdin ghcr.io", "--token-file ~/.config/t", "Token validation failed", "Basic usage of the API",
    "cookie consent banner", "token_type: bearer"]) assert.equal(maskText(t), t, t);
  const sha = "0123456789abcdef0123456789abcdef01234567";
  assert.deepEqual(maskWithRules(`git checkout ${sha}`, { weak: false }), { text: `git checkout ${sha}`, strong: 0, weak: 0 });
  assert.deepEqual(maskWithRules(`git checkout ${sha}`), { text: "git checkout [redacted:hex]", strong: 0, weak: 1 });
  for (const t of ["A_".repeat(32 * 1024), "export A".repeat(8 * 1024), "mysql ".repeat(10 * 1024)]) {
    const t0 = performance.now(); maskText(t); const ms = performance.now() - t0;
    assert.ok(ms < 500, `${ms.toFixed(0)} ms dla ${t.slice(0, 8)}…`);
  }
});
