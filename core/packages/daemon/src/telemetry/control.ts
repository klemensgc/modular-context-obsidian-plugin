/** Stan telemetrii w usłudze: ramki od aplikacji (pamięć procesu) + pliki i zmienne czytane przy każdej decyzji.
 *  Nie otwiera żadnego połączenia; nadawca (osobny moduł) pyta `decision()` przed każdą wysyłką.
 *
 *  Zatrzask: każde wyłączenie zobaczone przez usługę (pojawienie się pliku blokady, `enabled: false` w pliku stanu
 *  z identyfikatorem, którego usługa jeszcze nie widziała) dostaje identyfikator i zamyka bramkę, także po usunięciu
 *  pliku albo przepisaniu go na `enabled: true`. Zanim status pokaże zatrzask, wyłączenie leży już w pliku stanu
 *  (`enabled: false` z tym identyfikatorem), więc przeżywa restart usługi. Zatrzask zdejmuje wyłącznie ramka
 *  aplikacji, która przechodzi z `enabled: false` na `enabled: true` i potwierdza (`offAck`) właśnie ten identyfikator:
 *  gest człowieka, który to wyłączenie widział. Wyłączenie zobaczone po tym, co człowiek widział, ma nowy
 *  identyfikator i wygrywa z gestem. `status().offSeen` z `offId` mówi aplikacji, że ma zapisać wyłączenie u siebie. */
import { decide, envOff, type AppSwitch, type Channel, type GateDecision, type RemoteLimits } from "./gate";
import { SCHEMA } from "./schema";
import { parseTelemetryKeyFrame, parseTelemetryStateFrame, TelemetrySeal } from "./seal";
import { clearOff, ensureInstallId, lockFilePresent, newOffId, readFileState, readInstallId, resetInstallId, writeOff, type TelemetryFiles } from "./state";

type LogFn = (event: string, fields?: Record<string, string | number | boolean | null>) => void;

export interface TelemetryControlOptions {
  files: TelemetryFiles;
  env: Record<string, string | undefined>;
  /** Token projektu z budowy; pusty = nadawca nie powstaje. */
  token: string;
  channel: Channel;
  devToken?: boolean;
  sandbox: boolean;
  /** Wymagana wersja informacji; domyślnie `notice_version` ze schematu. */
  noticeVersionRequired?: number;
  log?: LogFn;
}

export interface TelemetryStatus {
  errors: GateDecision["errors"];
  usage: GateDecision["usage"];
  installId: string | null;
  envVar: string | null;
  appFrame: boolean;
  /** Wyłączenie widziane w tym życiu procesu: aplikacja zapisuje je u siebie na stałe. */
  offSeen: boolean;
  /** Identyfikator tego wyłączenia (null bez zatrzasku); gest „włącz” potwierdza go w ramce (`offAck`). */
  offId: string | null;
}

export class TelemetryControl {
  readonly seal = new TelemetrySeal();
  private app: AppSwitch | null = null;
  private lastN = -1;
  private remote: RemoteLimits | null = null;
  private offSeen = false;
  private offId: string | null = null;
  /** Wyłączenie widziane, ale niezapisane w pliku stanu (błąd zapisu): zapis jest ponawiany przy każdej decyzji. */
  private offUnsaved = false;
  /** Zatrzask pochodzi z ramki aplikacji (jej identyfikator), a nie z pliku blokady ani pliku stanu. */
  private offFromApp = false;
  /** Plik blokady przy poprzedniej decyzji (nowe wyłączenie = jego pojawienie się). */
  private lockSeen = false;
  /** Identyfikator wyłączenia z pliku stanu przy poprzedniej decyzji; undefined = plik nie wyłączał. */
  private fileOffSeen: string | null | undefined = undefined;
  private readonly log: LogFn;

  constructor(private readonly opts: TelemetryControlOptions) {
    this.log = opts.log ?? (() => undefined);
    this.decision();
  }

