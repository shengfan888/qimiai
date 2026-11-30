import { expect, test } from '@playwright/test';
import { spawnSync } from 'node:child_process';

test('旧页面不能在切换后的账号下自动恢复写入', async ({ browser }) => {
  test.skip(!process.env.FDE_DATABASE_URL?.includes('/fde_test_ui'), '需要隔离 UI 数据库');
  const fixture = spawnSync('.venv/bin/python', ['tools/frontend/session-fixture.py'], {
    encoding: 'utf8', env: process.env,
  });
  if (fixture.status !== 0) throw new Error(fixture.stderr || 'Synthetic session fixture failed');
  const second = JSON.parse(fixture.stdout) as { principal_id: string; cookie: string };
  const context = await browser.newContext({ storageState: '.local/browser/internal.json' });
  const page = await context.newPage();
  let releaseReads = () => {};
  try {
    await page.goto('http://localhost:5173/#/settings');
    const firstSave = page.waitForResponse(r => r.request().method() === 'PUT' && new URL(r.url()).pathname === '/v1/notifications/email-preference');
    await page.getByRole('button', { name: '保存通知偏好' }).click();
    expect((await firstSave).ok()).toBeTruthy();
    await expect(page.getByRole('button', { name: '保存通知偏好' })).toBeEnabled();
    // Keep background reads pending so this scenario specifically exercises the
    // CSRF recovery path. Otherwise a read may safely detect B first and abort
    // the old write before its CSRF retry, which is a different valid outcome.
    const gate = new Promise<void>(resolve => { releaseReads = resolve; });
    await page.route('**/v1/**', async route => {
      const request = route.request(), path = new URL(request.url()).pathname;
      if (request.method() === 'GET' && !['/v1/auth/me', '/v1/auth/csrf'].includes(path)) await gate;
      await route.continue().catch(() => undefined);
    });
    const writes: number[] = [];
    page.on('response', r => {
      if (r.request().method() === 'PUT' && new URL(r.url()).pathname === '/v1/notifications/email-preference') writes.push(r.status());
    });
    const rejected = page.waitForResponse(r => new URL(r.url()).pathname === '/v1/auth/csrf' && r.status() === 409);
    // Replace only this isolated browser context's cookie. No real IdP account,
    // fixture session or other browser's cookie is modified.
    await context.addCookies([{ name: 'fde_internal', value: second.cookie,
      domain: 'localhost', path: '/', httpOnly: true, secure: false, sameSite: 'Lax' }]);
    await page.getByRole('button', { name: '保存通知偏好' }).click();
    expect((await (await rejected).json()).code).toBe('identity_changed');
    releaseReads();
    await expect(page.getByRole('complementary').getByText('隔离检查身份 B', { exact: true })).toBeVisible();
    expect(writes).toEqual([403]);
    const preference = await page.request.get('http://localhost:5173/v1/notifications/email-preference');
    expect(preference.ok()).toBeTruthy();
    expect((await preference.json()).revision).toBe(0);
  } finally { releaseReads(); await context.close(); }
});
