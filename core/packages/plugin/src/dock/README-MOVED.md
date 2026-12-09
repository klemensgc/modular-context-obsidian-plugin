Rdzeń tablicy agentów (serwer, model, nadzorca, Glauka, strona i zasoby, testy) przeniesiono do `packages/daemon/src/core/` — importuj go z `@mc/daemon`, a czystą logikę bez `node:*` z `@mc/shared` (`src/dock/`).
W tym katalogu zostaje tylko `dock-window.ts`, czyli okno Electrona tablicy zależne od API Obsidiana.
