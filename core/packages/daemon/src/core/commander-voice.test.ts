import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { CommanderVoice, CommanderVoiceError, commanderPcmToWav, commanderWavPcm, decodeCommanderAudio, voiceBackendUsesDaemon, type VoiceOptions } from "./commander-voice";
import { Commander, defaultCommanderCapabilities } from "./commander";
import { SettingsStore, type DockProfile, type Language, type VoiceBackend } from "../settings-store";
import { daemonVoiceOptions } from "../daemon";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";

const recording = { mimeType: "audio/webm", audio: Buffer.from("synthetic audio only").toString("base64") };

test("voice validates exact MIME, canonical base64 and bounded payload before decoding", () => {
  assert.equal(decodeCommanderAudio(recording).format, "matroska");
  for (const raw of [null, { ...recording, mimeType: "text/html" }, { ...recording, mimeType: "__proto__" },
    { ...recording, mimeType: "audio/webm;codecs=opus" }, { ...recording, audio: "data:audio/webm;base64,AAAA" },
    { ...recording, audio: "a===" }, { ...recording, audio: "AB==" }, { ...recording, audio: "AAAA\n" }, { ...recording, audio: "A".repeat(4 * 1024 * 1024 + 4) }]) {
    assert.throws(() => decodeCommanderAudio(raw), CommanderVoiceError);
  }
  assert.equal(decodeCommanderAudio({ ...recording, audio: "A".repeat(4 * 1024 * 1024) }).audio.length, 3 * 1024 * 1024);
});

test("voice duration comes from decoded PCM, with exact 30 second limit", () => {
  const wav = commanderPcmToWav(Buffer.alloc(30 * 32000));
  assert.equal(wav.readUInt32LE(24), 16000);
  assert.equal(wav.readUInt16LE(22), 1);
  assert.equal(wav.readUInt32LE(40), 960000);
  for (const size of [0, 1, 960002, 992000]) assert.throws(() => commanderPcmToWav(Buffer.alloc(size)), CommanderVoiceError);
});

test("voice confines conversion to local files, uses Polish Whisper and removes private temporary files", async () => {
  let dir = "";
  const calls: { bin: string; args: string[]; timeout: number }[] = [];
  const voice = new CommanderVoice({ run: async (bin, args, timeout) => {
    calls.push({ bin, args, timeout });
    if (calls.length === 1) {
      const input = args[args.indexOf("-i") + 1]; dir = dirname(input);
      assert.equal(statSync(dir).mode & 0o777, 0o700);
      assert.equal(statSync(input).mode & 0o777, 0o600);
      assert.equal(readFileSync(input).toString(), "synthetic audio only");
      assert.equal(args[args.indexOf("-protocol_whitelist") + 1], "file,pipe");
      assert.equal(args[args.indexOf("-f") + 1], "matroska");
      assert.equal(args[args.indexOf("-t") + 1], "31");
      writeFileSync(args.at(-1)!, Buffer.alloc(32000));
    } else {
      assert.equal(args[args.indexOf("-l") + 1], "pl");
      assert.equal(readFileSync(args[args.indexOf("-f") + 1]).subarray(0, 4).toString(), "RIFF");
      writeFileSync(args[args.indexOf("-of") + 1] + ".txt", "  Syntetyczny tekst testowy.  ");
    }
  } });
  assert.equal(await voice.transcribe(recording), "Syntetyczny tekst testowy.");
  assert.deepEqual(calls.map((c) => c.timeout), [15000, 90000]);
  assert.equal(existsSync(dir), false);
  voice.close();
  assert.equal(voice.available(), false);
});

test("voice refuses overlong decoded audio before Whisper and removes files on failure", async () => {
  let calls = 0, dir = "";
  const voice = new CommanderVoice({ run: async (_bin, args) => { calls++; dir = dirname(args.at(-1)!); writeFileSync(args.at(-1)!, Buffer.alloc(31 * 32000)); } });
  await assert.rejects(voice.transcribe(recording), (e: any) => e.status === 422);
  assert.equal(calls, 1); assert.equal(existsSync(dir), false);
});