  /** Ramka `telemetry.state` (po `remote.hello`). Zły kształt i stare `n` są pomijane. */
  acceptStateFrame(raw: Record<string, unknown>): boolean {
    const f = parseTelemetryStateFrame(raw);
    if (!f || f.n <= this.lastN) { this.log("tel.frame.ignored", { kind: "state" }); return false; }
    this.lastN = f.n;
    let ackOk = this.offSeen && this.app?.enabled === false && f.enabled && f.offAck !== null && f.offAck === this.offId;
    if (ackOk && this.offFromApp && !clearOff(this.opts.files, f.offAck!)) {
      // Wpisu z tym identyfikatorem nie da się zdjąć z pliku: wyłączenie zostaje pod nowym identyfikatorem, więc
      // aplikacja widzi je jako nowe i pokazuje „off” zamiast przełącznika, który nic nie otworzył.
      this.offId = newOffId();
      this.offUnsaved = true;
      this.log("tel.off.clear-failed");
      ackOk = false;
    }
    if (ackOk) {
      // Wyłączenie z ramki aplikacji usługa zapisała w pliku sama; aplikacja mogła go jeszcze nie widzieć, gdy gest
      // „włącz” przyszedł tuż po „wyłącz”. Wpis z tym identyfikatorem zdejmuje więc usługa (zdjęte wyżej; inny wpis
      // zostaje i wygrywa). Wpis po każdym innym wyłączeniu zdejmuje aplikacja, która go widziała.
      this.offSeen = false;
      this.offFromApp = false;
      this.offId = null;
      this.offUnsaved = false;
      // Po zdjęciu zatrzasku blokada albo `enabled: false`, które leżą w tej chwili, są nowym wyłączeniem: decyzja
      // zaraz niżej zatrzaśnie je i zapisze (blokada założona ponownie bez decyzji pomiędzy nie może zginąć).
      this.lockSeen = false;
      this.fileOffSeen = undefined;
    }
    this.app = { enabled: f.enabled, noticeShown: f.noticeShown, noticeVersion: f.noticeVersion, usage: f.usage };
    this.log("tel.frame.state", { enabled: f.enabled, notice: f.noticeShown, noticeVersion: f.noticeVersion });
    if (!f.enabled && f.offId !== null && !this.offSeen && !readFileState(this.opts.files).off) {
      // Wyłączenie zapisane w aplikacji (ramka z identyfikatorem) trafia do pliku stanu jak każde inne: instalator
      // i aktualizator czytają tylko plik. Ramka bez identyfikatora (pusty pęk, zmienna środowiska) nie jest
      // decyzją człowieka: zamyka bramkę, ale nie nadpisuje wyboru z instalatora. Zdejmuje je ten sam gest „włącz”
      // z potwierdzeniem identyfikatora co resztę wyłączeń.
      this.offSeen = true;
      this.offId = f.offId;
      this.offFromApp = true;
      this.offUnsaved = true;
      this.log("tel.off.seen", { source: "app" });
    }
    this.decision();
    return true;
  }

  /** Ramka `telemetry.key` (raz na życie procesu). Treść klucza nigdy nie trafia do logu. */
  acceptKeyFrame(raw: Record<string, unknown>): boolean {
    const key = parseTelemetryKeyFrame(raw);
    const ok = !!key && this.seal.setKey(key);
    key?.fill(0);
    this.log(ok ? "tel.frame.key" : "tel.frame.ignored", ok ? {} : { kind: "key" });
    return ok;
  }

  /** Ostatnia przyjęta ramka stanu aplikacji (kopia; null = jeszcze żadnej). Przyczyna odmowy zgłoszenia agenta. */
  appFrame(): AppSwitch | null { return this.app ? { ...this.app } : null; }

  /** Ograniczenia ze zdalnej konfiguracji (pobierane tylko przy otwartej bramce). Umieją tylko zamykać. */
  setRemoteLimits(r: RemoteLimits | null): void { this.remote = r; }

  decision(): GateDecision {
    const lockFile = lockFilePresent(this.opts.files);
    const file = readFileState(this.opts.files);
    const fileOff = file.off;
    const lockNew = lockFile && !this.lockSeen;
    const fileNew = fileOff && (this.fileOffSeen === undefined || file.offId !== this.fileOffSeen);
    this.lockSeen = lockFile;
    this.fileOffSeen = fileOff ? file.offId : undefined;
    if (lockNew || fileNew) {
      // Wyłączenie z pliku stanu z identyfikatorem (polecenie, trasa) zachowuje go; każde inne dostaje nowy.
      const id = !lockNew && file.offId !== null ? file.offId : newOffId();
      this.offSeen = true;
      this.offId = id;
      this.offFromApp = false;
      this.offUnsaved = file.offId !== id;
      this.log("tel.off.seen", { source: lockNew ? "lock-file" : "file-off" });
    }
    if (this.offSeen && this.offUnsaved) this.persistOff();
    return decide({
      token: this.opts.token, channel: this.opts.channel, devToken: !!this.opts.devToken, sandbox: this.opts.sandbox,
      lockFile, envOff: envOff(this.opts.env) !== null, fileOff, offSeen: this.offSeen, remote: this.remote, app: this.app,
      noticeVersionRequired: this.opts.noticeVersionRequired ?? SCHEMA.notice_version,
    });
  }

  /** Zapis zatrzasku w pliku stanu (`enabled: false` z jego identyfikatorem), zanim status go pokaże. Błąd zapisu
   *  zostawia zatrzask w pamięci i ponawia zapis przy następnej decyzji. */
  private persistOff(): void {
    try {
      writeOff(this.opts.files, this.offId!);
      this.offUnsaved = false;
      this.fileOffSeen = this.offId;
    } catch {
      this.log("tel.off.save-failed");
    }
  }

  /** Identyfikator do wysyłki: istnieje dla nadawcy wyłącznie przy otwartej bramce. Przy zamkniętej bramce
   *  null, także gdy plik z dawnym identyfikatorem leży na dysku: zgłoszenie przy wyłączonym przełączniku
   *  nie może go użyć. Do pokazania w Ustawieniach służy `status().installId`. */
  installId(): string | null {
    return this.decision().installIdAllowed ? ensureInstallId(this.opts.files, true) : null;
  }

  /** Reset identyfikatora (trasa tylko dla aplikacji). */
  resetInstallId(): string | null {
    return resetInstallId(this.opts.files, this.decision().installIdAllowed);
  }

  status(): TelemetryStatus {
    const d = this.decision();
    return { errors: d.errors, usage: d.usage, installId: readInstallId(this.opts.files), envVar: envOff(this.opts.env), appFrame: this.app !== null, offSeen: this.offSeen, offId: this.offSeen ? this.offId : null };
  }

  close(): void { this.seal.wipe(); this.app = null; }
}
