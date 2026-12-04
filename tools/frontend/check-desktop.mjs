// Focused DOM integration using the real production bundles and deterministic native/API fixtures.
// No CLI, cloud write, account connection, recording, or model invocation is performed.
import { chromium } from '@playwright/test';
import { installNativeFixture, serveBundle } from './native-fixture.mjs';
import { readFile, mkdir } from 'node:fs/promises';
import { resolve, extname } from 'node:path';
import assert from 'node:assert/strict';
const browser = await chromium.launch({ channel: process.env.FDE_E2E_BROWSER_CHANNEL || 'chrome', headless: true });
const context = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
const screenshotDirectory = resolve('.local/desktop-ui-check'); await mkdir(screenshotDirectory, { recursive: true });
const errors = [];
try {
  const page = await context.newPage(); page.on('pageerror', error => errors.push(error.message));
  await serveBundle(page, 'desktop.test', 'dist/desktop');
  await installNativeFixture(page);
  await page.goto('https://desktop.test/index.html');
  await page.getByRole('heading', { name: '我的工作', exact: true }).waitFor();
  await page.getByRole('button', { name: '写资料', exact: true }).click();
  await page.getByLabel('正文', { exact: true }).fill('离线草稿在原生持久存储恢复。');
  await page.getByText('草稿已保存在本机，关窗后可继续。', { exact: true }).waitFor();
  await page.getByRole('button', { name: '收起编辑器' }).click();
  await page.reload(); await page.getByRole('button', { name: '写资料', exact: true }).click();
  assert.equal(await page.getByLabel('正文', { exact: true }).inputValue(), '离线草稿在原生持久存储恢复。');
  await page.getByRole('button', { name: '保存到本地资料' }).click();
  await page.getByText('仅保存在本机', { exact: true }).waitFor();
  await page.getByRole('button', { name: '收起编辑器' }).click();
  await page.getByRole('link', { name: 'Agent', exact: true }).click();
  await page.getByRole('button', { name: '新会话', exact: true }).click();
  await page.getByRole('button', { name: 'Codex', exact: true }).click();
  await page.getByRole('button', { name: '选择工作区', exact: true }).click();
  await page.getByText('/Users/local/project', { exact: true }).waitFor();
  assert.equal(await page.getByLabel('模型', { exact: true }).inputValue(), '');
  assert.equal(await page.getByLabel('推理强度', { exact: true }).inputValue(), '');
  assert.deepEqual(await page.getByLabel('推理强度', { exact: true }).locator('option').evaluateAll(options => options.map(option => option.value)), ['', 'low', 'medium']);
  await page.getByLabel('这次想做什么？', { exact: true }).fill('只建立会话，保留未发送任务');
  await page.getByRole('button', { name: '创建会话，继续编辑' }).click();
  await page.getByLabel('发送消息', { exact: true }).waitFor();
  assert.equal(await page.getByLabel('发送消息', { exact: true }).inputValue(), '只建立会话，保留未发送任务');
  const calls = await page.evaluate(() => window.__calls);
  const created = calls.find(item => item.op === 'create'); assert.equal(created.effort, ''); assert.equal(created.model, '');
  assert.equal(calls.filter(item => item.op === 'send' || item.op === 'request').length, 0, 'Offline boot and draft creation must not contact cloud or send tasks');
  await page.screenshot({ path: resolve(screenshotDirectory, 'desktop-agent.png'), fullPage: true });
  await page.setViewportSize({ width: 390, height: 844 });
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true, 'Desktop narrow layout must not overflow');
  await page.screenshot({ path: resolve(screenshotDirectory, 'desktop-narrow.png'), fullPage: true });

  const cloud = await context.newPage(); cloud.on('pageerror', error => errors.push(error.message));
  let unlocked = false, expiresAt = '', sensitiveCalls = 0;
  await cloud.route('https://cloud.test/**', async route => {
    const url = new URL(route.request().url());
    if (url.pathname.startsWith('/v1/')) {
      let body;
      if (url.pathname === '/v1/auth/me') body = { id: '01944ca0-0000-7000-8000-000000000001', display_name: '管理员检查', kind: 'internal', is_admin: true };
      else if (url.pathname === '/v1/auth/admin/status') body = { is_admin: true, unlocked, expires_at: unlocked ? expiresAt : null };
      else if (url.pathname === '/v1/events/baseline') body = { cursor: 0 };
      else if (url.pathname === '/v1/events') return route.fulfill({ status: 200, contentType: 'text/event-stream', body: ': ready\n\n' });
      else { sensitiveCalls++; body = { items: [], next_cursor: null }; }
      return route.fulfill({ json: body });
    }
    try { const body = await readFile(resolve('dist/web', url.pathname === '/' ? 'index.html' : url.pathname.slice(1))); await route.fulfill({ body, contentType: ({ '.html': 'text/html', '.js': 'application/javascript', '.mjs': 'application/javascript', '.css': 'text/css', '.woff2': 'font/woff2' })[extname(url.pathname)] || (url.pathname === '/' ? 'text/html' : 'application/octet-stream') }); }
    catch { await route.fulfill({ status: 404, body: 'Not found' }); }
  });
  await cloud.goto('https://cloud.test/?desktop_management=1#/management');
  await cloud.getByRole('heading', { name: '云端管理已锁定' }).waitFor();
  assert.equal(await cloud.getByRole('link', { name: '返回工作台' }).count(), 0);
  await cloud.evaluate(() => { location.hash = '/projects'; });
  await cloud.getByRole('heading', { name: '云端管理已锁定' }).waitFor(); assert.equal(sensitiveCalls, 0);
  unlocked = true; expiresAt = new Date(Date.now() + 5000).toISOString();
  await cloud.goto('https://cloud.test/?desktop_management=1#/management/projects');
  await cloud.reload(); // A completed OIDC redirect starts a fresh document, unlike hash navigation.
  await cloud.getByRole('heading', { name: '项目', exact: true }).waitFor();
  await cloud.getByRole('heading', { name: '云端管理已锁定' }).waitFor();
  assert.equal(await cloud.getByRole('heading', { name: '项目', exact: true }).count(), 0);
  await cloud.screenshot({ path: resolve(screenshotDirectory, 'management-expired.png'), fullPage: true });
  assert.deepEqual(errors, []);
  console.log('Passed: offline native bootstrap, durable note reload/save, native key validation, actual workspace capabilities, empty model/effort inheritance, no model/cloud calls, responsive layout, mirror no-escape gate and expiry cleanup.');
  console.log(`Screenshots: ${screenshotDirectory}`);
} finally { await browser.close(); }
