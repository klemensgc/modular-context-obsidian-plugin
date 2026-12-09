// Testy czasowe i wydajnościowe usługi: wynik zależy od obciążenia maszyny (pomiar w milisekundach, karencja liczona
// zegarem, plik setek MB), nie od błędu w produkcie. scripts/test.mjs czyta tę listę tylko przy MC_TEST_TIMING:
//   skip  — pełny zestaw bez tych testów (szybki, rozstrzygający zestaw automatu na GitHubie),
//   only  — wyłącznie te testy (osobny, informacyjny krok automatu; czerwony nie blokuje).
// Bez MC_TEST_TIMING biegnie wszystko, jak dotąd. Wpis = plik testu (nazwa pod src/) i DOKŁADNA nazwa testu
// najwyższego poziomu; zmiana nazwy w pliku testu bez zmiany tutaj kończy przebieg „only” błędem listy.
// Testy nie są tu usuwane ani zmieniane: lista tylko przenosi je do innego kroku.
export const TIMING_TESTS = [
  { file: 'glauka-advisor-ask.test.ts',
    name: 'busy (1 naraz), błąd modelu = 503, zła odpowiedź = 503, limit przekazany jako 429' },
  { file: 'secret-mask.test.ts',
    name: 'mask: 64 KB jednego znaku i 64 KB losowego base64 — każdy ≤ 50 ms; dłuższy tekst obcięty do MASK_INPUT_MAX' },
  { file: 'transcript-reader.test.ts',
    name: 'reader: wielki plik (≥ 200 MB) — ostatnia strona i strona ze środka w budżecie; pamięć ≤ 64 MB' },
  { file: 'glauka-czas.test.ts',
    name: 'szkic pod obciążeniem: model milczy → 504 model-timeout po limicie, proces zabity; model po 31 s → szkic; w wątku jedna wymiana' },
  { file: 'dockd.integration.test.ts',
    name: 'HOST-IDLE: keepalive (ping → pong), karencja w /api/agents: zerwanie + hello w 3 s → ten sam wiersz bez przerwy; zerwanie na 15 s → wiersz znika po ~10 s' },
  { file: 'dock-core-codex-send.test.ts',
    name: 'Codex: odpowiedź Send przy braku nowej tury przychodzi przed limitem aplikacji (10 s), także przy wolnym wpisywaniu' },
];
