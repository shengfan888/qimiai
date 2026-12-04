// 前端分层检查（ARCHITECTURE.md 3.1）。只看相对路径的引用，npm 包不管。
//   apps/web ─┐
//   apps/desktop ─→ packages/app ──┬─ packages/ui        样式和展示组件
//   apps/portal ──────────────────┴─ packages/workbench  路由、请求、原生桥 ／ packages/viewers 预览和上传
// 旧界面里已有的违规列在 LEGACY 里，只许减少不许增加；F6 删掉旧界面时清空。
import { readdir, readFile } from 'node:fs/promises';
import { dirname, join, normalize, relative, resolve } from 'node:path';

const ROOT = resolve('.');
const SCANNED = ['apps/web/src', 'apps/desktop/src', 'apps/portal/src', 'packages/ui/src', 'packages/workbench/src', 'packages/viewers/src', 'packages/app/src'];
const CODE = /\.(tsx?|mjs|js)$/;
const IMPORT = /(?:\bfrom\s*|\bimport\s*\(\s*|\bimport\s+)['"](\.[^'"]*)['"]/g;

/** 旧界面已有的跨应用引用：Mac 旧界面直接用了 Web 的页面。F6 删除 apps/desktop/src/Workbench.tsx 后去掉。 */
const LEGACY = new Map([
  ['apps/desktop/src/Workbench.tsx', 'apps/web'],
]);

async function files(dir) {
  const entries = await readdir(dir, { withFileTypes: true }).catch(() => []);
  const nested = await Promise.all(entries.map((e) => (e.isDirectory() ? files(join(dir, e.name)) : [join(dir, e.name)])));
  return nested.flat();
}

/** 一个文件属于哪一层：apps/web、packages/ui……；packages/app 再细分到功能模块和壳 */
function area(path) {
  const parts = path.split('/');
  if (parts[0] === 'apps' || parts[0] === 'packages') {
    const base = `${parts[0]}/${parts[1]}`;
    if (base === 'packages/app' && parts[2] === 'src') {
      if (parts[3] === 'features' && parts[4] && CODE.test(parts[4]) === false) return { base, feature: parts[4] };
      if (parts[3] === 'shell') return { base, shell: true };
      if (parts[3] === 'platform') return { base, platform: true };
    }
    return { base };
  }
  return { base: parts[0] };
}

const failures = [];
const fail = (file, why) => failures.push(`${file}：${why}`);

for (const dir of SCANNED) {
  for (const file of (await files(dir)).filter((f) => CODE.test(f))) {
    const from = area(file);
    const source = await readFile(file, 'utf8');

    for (const [, specifier] of source.matchAll(IMPORT)) {
      const target = relative(ROOT, normalize(resolve(dirname(file), specifier)));
      const to = area(target);
      if (from.base === to.base && !from.base.startsWith('packages/app')) continue;

      // 应用之间不互相引用
      if (from.base.startsWith('apps/') && to.base.startsWith('apps/') && from.base !== to.base && LEGACY.get(file) !== to.base)
        fail(file, `应用之间不能互相引用（${to.base}）`);
      // 门户只用 ui、workbench、viewers
      if (from.base === 'apps/portal' && !['apps/portal', 'packages/ui', 'packages/workbench', 'packages/viewers'].includes(to.base))
        fail(file, `门户只能引用 packages/ui、workbench、viewers（引用了 ${to.base}）`);
      // packages 不引用 apps；packages/app 只被 apps 引用
      if (from.base.startsWith('packages/') && to.base.startsWith('apps/')) fail(file, `packages 不能引用应用（${to.base}）`);
      if (from.base.startsWith('packages/') && from.base !== 'packages/app' && to.base === 'packages/app') fail(file, 'packages/app 只给应用入口用');
      // packages/ui 只管长什么样：不请求数据、不引用 workbench 和 viewers
      if (from.base === 'packages/ui' && to.base !== 'packages/ui') fail(file, `packages/ui 不能引用 ${to.base}`);
      // 功能模块之间不互相引用；跨功能只经过 shared、注册表和路由
      if (from.feature && to.feature && from.feature !== to.feature) fail(file, `功能模块不能引用别的功能（features/${to.feature}）`);
      if (from.feature && to.shell) fail(file, '功能模块不能引用壳（shell）');
      if (from.shell && to.feature) fail(file, '壳只读注册表（features/index.ts），不引用具体功能');
    }

    // 浏览器本地存储只放界面偏好：令牌、会话、消息、项目内容不进去
    if (/localStorage\.(setItem|getItem)\([^)]*(?:token|session|message|project)/i.test(source)) fail(file, '敏感内容不能存进浏览器本地存储');
    // 新代码：不写行内样式；页面不自己判断是不是 Mac，问平台能力
    if (from.base === 'packages/app' || from.base === 'packages/ui') {
      if (/\bstyle=\{/.test(source)) fail(file, '不写行内 style，样式只用 atelier.css / ui.css / app.css 的类和变量');
      if (!from.platform && /\bhasNativeBridge\s*\(|\bisNative\s*\(/.test(source)) fail(file, '页面不判断是不是 Mac，用 usePlatform().capabilities');
    }
  }
}

if (failures.length) {
  console.error(failures.join('\n'));
  process.exit(1);
}
console.log('分层检查通过：应用之间、门户、packages、功能模块之间的引用，以及浏览器本地存储和行内样式。');
