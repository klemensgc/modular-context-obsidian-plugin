// Kanał raportów usługi, ustalany przy budowie (esbuild.config.mjs → stała MO_TELEMETRY_BUILD_CHANNEL w bundlu).
//
// Źródło: adres `origin` klonu, z którego budowana jest usługa (instalator klonuje repo z GitHuba, aktualizator ma
// własny klon z adresem https://github.com/<repo>.git). Reguła:
//   klemensgc/modular-os       → stable     (repo publiczne)
//   klemensgc/modular-os-beta  → candidate  (oficjalne repo bet)
//   repo prywatne (PRIVATE_REPO) → dev      (usługa nie wysyła; bramka otwiera dev tylko z tokenem dev)
//   cokolwiek innego           → other      (fork, kopia bez gita, inny serwer, adres z loginem): nic nie wychodzi
// Tylko adresy GitHuba w trzech postaciach (https, ssh://, git@). To heurystyka, nie zabezpieczenie: kto zmieni
// adres origin, zmieni kanał, tak jak kto zmieni kod, zmieni wszystko.
// Wyjątek: gotowa aplikacja (.dmg) dostaje kanał jawnie (`releaseChannel`, zmienna MO_RELEASE_CHANNEL ustawiana
// przez apps/macos/scripts/zbuduj-dmg.sh --kanal); wtedy origin klonu budowy nie ma znaczenia.
import { execFileSync } from 'node:child_process';

// Nazwa repo prywatnego jest sklejana: eksport publiczny przepina każdy napis z pełną nazwą tego repo na repo
// wydania, a tu musi zostać nazwa repo prywatnego (inaczej repo wydania dostałoby kanał dev).
const PRIVATE_REPO = ['klemensgc', 'modularos'].join('/');

/** Oficjalne repo → kanał. Wszystko spoza tej tabeli to `other`. */
export const OFFICIAL_REPOS = Object.freeze({
  'klemensgc/modular-os': 'stable',
  'klemensgc/modular-os-beta': 'candidate',
  [PRIVATE_REPO]: 'dev',
});

export const CHANNELS = Object.freeze(['stable', 'candidate', 'dev', 'other']);

const FORMS = [/^https:\/\/github\.com\/(.+)$/i, /^ssh:\/\/git@github\.com\/(.+)$/i, /^git@github\.com:(.+)$/i];
const SLUG = /^[A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9._-]+$/;

/** Adres zdalnego repo → `właściciel/nazwa` małymi literami albo null. */
export function repoFromRemote(url) {
  if (typeof url !== 'string') return null;
  const u = url.trim();
  if (u.length === 0 || u.length > 300 || /\s/.test(u)) return null;
  let rest = null;
  for (const f of FORMS) {
    const m = u.match(f);
    if (m) { rest = m[1]; break; }
  }
  if (rest === null) return null;
  rest = rest.replace(/\/+$/, '').replace(/\.git$/i, '');
  if (!SLUG.test(rest)) return null;
  const name = rest.split('/')[1];
  if (name === '.' || name === '..') return null;
  return rest.toLowerCase();
}

/** Adres zdalnego repo → kanał. */
export function channelForRemote(url) {
  const r = repoFromRemote(url);
  return r !== null && Object.prototype.hasOwnProperty.call(OFFICIAL_REPOS, r) ? OFFICIAL_REPOS[r] : 'other';
}

function originOf(dir) {
  return execFileSync('git', ['-C', dir, 'remote', 'get-url', 'origin'], {
    encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 5000, maxBuffer: 64 * 1024,
  });
}

/** Kanały, które potok gotowej aplikacji (.dmg) może podać jawnie. */
export const RELEASE_CHANNELS = Object.freeze(['stable', 'candidate']);

/** Kanał podany jawnie przez potok wydania .dmg w zmiennej `MO_RELEASE_CHANNEL` (apps/macos/scripts/zbuduj-dmg.sh).
 *  Brak zmiennej = null: obowiązuje reguła z adresu `origin` (budowa deweloperska zostaje przy dev albo other).
 *  Każda inna wartość, także pusta, przerywa budowę: literówka nie może cicho zmienić kanału. */
export function releaseChannel(env = process.env) {
  if (env === null || typeof env !== 'object' || !Object.prototype.hasOwnProperty.call(env, 'MO_RELEASE_CHANNEL')) return null;
  const v = env.MO_RELEASE_CHANNEL;
  if (v === undefined) return null;
  if (typeof v === 'string' && RELEASE_CHANNELS.includes(v)) return v;
  throw new Error(`MO_RELEASE_CHANNEL must be stable or candidate, got ${JSON.stringify(String(v).slice(0, 40))}`);
}

/** Kanał budowy z klonu w katalogu `dir`. Brak gita, brak `origin` albo błąd = `other`. */
export function buildChannel(dir, readOrigin = originOf) {
  let url;
  try { url = readOrigin(dir); } catch { return 'other'; }
  return channelForRemote(url);
}