test("voice serializes jobs and cancels subprocess work and cleanup on close", async () => {
  let dir = "", started!: () => void;
  const ready = new Promise<void>((r) => started = r);
  const voice = new CommanderVoice({ run: async (_bin, args, _timeout, signal) => {
    dir = dirname(args.at(-1)!); started();
    await new Promise<void>((_resolve, reject) => signal.addEventListener("abort", () => reject(new Error("private stderr")), { once: true }));
  } });
  const first = voice.transcribe(recording);
  await ready;
  await assert.rejects(voice.transcribe(recording), (e: any) => e.status === 409);
  voice.close();
  await assert.rejects(first, (e: any) => e.status === 499 && !e.message.includes("private"));
  assert.equal(existsSync(dir), false);
  await assert.rejects(voice.transcribe(recording), (e: any) => e.status === 503);
});

test("voice request cancellation releases the slot and never exposes subprocess stderr", async () => {
  const controller = new AbortController();
  const voice = new CommanderVoice({ run: async () => { controller.abort(); throw new Error("private audio path and stderr"); } });
  await assert.rejects(voice.transcribe(recording, controller.signal), (e: any) => e.status === 499 && !e.message.includes("private"));
  const broken = new CommanderVoice({ run: async () => { throw new Error("private audio path and stderr"); } });
  for (let i = 0; i < 2; i++) await assert.rejects(broken.transcribe(recording), (e: any) => e.status === 503 && !e.message.includes("private"));
});

// ── WP1-D9 (spec D1 v2 §3.5, §7.1, §7.6; spec D5 v2 §8.5b): WAV bez ffmpeg, -l z language, backend ──

const ascii = (text: string) => Buffer.from(text, "latin1");
function u32(n: number): Buffer { const b = Buffer.alloc(4); b.writeUInt32LE(n, 0); return b; }
/** Chunk RIFF: identyfikator, rozmiar (domyślnie długość treści), treść i bajt wyrównania przy długości nieparzystej. */
function chunk(id: string, body: Buffer, size = body.length): Buffer {
  return Buffer.concat([ascii(id), u32(size), body, body.length % 2 ? Buffer.alloc(1) : Buffer.alloc(0)]);
}
function fmtChunk(o: { tag?: number; ch?: number; hz?: number; bits?: number } = {}): Buffer {
  const ch = o.ch ?? 1, hz = o.hz ?? 16000, bits = o.bits ?? 16, block = ch * bits / 8, fmt = Buffer.alloc(16);
  fmt.writeUInt16LE(o.tag ?? 1, 0); fmt.writeUInt16LE(ch, 2); fmt.writeUInt32LE(hz, 4); fmt.writeUInt32LE(hz * block, 8);
  fmt.writeUInt16LE(block, 12); fmt.writeUInt16LE(bits, 14);
  return chunk("fmt ", fmt);
}
/** Plik RIFF/WAVE z podanych chunków (rozmiar RIFF liczony z treści). */
function riff(...chunks: Buffer[]): Buffer {
  const body = Buffer.concat([ascii("WAVE"), ...chunks]);
  return Buffer.concat([ascii("RIFF"), u32(body.length), body]);
}
const b64 = (bytes: Buffer) => ({ mimeType: "audio/wav", audio: bytes.toString("base64") });
const PATHS = { ffmpeg: "/synthetic/ffmpeg", whisper: "/synthetic/whisper-cli", model: "/synthetic/model.bin" };
/** Atrapa sond plików: obecne są tylko ścieżki z `present`; `calls` liczy sondy. */
function files(present: (keyof typeof PATHS)[]) {
  const ok = new Set(present.map((k) => PATHS[k]));
  const probe = { calls: 0, fn: (path: string) => { probe.calls++; return ok.has(path); } };
  return probe;
}
/** Syntetyczny PCM s16le 16 kHz o zadanej długości (niezerowe próbki, żeby porównanie bajtów miało sens). */
function pcmOf(seconds: number): Buffer {
  const pcm = Buffer.alloc(Math.round(seconds * 32000));
  for (let i = 0; i < pcm.length; i += 2) pcm.writeInt16LE(((i * 37) % 2000) - 1000, i);
  return pcm;
}
/** Atrapa whispera: zapisuje tekst tam, gdzie whisper-cli zapisałby wynik (`-of` + .txt); bez `-of`
 *  (np. argv ffmpeg) rzuca, zamiast pisać plik w bieżącym katalogu. */
