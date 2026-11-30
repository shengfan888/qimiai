import { expect, test, type Page } from '@playwright/test';
import { createHash, randomUUID } from 'node:crypto';
import process from 'node:process';

// Runs against the Owner-provided authenticated project and real API/S3 worker.
// No API success response is fabricated. The one intercepted PUT is deliberately
// aborted to exercise durable recovery of an uncertain transport operation.
const projectURL = process.env.FDE_E2E_PROJECT_URL;
const storageState = process.env.FDE_E2E_STORAGE_STATE;
test.use(storageState ? { storageState } : {});
test.describe('真实文件上传与受控预览', () => {
  test.skip(!projectURL, '需要 Owner 提供 FDE_E2E_PROJECT_URL 及已认证的浏览器状态');
  test.setTimeout(180_000);

  async function openUpload(page: Page) {
    await page.goto(projectURL!);
    if(await page.locator('[data-upload-panel], [data-batch-upload-panel]').isVisible().catch(()=>false))await page.reload();
    // The configured URL may point directly at project materials or its parent.
    const materials = page.getByRole('button', { name: '资料', exact: true });
    if (await materials.isVisible().catch(() => false)) await materials.click();
    await page.getByRole('button', { name: '上传文件', exact: true }).click();
    await expect(page.locator('[data-upload-panel], [data-batch-upload-panel]')).toBeVisible();
  }
  const isCommit = (url: string) => /\/v1(?:\/portal)?\/uploads\/[^/]+\/commit$/.test(new URL(url).pathname);
  async function upload(page: Page, name: string, buffer: Buffer, mimeType: string) {
    await openUpload(page);
    const panel = page.locator('[data-upload-panel], [data-batch-upload-panel]');
    await panel.getByLabel(/^选择(多个)?上传文件$/).setInputFiles({ name, buffer, mimeType });
    await expect(panel.getByText('文件校验完成，尚未开始传输')).toBeVisible();
    const committed = page.waitForResponse(response => isCommit(response.url()) && response.request().method() === 'POST');
    await panel.getByRole('button', { name: /^(开始上传|开始批量上传)$/ }).click();
    const response = await committed;
    expect(response.ok()).toBeTruthy();
    const version = await response.json() as { id: string; sha256: string; size: number };
    expect(version.sha256).toBe(createHash('sha256').update(buffer).digest('hex'));
    expect(version.size).toBe(buffer.length);
    if (await page.locator('[data-batch-upload-panel]').isVisible().catch(() => false)) await expect(panel.locator('[data-status="complete"]')).toHaveCount(1);
    const close = panel.getByRole('button', { name: '关闭上传' });
    if (await close.isVisible().catch(() => false)) await close.click();
    return version;
  }

  test('分片暂停后刷新，重新选同哈希文件沿原会话完成', async ({ page }) => {
    const name = `browser-resume-${randomUUID()}.txt`;
    const buffer = Buffer.alloc(8 * 1024 * 1024 + 128, 'a');
    let creates = 0, paused = false;
    const commitKeys = new Set<string>();
    page.on('request', request => {
      if (request.method() === 'POST' && /\/v1(?:\/portal)?\/uploads$/.test(new URL(request.url()).pathname)) creates++;
      if (isCommit(request.url())) commitKeys.add(request.headers()['idempotency-key']);
    });
    let reached!: () => void, release!: () => void;
    const secondPart = new Promise<void>(resolve => { reached = resolve; });
    const resume = new Promise<void>(resolve => { release = resolve; });
    await page.route('**/*', async route => {
      const request = route.request();
      if (!paused && request.method() === 'PUT' && new URL(request.url()).searchParams.get('partNumber') === '2') {
        paused = true; reached(); await resume; await route.abort('aborted').catch(() => undefined); return;
      }
      await route.continue();
    });
    await openUpload(page);
    const panel = page.locator('[data-upload-panel], [data-batch-upload-panel]');
    await panel.getByLabel(/^选择(多个)?上传文件$/).setInputFiles({ name, buffer, mimeType: 'text/plain' });
    await expect(panel.getByText('文件校验完成，尚未开始传输')).toBeVisible();
    await panel.getByRole('button', { name: /^(开始上传|开始批量上传)$/ }).click();
    await secondPart;
    await panel.getByRole('button', { name: '暂停上传' }).click(); release();
    await expect(panel.getByText('已暂停，原上传记录已保留')).toBeVisible();
    await openUpload(page);
    await panel.getByLabel(/^选择(多个)?上传文件$/).setInputFiles({ name, buffer, mimeType: 'text/plain' });
    await expect(panel.getByText('原文件哈希已匹配，可继续原操作')).toBeVisible();
    const committed = page.waitForResponse(response => isCommit(response.url()) && response.request().method() === 'POST');
    await panel.getByRole('button', { name: /^(继续原操作|继续未完成上传)$/ }).click();
    const response = await committed;
    expect(response.ok()).toBeTruthy();
    const version = await response.json() as { sha256: string; size: number };
    expect(version.sha256).toBe(createHash('sha256').update(buffer).digest('hex'));
    expect(version.size).toBe(buffer.length);
    expect(creates).toBe(1); expect(commitKeys.size).toBe(1);
  });

  test('批量逐个传输，失败条目沿原会话重试', async ({ page }) => {
    const files = [0, 1].map(index => ({ name: `browser-batch-${index}-${randomUUID()}.txt`,
      buffer: Buffer.from(`批量上传真实原件 ${index}`), mimeType: 'text/plain' }));
    const created: string[] = [];
    page.on('request', request => {
      if (request.method() === 'POST' && /\/v1(?:\/portal)?\/uploads$/.test(new URL(request.url()).pathname)) {
        const body = request.postDataJSON() as { filename: string }; created.push(body.filename);
      }
    });
    let intercepted = false, reached!: () => void, release!: () => void;
    const firstPart = new Promise<void>(resolve => { reached = resolve; });
    const abortPart = new Promise<void>(resolve => { release = resolve; });
    await page.route('**/*', async route => {
      const request = route.request();
      if (!intercepted && request.method() === 'PUT' && new URL(request.url()).searchParams.has('partNumber')) {
        intercepted = true; reached(); await abortPart; await route.abort('failed').catch(() => undefined); return;
      }
      await route.continue();
    });
    await openUpload(page);
    const panel = page.locator('[data-batch-upload-panel]');
    await expect(panel).toBeVisible();
    await panel.getByLabel('选择多个上传文件', { exact: true }).setInputFiles(files);
    await expect(panel.locator('[data-status="ready"]')).toHaveCount(2);
    const first = panel.locator('[data-upload-item]').filter({ hasText: files[0].name });
    const second = panel.locator('[data-upload-item]').filter({ hasText: files[1].name });
    const secondCommit = page.waitForResponse(response => isCommit(response.url()) && response.request().method() === 'POST');
    await panel.getByRole('button', { name: '开始批量上传', exact: true }).click();
    await firstPart;
    try {
      await expect(second).toHaveAttribute('data-status', 'ready');
      expect(created).toEqual([files[0].name]);
    } finally { release(); }
    const secondResponse = await secondCommit;
    expect(secondResponse.ok()).toBeTruthy();
    const secondVersion = await secondResponse.json() as { sha256: string; size: number };
    expect(secondVersion.sha256).toBe(createHash('sha256').update(files[1].buffer).digest('hex'));
    expect(secondVersion.size).toBe(files[1].buffer.length);
    await expect(first).toHaveAttribute('data-status', 'failed');
    await expect(second).toHaveAttribute('data-status', 'complete');
    const firstCommit = page.waitForResponse(response => isCommit(response.url()) && response.request().method() === 'POST');
    await first.getByRole('button', { name: `重试 ${files[0].name}`, exact: true }).click();
    const firstResponse = await firstCommit;
    expect(firstResponse.ok()).toBeTruthy();
    const firstVersion = await firstResponse.json() as { sha256: string; size: number };
    expect(firstVersion.sha256).toBe(createHash('sha256').update(files[0].buffer).digest('hex'));
    expect(firstVersion.size).toBe(files[0].buffer.length);
    await expect(panel.locator('[data-status="complete"]')).toHaveCount(2);
    expect(created).toEqual(files.map(file => file.name));
  });

  test('文本正文作为文本显示，不执行上传内容', async ({ page }) => {
    const name = `browser-evidence-${randomUUID()}.txt`;
    const body = '浏览器验收材料\n<script>window.fdeUntrustedExecuted=true</script>\n第二段证据。';
    await upload(page, name, Buffer.from(body), 'text/plain');
    await page.getByText(name, { exact: true }).first().click();
    const viewer = page.locator('[data-evidence-viewer]');
    await expect(viewer).toBeVisible();
    await expect(viewer.getByText('<script>window.fdeUntrustedExecuted=true</script>', { exact: false })).toBeVisible();
    expect(await page.evaluate(() => (window as Window & { fdeUntrustedExecuted?: boolean }).fdeUntrustedExecuted)).toBeUndefined();
    const link = viewer.getByRole('link', { name: '下载原件' });
    expect(await link.getAttribute('href')).toMatch(/\/v1(?:\/portal)?\/assets\/versions\/[^/]+\/download$/);
  });

  test('位图使用本地对象 URL，身份世代失效立即释放', async ({ page }) => {
    await page.addInitScript(() => {
      const revoked: string[] = []; (window as Window & { fdeRevokedURLs?: string[] }).fdeRevokedURLs = revoked;
      const original = URL.revokeObjectURL.bind(URL);
      URL.revokeObjectURL = value => { revoked.push(value); original(value); };
    });
    const name = `browser-image-${randomUUID()}.png`;
    // Locally generated 16×16 PNG; IHDR, IDAT and IEND CRCs verified.
    const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFElEQVR4nGNoIBEwjGoY1TB8NQAAJYSAEGy7FvQAAAAASUVORK5CYII=', 'base64');
    await upload(page, name, png, 'image/png');
    await page.getByText(name, { exact: true }).first().click();
    const viewer = page.locator('[data-evidence-viewer]'), image = viewer.getByRole('img', { name });
    await expect(image).toBeVisible(); const url = await image.getAttribute('src'); expect(url).toMatch(/^blob:/);
    await page.evaluate(() => window.dispatchEvent(new CustomEvent('fde-logout')));
    await expect(viewer).not.toBeVisible();
    await expect.poll(() => page.evaluate(() => (window as Window & { fdeRevokedURLs?: string[] }).fdeRevokedURLs)).toContain(url);
  });
});
