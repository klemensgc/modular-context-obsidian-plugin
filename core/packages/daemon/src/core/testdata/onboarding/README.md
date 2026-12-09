# Złote pliki `POST /api/onboarding` (Onboarding 2, plan §1)

Dane zmyślone (gen-galeria-sesje.mjs), czasy wyzerowane do 1763424000000, ścieżki zastąpione `/Users/test/…`.
`status-idle`, `learn-preview`, `status-read`, `status-learned` zapisuje i sprawdza (kształt) `onboarding-http.test.ts`
(`MO_ONB_WRITE_GOLDEN=1` zapisuje od nowa). `status-reading`, `-building`, `-paused`, `-failed`, `-stopped`, `-no-claude`
i `error-busy` są wyprowadzone ręcznie z tamtych — kształty pól jak w kodzie `onboarding-learn.ts`.
`status-learned-terminal` (Learn w Terminalu: jedna notatka ze skilla „modularos-notes”, bez budowy automatem, `builtAt: null`)
sprawdza kształtem `scripts/onboarding/e2e.cjs`. Pole `learn.notes` (ścieżki skilla) dopisane ręcznie do `status-read`
i `status-learned`. Dekoduje je `OnboardingStatusTests` w aplikacji (pakiet A).
