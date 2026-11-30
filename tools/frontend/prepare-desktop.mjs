import { cp, mkdir, readdir, rm, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
const source = resolve('dist/desktop'), destination = resolve('apps/mac/Sources/WorkbenchDesktop/Resources/Workbench');
const entry = await readFile(resolve(source, 'index.html'), 'utf8');
if (!entry.includes('Content-Security-Policy') || /(?:src|href)="\/assets\//.test(entry)) throw new Error('Desktop entry must have its local CSP and relative assets.');
await mkdir(destination, { recursive: true });
for (const file of await readdir(destination)) await rm(resolve(destination, file), { recursive: true, force: true });
await cp(source, destination, { recursive: true });
console.log('Bundled desktop assets prepared.');
