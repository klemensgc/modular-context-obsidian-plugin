import { build } from 'esbuild';
import { existsSync, mkdtempSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawn } from 'node:child_process';
import { embedShim } from '../../daemon/esbuild.config.mjs';
const temp = mkdtempSync(join(tmpdir(), 'mc-dock-'));
const design = process.argv.includes('--design');
const preview = design || process.argv.includes('--preview');
const sources = preview ? [design ? 'scripts/dock-design-review.ts' : 'scripts/dock-preview.ts'] : ['../daemon/src/core', '../shared/src/dock', 'src'].filter(d => existsSync(d)).flatMap(d => readdirSync(d).filter(f => f.endsWith('.test.ts')).map(f => d + '/' + f));
try {
  const files = [];
  for (const source of sources) {
    const output = join(temp, source.split('/').pop().replace('.ts', preview ? '.mjs' : '.cjs'));
    await build({entryPoints:[resolve(source)],bundle:true,platform:'node',target:'node20',format:preview?'esm':'cjs',outfile:output,loader:{'.png':'binary','.ttf':'binary','.wasm':'binary','.txt':'text','.py':'text'},plugins:[embedShim]});
    files.push(output);
  }
  const child = spawn(process.execPath, preview ? files : ['--test', ...files], {stdio:'inherit'});
  for (const signal of ['SIGINT','SIGTERM']) process.on(signal,()=>child.kill(signal));
  child.on('exit', code => {rmSync(temp,{recursive:true,force:true});process.exitCode=code??1;});
} catch (error) {
  rmSync(temp,{recursive:true,force:true});
  throw error;
}
