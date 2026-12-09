/** Diff poddrzewa `hooks` pliku ustawień — podgląd w CLI (`dockd hooks install|uninstall --dry-run`)
 *  i w kreatorze (`files[].diff` w `--json`). Spec D5 v2 §5, K0-15, odstępstwo O-7.
 *
 *  Wejściem jest **wyłącznie** poddrzewo `hooks` serializowane `JSON.stringify(…, null, 2)`, więc sąsiednie
 *  klucze pliku (np. `env` z tokenami, `apiKeyHelper`) nie trafiają do diffu ani jako zmiana, ani jako
 *  kontekst. Python (`FilePlan.diff`, IH:310-316) robił `difflib.unified_diff` na całym pliku i 3 linie
 *  kontekstu potrafiły pokazać token stojący tuż przed `"hooks"`. Formatowanie oryginalnego pliku nie wpływa
 *  na wynik — o przepisaniu pliku z wcięciem 2 mówi `files[].reformat` (§2.5). Cudze hooki z kontekstu mogą
 *  być widoczne: to plik użytkownika pokazany jemu samemu (§5 „Poufność”).
 *
 *  Algorytm: najdłuższy wspólny podciąg linii (programowanie dynamiczne) po odcięciu wspólnego początku
 *  i końca; hunki unified z `context` liniami kontekstu, scalane, gdy między zmianami jest ≤ 2·context
 *  niezmienionych linii (jak difflib, git i GNU diff); zakresy `@@` jak w GNU diff (długość 1 bez przecinka,
 *  pusty zakres `-N,0`); nagłówki bez znacznika czasu i bez prefiksów `a/`/`b/`. Tekst poddrzewa zawsze
 *  kończy się `\n`, więc linia `\ No newline at end of file` nie występuje (brak końcowego `\n` w dowolnym
 *  wejściu traktowany jak obecny). Bezpiecznik: tablica LCS większa niż `DIFF_MAX_CELLS` → część różniąca
 *  się jako „całość usunięta / całość dodana” w jednym hunku (podgląd nadal poprawny).
 *
 *  Czyste funkcje, bez I/O. Wynik nie trafia do logu demona, raportu diagnostycznego ani `status --json`;
 *  pilnują tego wywołujący (`render.ts`, `status.ts`), nie ten moduł. */

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => !!v && typeof v === "object" && !Array.isArray(v);
const hasOwn = (o: Obj, key: string): boolean => Object.prototype.hasOwnProperty.call(o, key);

/** Domyślna liczba linii kontekstu (unified, jak `diff -u`). */
export const DIFF_CONTEXT = 3;
/** Bezpiecznik LCS: największa dopuszczalna liczba komórek tablicy (n·m linii części różniącej się,
 *  np. 2000 × 2000). Gwarantuje też min(n, m) ≤ 2000, więc długości LCS mieszczą się w `Uint16Array`. */
export const DIFF_MAX_CELLS = 4_000_000;
/** Opisy stron w nagłówkach `---`/`+++` (po ścieżce pliku i ` · `). */
export const DIFF_LABEL_BEFORE = "hooks (teraz)";
export const DIFF_LABEL_AFTER = "hooks (po zapisie)";

/** Tekst poddrzewa `hooks`: `JSON.stringify(data.hooks, null, 2) + "\n"`. Brak pliku (dane `{}` z `readJson`),
 *  brak klucza `hooks`, dane niebędące obiektem albo plik usuwany (wywołujący podaje `null`) → `"null\n"`.
 *  Pozostałe klucze `data` nie są czytane. */
export function hooksSubtreeText(data: unknown): string {
  const hooks = isObj(data) && hasOwn(data, "hooks") ? data.hooks : null;
  return (JSON.stringify(hooks ?? null, null, 2) ?? "null") + "\n";
}

/** Nagłówki diffu pliku: `<ścieżka> · hooks (teraz)` i `<ścieżka> · hooks (po zapisie)`. */
export function hooksDiffLabels(path: string): [before: string, after: string] {
  return [`${path} · ${DIFF_LABEL_BEFORE}`, `${path} · ${DIFF_LABEL_AFTER}`];
}

/** Diff poddrzewa `hooks` danych przed zapisem i danych do zapisu (przy `delete`: `afterData = null`).
 *  Pusty napis, gdy poddrzewo się nie zmienia (także wtedy, gdy zmieniło się coś poza `hooks`). */
export function hooksDiff(path: string, beforeData: unknown, afterData: unknown, context: number = DIFF_CONTEXT): string {
  const [nameBefore, nameAfter] = hooksDiffLabels(path);
  return unifiedDiff(hooksSubtreeText(beforeData), hooksSubtreeText(afterData), nameBefore, nameAfter, context);
}

type Op = " " | "-" | "+";

/** Linie tekstu bez znaków `\n`; końcowy `\n` nie tworzy pustej linii, a jego brak niczego nie zmienia. */
function splitLines(text: string): string[] {
  if (text === "") return [];
  const lines = text.split("\n");
  if (lines[lines.length - 1] === "") lines.pop();
  return lines;
}

/** Skrypt edycji `a` → `b` o minimalnej liczbie usuniętych i dodanych linii (z dokładnością do bezpiecznika):
 *  wspólny początek i koniec jako kontekst, środek z LCS. Przy remisie najpierw usunięcie, potem dodanie. */