function writeTranscript(args: string[], text: string) {
  const at = args.indexOf("-of");
  assert.ok(at >= 0 && args[at + 1]?.startsWith("/"), "argv whispera z -of <ścieżka absolutna>");
  writeFileSync(args[at + 1] + ".txt", text);
}

test("commanderWavPcm: tylko RIFF PCM 16 kHz mono 16 bit; obce chunki pominięte, ucięte i inne formaty → null", () => {
  const pcm = pcmOf(0.5);
  assert.deepEqual(commanderWavPcm(commanderPcmToWav(pcm)), pcm, "nagłówek kanoniczny (jak DyktowanieLogika.swift)");
  assert.deepEqual(commanderWavPcm(riff(fmtChunk(), chunk("LIST", ascii("INFOodd")), chunk("data", pcm))), pcm, "LIST o nieparzystej długości z bajtem wyrównania");
  const canonical = commanderPcmToWav(pcm);
  for (const [why, bytes] of [
    ["44,1 kHz", riff(fmtChunk({ hz: 44100 }), chunk("data", pcm))],
    ["stereo", riff(fmtChunk({ ch: 2 }), chunk("data", pcm))],
    ["8 bit", riff(fmtChunk({ bits: 8 }), chunk("data", pcm))],
    ["float", riff(fmtChunk({ tag: 3, bits: 32 }), chunk("data", pcm))],
    ["extensible", riff(fmtChunk({ tag: 0xfffe }), chunk("data", pcm))],
    ["data dłuższe niż plik", riff(fmtChunk(), chunk("data", pcm, pcm.length + 2))],
    ["nieparzyste data", riff(fmtChunk(), chunk("data", pcm.subarray(0, 3)))],
    ["puste data", riff(fmtChunk(), chunk("data", Buffer.alloc(0)))],
    ["data przed fmt", riff(chunk("data", pcm), fmtChunk())],
    ["brak data", riff(fmtChunk())],
    ["ucięty plik", canonical.subarray(0, 40)],
    ["RIFX", Buffer.concat([ascii("RIFX"), canonical.subarray(4)])],
    ["nie WAVE", Buffer.concat([canonical.subarray(0, 8), ascii("AVI "), canonical.subarray(12)])],
    ["sam nagłówek RIFF", riff()],
  ] as const) assert.equal(commanderWavPcm(bytes), null, why);
});

test("WAV bez wywołania ffmpeg: PCM 16 kHz mono 16 bit idzie wprost do whispera z nowym nagłówkiem", async () => {
  const pcm = pcmOf(1);
  const calls: { bin: string; args: string[]; timeout: number }[] = [];
  let dir = "";
  const voice = new CommanderVoice({ ...PATHS, probe: files(["whisper", "model"]).fn, run: async (bin, args, timeout) => {
    calls.push({ bin, args, timeout });
    const wav = args[args.indexOf("-f") + 1]; dir = dirname(wav);
    assert.equal(statSync(dir).mode & 0o777, 0o700);
    assert.equal(statSync(wav).mode & 0o777, 0o600);
    assert.deepEqual(readFileSync(wav), commanderPcmToWav(pcm), "kanoniczny nagłówek 44 B + te same próbki (bez chunka LIST klienta)");
    assert.equal(existsSync(join(dir, "input")), false, "surowe nagranie nie jest zapisywane");
    writeTranscript(args, " Tekst z WAV. ");
  } });
  assert.equal(voice.available(), false, "tor strony wymaga ffmpeg");
  assert.equal(voice.availableWav(), true, "tor WAV: wystarczą whisper-cli i model");
  assert.equal(await voice.transcribe(b64(riff(fmtChunk(), chunk("LIST", ascii("INFOmeta")), chunk("data", pcm)))), "Tekst z WAV.");
  assert.deepEqual(calls.map((c) => c.bin), [PATHS.whisper], "jedyny proces to whisper-cli");
  assert.deepEqual(calls[0].args.slice(0, 2), ["-m", PATHS.model]);
  assert.equal(calls[0].args[calls[0].args.indexOf("-l") + 1], "pl", "bez gettera language: pl");
  assert.equal(calls[0].timeout, 90000);
  assert.equal(existsSync(dir), false, "katalog tymczasowy usunięty");
  // Przy dostępnym ffmpeg poprawny WAV też go omija.
  const bins: string[] = [];
  const both = new CommanderVoice({ ...PATHS, probe: files(["ffmpeg", "whisper", "model"]).fn, run: async (bin, args) => { bins.push(bin); writeTranscript(args, "ok"); } });
  assert.equal(await both.transcribe(b64(commanderPcmToWav(pcm))), "ok");
  assert.deepEqual(bins, [PATHS.whisper]);
});

