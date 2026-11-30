import { expect, test, type Response } from '@playwright/test';
import { randomUUID } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import process from 'node:process';

type Seed = { projectURL?: string; projectID?: string; conversationID?: string };
type Payload = { body: string; references: Record<string, unknown>[]; client_message_id: string };
type Message = { id?: string; body?: string; code?: string };
type ObservationWindow = Window & { fdeRecoveryEvents?: { created: number; opened: number; changed: number } };
const seedPath = resolve('.local/browser/project.json');
const seed = existsSync(seedPath) ? JSON.parse(readFileSync(seedPath, 'utf8')) as Seed : {};
const projectURL = process.env.FDE_E2E_PROJECT_URL || seed.projectURL;
const statePath = process.env.FDE_E2E_STORAGE_STATE || resolve('.local/browser/internal.json');
const authenticated = existsSync(statePath);
test.use(authenticated ? { storageState: statePath } : {});

function deferred<T>() {
  let resolve!: (value: T) => void, reject!: (reason: unknown) => void;
  const promise = new Promise<T>((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

test('真实发送回执丢失后跨权限世代恢复，消息只保存一次', async ({ page, context }) => {
  test.skip(!projectURL || !seed.projectID || !seed.conversationID || !authenticated,
    '需要真实 workflow 生成的 project.json 与 internal.json');
  test.setTimeout(120_000);
  const projectID = seed.projectID!, conversationID = seed.conversationID!;
  const conversationURL = new URL(projectURL!);
  conversationURL.hash = `/projects/${projectID}/conversations/${conversationID}`;
  const path = `/v1/conversations/${conversationID}/messages`;
  const body = `原发送恢复验收 ${randomUUID()}：服务端已保存，回执暂未收到。`;
  const attempts: { key: string | undefined; wire: string; payload: Payload }[] = [];
  const committed = deferred<{ status: number; message: Message }>();
  const dropResponse = deferred<void>(), dropped = deferred<void>();
  let held = false;

  // Observe native SSE events without manufacturing an authorization change.
  await page.addInitScript(() => {
    const observed = window as ObservationWindow;
    observed.fdeRecoveryEvents = { created: 0, opened: 0, changed: 0 };
    const NativeEventSource = window.EventSource;
    window.EventSource = class extends NativeEventSource {
      constructor(url: string | URL, options?: EventSourceInit) {
        super(url, options);
        if (new URL(String(url), location.href).pathname !== '/v1/events') return;
        observed.fdeRecoveryEvents!.created++;
        this.addEventListener('open', () => { observed.fdeRecoveryEvents!.opened++; });
        this.addEventListener('authorization_changed', () => { observed.fdeRecoveryEvents!.changed++; });
      }
    };
  });
  page.on('request', request => {
    if (request.method() === 'POST' && new URL(request.url()).pathname === path) {
      attempts.push({ key: request.headers()['idempotency-key'], wire: request.postData() || '',
        payload: request.postDataJSON() as Payload });
    }
  });
  await page.route(`**${path}`, async route => {
    if (route.request().method() !== 'POST' || held) { await route.continue(); return; }
    held = true;
    try {
      // The real API commits. Only delivery of its first response is withheld.
      const response = await route.fetch();
      committed.resolve({ status: response.status(), message: await response.json() as Message });
      if (response.status() !== 200) { await route.fulfill({ response }); return; }
      await dropResponse.promise;
      await route.abort('connectionreset').catch(() => undefined);
      await response.dispose();
    } catch (error) { committed.reject(error); throw error; }
    finally { dropped.resolve(); }
  });
  const peer = await context.newPage();
  try {
    await page.goto(conversationURL.href);
    await peer.goto(projectURL!);
    const compose = page.locator('[data-compose]');
    const editor = compose.getByLabel('消息内容', { exact: true });
    await expect(editor).toBeEditable();
    await expect.poll(() => page.evaluate(() => (window as ObservationWindow).fdeRecoveryEvents?.created || 0)).toBeGreaterThan(0);
    await editor.fill(body);
    await compose.getByRole('button', { name: '发送消息', exact: true }).click();
    const first = await committed.promise;
    expect(first.status).toBe(200); expect(first.message.body).toBe(body);
    expect(first.message.id).toBeTruthy();
    // An idle SSE response can remain unflushed until its 25-second heartbeat.
    // Our real message now supplies an event; establish the live stream before
    // changing policy so its initial snapshot definitely predates the change.
    await expect.poll(() => page.evaluate(() => (window as ObservationWindow).fdeRecoveryEvents?.opened || 0), { timeout: 35_000 }).toBeGreaterThan(0);
    expect(attempts).toHaveLength(1);
    const original = attempts[0];
    expect(original.key).toMatch(/^[0-9a-f-]{36}$/);
    expect(original.payload.client_message_id).toMatch(/^[0-9a-f-]{36}$/);
    expect(original.payload.references).toEqual([]);
    await expect(editor).toBeDisabled();

    // Reapply only the existing active owner role. This changes the policy
    // revision without granting, revoking or replacing any member's access.
    const membership = await peer.evaluate(async ({ projectID }) => {
      async function read<T>(path: string): Promise<T> {
        const response = await fetch(path, { credentials: 'include', cache: 'no-store' });
        if (!response.ok) throw new Error(`真实准备请求失败：${response.status} ${path}`);
        return await response.json() as T;
      }
      const actor = await read<{ id: string }>('/v1/auth/me?surface=internal');
      const project = await read<{ owner_id: string; revision: number }>(`/v1/projects/${projectID}`);
      const members = await read<{ items: { principal_id: string; role: string; active: boolean }[] }>(`/v1/projects/${projectID}/members`);
      const owner = members.items.find(value => value.principal_id === project.owner_id);
      if (!owner || owner.role !== 'owner' || !owner.active) throw new Error('Fixture 当前 owner 状态不符合原值重写条件');
      const csrf = await read<{ csrf_token: string }>('/v1/auth/csrf?surface=internal');
      const response = await fetch(`/v1/projects/${projectID}/members/${project.owner_id}`, {
        method: 'PUT', credentials: 'include', cache: 'no-store', headers: {
          'Content-Type': 'application/json', 'X-CSRF-Token': csrf.csrf_token, 'X-FDE-Principal': actor.id,
          'Idempotency-Key': crypto.randomUUID(), 'If-Match': String(project.revision),
        }, body: JSON.stringify({ role: owner.role, active: owner.active }),
      });
      const result = await response.json() as { role?: string; active?: boolean; project_revision?: number; code?: string };
      return { status: response.status, actorID: actor.id, oldRevision: project.revision, result };
    }, { projectID });
    expect(membership.status).toBe(200);
    expect(membership.result).toMatchObject({ role: 'owner', active: true, project_revision: membership.oldRevision + 1 });
    await expect.poll(() => page.evaluate(() => (window as ObservationWindow).fdeRecoveryEvents?.changed || 0)).toBeGreaterThan(0);
    const retry = compose.getByRole('button', { name: '核验并继续原发送', exact: true });
    await expect(retry).toBeEnabled();
    await expect(editor).toBeDisabled(); await expect(editor).toHaveValue(body);
    await expect(compose.getByRole('status')).toContainText('发送结果尚未确认');
    const pendingKey = `fde:message:v1:internal:${membership.actorID}:${conversationID}`;
    const draftKey = `fde:draft:v1:internal:${membership.actorID}:${conversationID}`;
    const restored = await page.evaluate(key => JSON.parse(sessionStorage.getItem(key) || 'null') as { key: string; payload: Payload } | null, pendingKey);
    expect(restored).toEqual({ key: original.key, payload: original.payload });
    dropResponse.resolve(); await dropped.promise;

    async function retryOnce() {
      const response = page.waitForResponse(async (value: Response) => {
        if (value.request().method() !== 'POST' || new URL(value.url()).pathname !== path) return false;
        const result = await value.json() as Message;
        // The shared API may transparently refresh another tab's rotated CSRF
        // token. Its explicit rejection must preserve the same operation key.
        return result.code !== 'csrf_invalid';
      });
      await retry.click();
      const value = await response;
      return { status: value.status(), message: await value.json() as Message };
    }
    let result = await retryOnce();
    expect(attempts.every(value => value.key === original.key)).toBe(true);
    const policyRejected = result.message.code === 'idempotency_policy_changed';
    const beforeRecheck = attempts.length;
    if (policyRejected) {
      expect(result.status).toBe(409);
      await expect(retry).toBeEnabled();
      await expect(editor).toBeDisabled(); await expect(editor).toHaveValue(body);
      result = await retryOnce();
      const newKeys = new Set(attempts.slice(beforeRecheck).map(value => value.key));
      expect(newKeys.size).toBe(1); expect([...newKeys][0]).not.toBe(original.key);
    }
    expect(result.status).toBe(200); expect(result.message.id).toBe(first.message.id);
    expect(result.message.body).toBe(body);
    expect(attempts.length).toBeGreaterThanOrEqual(2);
    for (const attempt of attempts) {
      expect(attempt.payload).toEqual(original.payload);
      expect(attempt.wire).toBe(original.wire);
    }
    expect(new Set(attempts.map(value => value.key)).size).toBe(policyRejected ? 2 : 1);
    await expect(editor).toBeEditable(); await expect(editor).toHaveValue('');
    await expect.poll(() => page.evaluate(({ pendingKey, draftKey }) => ({
      pending: sessionStorage.getItem(pendingKey), draft: sessionStorage.getItem(draftKey),
    }), { pendingKey, draftKey })).toEqual({ pending: null, draft: null });

    const messages = await peer.evaluate(async ({ path, body }) => {
      let after: string | undefined; const cursors = new Set<string>(), matches: string[] = [];
      let pages = 0;
      do {
        const query = new URLSearchParams({ limit: '2', ...(after ? { after } : {}) });
        const response = await fetch(`${path}?${query}`, { credentials: 'include', cache: 'no-store' });
        if (!response.ok) throw new Error(`真实消息分页失败：${response.status}`);
        const result = await response.json() as { items: { id: string; body: string }[]; next_cursor?: string | null };
        matches.push(...result.items.filter(value => value.body === body).map(value => value.id));
        pages++;
        after = result.next_cursor || undefined;
        if (after && cursors.has(after)) throw new Error('消息分页游标没有前进');
        if (after) cursors.add(after);
        if (pages > 100) throw new Error('Fixture 消息分页超出检查范围');
      } while (after);
      return { matches, pages };
    }, { path, body });
    expect(messages.pages).toBeGreaterThan(0);
    expect(messages.matches).toEqual([first.message.id]);
  } finally {
    dropResponse.resolve();
    await peer.close();
  }
});
