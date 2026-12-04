import { expect, test } from '@playwright/test';
import { readFile } from 'node:fs/promises';
import { extname, resolve, sep } from 'node:path';

// The real production portal, with only the network boundary controlled. Unlike
// message-recovery.spec.ts this specifically cancels CSRF before any message POST.
test('权限刷新取消发送准备时，界面保留原发送并等待用户核验', async ({ page }) => {
  const projectID = '01944ca0-0000-7000-8000-000000000001';
  const conversationID = '01944ca0-0000-7000-8000-000000000002';
  const actorID = '01944ca0-0000-7000-8000-000000000003';
  const origin = 'https://portal-preflight.test';
  const messagePath = `/v1/portal/conversations/${conversationID}/messages`;
  const actor = { id: actorID, kind: 'customer', display_name: '取消发送测试', is_admin: false };
  const message = '权限刷新前已输入的原文';
  const sent: { key?: string; payload: unknown }[] = [];
  const unexpected: string[] = [];
  const errors: string[] = [];
  let csrfReads = 0;
  let releaseCSRF!: () => void;
  const csrfGate = new Promise<void>(resolve => { releaseCSRF = resolve; });
  const root = resolve('dist/portal');
  page.on('pageerror', error => errors.push(error.message));
  await page.route(`${origin}/**`, async route => {
    const request = route.request(), pathname = new URL(request.url()).pathname;
    if (!pathname.startsWith('/v1/')) {
      const file = resolve(root, pathname === '/' ? 'index.html' : pathname.slice(1));
      if (!file.startsWith(root + sep)) throw new Error('Fixture path outside portal bundle');
      const types: Record<string, string> = { '.html': 'text/html', '.js': 'application/javascript', '.css': 'text/css', '.woff2': 'font/woff2' };
      await route.fulfill({ body: await readFile(file), contentType: types[extname(file)] || 'application/octet-stream' });
      return;
    }
    let value: unknown;
    if (pathname === '/v1/auth/me') value = actor;
    else if (pathname === '/v1/auth/csrf') {
      csrfReads++;
      if (csrfReads === 1) await csrfGate;
      value = { csrf_token: 'fixture-token' };
    } else if (pathname === `/v1/portal/projects/${projectID}`)
      value = { id: projectID, name: '权限恢复检查', status: 'active' };
    else if (pathname === `/v1/portal/conversations/${conversationID}`)
      value = { id: conversationID, project_id: projectID, title: '讨论', kind: 'customer_group', membership: { history_since: '2026-12-04T00:00:00Z' } };
    else if (pathname === messagePath && request.method() === 'POST') {
      sent.push({ key: request.headers()['idempotency-key'], payload: request.postDataJSON() });
      value = { id: '01944ca0-0000-7000-8000-000000000004', ...request.postDataJSON() };
    } else if (pathname === messagePath) value = { items: [] };
    else if (pathname === '/v1/portal/notifications/summary') value = { unread_count: 0 };
    else if (pathname === '/v1/portal/events/baseline') value = { cursor: 0 };
    else if (pathname === '/v1/portal/events') {
      await route.fulfill({ contentType: 'text/event-stream', body: ': fixture heartbeat\n\n' }); return;
    } else { unexpected.push(`${request.method()} ${pathname}`); value = { items: [] }; }
    await route.fulfill({ json: value });
  });
  try {
    await page.goto(`${origin}/#/projects/${projectID}/conversations/${conversationID}`);
    const compose = page.locator('[data-compose]'), editor = compose.getByLabel('消息内容', { exact: true });
    await editor.fill(message);
    await compose.getByRole('button', { name: '发送消息', exact: true }).click();
    await expect.poll(() => csrfReads).toBe(1);
    const key = `fde:message:v1:portal:${actorID}:${conversationID}`;
    const original = await page.evaluate(key => JSON.parse(sessionStorage.getItem(key) || 'null'), key);
    expect(original.payload.body).toBe(message); expect(sent).toEqual([]);
    // This is the same permission-generation invalidation invoked by the real
    // SSE authorization_changed handler. It must abort the pending CSRF read.
    const cancelled = page.waitForEvent('requestfailed', request => new URL(request.url()).pathname === '/v1/auth/csrf');
    await page.evaluate(() => window.dispatchEvent(new Event('fde-permissions-changed')));
    await cancelled; releaseCSRF();
    const recover = compose.getByRole('button', { name: '核验并继续原发送', exact: true });
    await expect(recover).toBeEnabled(); await expect(editor).toBeDisabled(); await expect(editor).toHaveValue(message);
    expect(sent).toEqual([]); // Revalidation itself must never replay a write.
    await recover.click();
    await expect(editor).toBeEditable(); await expect(editor).toHaveValue('');
    expect(sent).toEqual([{ key: original.key, payload: original.payload }]);
    expect(await page.evaluate(key => sessionStorage.getItem(key), key)).toBeNull();
    expect(unexpected).toEqual([]); expect(errors).toEqual([]);
  } finally { releaseCSRF(); }
});