test("WAV: zły nagłówek → ffmpeg jak dziś albo 400 bez ffmpeg; limit 30 s bez zmian (422 bez procesów)", async () => {
  const stereo = riff(fmtChunk({ ch: 2 }), chunk("data", pcmOf(0.5)));
  const bins: string[] = [];
  const withFfmpeg = new CommanderVoice({ ...PATHS, probe: files(["ffmpeg", "whisper", "model"]).fn, run: async (bin, args) => {
    bins.push(bin);
    if (bin === PATHS.ffmpeg) { assert.equal(args[args.indexOf("-f") + 1], "wav"); writeFileSync(args.at(-1)!, Buffer.alloc(32000)); }
    else writeTranscript(args, "przez ffmpeg");
  } });
  assert.equal(await withFfmpeg.transcribe(b64(stereo)), "przez ffmpeg");
  assert.deepEqual(bins, [PATHS.ffmpeg, PATHS.whisper]);
  const runs: string[] = [];
  const noFfmpeg = new CommanderVoice({ ...PATHS, probe: files(["whisper", "model"]).fn, run: async (bin, args) => { runs.push(bin); writeTranscript(args, "30 s"); } });
  await assert.rejects(noFfmpeg.transcribe(b64(stereo)), (e: any) => e.status === 400 && /PCM 16 kHz, mono, 16 bit/.test(e.message));
  await assert.rejects(noFfmpeg.transcribe(recording), (e: any) => e.status === 503, "WebM bez ffmpeg: jak dziś niedostępne");
  assert.equal(await noFfmpeg.transcribe(b64(commanderPcmToWav(Buffer.alloc(30 * 32000)))), "30 s", "dokładnie 30 s przechodzi");
  await assert.rejects(noFfmpeg.transcribe(b64(riff(fmtChunk(), chunk("data", Buffer.alloc(30 * 32000 + 2))))), (e: any) => e.status === 422);
  assert.deepEqual(runs, [PATHS.whisper], "ponad 30 s: żadnego procesu");
  const noWhisper = new CommanderVoice({ ...PATHS, probe: files(["ffmpeg", "model"]).fn, run: async (bin) => { runs.push(bin); } });
  assert.equal(noWhisper.availableWav(), false);
  await assert.rejects(noWhisper.transcribe(b64(commanderPcmToWav(pcmOf(1)))), (e: any) => e.status === 503);
  assert.equal(runs.length, 1);
});

test("-l z language: getter czytany przy każdej transkrypcji, do argv trafia wyłącznie pl albo en", async () => {
  let lang: unknown = "en";
  const seen: string[] = [];
  const voice = new CommanderVoice({ language: () => lang as Language, run: async (_bin, args) => {
    if (args.includes("-i")) return writeFileSync(args.at(-1)!, Buffer.alloc(32000)); // ffmpeg (tor strony)
    seen.push(args[args.indexOf("-l") + 1]);
    writeTranscript(args, "x");
  } });
  const wav = b64(commanderPcmToWav(pcmOf(0.2)));
  await voice.transcribe(wav);
  lang = "pl"; await voice.transcribe(wav);
  lang = "de"; await voice.transcribe(wav);
  lang = undefined; await voice.transcribe(wav);
  lang = "en"; await voice.transcribe(recording);
  assert.deepEqual(seen, ["en", "pl", "pl", "pl", "en"]);
});

