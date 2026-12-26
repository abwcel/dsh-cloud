import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const home = process.env.HOME;
const profDir = join(home, '.dsh', 'profiles', 'web');
mkdirSync(profDir, { recursive: true });
const patchPath = join(profDir, 'cordis.patch.yml');
const here = fileURLToPath(new URL('.', import.meta.url));
const frag = readFileSync(join(here, 'patch-entries.yml'), 'utf8');

let cur = existsSync(patchPath) ? readFileSync(patchPath, 'utf8') : '[]';
if (cur.includes('id: dsh-connect-workbuddy')) {
  console.log('patch already has workbuddy');
  process.exit(0);
}
cur = cur.split('\n').filter((l) => l.trim() !== '[]').join('\n').trimEnd();
const next = cur.trim() === '' ? frag : cur + '\n' + frag;
writeFileSync(patchPath, next);
console.log('patch merged');
