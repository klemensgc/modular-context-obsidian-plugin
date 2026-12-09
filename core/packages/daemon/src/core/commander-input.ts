// Czysta logika edytora commandera (bez node:*) żyje w @mc/shared; re-eksport utrzymuje dotychczasowe importy.
export { hasCommanderInput, sendCommanderAtVerifiedPrompt } from "@mc/shared";