test("język nagrania z ciała żądania: en przy globalnym pl i pl przy globalnym en; bez pola albo z inną wartością — ustawienie globalne", async () => {
  let global: Language = "pl";
  const seen: string[] = [];
  const voice = new CommanderVoice({ language: () => global, run: async (_bin, args) => {
    if (args.includes("-i")) return writeFileSync(args.at(-1)!, Buffer.alloc(32000));
    seen.push(args[args.indexOf("-l") + 1]);
    writeTranscript(args, "x");
  } });
  const wav = b64(commanderPcmToWav(pcmOf(0.2)));
  const body = (language?: unknown) => ({ ...wav, ...(language === undefined ? {} : { language }) });
  await voice.transcribe(body("en"));
  await voice.transcribe(body());
  await voice.transcribe(body("de"));
  global = "en";
  await voice.transcribe(body("pl"));
  await voice.transcribe(body());
  await voice.transcribe(body(42));
  await voice.transcribe({ ...recording, language: "pl" });
  assert.deepEqual(seen, ["en", "pl", "pl", "pl", "en", "en", "pl"]);
  assert.equal(voice.busy, false, "po transkrypcji nic nie trwa");
});

test("available() wg voice.backend: speech-device/speech-server/off → false bez sondowania plików i bez transkrypcji; auto/whisper → pliki", async () => {
  assert.deepEqual((["auto", "speech-device", "speech-server", "whisper", "off"] as VoiceBackend[]).map(voiceBackendUsesDaemon), [true, false, false, true, false]);
  for (const backend of ["speech-device", "speech-server", "off"] as VoiceBackend[]) {
    const probe = files(["ffmpeg", "whisper", "model"]);
    let runs = 0;
    const voice = new CommanderVoice({ ...PATHS, backend: () => backend, probe: probe.fn, run: async () => { runs++; } });
    assert.equal(voice.available(), false, backend);
    assert.equal(probe.calls, 0, `${backend}: available() nie sonduje plików`);
    await assert.rejects(voice.transcribe(b64(commanderPcmToWav(pcmOf(0.2)))), (e: any) => e.status === 503 && /wyłączona w ustawieniach głosu/.test(e.message), backend);
    await assert.rejects(voice.transcribe(recording), (e: any) => e.status === 503, backend);
    assert.equal(runs, 0, `${backend}: demon nie transkrybuje`);
    assert.equal(voice.availableWav(), true, `${backend}: transcriptionWav to fakt o plikach (aplikacja łączy go z backendem)`);
  }
  for (const backend of ["auto", "whisper"] as VoiceBackend[]) {
    const probe = files(["ffmpeg", "whisper", "model"]);
    const voice = new CommanderVoice({ ...PATHS, backend: () => backend, probe: probe.fn });
    assert.equal(voice.available(), true, backend);
    assert.equal(probe.calls, 3, backend);
  }
  // Zmiana backendu działa od razu (getter przy każdym wywołaniu); sondy plików pamiętane 10 s.
  let backend: VoiceBackend = "off", now = 0;
  const probe = files(["ffmpeg", "whisper", "model"]);
  const voice = new CommanderVoice({ ...PATHS, backend: () => backend, probe: probe.fn, now: () => now });
  assert.equal(voice.available(), false);
  backend = "whisper";
  assert.equal(voice.available(), true);
  assert.equal(voice.availableWav(), true);
  assert.equal(probe.calls, 3, "jedna sonda trzech plików dla obu torów");
  now = 9_999; voice.available(); assert.equal(probe.calls, 3);
  now = 10_000; voice.availableWav(); assert.equal(probe.calls, 6);
  voice.close();
  assert.equal(voice.available(), false);
  assert.equal(voice.availableWav(), false);
});

test("capabilities planera: transcriptionWav obok transcription (trafia do /api/agents i /api/capabilities)", () => {
  const options: VoiceOptions = { ...PATHS, probe: files(["whisper", "model"]).fn };
  const commander = new Commander({ bin: null, voice: new CommanderVoice(options), listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }) });
  const caps = commander.capabilities();
  assert.equal(caps.transcription, false);
  assert.equal(caps.transcriptionWav, true);
  commander.close();
  assert.equal(commander.capabilities().transcriptionWav, false);
  assert.deepEqual(defaultCommanderCapabilities(), { name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, transcriptionWav: false, maxMessageChars: 4000, maxTargets: 8,
    voice: { backend: "off", language: "pl" } }, "bez planera: voice.backend off (spec D5 v2 §8.5b)");
});

