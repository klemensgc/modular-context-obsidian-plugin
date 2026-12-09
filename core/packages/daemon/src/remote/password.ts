/** WP-REMOTE (plan §6, §5.4): weryfikator hasła ustawianego na Macu. PBKDF2-HMAC-SHA256, wynik 32 B, hasło jako
 *  bajty UTF-8 po normalizacji NFC, bez przycinania. Usługa tylko sprawdza (asynchroniczny `crypto.pbkdf2`,
 *  porównanie `timingSafeEqual`); weryfikator liczy i zapisuje aplikacja. Hasła nie logujemy nigdzie. */
import { pbkdf2, pbkdf2Sync, timingSafeEqual } from "node:crypto";
import type { RemotePassword } from "./state-schema";

export const PASSWORD_ITER = 600_000;
export const PASSWORD_MAX_CHARS = 1024;

/** Bajty hasła: NFC → UTF-8. */
export function passwordBytes(password: string): Buffer {
  return Buffer.from(password.normalize("NFC"), "utf8");
}

/** Synchronicznie (testy, wektory). */
export function derivePasswordSync(password: string, salt: Buffer, iter = PASSWORD_ITER): Buffer {
  return pbkdf2Sync(passwordBytes(password), salt, iter, 32, "sha256");
}

export function derivePassword(password: string, salt: Buffer, iter = PASSWORD_ITER): Promise<Buffer> {
  return new Promise((resolve, reject) => pbkdf2(passwordBytes(password), salt, iter, 32, "sha256", (e, k) => (e ? reject(e) : resolve(k))));
}

/** true tylko przy zgodnym weryfikatorze; zły typ albo za długie hasło = false (bez liczenia). */
export async function verifyPassword(password: unknown, rec: RemotePassword): Promise<boolean> {
  if (typeof password !== "string" || !password || password.length > PASSWORD_MAX_CHARS) return false;
  const want = Buffer.from(rec.hash, "base64url");
  const got = await derivePassword(password, Buffer.from(rec.salt, "base64url"), rec.iter);
  return got.length === want.length && timingSafeEqual(got, want);
}
