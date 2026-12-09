// Konta Google w dodatku: każdy vault ma własny indeks, katalog kont i konto domyślne dla narzędzi MCP;
// „Connected” dopiero, gdy narzędzia przyjmą konto (także po odnowieniu tokenu); Reconnect niczego nie
// zmienia, dopóki Google nie potwierdzi nowego logowania wybranego konta.
// Wszystko na atrapach: HOME w katalogu tymczasowym, safeStorage bez pęku kluczy, przeglądarka i endpointy
// Google podstawione (pętla zwrotna 127.0.0.1 to prawdziwy serwer dodatku, fetch nie wychodzi do sieci).
import { after, test } from "node:test";
import assert from "node:assert/strict";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { execFileSync } from "node:child_process";
import { request } from "node:http";
import { join } from "node:path";
import { tmpdir } from "node:os";

const home = mkdtempSync(join(tmpdir(), "mc-gvault-"));
process.env.HOME = home; // SIDECAR_DIR liczy się z homedir() przy pierwszym imporcie modułu (niżej, dynamicznie)
after(() => rmSync(home, { recursive: true, force: true }));
const logger: any = { debug() {}, info() {}, warn() {}, error() {} };

// ---------- atrapy: electron (safeStorage + przeglądarka), obsidian (Modal, Notice, Setting), fetch ----------

type BrowserMode = { kind: "approve"; email: string } | { kind: "deny" } | { kind: "no-browser" };
let browser: BrowserMode = { kind: "deny" };
const openedUrls: string[] = [];
const tokenRequests: URLSearchParams[] = [];
let issued = 0;

function hitCallback(url: string): void {
  const req = request(url, { method: "GET" }, (res) => res.resume());
  req.on("error", () => undefined);
  req.end();
}

const fakeElectron = {
  safeStorage: {
    isEncryptionAvailable: () => true,
    encryptString: (s: string) => Buffer.from("ENC:" + s),
    decryptString: (b: Buffer) => b.toString().slice(4),
  },
  shell: {
    openExternal: async (url: string) => {
      openedUrls.push(url);
      if (browser.kind === "no-browser") throw new Error("no browser");
      const u = new URL(url);
      const redirect = u.searchParams.get("redirect_uri")!;
      const state = u.searchParams.get("state")!;
      const q = browser.kind === "approve" ? `code=c${++issued}&state=${state}` : `error=access_denied&state=${state}`;
      // Google odpowiada po chwili — dodatek czeka na kod dopiero po otwarciu przeglądarki.
      setTimeout(() => hitCallback(`${redirect}?${q}`), 30);
    },
  },
};

let notices: string[] = [];

class FakeEl {
  children: FakeEl[] = [];
  cls = new Set<string>();
  text = "";
  attrs: Record<string, string> = {};
  listeners: Record<string, Array<() => void>> = {};
  type = "";
  value = "";
  constructor(public tag = "div") {}
  set innerHTML(_v: string) {}
  private add(tag: string, o?: { cls?: string; text?: string }): FakeEl {
    const el = new FakeEl(tag);
    if (o?.cls) for (const c of o.cls.split(/\s+/)) if (c) el.cls.add(c);
    if (o?.text) el.text = o.text;
    this.children.push(el);
    return el;
  }
  createDiv(o?: { cls?: string; text?: string }) { return this.add("div", o); }
  createSpan(o?: { cls?: string; text?: string }) { return this.add("span", o); }
  createEl(tag: string, o?: { cls?: string; text?: string }) { return this.add(tag, o); }
  empty() { this.children = []; }
  addClass(c: string) { this.cls.add(c); }
  setText(t: string) { this.text = t; }
  setAttr(k: string, v: string) { this.attrs[k] = v; }
  prepend(_e: unknown) {}
  addEventListener(ev: string, fn: () => void) { (this.listeners[ev] ??= []).push(fn); }
  click() { for (const fn of this.listeners.click ?? []) fn(); }
  all(): FakeEl[] { return [this, ...this.children.flatMap((c) => c.all())]; }
  textAll(): string { return this.all().map((e) => e.text).join(" | "); }
}

const textInputs: Array<{ name: string; onChange: (v: string) => void; value: () => string }> = [];
const fakeObsidian = {
  App: class {},
  Notice: class { constructor(m: string) { notices.push(m); } },
  Modal: class {
    contentEl = new FakeEl();
    constructor(public app: unknown) {}
    open() { void (this as any).onOpen?.(); }
    close() { (this as any).onClose?.(); }
  },
  Setting: class {
    private name = "";
    constructor(public container: FakeEl) {}
    setName(n: string) { this.name = n; return this; }
    addText(cb: (t: any) => void) {
      let handler: (v: string) => void = () => undefined;
      let value = "";
      const t = {
        inputEl: { type: "" },
        setPlaceholder() { return t; },
        setValue(v: string) { value = v; return t; },
        onChange(fn: (v: string) => void) { handler = fn; return t; },
      };
      cb(t);
      textInputs.push({ name: this.name, onChange: (v) => { value = v; handler(v); }, value: () => value });
      return this;
    }
  },
};

// eslint-disable-next-line @typescript-eslint/no-require-imports
const Module = require("node:module");
const origLoad = Module._load;
Module._load = function (req: string, ...rest: unknown[]) {
  if (req === "electron") return fakeElectron;
  if (req === "obsidian") return fakeObsidian;
  return origLoad.call(this, req, ...rest);
};

globalThis.fetch = (async (input: any, init?: any) => {
  const url = String(input);
  const json = (body: unknown, status = 200) =>
    ({ ok: status < 400, status, json: async () => body, text: async () => JSON.stringify(body) }) as any;
  if (url.startsWith("https://oauth2.googleapis.com/token")) {
    const body = new URLSearchParams(String(init?.body ?? ""));
    tokenRequests.push(body);
    const n = ++issued;
    return json({
      access_token: `at-new-${n}`,
      expires_in: 3600,
      scope: "openid email profile",
      token_type: "Bearer",
      ...(body.get("grant_type") === "authorization_code" ? { refresh_token: `rt-new-${n}` } : {}),
    });
  }
  if (url.startsWith("https://www.googleapis.com/oauth2/v2/userinfo")) {
    return json({ email: browser.kind === "approve" ? browser.email : "nobody@example.com", id: "1" });
  }
  throw new Error(`atrapa fetch: nieoczekiwany adres ${url}`);
}) as typeof fetch;

