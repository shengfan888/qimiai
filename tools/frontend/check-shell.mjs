// 新界面（工坊）的验收：真实的生产包 ＋ 假的原生桥，在 Chrome 里走一遍 F0 的验收点。
// 不连云端、不调 CLI、不录音。先 npm run build，再 npm run check:shell。
// Safari 18（macOS 15 的内嵌页）缺锚点定位和 field-sizing：用 fde.debug.compat=safari18 强制走回退，再走一遍。
import { chromium } from '@playwright/test';
import { mkdir } from 'node:fs/promises';
import { resolve } from 'node:path';
import assert from 'node:assert/strict';
import { installNativeFixture, serveBundle } from './native-fixture.mjs';

const shots = resolve('.local/shell-check');
await mkdir(shots, { recursive: true });
const browser = await chromium.launch({ channel: process.env.FDE_E2E_BROWSER_CHANNEL || 'chrome', headless: true });
const errors = [];
const near = (actual, expected, label) => assert.ok(Math.abs(actual - expected) <= 2, `${label}：${actual} 应约等于 ${expected}`);
const dir = page => page.evaluate(() => document.documentElement.dataset.dir);
const rect = locator => locator.evaluate(element => { const r = element.getBoundingClientRect(); return { top: r.top, bottom: r.bottom, left: r.left, right: r.right, height: r.height }; });

async function desktop(compat) {
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  page.on('pageerror', error => errors.push(`${compat}：${error.message}`));
  await serveBundle(page, 'desktop.test', 'dist/desktop');
  await installNativeFixture(page);

  // 默认是旧界面；在旧界面的设置里打开新界面，整页重新载入
  await page.goto('https://desktop.test/index.html');
  await page.getByText('你好，本机检查').waitFor();
  assert.equal(await dir(page), 'graphite', '默认应是旧界面');
  if (compat === 'safari18') await page.evaluate(() => localStorage.setItem('fde.debug.compat', 'safari18'));
  await page.evaluate(() => { location.hash = '/settings'; });
  await page.getByRole('switch', { name: '使用新界面' }).click();
  await page.waitForFunction(() => document.documentElement.dataset.dir === 'atelier');
  await page.getByRole('navigation', { name: '主导航' }).waitFor();
  await page.evaluate(() => { location.hash = '/'; });
  assert.deepEqual(await page.getByRole('navigation', { name: '主导航' }).getByRole('link').allInnerTexts(), ['我的工作', '资料', '雷达', '项目']);
  const flags = await page.evaluate(() => [document.documentElement.hasAttribute('data-no-anchor'), document.documentElement.hasAttribute('data-no-field-sizing')]);
  assert.deepEqual(flags, compat === 'safari18' ? [true, true] : [false, false], `回退开关（${compat}）`);
  assert.equal(await page.evaluate(() => document.documentElement.hasAttribute('data-theme')), false, '默认跟随系统明暗');

  // 输入框按内容长高
  const input = page.getByRole('textbox', { name: '开始一个 Agent 会话' });
  const before = (await rect(input)).height;
  await input.fill('第一行\n第二行\n第三行\n第四行');
  const after = (await rect(input)).height;
  assert.ok(after > before + 40, `输入框应长高：${before} → ${after}`);
  await page.screenshot({ path: resolve(shots, `home-${compat}.png`) });

  // 菜单贴着按钮弹出：按钮靠右，菜单右边对齐按钮右边，顶边在按钮下面 6px
  const trigger = page.getByRole('button', { name: /账号和外观/ });
  await trigger.click();
  const menu = page.getByRole('menu');
  await menu.waitFor();
  await page.waitForTimeout(300); // 等打开动画（缩放）结束再量
  const [t, m] = [await rect(trigger), await rect(menu)];
  near(m.top, t.bottom + 6, `菜单顶边（${compat}）`);
  near(m.right, t.right, `菜单右边（${compat}）`);
  await page.getByRole('menuitemradio', { name: '深色' }).click();
  assert.equal(await page.evaluate(() => document.documentElement.dataset.theme), 'dark');
  await page.screenshot({ path: resolve(shots, `menu-dark-${compat}.png`) });
  await page.keyboard.press('Escape');
  await menu.waitFor({ state: 'hidden' });

  // 设置页：明暗分段、回到旧界面
  await page.getByRole('link', { name: '设置' }).click();
  await page.getByRole('radiogroup', { name: '明暗' }).getByText('浅色').click();
  assert.equal(await page.evaluate(() => document.documentElement.dataset.theme), 'light');
  await page.screenshot({ path: resolve(shots, `settings-${compat}.png`) });

  // 窄窗口：没有横向滚动，侧栏收起
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForTimeout(100);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true, '窄窗口不应横向滚动');
  assert.equal(await page.locator('.app').getAttribute('data-sidebar'), 'closed', '窄窗口侧栏应收起');
  await page.screenshot({ path: resolve(shots, `narrow-${compat}.png`) });
  await page.setViewportSize({ width: 1440, height: 900 });

  await page.getByRole('switch', { name: '使用新界面' }).click();
  await page.waitForFunction(() => document.documentElement.dataset.dir === 'graphite');
  await page.getByText('Mac 桌面端设置与连接').waitFor(); // 切回后停在同一个地址：旧界面的设置页
  await context.close();
}

async function web() {
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await context.newPage();
  page.on('pageerror', error => errors.push(`web：${error.message}`));
  await serveBundle(page, 'cloud.test', 'dist/web');
  await page.route('https://cloud.test/v1/**', route => {
    const path = new URL(route.request().url()).pathname;
    if (path === '/v1/auth/me') return route.fulfill({ json: { id: '01944ca0-0000-7000-8000-000000000001', display_name: '网页检查', kind: 'internal', is_admin: false } });
    if (path === '/v1/events/baseline') return route.fulfill({ json: { cursor: 0 } });
    if (path === '/v1/events') return route.fulfill({ status: 200, contentType: 'text/event-stream', body: ': ready\n\n' });
    return route.fulfill({ json: { items: [], next_cursor: null } });
  });
  await page.addInitScript(() => localStorage.setItem('fde.ui.shell', JSON.stringify('atelier')));
  await page.goto('https://cloud.test/');
  await page.getByRole('navigation', { name: '主导航' }).waitFor();
  assert.equal(await dir(page), 'atelier', 'Web 打开开关后应是新界面');
  await page.screenshot({ path: resolve(shots, 'web-home.png') });
  // Mac 打开的云端管理窗口在 F6 之前一直用旧界面
  await page.goto('https://cloud.test/?desktop_management=1#/management');
  await page.waitForFunction(() => document.getElementById('root')?.childElementCount > 0);
  assert.equal(await dir(page), 'graphite', '云端管理应保持旧界面');
  await context.close();
}

try {
  await desktop('native');
  await desktop('safari18');
  await web();
  assert.deepEqual(errors, []);
  console.log('通过：旧界面里打开新界面、侧栏四个入口、输入框长高、菜单贴着按钮弹出、明暗切换、窄窗口、切回旧界面；Safari 18 回退同样通过；Web 新界面与云端管理保持旧界面。');
  console.log(`截图：${shots}`);
} finally {
  await browser.close();
}
