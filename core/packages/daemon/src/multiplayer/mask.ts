/** Multiplayer: secret masking for anything that leaves or enters this Mac. `maskSecrets` reads at most 64 KB, while
 *  an attachment may have 256 KB, so long text is masked in windows that end on whitespace (a secret token has none)
 *  within the last 512 characters; only a 512-character run without whitespace is cut hard. */
import { MASK_INPUT_MAX, maskSecrets } from "../remote/secret-mask";

export const MASK_WINDOW = MASK_INPUT_MAX;
export const MASK_OVERLAP = 512;

export interface PeerMask { text: string; hits: number; strong: number }

export function maskForPeer(raw: string, window: number = MASK_WINDOW): PeerMask {
  if (raw.length <= window) return maskSecrets(raw);
  let out = "";
  let hits = 0;
  let strong = 0;
  let i = 0;
  while (i < raw.length) {
    let end = Math.min(raw.length, i + window);
    if (end < raw.length) {
      const tail = raw.slice(Math.max(i, end - MASK_OVERLAP), end);
      const ws = Math.max(tail.lastIndexOf(" "), tail.lastIndexOf("\n"), tail.lastIndexOf("\t"));
      if (ws >= 0) end = end - tail.length + ws + 1;
    }
    const r = maskSecrets(raw.slice(i, end));
    out += r.text;
    hits += r.hits;
    strong += r.strong;
    i = end;
  }
  return { text: out, hits, strong };
}