// ---------- pomocnicze ----------

const tok = (email: string, over: Record<string, unknown> = {}) =>
  ({
    accessToken: "at-" + email,
    refreshToken: "rt-" + email,
    expiresAt: Date.now() + 3600_000,
    tokenType: "Bearer",
    accountEmail: email,
    scope: "openid",
    ...over,
  }) as any;
const idx = (email: string, isPrimary: boolean) => ({
  id: email,
  email,
  filename: email.replace("@", "-at-").replace(/\./g, "-"),
  scope: "openid",
  connectedAt: new Date().toISOString(),
  lastRefreshed: new Date().toISOString(),
  isPrimary,
});

async function mods() {
  const sync = await import("./google/mcp-config/mcp-sync");
  const side = await import("./google/mcp-config/credentials-sidecar");
  const { getValidAccessToken } = await import("../../mcp-google/src/auth/token-loader");
  const { parseEnv } = await import("../../mcp-google/src/types");
  assert.ok(side.SIDECAR_DIR.startsWith(home), "test musi pisać w tymczasowym HOME");
  return { sync, side, getValidAccessToken, parseEnv };
}

function serverSrc(): string {
  const src = join(home, "server.js");
  if (!existsSync(src)) writeFileSync(src, "// atrapa serwera");
  return src;
}

function newVault(name: string): string {
  const v = join(home, name);
  mkdirSync(v, { recursive: true });
  return v;
}

const opts = (v: string, client = { clientId: "cid", clientSecret: "sec" }) => ({
  vaultRoot: v,
  sourceServerPath: serverSrc(),
  ...client,
  pluginVersion: "t",
});

async function toolsEnv(v: string) {
  const { parseEnv } = await mods();
  return parseEnv(JSON.parse(readFileSync(join(v, ".mcp.json"), "utf8")).mcpServers["google-workspace"].env);
}

async function toolsAccount(v: string, account?: string): Promise<string> {
  const { getValidAccessToken } = await mods();
  return (await getValidAccessToken(await toolsEnv(v), account, logger)).accountEmail;
}

async function until(cond: () => boolean, what: string, ms = 10_000): Promise<void> {
  const end = Date.now() + ms;
  while (!cond()) {
    if (Date.now() > end) throw new Error(`nie doczekano: ${what}`);
    await new Promise((r) => setTimeout(r, 10));
  }
}

// ---------- konta związane z vaultem ----------

test("dwa vaulty: dodanie, zmiana domyślnego i odłączenie w B nie zmieniają konta A ani nie kasują go", async () => {
  const { sync, side } = await mods();
  const A = newVault("c31-A");
  const B = newVault("c31-B");

  assert.ok(sync.syncConnectedAccount(tok("a@example.com"), opts(A), { accounts: [idx("a@example.com", true)], primary: "a@example.com" }).ok);
  assert.ok(sync.syncConnectedAccount(tok("b@example.com"), opts(B), { accounts: [idx("b@example.com", true)], primary: "b@example.com" }).ok);
  assert.notEqual((await toolsEnv(A)).accountsIndexPath, (await toolsEnv(B)).accountsIndexPath);
  assert.equal(await toolsAccount(A), "a@example.com", "A bez jawnego konta");
  assert.equal(await toolsAccount(A, "a@example.com"), "a@example.com", "A z jawnym kontem");

  // B: drugie konto, zmiana domyślnego, odświeżenie, odłączenie jednego, potem wszystkich
  const bAccounts = [idx("b@example.com", false), idx("b2@example.com", true)];
  assert.ok(sync.syncConnectedAccount(tok("b2@example.com"), opts(B), { accounts: bAccounts, primary: "b2@example.com" }).ok);
  assert.equal(await toolsAccount(B), "b2@example.com");
  assert.ok(sync.syncOnRefresh("b@example.com", tok("b@example.com", { accessToken: "at-b-2" }), opts(B)).ok);
  assert.ok(sync.syncOnDisconnect("b2@example.com", { vaultRoot: B }).ok);
  assert.ok(sync.reconcileMcpSidecar([idx("b@example.com", true)], "b@example.com", { vaultRoot: B }).ok);
  assert.equal(await toolsAccount(A), "a@example.com");
  assert.ok(sync.syncDisconnectAll({ vaultRoot: B }).ok);

  assert.equal(await toolsAccount(A), "a@example.com", "po odłączeniu wszystkiego w B");
  assert.equal(await toolsAccount(A, "a@example.com"), "a@example.com");
  await assert.rejects(toolsAccount(A, "b@example.com"), /ACCOUNT_NOT_FOUND|No account/);
  assert.ok(existsSync(side.accountCredentialsPath(side.vaultSidecarPaths(A), "a@example.com")));
  assert.deepEqual(sync.checkToolsReady(A, "a@example.com"), { ok: true, accountId: "a@example.com" });
});

// ---------- migracja wspólnego indeksu ----------

function writeSharedLayout(side: any, accounts: string[], primary: string | null, client = { clientId: "cid", clientSecret: "sec" }) {
  const shared = side.sharedSidecarPaths();
  mkdirSync(shared.accountsDir, { recursive: true });
  for (const e of accounts) {
    const dir = join(shared.accountsDir, e.replace("@", "-at-").replace(/\./g, "-"));
    mkdirSync(dir, { recursive: true });
    writeFileSync(
      join(dir, "credentials.json"),
      JSON.stringify({
        accountId: e, ...client, refreshToken: "rt-shared-" + e, accessToken: "at-shared-" + e,
        accessTokenExpiresAt: new Date(Date.now() + 3600_000).toISOString(), accountEmail: e, scope: "openid",
        writtenAt: new Date().toISOString(), writtenBy: "plugin-old",
      }),
      { mode: 0o600 },
    );
  }
  writeFileSync(
    shared.indexPath,
    JSON.stringify({ schemaVersion: 1, primaryAccount: primary, accounts: accounts.map((e) => idx(e, e === primary)) }),
  );
}

