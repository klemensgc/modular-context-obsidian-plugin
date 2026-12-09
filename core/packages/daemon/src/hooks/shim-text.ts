/** Tekst shima hooków Node (`src/hook-shim/dock-hook.ts` po esbuild) osadzony w bundlu demona
 *  przez wtyczkę `embedShim` (`esbuild.config.mjs`, wirtualny moduł `mc:dock-hook-shim`). Te same
 *  bajty co `dist/dock-hook.cjs` obok `dockd.cjs` (spec D5 v2 §6.4; test `embedded shim equals dist
 *  file`). Jedyne miejsce importu `mc:dock-hook-shim` w demonie — sondy doctora przechodzą na nie
 *  w WP1-C10 (`BUNDLED_SHIM`). */
import HOOK_SHIM from "mc:dock-hook-shim";

export default HOOK_SHIM;
