import esbuild from "esbuild";
import { chmodSync } from "node:fs";

const outfile = "dist/index.js";
// Release build (MC_RELEASE=1): minified, no source map; the source is in this repository
// (see packages/plugin/esbuild.config.mjs).
const RELEASE = process.env.MC_RELEASE === "1";

await esbuild
  .build({
    entryPoints: ["src/index.ts"],
    bundle: true,
    outfile,
    platform: "node",
    target: "node20",
    format: "cjs",
    sourcemap: RELEASE ? false : "inline",
    minify: RELEASE,
    keepNames: RELEASE,
    legalComments: RELEASE ? "none" : "inline",
    banner: {
      js: "#!/usr/bin/env node\n",
    },
    external: [],
  })
  .catch(() => process.exit(1));

chmodSync(outfile, 0o755);