function writeOldMcpJson(side: any, v: string) {
  writeFileSync(
    join(v, ".mcp.json"),
    JSON.stringify({
      mcpServers: {
        other: { command: "x", args: [] },
        "google-workspace": {
          command: "node",
          args: [side.SERVER_ENTRY],
          env: { MC_ACCOUNTS_DIR: side.SHARED_ACCOUNTS_DIR, MC_ACCOUNTS_INDEX: side.SHARED_ACCOUNTS_INDEX_PATH },
        },
      },
    }),
  );
}

function snapshot(dir: string): string {
  return execFileSync("/bin/sh", ["-c", `cd "${dir}" && find . -type f | sort | xargs cat`]).toString();
}

test("migracja, jeden vault: to samo konto i token co przed aktualizacją; stare pliki nietknięte; drugi przebieg nic nie zmienia", async () => {
  const { sync, side } = await mods();
  const V = newVault("mig-one");
  writeSharedLayout(side, ["solo@example.com"], "solo@example.com");
  writeOldMcpJson(side, V);
  const before = await toolsAccount(V);
  const sharedBefore = snapshot(side.SHARED_ACCOUNTS_DIR) + readFileSync(side.SHARED_ACCOUNTS_INDEX_PATH, "utf8");

  const prep = () =>
    sync.prepareVaultSidecar({
      ...opts(V), accounts: [idx("solo@example.com", true)], primary: "solo@example.com",
      loadTokens: async () => null, updateConfig: "if-present",
    });
  const r1 = await prep();
  assert.deepEqual([r1.ok, r1.missing], [true, []]);
  assert.equal(before, "solo@example.com");
  assert.equal(await toolsAccount(V), "solo@example.com");
  const { getValidAccessToken } = await mods();
  assert.equal((await getValidAccessToken(await toolsEnv(V), undefined, logger)).accessToken, "at-shared-solo@example.com");
  const cfg = JSON.parse(readFileSync(join(V, ".mcp.json"), "utf8"));
  assert.ok(cfg.mcpServers.other, "inne serwery w .mcp.json zostają");
  assert.equal(cfg.mcpServers["google-workspace"].env.MC_ACCOUNTS_DIR, side.vaultSidecarPaths(V).accountsDir);

  const vaultAfter1 = snapshot(side.vaultSidecarPaths(V).accountsDir);
  const r2 = await prep();
  assert.deepEqual([r2.ok, r2.missing], [true, []]);
  assert.equal(snapshot(side.vaultSidecarPaths(V).accountsDir), vaultAfter1, "migracja jest idempotentna");
  assert.equal(snapshot(side.SHARED_ACCOUNTS_DIR) + readFileSync(side.SHARED_ACCOUNTS_INDEX_PATH, "utf8"), sharedBefore);
});

test("migracja, dwa vaulty ze wspólnym indeksem: każdy dostaje swoje konto albo jasną prośbę — nigdy cudzego", async () => {
  const { sync, side } = await mods();
  const A = newVault("mig-A");
  const B = newVault("mig-B");
  // Stan po błędzie: B ustawił swoje konto jako domyślne i usunął konto A ze wspólnego katalogu.
  writeSharedLayout(side, ["mb@example.com", "mc@example.com"], "mb@example.com");
  writeOldMcpJson(side, A);
  writeOldMcpJson(side, B);

  const rb = await sync.prepareVaultSidecar({
    ...opts(B), accounts: [idx("mb@example.com", true)], primary: "mb@example.com",
    loadTokens: async () => null, updateConfig: "if-present",
  });
  assert.deepEqual(rb.missing, []);
  assert.equal(await toolsAccount(B), "mb@example.com");

  // A ma konto ma@ (brak we wspólnym katalogu) i mc@ (jest). Tokeny ma@ bez zapisanego klienta: prośba o wybór.
  const ra = await sync.prepareVaultSidecar({
    ...opts(A), accounts: [idx("ma@example.com", true), idx("mc@example.com", false)], primary: "ma@example.com",
    loadTokens: async (id: string) => (id === "ma@example.com" ? tok("ma@example.com") : null), updateConfig: "if-present",
  });
  assert.ok(ra.ok);
  assert.deepEqual(ra.missing, ["ma@example.com"]);
  await assert.rejects(toolsAccount(A), /TOKEN_MISSING|not found/, "A nie może po cichu użyć cudzego konta");
  assert.equal(await toolsAccount(A, "mc@example.com"), "mc@example.com");
  assert.equal((sync.checkToolsReady(A) as any).ok, false);

  // Tokeny z zapisanym klientem (logowanie po tej poprawce) odtwarzają dane narzędzi bez pytania.
  const rc = await sync.prepareVaultSidecar({
    ...opts(A), accounts: [idx("ma@example.com", true), idx("mc@example.com", false)], primary: "ma@example.com",
    loadTokens: async () => tok("ma@example.com", { oauthClient: { clientId: "byo-id", clientSecret: "byo-sec" } }),
    updateConfig: "if-present",
  });
  assert.deepEqual(rc.missing, []);
  assert.equal(await toolsAccount(A), "ma@example.com");
  assert.equal(await toolsAccount(B), "mb@example.com");
  assert.ok(existsSync(join(side.SHARED_ACCOUNTS_DIR, "mb-at-example-com", "credentials.json")), "wspólne pliki zostają");

  // .mcp.json wskazujący wspólną listę to nie jest gotowość tego vaultu
  writeOldMcpJson(side, A);
  assert.deepEqual(sync.checkToolsReady(A, "mc@example.com"), { ok: false, reason: ".mcp.json points the tools at another account list" });
});

