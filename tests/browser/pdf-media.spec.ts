import { expect, test, type Page } from '@playwright/test';
import { createHash, randomUUID } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import process from 'node:process';

const seedPath = resolve('.local/browser/project.json');
const seed = existsSync(seedPath) ? JSON.parse(readFileSync(seedPath, 'utf8')) as { projectURL?: string } : {};
const projectURL = process.env.FDE_E2E_PROJECT_URL || seed.projectURL;
const statePath = process.env.FDE_E2E_STORAGE_STATE || resolve('.local/browser/internal.json');
const authenticated = existsSync(statePath);
test.use(authenticated ? { storageState: statePath } : {});

// ASCII PDF with exact xref offsets, two real page objects and distinguishable
// red/blue page contents. No third-party sample or rendering response is used.
function twoPagePDF(): Buffer {
  const streams = [
    '0.85 0.12 0.10 rg 0 0 300 200 re f\n1 1 1 rg BT /F1 18 Tf 20 160 Td (PDF SMOKE PAGE 1) Tj ET\n',
    '0.12 0.25 0.85 rg 0 0 300 200 re f\n1 1 1 rg BT /F1 18 Tf 20 160 Td (PDF SMOKE PAGE 2) Tj ET\n',
  ];
  const page = (contents: number) => `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources << /Font << /F1 7 0 R >> >> /Contents ${contents} 0 R >>`;
  const stream = (body: string) => `<< /Length ${Buffer.byteLength(body)} >>\nstream\n${body}endstream`;
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>',
    page(4), stream(streams[0]), page(6), stream(streams[1]),
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  let pdf = '%PDF-1.7\n';
  const offsets = [0];
  objects.forEach((object, index) => {
    offsets.push(Buffer.byteLength(pdf));
    pdf += `${index + 1} 0 obj\n${object}\nendobj\n`;
  });
  const xref = Buffer.byteLength(pdf);
  pdf += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`;
  pdf += offsets.slice(1).map(offset => `${String(offset).padStart(10, '0')} 00000 n \n`).join('');
  pdf += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(pdf, 'ascii');
}

// Six seconds of quiet mono PCM, generated locally; playback remains muted.
function shortWAV(): Buffer {
  const sampleRate = 8000, sampleCount = sampleRate * 6, dataBytes = sampleCount * 2;
  const wav = Buffer.alloc(44 + dataBytes);
  wav.write('RIFF', 0); wav.writeUInt32LE(36 + dataBytes, 4); wav.write('WAVE', 8);
  wav.write('fmt ', 12); wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(sampleRate, 24); wav.writeUInt32LE(sampleRate * 2, 28);
  wav.writeUInt16LE(2, 32); wav.writeUInt16LE(16, 34); wav.write('data', 36); wav.writeUInt32LE(dataBytes, 40);
  for (let index = 0; index < sampleCount; index++) wav.writeInt16LE(Math.round(500 * Math.sin(2 * Math.PI * 440 * index / sampleRate)), 44 + index * 2);
  return wav;
}

async function upload(page: Page, name: string, buffer: Buffer, mimeType: string) {
  await page.goto(projectURL!);
  await page.getByRole('button', { name: '上传文件', exact: true }).click();
  const panel = page.locator('[data-batch-upload-panel]');
  await panel.getByLabel('选择多个上传文件', { exact: true }).setInputFiles({ name, buffer, mimeType });
  await expect(panel.locator('[data-status="ready"]')).toHaveCount(1);
  const committed = page.waitForResponse(response => response.request().method() === 'POST'
    && /\/v1\/uploads\/[^/]+\/commit$/.test(new URL(response.url()).pathname));
  await panel.getByRole('button', { name: '开始批量上传', exact: true }).click();
  const response = await committed;
  expect(response.ok()).toBeTruthy();
  const version = await response.json() as { id: string; sha256: string; size: number };
  expect(version.sha256).toBe(createHash('sha256').update(buffer).digest('hex'));
  expect(version.size).toBe(buffer.length);
  await expect(panel.locator('[data-status="complete"]')).toHaveCount(1);
  await panel.getByRole('button', { name: '关闭上传', exact: true }).click();
  await expect(panel).not.toBeVisible();
  return version;
}

test('真实 PDF 第二页 worker 渲染与音频 Range、metadata、seek', async ({ page }) => {
  test.skip(!projectURL || !authenticated, '需要已生成的 .local/browser/project.json 与 internal.json，或对应 FDE_E2E 环境变量');
  test.setTimeout(180_000);
  const pdfName = `browser-pdf-${randomUUID()}.pdf`;
  await upload(page, pdfName, twoPagePDF(), 'application/pdf');
  const pdfWorker = page.waitForEvent('worker', { predicate: worker => /pdf\.worker/.test(worker.url()) });
  await page.getByText(pdfName, { exact: true }).first().click();
  const viewer = page.locator('[data-evidence-viewer]');
  await expect(viewer).toBeVisible();
  expect((await pdfWorker).url()).toMatch(/pdf\.worker/);
  const firstPage = viewer.getByLabel('PDF 第 1 页', { exact: true });
  await expect(firstPage).toBeVisible();
  await expect.poll(() => firstPage.evaluate((canvas: HTMLCanvasElement) => {
    const pixel = canvas.getContext('2d')!.getImageData(canvas.width / 2, canvas.height / 2, 1, 1).data;
    return pixel[0] - pixel[2];
  })).toBeGreaterThan(100);
  await viewer.getByRole('button', { name: '下一页', exact: true }).click();
  await expect(viewer.getByLabel('PDF 页码', { exact: true })).toHaveValue('2');
  const secondPage = viewer.getByLabel('PDF 第 2 页', { exact: true });
  await expect(secondPage).toBeVisible();
  // Page state precedes asynchronous canvas painting. Wait for the new page's
  // real pixels instead of sampling the cleared canvas between render frames.
  await expect.poll(() => secondPage.evaluate((canvas: HTMLCanvasElement) => {
    const pixel = canvas.getContext('2d')!.getImageData(canvas.width / 2, canvas.height / 2, 1, 1).data;
    return pixel[2] - pixel[0];
  })).toBeGreaterThan(100);
  const secondPixel = await secondPage.evaluate((canvas: HTMLCanvasElement) => {
    const pixel = canvas.getContext('2d')!.getImageData(canvas.width / 2, canvas.height / 2, 1, 1).data;
    return { width: canvas.width, height: canvas.height, rgba: Array.from(pixel) };
  });
  expect(secondPixel.width).toBeGreaterThan(0); expect(secondPixel.height).toBeGreaterThan(0);
  expect(secondPixel.rgba[2] - secondPixel.rgba[0]).toBeGreaterThan(100);
  expect(secondPixel.rgba[3]).toBe(255);
  await page.getByRole('dialog', { name: pdfName, exact: true }).getByRole('button', { name: '关闭', exact: true }).click();
  await expect(viewer).not.toBeVisible();

  const wavName = `browser-audio-${randomUUID()}.wav`, wav = shortWAV();
  const version = await upload(page, wavName, wav, 'audio/wav');
  const mediaResponse = page.waitForResponse(response => response.request().resourceType() === 'media'
    && new URL(response.url()).pathname === `/v1/assets/versions/${version.id}/download`);
  await page.getByText(wavName, { exact: true }).first().click();
  const audio = viewer.getByLabel('音频原件', { exact: true });
  await expect(audio).toBeVisible();
  const response = await mediaResponse;
  expect(response.request().headers()['range']).toMatch(/^bytes=\d+-\d*$/);
  expect(response.status()).toBe(206);
  expect(response.headers()['content-range']).toMatch(new RegExp(`^bytes \\d+-\\d+/${wav.length}$`));
  expect(response.headers()['accept-ranges']).toBe('bytes');
  expect(response.headers()['content-type']).toContain('audio/wav');
  await expect.poll(() => audio.evaluate((media: HTMLAudioElement) => ({ duration: media.duration,
    ready: media.readyState >= 1, error: media.error?.code ?? null, credentials: media.crossOrigin })))
    .toEqual({ duration: 6, ready: true, error: null, credentials: 'use-credentials' });
  const seeked = await audio.evaluate((media: HTMLAudioElement) => new Promise<number>((resolve, reject) => {
    const timeout = window.setTimeout(() => reject(new Error('媒体没有发出 seeked 事件')), 10_000);
    media.addEventListener('seeked', () => { window.clearTimeout(timeout); resolve(media.currentTime); }, { once: true });
    media.currentTime = 3;
  }));
  expect(seeked).toBeCloseTo(3, 1);
  await audio.evaluate(async (media: HTMLAudioElement) => { media.muted = true; await media.play(); });
  await expect.poll(() => audio.evaluate((media: HTMLAudioElement) => media.currentTime)).toBeGreaterThan(3.15);
  await audio.evaluate((media: HTMLAudioElement) => media.pause());
  const mediaHandle = await audio.elementHandle();
  expect(mediaHandle).not.toBeNull();
  await page.getByRole('dialog', { name: wavName, exact: true }).getByRole('button', { name: '关闭', exact: true }).click();
  await expect(viewer).not.toBeVisible();
  await expect.poll(() => mediaHandle!.evaluate(element => {
    const media = element as HTMLAudioElement;
    return { source: media.getAttribute('src'), paused: media.paused, readyState: media.readyState };
  })).toEqual({ source: null, paused: true, readyState: 0 });
  await mediaHandle!.dispose();
});
