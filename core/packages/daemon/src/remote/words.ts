/** WP-REMOTE (plan §6 „Logowanie passkeyem”, §5.3 `pending[].words`): kod porównania nowego urządzenia.
 *  Dwa słowa ze stałej listy 256 neutralnych słów angielskich (indeksy = bajty 0 i 1 z
 *  SHA-256(pendingId ‖ x‖y klucza signPub)) i dwie cyfry (uint16be(bajty 2..3) mod 100): „amber · fox · 42”.
 *  Ten sam napis dostaje telefon (odpowiedź 202) i aplikacja (`sync` → `pending`). Lista jest częścią kontraktu:
 *  jej zmiana zmienia kody — nie przestawiać, nie podmieniać słów. */
import { createHash } from "node:crypto";
import type { JwkP256 } from "./state-schema";

export const WORDS: readonly string[] = Object.freeze([
  "acorn", "amber", "anchor", "apple", "apron", "arch", "arrow", "aspen", "atlas", "attic", "autumn", "badge",
  "bagel", "bamboo", "banjo", "barley", "basil", "basket", "beacon", "bean", "beaver", "bell", "berry", "birch",
  "biscuit", "blanket", "bloom", "boat", "bonnet", "border", "bottle", "boulder", "bow", "branch", "bread", "breeze",
  "brick", "bridge", "brook", "broom", "bubble", "bucket", "bud", "bugle", "bundle", "butter", "button", "cabin",
  "cactus", "cake", "camel", "candle", "canoe", "canyon", "cape", "carpet", "carrot", "castle", "cedar", "cello",
  "chalk", "cherry", "chess", "chimney", "cider", "cinnamon", "circle", "citrus", "clay", "cliff", "clock", "cloud",
  "clover", "coast", "cobalt", "cocoa", "comet", "compass", "copper", "coral", "cotton", "cradle", "crane", "crayon",
  "creek", "cricket", "crystal", "cup", "daisy", "delta", "desert", "dew", "dial", "dolphin", "domino", "door",
  "dove", "drum", "dune", "eagle", "easel", "echo", "elm", "ember", "falcon", "feather", "fern", "fiddle",
  "field", "fig", "finch", "flag", "flame", "flint", "flute", "fog", "forest", "fossil", "fox", "frost",
  "garden", "garnet", "gate", "gecko", "ginger", "glacier", "globe", "glove", "goose", "grape", "gravel", "grove",
  "guitar", "gull", "harbor", "harp", "hazel", "heron", "hill", "hive", "honey", "horizon", "iris", "island",
  "ivory", "ivy", "jade", "jar", "jelly", "kayak", "kettle", "kite", "koala", "ladder", "lagoon", "lake",
  "lamp", "lantern", "lark", "lava", "leaf", "lemon", "lily", "linen", "lotus", "lynx", "magnet", "maple",
  "marble", "meadow", "melon", "mint", "mirror", "mist", "moon", "moss", "mountain", "nectar", "nest", "nutmeg",
  "oak", "oasis", "ocean", "olive", "onion", "opal", "orbit", "orchid", "otter", "owl", "paddle", "palm",
  "panda", "paper", "parrot", "peach", "pearl", "pebble", "pepper", "piano", "pine", "planet", "plum", "pond",
  "poppy", "prairie", "quartz", "quill", "rabbit", "raft", "rain", "raven", "reed", "ribbon", "ridge", "river",
  "robin", "rocket", "rose", "ruby", "saddle", "sage", "sail", "salmon", "sand", "satin", "shell", "silver",
  "sky", "slate", "snow", "sparrow", "spruce", "star", "stone", "straw", "stream", "sugar", "summit", "sun",
  "swan", "thistle", "thunder", "tide", "tiger", "timber", "topaz", "tulip", "tundra", "valley", "velvet", "violet",
  "walnut", "whale", "willow", "wind",
]);

export const WORDS_SEP = " · ";

/** Kod `words` dla oczekującego urządzenia. */
export function pendingWords(pendingId: string, signPub: Pick<JwkP256, "x" | "y">): string {
  const h = createHash("sha256")
    .update(Buffer.from(pendingId, "utf8"))
    .update(Buffer.from(signPub.x, "base64url"))
    .update(Buffer.from(signPub.y, "base64url"))
    .digest();
  const digits = String(h.readUInt16BE(2) % 100).padStart(2, "0");
  return [WORDS[h[0]], WORDS[h[1]], digits].join(WORDS_SEP);
}