test("migracja: błąd zapisu zostawia stan, przerwany przebieg kończy się przy ponownym starcie", async () => {
  const { sync, side } = await mods();
  const V = newVault("mig-fail");
  writeSharedLayout(side, ["f1@example.com", "f2@example.com"], "f1@example.com");
  writeOldMcpJson(side, V);
  const paths = side.vaultSidecarPaths(V);
  const sharedBefore = snapshot(side.SHARED_ACCOUNTS_DIR);
  const prep = () =>
    sync.prepareVaultSidecar({
      ...opts(V), accounts: [idx("f1@example.com", true), idx("f2@example.com", false)], primary: "f1@example.com",
      loadTokens: async () => null, updateConfig: "if-present",
    });

  // Restart w połowie: pierwsze konto przeniesione, indeks jeszcze nie; po nim został plik tymczasowy.
  assert.equal(side.migrateSharedAccount(paths, "f1@example.com"), "copied");
  writeFileSync(join(paths.accountsDir, "f2-at-example-com.tmp"), "x");
  mkdirSync(join(paths.accountsDir, "f2-at-example-com"), { recursive: true });
  writeFileSync(join(paths.accountsDir, "f2-at-example-com", "credentials.json.tmp"), "urwany zapis");

  // Błąd zapisu: katalog sidecara vaultu tylko do odczytu (indeks nie da się zapisać)
  chmodSync(paths.root, 0o500);
  try {
    const bad = await prep();
    assert.equal(bad.ok, false);
  } finally {
    chmodSync(paths.root, 0o700);
  }
  assert.equal(snapshot(side.SHARED_ACCOUNTS_DIR), sharedBefore, "błąd nie rusza wspólnych plików");

  const ok = await prep();
  assert.deepEqual([ok.ok, ok.missing], [true, []]);
  assert.equal(await toolsAccount(V), "f1@example.com");
  assert.equal(await toolsAccount(V, "f2@example.com"), "f2@example.com");
});

test("pliki z dysku: dowiązanie, potok nazwany i plik ponad limit nie są czytane; .mcp.json nie do odczytu zostaje", async () => {
  const { sync, side } = await mods();
  const V = newVault("disk");
  const paths = side.vaultSidecarPaths(V);
  const shared = side.sharedSidecarPaths();
  const file = (e: string) => join(shared.accountsDir, e.replace("@", "-at-").replace(/\./g, "-"), "credentials.json");
  writeSharedLayout(side, ["real@example.com"], "real@example.com");

  // dowiązanie do cudzych danych udające konto
  mkdirSync(join(shared.accountsDir, "ln-at-example-com"), { recursive: true });
  writeFileSync(join(home, "elsewhere.json"), JSON.stringify({ accountEmail: "ln@example.com", refreshToken: "rt", clientId: "c", clientSecret: "s" }));
  symlinkSync(join(home, "elsewhere.json"), file("ln@example.com"));
  assert.equal(side.migrateSharedAccount(paths, "ln@example.com"), "missing");

  // potok nazwany: odczyt nie może zawiesić dodatku
  mkdirSync(join(shared.accountsDir, "fifo-at-example-com"), { recursive: true });
  execFileSync("mkfifo", [file("fifo@example.com")]);
  assert.equal(side.migrateSharedAccount(paths, "fifo@example.com"), "missing");

  // plik ponad limit (300 KB, limit 256 KB)
  mkdirSync(join(shared.accountsDir, "big-at-example-com"), { recursive: true });
  writeFileSync(file("big@example.com"), JSON.stringify({ accountEmail: "big@example.com", refreshToken: "rt", pad: "x".repeat(300 * 1024) }));
  assert.equal(side.migrateSharedAccount(paths, "big@example.com"), "missing");

  // wspólny plik pod nazwą konta x, ale z e-mailem innego konta: vault nie dostaje cudzego konta pod swoją nazwą
  mkdirSync(join(shared.accountsDir, "x-at-example-com"), { recursive: true });
  writeFileSync(
    file("x@example.com"),
    JSON.stringify({ accountId: "other@example.com", accountEmail: "other@example.com", refreshToken: "rt-other", clientId: "c", clientSecret: "s" }),
  );
  assert.equal(side.migrateSharedAccount(paths, "x@example.com"), "missing");
  assert.equal(side.readAccountCredentials(paths, "x@example.com"), null);

  // .mcp.json: zły JSON i potok nazwany — zapis odmawia, plik użytkownika zostaje bajt w bajt
  writeFileSync(join(V, ".mcp.json"), "{ to nie json");
  const r = sync.syncOnConnect(tok("real@example.com"), opts(V));
  assert.equal(r.ok, false);
  assert.equal(readFileSync(join(V, ".mcp.json"), "utf8"), "{ to nie json");
  const W = newVault("disk-fifo");
  execFileSync("mkfifo", [join(W, ".mcp.json")]);
  assert.equal(sync.syncOnConnect(tok("real@example.com"), opts(W)).ok, false);
  assert.equal(sync.checkToolsReady(W).ok, false);
});

// ---------- modal: prawdziwa droga kliknięcia ----------

async function openModal(options: unknown) {
  const { ConnectGoogleModal } = await import("./google/ui/connect-google-modal");
  const modal: any = new (ConnectGoogleModal as any)({}, options);
  modal.open();
  await until(() => modal.getState().kind !== "loading", "lista kont");
  return modal;
}

function button(modal: any, label: string, nth = 0): FakeEl {
  const found = (modal.contentEl as FakeEl)
    .all()
    .filter((e) => e.tag === "button" && e.all().some((d) => d.text === label));
  assert.ok(found[nth], `brak przycisku „${label}” (#${nth}); widok: ${(modal.contentEl as FakeEl).textAll()}`);
  return found[nth];
}

function rowButton(modal: any, email: string, label: string): FakeEl {
  const rows = (modal.contentEl as FakeEl).all().filter((e) => e.cls.has("mc-account-list-item"));
  const row = rows.find((r) => r.all().some((e) => e.text === email));
  assert.ok(row, `brak wiersza ${email}`);
  const b = row!.all().find((e) => e.tag === "button" && e.text === label);
  assert.ok(b, `brak „${label}” przy ${email}`);
  return b!;
}