function editScript(a: readonly string[], b: readonly string[]): Op[] {
  const n = a.length;
  const m = b.length;
  let pre = 0;
  while (pre < n && pre < m && a[pre] === b[pre]) pre++;
  let suf = 0;
  while (suf < n - pre && suf < m - pre && a[n - 1 - suf] === b[m - 1 - suf]) suf++;
  const N = n - pre - suf;
  const M = m - pre - suf;
  const ops: Op[] = [];
  for (let k = 0; k < pre; k++) ops.push(" ");
  if (N === 0 || M === 0 || N * M > DIFF_MAX_CELLS) {
    for (let i = 0; i < N; i++) ops.push("-");
    for (let j = 0; j < M; j++) ops.push("+");
  } else {
    // Linie → liczby: porównania w tablicy to porównania liczb, nie napisów.
    const ids = new Map<string, number>();
    const idOf = (line: string): number => {
      let id = ids.get(line);
      if (id === undefined) { id = ids.size; ids.set(line, id); }
      return id;
    };
    const A = new Int32Array(N);
    const B = new Int32Array(M);
    for (let i = 0; i < N; i++) A[i] = idOf(a[pre + i]);
    for (let j = 0; j < M; j++) B[j] = idOf(b[pre + j]);
    // L[i·W + j] = długość LCS(A[i..], B[j..]); wiersz N i kolumna M to zera.
    const W = M + 1;
    const L = new Uint16Array((N + 1) * W);
    for (let i = N - 1; i >= 0; i--) {
      const row = i * W;
      const next = row + W;
      for (let j = M - 1; j >= 0; j--) {
        L[row + j] = A[i] === B[j] ? L[next + j + 1] + 1 : Math.max(L[next + j], L[row + j + 1]);
      }
    }
    let i = 0;
    let j = 0;
    while (i < N && j < M) {
      if (A[i] === B[j]) { ops.push(" "); i++; j++; } else if (L[(i + 1) * W + j] >= L[i * W + j + 1]) { ops.push("-"); i++; } else { ops.push("+"); j++; }
    }
    for (; i < N; i++) ops.push("-");
    for (; j < M; j++) ops.push("+");
  }
  for (let k = 0; k < suf; k++) ops.push(" ");
  return ops;
}

/** Zakres `@@` jak GNU diff: `start` = liczba linii przed hunkiem (od 0); długość 1 → sam numer linii,
 *  długość 0 → `<linia, po której>,0`, inaczej `<pierwsza linia>,<długość>`. */
function formatRange(start: number, length: number): string {
  if (length === 1) return String(start + 1);
  if (length === 0) return `${start},0`;
  return `${start + 1},${length}`;
}

/** Nagłówek zawsze w jednej linii: znaki sterujące nazwy (poza tabulatorem) jako ucieczki. */
const CONTROL_RE = /[\u0000-\u0008\u000a-\u001f\u007f]/g;
function oneLine(name: string): string {
  return name.replace(CONTROL_RE, (c) => (c === "\n" ? "\\n" : c === "\r" ? "\\r" : `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`));
}

/** Unified diff dwóch tekstów (linie rozdzielone `\n`): nagłówki `--- <nameBefore>` i `+++ <nameAfter>`,
 *  hunki `@@ -a,b +c,d @@` z `context` liniami kontekstu. Każda linia wyniku kończy się `\n`.
 *  Teksty równe (po podziale na linie) → pusty napis, bez nagłówków (jak difflib i GNU diff). */
export function unifiedDiff(before: string, after: string, nameBefore: string, nameAfter: string, context: number = DIFF_CONTEXT): string {
  if (!Number.isInteger(context) || context < 0) throw new RangeError(`context: oczekiwano nieujemnej liczby całkowitej, jest ${context}`);
  if (before === after) return "";
  const a = splitLines(before);
  const b = splitLines(after);
  const ops = editScript(a, b);
  const total = ops.length;
  // ai[k], bi[k] = liczba linii `a`/`b` przed operacją k.
  const ai = new Int32Array(total + 1);
  const bi = new Int32Array(total + 1);
  const changes: number[] = [];
  for (let k = 0; k < total; k++) {
    ai[k + 1] = ai[k] + (ops[k] === "+" ? 0 : 1);
    bi[k + 1] = bi[k] + (ops[k] === "-" ? 0 : 1);
    if (ops[k] !== " ") changes.push(k);
  }
  if (changes.length === 0) return "";

  // Hunki [początek, koniec) w indeksach operacji: zmiany oddzielone ≤ 2·context liniami kontekstu idą razem.
  const hunks: Array<[number, number]> = [];
  let start = Math.max(0, changes[0] - context);
  let end = changes[0] + 1;
  for (let c = 1; c < changes.length; c++) {
    const k = changes[c];
    if (k - end <= 2 * context) { end = k + 1; continue; }
    hunks.push([start, Math.min(total, end + context)]);
    start = k - context;
    end = k + 1;
  }
  hunks.push([start, Math.min(total, end + context)]);

  const out: string[] = [`--- ${oneLine(nameBefore)}\n`, `+++ ${oneLine(nameAfter)}\n`];
  for (const [s, e] of hunks) {
    out.push(`@@ -${formatRange(ai[s], ai[e] - ai[s])} +${formatRange(bi[s], bi[e] - bi[s])} @@\n`);
    for (let k = s; k < e; k++) out.push(`${ops[k]}${ops[k] === "+" ? b[bi[k]] : a[ai[k]]}\n`);
  }
  return out.join("");
}
