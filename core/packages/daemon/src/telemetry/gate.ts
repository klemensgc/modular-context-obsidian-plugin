/** Bramka telemetrii: jedyny punkt decyzji, czysta funkcja bez wejścia-wyjścia.
 *
 *  Wejście: bezpieczniki budowy (token, kanał, piaskownica), wyłączniki od użytkownika w kolejności
 *  (plik blokady → zmienne → wybór w pliku stanu → zdalna konfiguracja → przełącznik z ramki aplikacji)
 *  i to, czy informacja została pokazana w wersji nie starszej niż wymagana przez schemat. Wynik osobno dla `errors` i `usage`: model zgody można zmienić
 *  jedną stałą (`CONSENT_MODEL`), bez przebudowy reszty.
 *
 *  Zasada: każdy wyłącznik umie tylko zamykać. Stan „włączone” przychodzi wyłącznie ramką
 *  `telemetry.state` od aplikacji, w tym życiu procesu; bez niej bramka jest zamknięta. Raporty są domyślnie włączone:
 *  aplikacja przysyła „włączone”, gdy nikt nie wyłączył, i „informacja pokazana” od chwili, gdy informacja stanęła na
 *  ekranie (zapis w pęku kluczy albo w pliku stanu); usługa podejmuje z ramki tę samą decyzję co aplikacja. */

export type Stream = "errors" | "usage";
export type Channel = "stable" | "candidate" | "dev" | "other";

/** `notice`: jeden przełącznik na błędy i użycie, informacja pokazana przed pierwszą wysyłką.
 *  `notice-errors-ask-usage`: błędy jak wyżej, użycie dopiero po jawnym „tak” (`usage: true` w ramce). */
export type ConsentModel = "notice" | "notice-errors-ask-usage";
export const CONSENT_MODEL: ConsentModel = "notice";

/** Powody w kolejności sprawdzania; pierwszy pasujący wygrywa. */
export const GATE_REASONS = [
  "token-empty", "channel", "sandbox", "lock-file", "env", "file-off", "off-seen", "remote-off",
  "no-app-frame", "app-off", "notice-not-shown", "usage-not-asked", "open",
] as const;
export type GateReason = typeof GATE_REASONS[number];

/** Zdalna konfiguracja: same ograniczenia. Pole nieobecne = brak ograniczenia, nigdy „włącz”. */
export interface RemoteLimits { disableAll?: boolean; disableErrors?: boolean; disableUsage?: boolean }

/** Stan z ramki aplikacji (pamięć procesu). `usage` ma znaczenie tylko w modelu `notice-errors-ask-usage`.
 *  `noticeVersion`: wersja informacji, którą człowiek zobaczył. */
export interface AppSwitch { enabled: boolean; noticeShown: boolean; noticeVersion: number; usage: boolean | null }

export interface GateInput {
  token: string;
  channel: Channel;
  /** Kanał `dev` wysyła tylko z jawnie podanym tokenem projektu deweloperskiego. */
  devToken: boolean;
  /** Katalog usługi z `MC_DOCK_DIR` bez atrapy serwera: nadawca fizycznie wyłączony. */
  sandbox: boolean;
  lockFile: boolean;
  envOff: boolean;
  /** `enabled: false` w pliku stanu (instalator, `dockd telemetry off`). */
  fileOff: boolean;
  /** Plik blokady albo `enabled: false` widziane wcześniej w tym życiu procesu. Zostaje po usunięciu pliku;
   *  zdejmuje je tylko ramka aplikacji po geście (patrz `TelemetryControl`). */
  offSeen: boolean;
  remote: RemoteLimits | null;
  app: AppSwitch | null;
  /** Wersja informacji wymagana przez schemat (`notice_version`). Nowa klasa danych ją podbija i wtedy
   *  informacja pokazana w starszej wersji nie otwiera niczego, dopóki aplikacja nie pokaże nowej. */
  noticeVersionRequired: number;
  model?: ConsentModel;
}

export interface StreamDecision { open: boolean; reason: GateReason }
export interface GateDecision {
  errors: StreamDecision;
  usage: StreamDecision;
  /** Identyfikator instalacji wolno utworzyć tylko wtedy, gdy któryś strumień jest otwarty. */
  installIdAllowed: boolean;
}

function closedBefore(i: GateInput): GateReason | null {
  if (!i.token) return "token-empty";
  if (i.channel === "other" || (i.channel === "dev" && !i.devToken)) return "channel";
  if (i.sandbox) return "sandbox";
  if (i.lockFile) return "lock-file";
  if (i.envOff) return "env";
  if (i.fileOff) return "file-off";
  if (i.offSeen) return "off-seen";
  if (i.remote?.disableAll) return "remote-off";
  return null;
}

function stream(i: GateInput, s: Stream, common: GateReason | null): StreamDecision {
  const shut = (reason: GateReason): StreamDecision => ({ open: false, reason });
  if (common) return shut(common);
  if (s === "errors" && i.remote?.disableErrors) return shut("remote-off");
  if (s === "usage" && i.remote?.disableUsage) return shut("remote-off");
  if (!i.app) return shut("no-app-frame");
  if (i.app.enabled !== true) return shut("app-off");
  if (i.app.noticeShown !== true) return shut("notice-not-shown");
  // Porównanie zapisane tak, by brak liczby po którejkolwiek stronie (NaN) zamykał.
  if (!(i.app.noticeVersion >= i.noticeVersionRequired)) return shut("notice-not-shown");
  if (s === "usage" && (i.model ?? CONSENT_MODEL) === "notice-errors-ask-usage" && i.app.usage !== true) return shut("usage-not-asked");
  return { open: true, reason: "open" };
}

export function decide(i: GateInput): GateDecision {
  const common = closedBefore(i);
  const errors = stream(i, "errors", common);
  const usage = stream(i, "usage", common);
  return { errors, usage, installIdAllowed: errors.open || usage.open };
}

/** Wartości zmiennych środowiskowych. `MO_TELEMETRY`: `0 false off no disabled` wyłączają.
 *  `MODULAROS_TELEMETRY_DISABLED` i `DO_NOT_TRACK`: wyłącza każda wartość poza pustą, `0` i `false`.
 *  Żadna wartość niczego nie włącza. */
export const ENV_OFF_VARS = ["MO_TELEMETRY", "MODULAROS_TELEMETRY_DISABLED", "DO_NOT_TRACK"] as const;

export function envVarOff(name: typeof ENV_OFF_VARS[number], raw: string | undefined): boolean {
  const v = (raw ?? "").trim().toLowerCase();
  if (name === "MO_TELEMETRY") return ["0", "false", "off", "no", "disabled"].includes(v);
  return v !== "" && v !== "0" && v !== "false";
}

/** Pierwsza zmienna, która wyłącza, albo null. */
export function envOff(env: Record<string, string | undefined>): typeof ENV_OFF_VARS[number] | null {
  for (const n of ENV_OFF_VARS) if (envVarOff(n, env[n])) return n;
  return null;
}
