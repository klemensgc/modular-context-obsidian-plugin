/** Klient host.sock przeniesiony do @mc/daemon (krok 13) — wspólna implementacja pluginu i apki.
 *  Ten re-eksport zostaje, żeby main.ts i dock-host-client.test.ts nie zmieniały importów. */
export * from "@mc/daemon/src/host-client";
