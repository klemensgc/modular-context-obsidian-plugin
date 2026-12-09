/** Ścieżka awaryjna demona: nieobsłużony wyjątek albo odrzucenie → jedna linia w logu, drugi wiersz do kolejki
 *  telemetrii (synchronicznie, bez sieci; sama klasa i oczyszczone ramki, wysyłka po restarcie), usunięcie locka
 *  i gniazda, exit 1 (launchd z KeepAlive{SuccessfulExit:false} restartuje).
 *  JEDYNE miejsce nowego kodu z synchronicznym fs (appendFileSync/unlinkSync): po wyjątku
 *  pętla zdarzeń może już nie dowieźć zapisu asynchronicznego. Wpis w ALLOWED w proc-table.test.ts. */
import { appendFileSync, unlinkSync } from "node:fs";
import { formatLogLine } from "./logger";
import { errorClass } from "./logger";

export interface FatalTargets {
  log: string;
  /** Pliki do usunięcia (lock, gniazdo) — tylko te, które ten proces posiada. */
  owned: () => string[];
  exit?: (code: number) => void;
  /** Zapis do kolejki telemetrii (synchroniczny, nie rzuca); null = telemetria jeszcze nie istnieje. */
  telemetry?: () => ((kind: string, error: unknown) => void) | null;
}

export function installFatalHandlers(t: FatalTargets): () => void {
  let fired = false;
  const die = (kind: string, e: unknown) => {
    if (fired) return;
    fired = true;
    try { appendFileSync(t.log, formatLogLine(new Date(), "fatal", { kind, error: errorClass(e) }), { mode: 0o600 }); } catch {}
    try { t.telemetry?.()?.(kind, e); } catch {}
    for (const f of t.owned()) { try { unlinkSync(f); } catch {} }
    (t.exit ?? ((c: number) => process.exit(c)))(1);
  };
  const onException = (e: unknown) => die("uncaughtException", e);
  const onRejection = (e: unknown) => die("unhandledRejection", e);
  process.on("uncaughtException", onException);
  process.on("unhandledRejection", onRejection);
  return () => {
    process.off("uncaughtException", onException);
    process.off("unhandledRejection", onRejection);
  };
}