async function vaultStorage(name: string) {
  const { createStorageMethod } = await import("./google/tokens/storage");
  const v = newVault(name);
  const storage: any = createStorageMethod({ vaultRoot: v, vaultId: name });
  return { v, storage, multi: storage.getMulti() };
}

// Te same zależności, które main.ts (googleConnectDeps) podaje komendom i oknu: client = klient buildu.
async function pluginDeps(v: string, storage: any, client: { clientId: string; clientSecret: string }) {
  const glue = await import("./google/plugin-google");
  return {
    storage,
    quickConnect: client,
    confirm: (id: string) => glue.confirmGoogleAccount(storage, opts(v, client), id, { quiet: true }),
    onAccountChanged: (id: string) => void glue.confirmGoogleAccount(storage, opts(v, client), id),
    onAllDisconnected: () => undefined,
  };
}

async function modalOptions(v: string, storage: any, client: { clientId: string; clientSecret: string }) {
  const glue = await import("./google/plugin-google");
  return glue.connectModalOptions({ ...(await pluginDeps(v, storage, client)), multiStorage: storage.getMulti() });
}

test("własny klient OAuth w buildzie bez Quick Connect: klik → Connected tylko gdy narzędzia przyjmą konto; po odnowieniu tokenu też", async () => {
  const { sync, side, getValidAccessToken } = await mods();
  const { v, storage, multi } = await vaultStorage("byo");
  notices = [];
  textInputs.length = 0;
  const modal = await openModal(await modalOptions(v, storage, { clientId: "", clientSecret: "" }));
  assert.equal(modal.getState().kind, "empty");
  textInputs.find((t) => t.name === "Client ID")!.onChange("byo-1.apps.googleusercontent.com");
  textInputs.find((t) => t.name === "Client Secret")!.onChange("byo-secret");
  browser = { kind: "approve", email: "nora@example.com" };
  button(modal, "Connect with my OAuth client").click();
  await until(() => notices.some((n) => n.startsWith("Connected")) || modal.getState().kind === "error", "koniec logowania");

  assert.deepEqual(notices.filter((n) => n.startsWith("Connected")), ["Connected to Google Workspace as nora@example.com"]);
  assert.equal(new URL(openedUrls.at(-1)!).searchParams.get("client_id"), "byo-1.apps.googleusercontent.com");
  const creds = side.readAccountCredentials(side.vaultSidecarPaths(v), "nora@example.com")!;
  assert.equal(creds.clientId, "byo-1.apps.googleusercontent.com");
  assert.equal(creds.clientSecret, "byo-secret");
  const env = await toolsEnv(v);
  assert.equal((await getValidAccessToken(env, undefined, logger)).accountEmail, "nora@example.com");

  // Odnowienie tokenu przez dodatek: klient z logowania, nie klient buildu; narzędzia dalej przyjmują konto.
  const { getValidAccessTokenFor } = await import("./google/tokens/refresh");
  const stored = await multi.loadTokens("nora@example.com");
  await multi.saveTokens("nora@example.com", { ...stored, expiresAt: Date.now() - 1000 });
  const qc = { clientId: "qc-id", clientSecret: "qc-sec" };
  tokenRequests.length = 0;
  const { tokensUpdatedHandler } = await import("./google/plugin-google");
  const refreshNotices: string[] = [];
  const onTokensUpdated = tokensUpdatedHandler({ syncOptions: () => opts(v, qc), notify: (m) => refreshNotices.push(m) });
  const fresh = await getValidAccessTokenFor("nora@example.com", {
    multiStorage: multi,
    config: { ...qc, scopes: [], mode: "quick-connect" },
    skipScopeCheck: true,
    onTokensUpdated,
  });
  assert.equal(tokenRequests.length, 1);
  assert.equal(tokenRequests[0].get("client_id"), "byo-1.apps.googleusercontent.com");
  assert.equal(side.readAccountCredentials(side.vaultSidecarPaths(v), "nora@example.com")!.clientId, "byo-1.apps.googleusercontent.com");
  assert.deepEqual(sync.checkToolsReady(v, "nora@example.com"), { ok: true, accountId: "nora@example.com" });
  assert.equal((await getValidAccessToken(env, undefined, logger)).accessToken, fresh);
  assert.deepEqual(refreshNotices, [], "narzędzia gotowe: bez komunikatu");

  // .mcp.json wskazuje cudzą listę kont: po odnowieniu jeden komunikat na sesję, nie przy każdym odnowieniu
  writeOldMcpJson(side, v);
  const again = { ...(await multi.loadTokens("nora@example.com")), accessToken: "at-x" };
  await onTokensUpdated("nora@example.com", again);
  await onTokensUpdated("nora@example.com", again);
  assert.equal(refreshNotices.length, 1);
  assert.match(refreshNotices[0], /tools can't use nora@example\.com: \.mcp\.json points the tools at another account list/);
});

test("„Connected” nie pada, gdy narzędzia nie przyjmą konta — modal mówi dlaczego", async () => {
  const { v, storage, multi } = await vaultStorage("not-ready");
  writeFileSync(join(v, ".mcp.json"), "{ uszkodzony");
  notices = [];
  const modal = await openModal(await modalOptions(v, storage, { clientId: "qc-id", clientSecret: "qc-sec" }));
  browser = { kind: "approve", email: "sam@example.com" };
  button(modal, "Connect with Google").click();
  await until(() => modal.getState().kind === "error" || notices.some((n) => n.startsWith("Connected")), "koniec logowania");
  assert.deepEqual(notices.filter((n) => n.startsWith("Connected")), []);
  assert.equal(modal.getState().kind, "error");
  assert.match(modal.getState().message, /tools can't use this account yet: .*\.mcp\.json left unchanged \(not valid JSON\)/);
  // Logowanie się udało i jest zapisane: nagłówek mówi to, a nie „Connection failed”.
  const headings = (modal.contentEl as FakeEl).all().filter((e) => e.tag === "h3").map((e) => e.text);
  assert.deepEqual(headings, ["Signed in, tools not ready"]);
  assert.ok(await multi.loadTokens("sam@example.com"));
});

test("Reconnect: anulowanie, odmowa i inne konto nic nie zmieniają; udane logowanie podmienia tylko wybrane konto", async () => {
  const { sync, side } = await mods();
  const { v, storage, multi } = await vaultStorage("reconnect");
  const qc = { clientId: "qc-id", clientSecret: "qc-sec" };
  for (const e of ["ra@example.com", "rb@example.com"]) {
    await multi.saveTokens(e, tok(e));
  }
  await multi.setPrimary("rb@example.com");
  assert.ok(
    sync.syncConnectedAccount(tok("ra@example.com"), opts(v, qc), { accounts: await multi.listAccounts(), primary: "rb@example.com" }).ok,
  );
  assert.ok(
    sync.syncConnectedAccount(tok("rb@example.com"), opts(v, qc), { accounts: await multi.listAccounts(), primary: "rb@example.com" }).ok,
  );
  const state = async () => ({
    accounts: (await multi.listAccounts()).map((a: any) => a.id).sort(),
    primary: await multi.getPrimaryAccountId(),
    ra: (await multi.loadTokens("ra@example.com"))?.accessToken,
    rb: (await multi.loadTokens("rb@example.com"))?.accessToken,
    sidecar: snapshot(side.vaultSidecarPaths(v).root),
    tools: await toolsAccount(v),
  });
  const before = await state();
  assert.deepEqual(before.accounts, ["ra@example.com", "rb@example.com"]);
  assert.equal(before.tools, "rb@example.com");

  // Komenda Reconnect tak, jak rejestruje ją main.ts: okno w trybie reconnect, konta nietknięte przed oknem.
  const { googleConnectCommands } = await import("./google/plugin-google");
  let opened: any = null;
  const commands = googleConnectCommands({ ...(await pluginDeps(v, storage, qc)), open: (o) => (opened = o) });
  commands.find((c) => c.id === "google-workspace-reconnect")!.callback();
  await until(() => opened !== null, "okno Reconnect");
  assert.equal(opened.reconnect, true);
  assert.deepEqual(await state(), before, "Reconnect niczego nie zmienia przed logowaniem");
  const modal = await openModal(opened);
  const attempt = async (mode: BrowserMode) => {
    browser = mode;
    notices = [];
    rowButton(modal, "ra@example.com", "Reconnect").click();
    await until(() => modal.getState().kind === "error" || notices.some((n) => n.startsWith("Reconnected")), "koniec próby");
    const s = modal.getState();
    if (s.kind === "error") button(modal, "Try again").click();
    await until(() => modal.getState().kind === "list", "powrót do listy");
    return s;
  };

  for (const mode of [{ kind: "deny" }, { kind: "no-browser" }, { kind: "approve", email: "rb@example.com" }] as BrowserMode[]) {
    const s = await attempt(mode);
    assert.equal(s.kind, "error", mode.kind);
    assert.deepEqual(await state(), before, `po próbie ${mode.kind} nic się nie zmieniło`);
  }
  assert.match((await attempt({ kind: "approve", email: "rb@example.com" })).message, /Signed in as rb@example\.com, not ra@example\.com\. Nothing was changed\./);

  // dwa kliknięcia naraz: jedno logowanie
  browser = { kind: "approve", email: "ra@example.com" };
  notices = [];
  const urlsBefore = openedUrls.length;
  const first = rowButton(modal, "ra@example.com", "Reconnect");
  const second = rowButton(modal, "rb@example.com", "Reconnect");
  first.click();
  second.click();
  await until(() => notices.some((n) => n.startsWith("Reconnected")), "udany Reconnect");
  assert.equal(openedUrls.length - urlsBefore, 1);
  assert.equal(new URL(openedUrls.at(-1)!).searchParams.get("login_hint"), "ra@example.com");
  assert.ok(notices.includes("OAuth flow already in progress, please wait"));

  const after = await state();
  assert.deepEqual(after.accounts, before.accounts);
  assert.equal(after.primary, "rb@example.com");
  assert.notEqual(after.ra, before.ra, "wybrane konto dostało nowe tokeny");
  assert.equal(after.rb, before.rb, "drugie konto bez zmian");
  assert.equal(after.tools, "rb@example.com", "konto domyślne narzędzi bez zmian");
  assert.equal(await toolsAccount(v, "ra@example.com"), "ra@example.com");
});

// ---------- sprzątanie osieroconych kont, .mcp.json przy starcie, prośba o ponowne logowanie ----------

test("osierocone konto w A znika tylko z A: wspólny plik i to samo konto w B zostają", async () => {
  const { sync, side } = await mods();
  const A = newVault("orphan-A");
  const B = newVault("orphan-B");
  writeSharedLayout(side, ["x@example.com"], "x@example.com");
  assert.ok(sync.syncConnectedAccount(tok("x@example.com"), opts(B), { accounts: [idx("x@example.com", true)], primary: "x@example.com" }).ok);
  // A miał kiedyś x, ale lista dodatku A ma już tylko a@
  assert.ok(sync.syncConnectedAccount(tok("a@example.com"), opts(A), null).ok);
  assert.ok(sync.syncOnConnect(tok("x@example.com"), opts(A)).ok);
  const pa = side.vaultSidecarPaths(A);
  const pb = side.vaultSidecarPaths(B);
  assert.ok(side.readAccountCredentials(pa, "x@example.com"), "warunek wstępny: x jest w sidecarze A");
  const sharedFile = join(side.SHARED_ACCOUNTS_DIR, "x-at-example-com", "credentials.json");
  const sharedBefore = readFileSync(sharedFile, "utf8");

  const r = sync.reconcileMcpSidecar([idx("a@example.com", true)], "a@example.com", { vaultRoot: A });
  assert.ok(r.ok);
  assert.equal(side.readAccountCredentials(pa, "x@example.com"), null, "x zniknęło z A");
  assert.deepEqual(side.readAccountsIndex(pa).accounts.map((a: any) => a.id), ["a@example.com"]);
  assert.equal(readFileSync(sharedFile, "utf8"), sharedBefore, "wspólny plik nietknięty");
  assert.ok(side.readAccountCredentials(pb, "x@example.com"), "x w B zostaje");
  assert.equal(await toolsAccount(B), "x@example.com");
  assert.equal(await toolsAccount(A), "a@example.com");
});

test("start (if-present): .mcp.json dostaje tylko ścieżki kont vaultu, reszta wpisu zostaje; bez zmian brak zapisu", async () => {
  const { sync, side } = await mods();
  const V = newVault("if-present");
  writeSharedLayout(side, ["ip@example.com"], "ip@example.com");
  const cfgPath = join(V, ".mcp.json");
  writeFileSync(
    cfgPath,
    JSON.stringify({
      mcpServers: {
        other: { command: "x", args: ["y"] },
        "google-workspace": {
          command: "node",
          args: [side.SERVER_ENTRY, "--extra"],
          env: {
            MC_ACCOUNTS_DIR: side.SHARED_ACCOUNTS_DIR,
            MC_ACCOUNTS_INDEX: side.SHARED_ACCOUNTS_INDEX_PATH,
            MC_LOG_LEVEL: "DEBUG",
            MY_VAR: "1",
          },
        },
      },
      extra: true,
    }),
  );
  const prep = () =>
    sync.prepareVaultSidecar({
      ...opts(V), accounts: [idx("ip@example.com", true)], primary: "ip@example.com",
      loadTokens: async () => null, updateConfig: "if-present",
    });
  assert.deepEqual((await prep()).missing, []);
  const cfg = JSON.parse(readFileSync(cfgPath, "utf8"));
  const gw = cfg.mcpServers["google-workspace"];
  const paths = side.vaultSidecarPaths(V);
  assert.deepEqual(gw.env, {
    MC_ACCOUNTS_DIR: paths.accountsDir,
    MC_ACCOUNTS_INDEX: paths.indexPath,
    MC_LOG_LEVEL: "DEBUG",
    MY_VAR: "1",
  });
  assert.deepEqual(gw.args, [side.SERVER_ENTRY, "--extra"]);
  assert.deepEqual(cfg.mcpServers.other, { command: "x", args: ["y"] });
  assert.equal(cfg.extra, true);
  assert.equal(await toolsAccount(V), "ip@example.com");

  // Ścieżki już właściwe: plik zostaje bajt w bajt (także własne formatowanie użytkownika)
  const compact = JSON.stringify(cfg);
  writeFileSync(cfgPath, compact);
  assert.deepEqual((await prep()).missing, []);
  assert.equal(readFileSync(cfgPath, "utf8"), compact);

  // Bez wpisu google-workspace plik nie powstaje
  const W = newVault("if-present-none");
  await sync.prepareVaultSidecar({
    ...opts(W), accounts: [idx("ip@example.com", true)], primary: "ip@example.com",
    loadTokens: async () => null, updateConfig: "if-present",
  });
  assert.equal(existsSync(join(W, ".mcp.json")), false);
});

test("prośba o ponowne logowanie: raz na sesję; bez Quick Connect i bez zapisanego klienta od razu Disconnect + własny klient", async () => {
  const { signInAgainNotifier } = await import("./google/plugin-google");
  const { multi } = await vaultStorage("sign-in-again");
  await multi.saveTokens("old@example.com", tok("old@example.com"));
  await multi.saveTokens("byo@example.com", tok("byo@example.com", { oauthClient: { clientId: "byo-id", clientSecret: "byo-sec" } }));

  const shown: string[] = [];
  const noQc = signInAgainNotifier({ multiStorage: multi, quickConnectAvailable: false, notify: (m) => shown.push(m) });
  await noQc(["old@example.com", "byo@example.com"]);
  await noQc(["old@example.com", "byo@example.com"]);
  assert.equal(shown.length, 1, "raz na sesję");
  assert.match(shown[0], /byo@example\.com: run "Google Workspace: Reconnect"/);
  assert.match(shown[0], /old@example\.com has no OAuth client saved with it: Disconnect it, then connect it again with your own OAuth client\./);
  assert.doesNotMatch(shown[0], /Advanced/);
  assert.doesNotMatch(shown[0], /old@example\.com[^.]*Reconnect/);
  await noQc(["old@example.com"], { always: true });
  assert.equal(shown.length, 2, "jawna komenda (Repair) pokazuje zawsze");

  const withQc: string[] = [];
  await signInAgainNotifier({ multiStorage: multi, quickConnectAvailable: true, notify: (m) => withQc.push(m) })(["old@example.com"]);
  assert.match(withQc[0], /sign in again in this vault for old@example\.com: run "Google Workspace: Reconnect"/);
});

// ---------- wydanie bez klienta Google (7.12): własny klient jako pierwsza i jasna droga ----------

const noQc = { clientId: "", clientSecret: "" };

test("bez Quick Connect: okno zaczyna od własnego klienta (otwarta sekcja, kroki, link), nie od „Advanced”", async () => {
  const { v, storage } = await vaultStorage("own-first");
  textInputs.length = 0;
  const modal = await openModal(await modalOptions(v, storage, noQc));
  assert.equal(modal.getState().kind, "empty");
  const els = (modal.contentEl as FakeEl).all();
  const text = (modal.contentEl as FakeEl).textAll();
  assert.ok(els.some((e) => e.tag === "h3" && e.text === "Connect with your own Google OAuth client"), text);
  assert.ok(!els.some((e) => e.tag === "summary" && /Advanced/.test(e.text)), "własny klient nie siedzi w zwiniętym „Advanced”");
  assert.ok(!els.some((e) => e.tag === "details" && e.cls.has("mc-byo-section")), "sekcja własnego klienta nie jest zwijana");
  assert.doesNotMatch(text, /Quick Connect unavailable|issue #3/);
  assert.ok(!els.some((e) => e.tag === "span" && e.text === "Connect with Google"), "bez przycisku Quick Connect");
  assert.ok(els.some((e) => e.tag === "a" && e.text === "Step-by-step guide"), "link do instrukcji");
  assert.match(text, /type Desktop app/);
  assert.match(text, /Gmail, Calendar, Drive, Docs, Sheets and Slides APIs/);
  // Kolejność: sekcja własnego klienta przed listą uprawnień.
  const iOwn = els.findIndex((e) => e.cls.has("mc-byo-primary"));
  const iScopes = els.findIndex((e) => e.cls.has("mc-scope-disclosure"));
  assert.ok(iOwn >= 0 && iScopes > iOwn, "własny klient jest pierwszy");
  assert.ok(button(modal, "Connect with my OAuth client").cls.has("mc-oauth-button-primary"));
  assert.ok(textInputs.some((t) => t.name === "Client ID") && textInputs.some((t) => t.name === "Client Secret"));

  const { OWN_CLIENT_GUIDE_URL } = await import("./google/ui/connect-google-modal");
  assert.match(OWN_CLIENT_GUIDE_URL, /core\/packages\/mcp-google\/README\.md#connect-google-with-your-own-oauth-client$/);
});

test("z Quick Connect (budowa lokalna): przycisk Google pierwszy, własny klient pod „Advanced” jak dotąd", async () => {
  const { v, storage } = await vaultStorage("qc-first");
  const modal = await openModal(await modalOptions(v, storage, { clientId: "qc-id", clientSecret: "qc-sec" }));
  const els = (modal.contentEl as FakeEl).all();
  assert.ok(button(modal, "Connect with Google"));
  assert.ok(els.some((e) => e.tag === "summary" && e.text === "Advanced: use your own OAuth client"));
  assert.ok(button(modal, "Connect with my OAuth client").cls.has("mc-oauth-button-secondary"));
});

test("bez Quick Connect: „Add another account” otwiera formularz z klientem konta z vaultu; nowe konto loguje się nim", async () => {
  const { v, storage, multi } = await vaultStorage("own-add");
  const own = { clientId: "own-7.apps.googleusercontent.com", clientSecret: "own-sec" };
  await multi.saveTokens("first@example.com", tok("first@example.com", { oauthClient: own }));
  textInputs.length = 0;
  notices = [];
  const modal = await openModal(await modalOptions(v, storage, noQc));
  assert.equal(modal.getState().kind, "list");
  const urlsBefore = openedUrls.length;
  button(modal, "+ Add another account").click();
  await until(() => modal.getState().kind === "add", "formularz dodania konta");
  assert.equal(openedUrls.length, urlsBefore, "bez klienta nie otwiera przeglądarki z pustym client_id");
  assert.equal(modal.getState().prefilledFrom, "first@example.com");
  assert.match((modal.contentEl as FakeEl).textAll(), /Uses the same OAuth client as first@example\.com/);
  assert.equal(textInputs.filter((t) => t.name === "Client ID").at(-1)!.value(), own.clientId);
  assert.equal(textInputs.filter((t) => t.name === "Client Secret").at(-1)!.value(), own.clientSecret);

  browser = { kind: "approve", email: "second@example.com" };
  button(modal, "Connect with my OAuth client").click();
  await until(() => notices.some((n) => n.startsWith("Connected")) || modal.getState().kind === "error", "koniec logowania");
  assert.equal(new URL(openedUrls.at(-1)!).searchParams.get("client_id"), own.clientId);
  const saved = await multi.loadTokens("second@example.com");
  assert.deepEqual(saved.oauthClient, own);
  assert.equal(await multi.getPrimaryAccountId(), "first@example.com", "konto domyślne bez zmian");

  // Bez zapisanego klienta: pusty formularz, przycisk „Back” wraca do listy.
  const { v: v2, storage: s2, multi: m2 } = await vaultStorage("own-add-empty");
  await m2.saveTokens("legacy@example.com", tok("legacy@example.com"));
  textInputs.length = 0;
  const modal2 = await openModal(await modalOptions(v2, s2, noQc));
  button(modal2, "+ Add another account").click();
  await until(() => modal2.getState().kind === "add", "formularz dodania konta");
  assert.equal(modal2.getState().prefilledFrom, undefined);
  assert.equal(textInputs.filter((t) => t.name === "Client ID").at(-1)!.value(), "");
  button(modal2, "Back").click();
  await until(() => modal2.getState().kind === "list", "powrót do listy");
});

test("bez Quick Connect: odmowa przy własnym kliencie mówi o test userze tego klienta, nie o issue #3; Reconnect bez klienta mówi, co zrobić", async () => {
  const { v, storage, multi } = await vaultStorage("own-denied");
  textInputs.length = 0;
  const modal = await openModal(await modalOptions(v, storage, noQc));
  textInputs.find((t) => t.name === "Client ID")!.onChange("own-8.apps.googleusercontent.com");
  textInputs.find((t) => t.name === "Client Secret")!.onChange("own-sec");
  browser = { kind: "deny" };
  button(modal, "Connect with my OAuth client").click();
  await until(() => modal.getState().kind === "error", "odmowa");
  const msg = modal.getState().message as string;
  assert.match(msg, /Your OAuth client is in Testing mode: add this Google account as a test user/);
  assert.doesNotMatch(msg, /issues\/3|Quick Connect/);

  await multi.saveTokens("legacy@example.com", tok("legacy@example.com"));
  const modal2 = await openModal({ ...(await modalOptions(v, storage, noQc)), reconnect: true });
  rowButton(modal2, "legacy@example.com", "Reconnect").click();
  await until(() => modal2.getState().kind === "error", "Reconnect bez klienta");
  assert.match(
    modal2.getState().message,
    /legacy@example\.com has no OAuth client saved with it, so it can't sign in again here\. Disconnect it, then connect it again with your own OAuth client\./,
  );
});
