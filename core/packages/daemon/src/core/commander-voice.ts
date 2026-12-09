import { execFile } from "node:child_process";
import { accessSync, constants, rmSync, statSync } from "node:fs";
import { mkdtemp, readFile, stat, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import type { Language, VoiceBackend } from "../settings-store";

export const COMMANDER_AUDIO_BODY_LIMIT = 4 * 1024 * 1024;
const MAX_AUDIO_BYTES = 3 * 1024 * 1024;
const PCM_HZ = 16_000;
const PCM_BYTES_PER_SECOND = PCM_HZ * 2;
const FORMATS: Record<string, string> = { "audio/webm": "matroska", "audio/mp4": "mov", "audio/ogg": "ogg", "audio/wav": "wav" };

export class CommanderVoiceError extends Error {
  constructor(public readonly status: number, message: string) { super(message); }
}

export interface VoiceOptions {
  ffmpeg?: string;
  whisper?: string;
  model?: string;
  /** Język whispera (`-l`), czytany przy każdej transkrypcji (K0-14: zmiana działa bez restartu).
   *  Brak = `pl`. Demon podaje `() => store.language` (WP1-B4). */
  language?: () => Language;
  /** `voice.backend` (K0-13), czytany przy każdym wywołaniu. Brak = `auto` (dzisiejsze zachowanie). */
  backend?: () => VoiceBackend;
  /** Only synthetic tests replace execution. Production always uses execFile. */
  run?: (bin: string, args: string[], timeout: number, signal: AbortSignal) => Promise<void>;
  /** Only synthetic tests replace file probes (exec = wykonywalny plik, read = czytelny plik). */
  probe?: (path: string, mode: "exec" | "read") => boolean;
  now?: () => number;
}

/** available()/availableWav() sprawdzają 3 pliki przy każdym /api/agents — wynik pamiętany tyle ms. */
const AVAILABLE_TTL_MS = 10_000;

export function decodeCommanderAudio(raw: unknown): { audio: Buffer; format: string } {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new CommanderVoiceError(400, "Nieprawidłowe nagranie.");
  const { audio, mimeType } = raw as Record<string, unknown>;
  if (typeof mimeType !== "string" || !Object.prototype.hasOwnProperty.call(FORMATS, mimeType)) throw new CommanderVoiceError(400, "Obsługiwane nagrania: WebM, MP4, Ogg lub WAV.");
  if (typeof audio !== "string" || !audio.length || audio.length > COMMANDER_AUDIO_BODY_LIMIT
    || audio.length % 4 !== 0 || !/^[A-Za-z0-9+/]*={0,2}$/.test(audio)) throw new CommanderVoiceError(400, "Nieprawidłowy zapis nagrania.");
  const bytes = Buffer.from(audio, "base64");
  if (!bytes.length || bytes.length > MAX_AUDIO_BYTES || bytes.toString("base64") !== audio) throw new CommanderVoiceError(400, "Nagranie jest nieprawidłowe lub zbyt duże.");
  return { audio: bytes, format: FORMATS[mimeType] };
}

/** ffmpeg writes bounded raw PCM; our WAV header guarantees the exact format
 * passed to Whisper, independently of container metadata supplied by a client. */
export function commanderPcmToWav(pcm: Buffer): Buffer {
  if (pcm.length < 2 || pcm.length % 2 || pcm.length > 30 * PCM_BYTES_PER_SECOND) throw new CommanderVoiceError(422, "Nagranie musi zawierać dźwięk i trwać najwyżej 30 sekund.");
  const header = Buffer.alloc(44);
  header.write("RIFF", 0); header.writeUInt32LE(36 + pcm.length, 4); header.write("WAVEfmt ", 8);
  header.writeUInt32LE(16, 16); header.writeUInt16LE(1, 20); header.writeUInt16LE(1, 22);
  header.writeUInt32LE(PCM_HZ, 24); header.writeUInt32LE(PCM_BYTES_PER_SECOND, 28);
  header.writeUInt16LE(2, 32); header.writeUInt16LE(16, 34); header.write("data", 36); header.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([header, pcm]);
}

/** Najwyżej tyle chunków RIFF przegląda parser (nagłówek aplikacji ma dwa: `fmt ` i `data`). */
const WAV_MAX_CHUNKS = 16;

/** Próbki z WAV RIFF PCM 16 kHz, mono, 16 bit (spec D1 v2 §3.5, D1-04) albo `null`, gdy nagłówek
 *  jest inny (inny format, częstotliwość, liczba kanałów, ucięty plik). Chunki inne niż `fmt `
 *  i `data` (np. `LIST`) są pomijane; `fmt ` musi poprzedzać `data`. Zwraca widok bez kopii. */
export function commanderWavPcm(bytes: Buffer): Buffer | null {
  if (bytes.length < 12 || bytes.toString("latin1", 0, 4) !== "RIFF" || bytes.toString("latin1", 8, 12) !== "WAVE") return null;
  const end = Math.min(bytes.length, 8 + bytes.readUInt32LE(4));
  let fmtOk = false;
  for (let at = 12, n = 0; at + 8 <= end && n < WAV_MAX_CHUNKS; n++) {
    const id = bytes.toString("latin1", at, at + 4), size = bytes.readUInt32LE(at + 4), body = at + 8;
    if (body + size > end) return null;
    if (id === "fmt ") {
      if (size < 16) return null;
      fmtOk = bytes.readUInt16LE(body) === 1 && bytes.readUInt16LE(body + 2) === 1 && bytes.readUInt32LE(body + 4) === PCM_HZ
        && bytes.readUInt32LE(body + 8) === PCM_BYTES_PER_SECOND && bytes.readUInt16LE(body + 12) === 2 && bytes.readUInt16LE(body + 14) === 16;
      if (!fmtOk) return null;
    } else if (id === "data") {
      if (!fmtOk || size < 2 || size % 2) return null;
      return bytes.subarray(body, body + size);
    }
    at = body + size + (size % 2);
  }
  return null;
}

/** Ścieżki, których CommanderVoice używa bez bins z settings.json (doctor sonduje te same). */
export const VOICE_DEFAULT_FFMPEG = "/opt/homebrew/bin/ffmpeg";
export const VOICE_DEFAULT_WHISPER = "/opt/homebrew/bin/whisper-cli";
/** Model whispera pod stałą ścieżką względem HOME (spec D5 v2 §8.1: bez klucza `voice.model`). */
export const VOICE_MODEL_RELATIVE = ".cache/whisper/ggml-large-v3-turbo.bin";
export function voiceDefaultModel(home: string = homedir()): string { return join(home, VOICE_MODEL_RELATIVE); }

/** Demon sam transkrybuje (whisper) tylko przy `auto` i `whisper` (spec D5 v2 D5-11); przy
 *  `speech-device`, `speech-server` i `off` rozpoznaje aplikacja albo nikt (sam tekst). */
export function voiceBackendUsesDaemon(backend: VoiceBackend): boolean { return backend === "auto" || backend === "whisper"; }

function probeVoiceFile(path: string, mode: "exec" | "read"): boolean {
  try { accessSync(path, mode === "exec" ? constants.X_OK : constants.R_OK); return statSync(path).isFile(); } catch { return false; }
}

interface VoiceFiles { ffmpeg: boolean; whisper: boolean; model: boolean }
const ALL_FILES: Readonly<VoiceFiles> = Object.freeze({ ffmpeg: true, whisper: true, model: true });

export class CommanderVoice {
  private readonly ffmpeg: string;
  private readonly whisper: string;
  private readonly model: string;
  private active: AbortController | null = null;
  private stopped = false;
  private filesAt = -Infinity;
  private filesValue: VoiceFiles = { ffmpeg: false, whisper: false, model: false };

  constructor(private readonly options: VoiceOptions = {}) {
    this.ffmpeg = options.ffmpeg ?? VOICE_DEFAULT_FFMPEG;
    this.whisper = options.whisper ?? VOICE_DEFAULT_WHISPER;
    this.model = options.model ?? voiceDefaultModel();
  }
  /** Tor strony tablicy (`commander.transcription`): nagranie dowolnego obsługiwanego formatu przez
   *  ffmpeg → whisper. Przy `voice.backend` ∈ {speech-device, speech-server, off} → `false` bez
   *  sondowania plików (spec D1 v2 §3.5 pkt 4). */
  available(): boolean {
    if (this.stopped || !this.daemonTranscribes()) return false;
    const f = this.files();
    return f.ffmpeg && f.whisper && f.model;
  }
  /** Tor WAV z aplikacji (`commander.transcriptionWav`): WAV PCM 16 kHz mono 16 bit idzie wprost do
   *  whispera, więc wystarczą whisper-cli i model (spec D1 v2 §3.5 pkt 2). To fakt o plikach na tym
   *  Macu, niezależny od `voice.backend` — aplikacja łączy go z backendem sama (K0-22). */
  availableWav(): boolean {
    if (this.stopped) return false;
    const f = this.files();
    return f.whisper && f.model;
  }
  close() { this.stopped = true; this.active?.abort(); }
  /** Transkrypcja w toku (zatrzymanie usługi ją przerwie). */
  get busy(): boolean { return !!this.active; }

  async transcribe(raw: unknown, signal?: AbortSignal): Promise<string> {
    if (!this.stopped && !this.daemonTranscribes()) throw new CommanderVoiceError(503, "Transkrypcja w demonie jest wyłączona w ustawieniach głosu. Wpisz wiadomość.");
    if (!this.availableWav()) throw new CommanderVoiceError(503, "Lokalna transkrypcja jest niedostępna. Wpisz wiadomość.");
    if (this.active) throw new CommanderVoiceError(409, "Trwa już transkrypcja. Poczekaj na tekst.");
    const { audio, format } = decodeCommanderAudio(raw);
    // WAV z aplikacji (PCM 16 kHz mono 16 bit) omija ffmpeg; nagłówek budujemy od nowa z samych próbek.
    const pcm = format === "wav" ? commanderWavPcm(audio) : null;
    const direct = pcm ? commanderPcmToWav(pcm) : null;
    if (!direct && !this.files().ffmpeg) {
      if (format === "wav") throw new CommanderVoiceError(400, "Nagranie WAV musi mieć format PCM 16 kHz, mono, 16 bit.");
      throw new CommanderVoiceError(503, "Lokalna transkrypcja jest niedostępna. Wpisz wiadomość.");
    }
    if (signal?.aborted) throw new CommanderVoiceError(499, "Transkrypcja anulowana.");
    // Język tego nagrania (przełącznik w kapsule Glauki); klient bez pola dostaje ustawienie globalne.
    const asked = (raw as Record<string, unknown>).language;
    const language: Language = asked === "en" || asked === "pl" ? asked : this.language();
    const controller = new AbortController();
    this.active = controller;
    const abort = () => controller.abort();
    signal?.addEventListener("abort", abort, { once: true });
    let dir: string | null = null;
    try {
      // mkdtemp creates a mode-0700 directory. No names or paths come from input.
      dir = await mkdtemp(join(tmpdir(), "mc-dock-voice-"));
      const input = join(dir, "input"), pcmPath = join(dir, "audio.pcm"), wav = join(dir, "audio.wav"), output = join(dir, "transcript");
      if (direct) await writeFile(wav, direct, { mode: 0o600 });
      else {
        await writeFile(input, audio, { mode: 0o600 });
        // A forced audio/container demuxer plus protocol whitelist excludes network
        // URLs and playlists; output is at most 31 seconds and rejected above 30.
        await this.run(this.ffmpeg, ["-nostdin", "-hide_banner", "-loglevel", "error", "-protocol_whitelist", "file,pipe", "-f", format,
          "-i", input, "-map", "0:a:0", "-vn", "-t", "31", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", "-f", "s16le", pcmPath], 15_000, controller.signal);
        if ((await stat(pcmPath)).size > 31 * PCM_BYTES_PER_SECOND) throw new CommanderVoiceError(422, "Nagranie jest zbyt długie.");
        await writeFile(wav, commanderPcmToWav(await readFile(pcmPath)), { mode: 0o600 });
      }
      await this.run(this.whisper, ["-m", this.model, "-f", wav, "-l", language, "-otxt", "-of", output, "-np", "-nt", "-t", "4"], 90_000, controller.signal);
      if (controller.signal.aborted || this.stopped) throw new CommanderVoiceError(499, "Transkrypcja anulowana.");
      const resultPath = output + ".txt";
      if ((await stat(resultPath)).size > 20_000) throw new CommanderVoiceError(422, "Transkrypcja jest zbyt długa. Nagraj krótszą wiadomość.");
      const text = (await readFile(resultPath, "utf8")).trim();
      if (!text || text.length > 4000) throw new CommanderVoiceError(422, "Nie udało się odczytać krótkiej wypowiedzi. Spróbuj nagrać ją ponownie.");
      return text;
    } catch (error) {
      if (error instanceof CommanderVoiceError) throw error;
      if (controller.signal.aborted || this.stopped) throw new CommanderVoiceError(499, "Transkrypcja anulowana.");
      // ffmpeg/Whisper stderr can contain recording details; never expose or log it.
      throw new CommanderVoiceError(503, "Lokalna transkrypcja nie powiodła się lub przekroczyła limit czasu. Wpisz wiadomość albo spróbuj ponownie.");
    } finally {
      signal?.removeEventListener("abort", abort);
      if (dir) { try { rmSync(dir, { recursive: true, force: true }); } catch {} }
      if (this.active === controller) this.active = null;
    }
  }

  private daemonTranscribes(): boolean { return voiceBackendUsesDaemon(this.options.backend?.() ?? "auto"); }
  /** Wartość spoza listy (getter bez typów) → `pl`; do argv trafia wyłącznie `pl` albo `en`. */
  private language(): Language { return this.options.language?.() === "en" ? "en" : "pl"; }
  /** Jedna sonda trzech plików na AVAILABLE_TTL_MS; atrapa `run` bez `probe` = wszystkie obecne. */
  private files(): Readonly<VoiceFiles> {
    if (this.options.run && !this.options.probe) return ALL_FILES;
    const now = (this.options.now ?? Date.now)();
    if (now - this.filesAt < AVAILABLE_TTL_MS) return this.filesValue;
    const probe = this.options.probe ?? probeVoiceFile;
    this.filesValue = { whisper: probe(this.whisper, "exec"), model: probe(this.model, "read"), ffmpeg: probe(this.ffmpeg, "exec") };
    this.filesAt = now;
    return this.filesValue;
  }

  private run(bin: string, args: string[], timeout: number, signal: AbortSignal): Promise<void> {
    if (signal.aborted) return Promise.reject(new CommanderVoiceError(499, "Transkrypcja anulowana."));
    if (this.options.run) return this.options.run(bin, args, timeout, signal);
    return new Promise((resolve, reject) => {
      let failure: Error | null = null;
      const child = execFile(bin, args, { timeout, signal, killSignal: "SIGKILL", maxBuffer: 64 * 1024, windowsHide: true }, (error) => { failure = error; });
      // Abort can call execFile's callback before the process has exited. Wait
      // for close so cleanup cannot race a subprocess still writing its output.
      child.once("close", () => failure ? reject(failure) : resolve());
      child.stdin?.on("error", () => {});
      child.stdin?.end();
    });
  }
}