// ── WP1-B4 (spec D5 v2 §8.5b, K0-13, K0-14c): capabilities.voice z profilu, gettery głosu z settings.json ──

test("capabilities.voice = {backend, language} z profilu, czytane przy każdym wywołaniu; bez profilu auto/en", () => {
  const deliver = async () => ({ ok: false, message: "never" });
  const plain = new Commander({ bin: null, voice: new CommanderVoice({ ...PATHS, probe: files([]).fn }), listAgents: () => [], deliver });
  assert.deepEqual(plain.capabilities().voice, { backend: "auto", language: "en" }, "tryb embedded (bez profilu) = domyślny profil (en)");
  let profile: DockProfile = { ownerName: "Tadeusz", language: "en", voice: { backend: "speech-device", appleServerConsent: true } };
  const commander = new Commander({ bin: null, voice: new CommanderVoice({ ...PATHS, probe: files([]).fn }), listAgents: () => [], deliver, profile: () => profile });
  assert.deepEqual(commander.capabilities().voice, { backend: "speech-device", language: "en" });
  profile = { ...profile, language: "pl", voice: { backend: "off", appleServerConsent: false } };
  assert.deepEqual(commander.capabilities().voice, { backend: "off", language: "pl" }, "zmiana bez restartu");
  assert.equal(JSON.stringify(commander.capabilities()).includes("Tadeusz"), false, "imię nie trafia do capabilities");
  // Wartości spoza listy (getter bez typów) → auto/pl; wyjątek gettera → domyślne, /api/agents nie pada.
  profile = { ...profile, language: "de" as Language, voice: { backend: "siri" as VoiceBackend, appleServerConsent: false } };
  assert.deepEqual(commander.capabilities().voice, { backend: "auto", language: "pl" });
  const broken = new Commander({ bin: null, listAgents: () => [], deliver, voice: new CommanderVoice({ ...PATHS, probe: files([]).fn }), profile: () => { throw new Error("settings"); } });
  assert.deepEqual(broken.capabilities().voice, { backend: "auto", language: "en" }, "wyjątek gettera = domyślny profil (en)");
});

test("daemonVoiceOptions: -l i voice.backend z settings.json na żywo (bez restartu), ścieżki z bins", async (t) => {
  const dir = mkdtempSync(join(tmpdir(), "mc-voice-store-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const store = new SettingsStore(join(dir, "settings.json"));
  await store.init();
  const opts = daemonVoiceOptions(store, { whisper: PATHS.whisper, ffmpeg: PATHS.ffmpeg, claude: null });
  assert.equal(opts.whisper, PATHS.whisper);
  assert.equal(opts.ffmpeg, PATHS.ffmpeg);
  assert.equal(opts.model, undefined, "model pod stałą ścieżką (spec D5 v2 §8.1)");
  assert.deepEqual(Object.keys(daemonVoiceOptions(store, {})).sort(), ["backend", "language"], "bez bins: ścieżki domyślne CommanderVoice");
  const seen: string[] = [];
  const probe = files(["ffmpeg", "whisper", "model"]);
  const voice = new CommanderVoice({ ...opts, model: PATHS.model, probe: probe.fn, run: async (bin, args) => {
    assert.equal(bin, PATHS.whisper);
    seen.push(args[args.indexOf("-l") + 1]);
    writeTranscript(args, "ok");
  } });
  const wav = b64(commanderPcmToWav(pcmOf(0.2)));
  await voice.transcribe(wav);
  await store.setProfile({ language: "pl" });
  await voice.transcribe(wav);
  assert.deepEqual(seen, ["en", "pl"], "-l z settings.json przy każdej transkrypcji (domyślnie en)");
  assert.equal(voice.available(), true);
  await store.setProfile({ voice: { backend: "off" } });
  assert.equal(voice.available(), false, "voice.backend=off od razu");
  await assert.rejects(voice.transcribe(wav), (e: any) => e.status === 503 && /wyłączona w ustawieniach głosu/.test(e.message));
  assert.equal(voice.availableWav(), true, "transcriptionWav = fakt o plikach (K0-22b)");
  await store.setProfile({ voice: { backend: "whisper" } });
  assert.equal(voice.available(), true);
  assert.deepEqual(seen, ["en", "pl"], "przy off żadnego procesu");
});
