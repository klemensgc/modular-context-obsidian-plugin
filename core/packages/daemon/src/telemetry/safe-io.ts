/** Odczyt i zapis plików w katalogu telemetrii. Katalog jest niezaufany: każdy proces użytkownika może podstawić
 *  pod znaną nazwą dowiązanie, katalog albo potok nazwany.
 *
 *  - Żadne otwarcie nie idzie za dowiązaniem (`O_NOFOLLOW`) i żadne nie czeka na drugą stronę potoku
 *    (`O_NONBLOCK`): zwykłe `open` potoku nazwanego zawiesza wątek, a z nim całą pętlę zdarzeń usługi.
 *  - Czytany i dopisywany jest wyłącznie zwykły plik (`fstat` po otwarciu, na tym samym deskryptorze).
 *  - Zapis atomowy tworzy plik tymczasowy od nowa (`O_CREAT | O_EXCL`), więc nie trafia w nic podstawionego. */
import { closeSync, constants, fstatSync, openSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";

const READ = constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK;
const APPEND = constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | constants.O_NOFOLLOW | constants.O_NONBLOCK;
const CREATE = constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW | constants.O_NONBLOCK;

/** Treść zwykłego pliku albo null (brak, dowiązanie, katalog, potok, błąd odczytu, plik większy niż `maxBytes`).
 *  Rozmiar jest sprawdzany na otwartym deskryptorze, zanim cokolwiek zostanie wczytane do pamięci. */
export function readRegularFile(path: string, maxBytes = Infinity): string | null {
  let fd: number;
  try { fd = openSync(path, READ); } catch { return null; }
  try {
    const st = fstatSync(fd);
    if (!st.isFile() || st.size > maxBytes) return null;
    return readFileSync(fd, "utf8");
  } catch {
    return null;
  } finally {
    closeSync(fd);
  }
}

/** Dopisanie do zwykłego pliku (tworzy go z `mode`). Pod nazwą coś innego niż zwykły plik = wyjątek, nic nie
 *  zapisane. Potok bez czytelnika kończy się od razu błędem `ENXIO`. */
export function appendRegularFile(path: string, text: string, mode = 0o600): void {
  const fd = openSync(path, APPEND, mode);
  try {
    if (!fstatSync(fd).isFile()) throw new Error("not a regular file");
    writeFileSync(fd, text);
  } finally {
    closeSync(fd);
  }
}

/** Zapis atomowy: świeży plik tymczasowy obok celu, potem zmiana nazwy. Błąd = wyjątek, cel nietknięty. */
export function writeFileAtomic(path: string, text: string, mode = 0o600): void {
  const tmp = `${path}.${process.pid}.tmp`;
  try { unlinkSync(tmp); } catch {}
  const fd = openSync(tmp, CREATE, mode);
  try { writeFileSync(fd, text); } finally { closeSync(fd); }
  renameSync(tmp, path);
}
