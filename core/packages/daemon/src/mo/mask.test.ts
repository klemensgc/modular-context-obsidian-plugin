import test from "node:test";
import assert from "node:assert/strict";
import { Readable } from "node:stream";
import { MaskStream, maskText, patternsFor } from "./mask";

const V = "fake-S3cr3t/+=?&é";

async function through(chunks: Buffer[], secrets = [{ name: "T", value: V }]): Promise<string> {
  const out: Buffer[] = [];
  const m = new MaskStream(patternsFor(secrets));
  m.on("data", (c: Buffer) => out.push(c));
  await new Promise<void>((resolve) => { m.on("end", () => resolve()); Readable.from(chunks).pipe(m); });
  return Buffer.concat(out).toString("utf8");
}

test("dokładna wartość i postaci base64, base64url, URL, hex (małe i wielkie)", () => {
  const raw = Buffer.from(V);
  const forms = [V, raw.toString("base64"), raw.toString("base64url"), encodeURIComponent(V), raw.toString("hex"), raw.toString("hex").toUpperCase()];
  const text = forms.map((f) => `<${f}>`).join(" ");
  const masked = maskText(text, patternsFor([{ name: "T", value: V }]));
  assert.equal(masked, forms.map(() => "<[secret:T]>").join(" "));
});

test("wartość rozcięta między porcje — po każdym bajcie", async () => {
  const text = Buffer.from(`a${V}b${V}c`);
  for (let cut = 1; cut < text.length; cut++) {
    const out = await through([text.subarray(0, cut), text.subarray(cut)]);
    assert.equal(out, "a[secret:T]b[secret:T]c", `cut ${cut}`);
  }
  const bytes = [...text].map((b) => Buffer.from([b]));
  assert.equal(await through(bytes), "a[secret:T]b[secret:T]c");
});

test("krótkie wartości (< 6) nie są maskowane; tekst bez sekretu przechodzi bez zmian", async () => {
  assert.equal(patternsFor([{ name: "S", value: "abc" }]).length, 0);
  assert.equal(await through([Buffer.from("hello\nworld")]), "hello\nworld");
  assert.equal(await through([Buffer.from("x")], []), "x");
});

test("długa wartość (64 KB) w wielu porcjach", async () => {
  const long = "fake".repeat(16384);
  const text = Buffer.from(`>${long}<`);
  const chunks: Buffer[] = [];
  for (let i = 0; i < text.length; i += 1000) chunks.push(text.subarray(i, i + 1000));
  assert.equal(await through(chunks, [{ name: "L", value: long }]), ">[secret:L]<");
});

test("base64 z prefiksem o dowolnym przesunięciu (nagłówek Basic) nie zdradza wartości", () => {
  const V = "FAKE-test-token-not-real-0123456789"; // zmyślona wartość testowa
  const ps = patternsFor([{ name: "T", value: V }]);
  for (const pre of ["", "u:", "ab:", "user:", "x"]) {
    const b64 = Buffer.from(pre + V, "utf8").toString("base64");
    const out = maskText(`Authorization: Basic ${b64}`, ps);
    assert.match(out, /\[secret:T\]/, `prefiks "${pre}"`);
    assert.ok(!out.includes(Buffer.from(V).toString("base64").slice(4, 20)), `prefiks "${pre}" zostawił środek`);
  }
});
