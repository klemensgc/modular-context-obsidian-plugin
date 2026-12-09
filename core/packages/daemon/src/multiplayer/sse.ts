/** Multiplayer, live view: Server-Sent Events with a signature on every event.
 *
 *  A streamed body cannot be bound by one `content-digest`, so each event carries its own ECDSA P-256 signature in
 *  an extra SSE field `sig:` (unknown fields are ignored by standard SSE readers). The signature base chains the
 *  events of one connection:
 *
 *    modularos-peer-v1-stream
 *    nonce=<nonce of the subscribe request>
 *    epoch=<id of the recipient's live buffer>
 *    seq=<0, 1, 2 … within this connection>
 *    prev=<base64url SHA-256 of the previous base, "-" for the first>
 *    data=<base64url SHA-256 of the `data:` bytes>
 *
 *  The request nonce binds the stream to the sender's own signed request (no replay of another stream), `seq` and
 *  `prev` rule out inserted, reordered or removed events, `data` binds the payload. Any failure is a network error
 *  for the sender (it reconnects), never content. Pure functions plus an incremental parser with a line limit. */
import { verifyP256 } from "../remote/envelope";
import type { JwkP256 } from "../remote/state-schema";
import { LIVE_EVENT_BYTES_MAX, SIG_TAG_STREAM } from "./constants";
import { b64url, sha256, type SignerLike } from "./signature";

export const EPOCH_RE = /^[A-Za-z0-9_-]{8,32}$/;

export interface StreamLink { nonce: string; epoch: string; seq: number; prev: string; data: Buffer }

export function streamBase(l: StreamLink): string {
  return [SIG_TAG_STREAM, `nonce=${l.nonce}`, `epoch=${l.epoch}`, `seq=${l.seq}`, `prev=${l.prev}`, `data=${b64url(sha256(l.data))}`].join("\n");
}

/** Server side: signs events of one connection in order. */
export class StreamSigner {
  private seq = 0;
  private prev = "-";
  constructor(private readonly signer: SignerLike, private readonly nonce: string, readonly epoch: string) {}

  /** One SSE event (`id`, `data`, `sig`), ready to write. `data` must be one line of JSON. */
  async event(json: unknown): Promise<string> {
    const data = JSON.stringify(json);
    const bytes = Buffer.from(data, "utf8");
    const base = streamBase({ nonce: this.nonce, epoch: this.epoch, seq: this.seq, prev: this.prev, data: bytes });
    const sig = Buffer.from(await this.signer.sign(Buffer.from(base, "utf8")));
    const out = `id: ${this.epoch}.${this.seq}\ndata: ${data}\nsig: ${b64url(sig)}\n\n`;
    this.prev = b64url(sha256(base));
    this.seq++;
    return out;
  }
}

export interface SseEvent { id: string | null; data: string; sig: string | null }

/** Incremental SSE reader (WHATWG event-stream subset): `field: value` lines, comments (`:`), blank line ends an
 *  event. A line longer than `maxLine` bytes is an error (the sender drops the connection). */
export class SseParser {
  private buf = "";
  private cur: { id: string | null; data: string[]; sig: string | null } = { id: null, data: [], sig: null };
  /** Bytes or comments seen (heartbeats keep the connection alive). */
  activity = 0;
  constructor(private readonly maxLine = LIVE_EVENT_BYTES_MAX) {}

  feed(chunk: Buffer | string): SseEvent[] | "too-large" {
    this.activity++;
    this.buf += typeof chunk === "string" ? chunk : chunk.toString("utf8");
    const out: SseEvent[] = [];
    for (;;) {
      const nl = this.buf.search(/\r\n|\n|\r/);
      if (nl === -1) break;
      const line = this.buf.slice(0, nl);
      const sepLen = this.buf.startsWith("\r\n", nl) ? 2 : 1;
      this.buf = this.buf.slice(nl + sepLen);
      if (Buffer.byteLength(line) > this.maxLine) return "too-large";
      if (line === "") {
        if (this.cur.data.length) out.push({ id: this.cur.id, data: this.cur.data.join("\n"), sig: this.cur.sig });
        this.cur = { id: null, data: [], sig: null };
        continue;
      }
      if (line.startsWith(":")) continue;
      const c = line.indexOf(":");
      const field = c === -1 ? line : line.slice(0, c);
      let value = c === -1 ? "" : line.slice(c + 1);
      if (value.startsWith(" ")) value = value.slice(1);
      if (field === "data") this.cur.data.push(value);
      else if (field === "id") this.cur.id = value;
      else if (field === "sig") this.cur.sig = value;
    }
    if (Buffer.byteLength(this.buf) > this.maxLine) return "too-large";
    return out;
  }
}

export type StreamCheck = { ok: true; json: unknown; epoch: string } | { ok: false; why: "unsigned" | "bad-id" | "bad-signature" | "bad-json" | "epoch" };

/** Sender side: verifies events of one connection in order with the pinned key and the own request nonce. */
export class StreamVerifier {
  private seq = 0;
  private prev = "-";
  private epoch: string | null = null;
  constructor(private readonly key: JwkP256, private readonly nonce: string) {}

  check(ev: SseEvent): StreamCheck {
    if (!ev.sig || !/^[A-Za-z0-9_-]{80,100}$/.test(ev.sig)) return { ok: false, why: "unsigned" };
    const m = /^([A-Za-z0-9_-]{8,32})\.(\d{1,9})$/.exec(ev.id ?? "");
    if (!m || Number(m[2]) !== this.seq) return { ok: false, why: "bad-id" };
    if (this.epoch !== null && m[1] !== this.epoch) return { ok: false, why: "epoch" };
    const data = Buffer.from(ev.data, "utf8");
    const base = streamBase({ nonce: this.nonce, epoch: m[1], seq: this.seq, prev: this.prev, data });
    if (!verifyP256(this.key, base, ev.sig)) return { ok: false, why: "bad-signature" };
    let json: unknown;
    try { json = JSON.parse(ev.data); } catch { return { ok: false, why: "bad-json" }; }
    this.epoch = m[1];
    this.prev = b64url(sha256(base));
    this.seq++;
    return { ok: true, json, epoch: m[1] };
  }
}
