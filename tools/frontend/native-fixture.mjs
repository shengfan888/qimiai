// 假的原生桥和本地包服务：在 Chrome 里跑真实的生产包，不连云端、不调 CLI、不录音。
// check-desktop.mjs（旧界面）和 check-shell.mjs（新界面）共用。
import { readFile } from 'node:fs/promises';
import { resolve, extname } from 'node:path';

const TYPES = { '.html': 'text/html', '.js': 'application/javascript', '.mjs': 'application/javascript', '.css': 'text/css', '.woff2': 'font/woff2' };

/** 把 dir（例如 dist/desktop）当成 https://<host>/ 提供给页面 */
export async function serveBundle(page, host, dir) {
  await page.route(`https://${host}/**`, async route => {
    const path = new URL(route.request().url()).pathname;
    try { const body = await readFile(resolve(dir, path === '/' ? 'index.html' : path.slice(1))); await route.fulfill({ body, contentType: path === '/' ? 'text/html' : TYPES[extname(path)] || 'application/octet-stream' }); }
    catch { await route.fulfill({ status: 404, body: 'Not found' }); }
  });
}

/** window.webkit.messageHandlers 的假实现：偏好、资料、会话存在页面的 localStorage（fixture:<键>） */
export async function installNativeFixture(page) {
  await page.addInitScript(() => {
    Object.defineProperty(Crypto.prototype, 'randomUUID', { value: undefined, configurable: true });
    const saved = key => JSON.parse(localStorage.getItem(`fixture:${key}`) || 'null');
    const put = (key, value) => localStorage.setItem(`fixture:${key}`, JSON.stringify(value));
    window.__calls = [];
    const actor = { id: '01944ca0-0000-7000-8000-000000000001', display_name: '本机检查', kind: 'internal', is_admin: false };
    const reply = (channel, message, result, error) => queueMicrotask(() => window.dispatchEvent(new CustomEvent(channel === 'workbench' ? 'fde-workbench-response' : 'fde-agent-response', { detail: { id: message.id, ok: !error, result, error } })));
    const handler = channel => ({ postMessage: message => {
      window.__calls.push({ channel, ...message });
      if (channel === 'workbench' && message.op !== 'bootstrap' && message.expectedActorID !== actor.id) return reply(channel, message, null, 'wrong_actor');
      let result;
      if (channel === 'workbench') {
        if (message.op === 'bootstrap') result = { actor, cloudConnected: false, backendOrigin: 'https://cloud.test', webOrigin: 'https://cloud.test' };
        else if (message.op === 'status') result = { cloudConnected: false, capture: { available: true, state: 'stopped' }, pendingMaterials: 0 };
        else if (message.op === 'materialsList') result = { items: saved('materials') || [] };
        else if (message.op === 'preferencesGet' || message.op === 'preferencesSet') {
          if (!/^[A-Za-z0-9_.:-]{1,100}$/.test(message.key)) return reply(channel, message, null, 'invalid_preference_key');
          if (message.op === 'preferencesSet') { put(message.key, message.body); result = { saved: true }; } else result = { value: saved(message.key) };
        } else if (message.op === 'materialSave') {
          result = { id: message.materialID || '01944ca0-0000-7000-8000-000000000010', title: message.title, kind: 'note', byteCount: message.text.length, createdAt: '2026-11-30T00:00:00Z', updatedAt: '2026-11-30T00:00:00Z', revision: (message.revision || 0) + 1, syncState: 'local' }; put('materials', [result]);
        } else if (message.op === 'captureStart' || message.op === 'openCloud') result = { opened: true };
        else return reply(channel, message, null, `unexpected workbench ${message.op}`);
      } else {
        const sessions = saved('sessions') || [];
        if (message.op === 'list') result = { items: sessions };
        else if (message.op === 'capabilities') result = { tool: message.tool, installed: true, model: { value: 'project-model', source: message.workspaceToken ? 'workspace config' : 'user config' }, effort: { value: 'medium', source: 'workspace config' }, models: [{ id: 'project-model', name: 'Workspace model', efforts: ['low', 'medium'] }], canSelectModel: true, canSelectEffort: true, permissions: true };
        else if (message.op === 'chooseWorkspace') result = { token: 'workspace-token', path: '/Users/local/project' };
        else if (message.op === 'create') { result = { id: '01944ca0-0000-7000-8000-000000000020', title: message.title, tool: message.tool, workspace: '/Users/local/project', runIDs: [], archived: false, state: 'ready', running: false, structured: true, options: { model: message.model, effort: message.effort, fullAccess: message.fullAccess } }; put('sessions', [...sessions, result]); }
        else if (message.op === 'read') result = { conversation: sessions.find(item => item.id === message.conversationID), messages: [], attachments: [] };
        else return reply(channel, message, null, `unexpected agent ${message.op}`);
      }
      reply(channel, message, result);
    } });
    window.webkit = { messageHandlers: { workbench: handler('workbench'), agentSession: handler('agentSession') } };
  });
}
