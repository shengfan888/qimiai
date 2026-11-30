import { ApiError, type WorkbenchAPI } from '../../workbench/src/api';
import { checkAbort } from './upload';
import { workbenchNative } from '../../workbench/src/native';

export type PreviewKind = 'pdf' | 'image' | 'audio' | 'video' | 'text' | 'office' | 'unsupported';
export type PreviewSource = { kind: PreviewKind; filename: string; contentType: string; bytes?: Uint8Array; url?: string };
const MAX_PREVIEW = 128 * 1024 * 1024;
const MAX_TEXT = 8 * 1024 * 1024;
export function downloadPath(api: WorkbenchAPI, versionID: string, inline = false) {
  // Only a fixed application endpoint can become a credentialed media URL.
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(versionID)) throw new Error('文件版本标识无效。');
  return api.path(`/assets/versions/${encodeURIComponent(versionID)}/download`) + (inline ? '?inline=true' : '');
}
async function response(api: WorkbenchAPI, path: string, signal: AbortSignal, range?: string) {
  const value = await fetch(api.url(path), { credentials: 'include', redirect: 'error', cache: 'no-store',
    signal, ...(range ? { headers: { Range: range } } : {}) });
  if (!value.ok) {
    let code = 'download_unavailable', detail = '原件暂时无法读取，请重新打开或下载查看。';
    try { const body: unknown = await value.json(); if (body && typeof body === 'object') {
      const problem = body as Record<string, unknown>;
      if (typeof problem.code === 'string') code = problem.code;
      if (typeof problem.detail === 'string') detail = problem.detail;
    } } catch { /* No untrusted response body is displayed as HTML. */ }
    throw new ApiError(value.status, code, detail);
  }
  return value;
}
async function readBytes(value: Response, limit: number, signal: AbortSignal, truncate = false) {
  const reader = value.body?.getReader();
  if (!reader) throw new Error('浏览器无法读取文件流。');
  const chunks: Uint8Array[] = []; let total = 0;
  try {
    while (true) {
      checkAbort(signal);
      const part = await reader.read();
      if (part.done) break;
      if (total + part.value.length > limit && !truncate) throw new Error(`文件超过 ${Math.floor(limit / 1024 / 1024)} MB 的浏览器预览上限，请下载原件查看。`);
      const bytes = part.value.slice(0, limit - total); chunks.push(bytes); total += bytes.length;
      if (truncate && total >= limit) break;
    }
  } finally { await reader.cancel().catch(() => undefined); reader.releaseLock(); }
  const combined = new Uint8Array(total); let offset = 0;
  for (const chunk of chunks) { combined.set(chunk, offset); offset += chunk.length; }
  return combined;
}
function filenameHeader(value: string | null, fallback: string) {
  const extended = value?.match(/filename\*=UTF-8''([^;]+)/i)?.[1];
  try { if (extended) return decodeURIComponent(extended).replace(/[\r\n\x00]/g, ''); } catch { /* use safe fallback */ }
  return fallback;
}
function imageType(bytes: Uint8Array) {
  if ([137, 80, 78, 71, 13, 10, 26, 10].every((n, i) => bytes[i] === n)) return 'image/png';
  if (bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255) return 'image/jpeg';
  const head = new TextDecoder('ascii').decode(bytes.slice(0, 12));
  if (head.startsWith('GIF87a') || head.startsWith('GIF89a')) return 'image/gif';
  if (head.startsWith('RIFF') && head.slice(8) === 'WEBP') return 'image/webp';
  return undefined;
}
export async function verifyDownloadAccess(api: WorkbenchAPI, versionID: string, signal: AbortSignal) {
  if (api.transport) {
    // This route runs the same get_version ACL check as the binary download.
    // It also lets foreground authorization checks avoid re-downloading bytes.
    await api.read(api.path(`/assets/versions/${encodeURIComponent(versionID)}/processing-results?limit=1`), signal);
    return true;
  }
  const value = await response(api, downloadPath(api, versionID, true), signal, 'bytes=0-0');
  await readBytes(value, 1, signal, true);
  return true;
}
export async function loadPreview(api: WorkbenchAPI, versionID: string, filename: string, mediaType: string | undefined,
  signal: AbortSignal): Promise<PreviewSource> {
  const path = downloadPath(api, versionID, true);
  if (api.transport) {
    const value = await workbenchNative<{ mimeType: string; fileName: string; data: string }>('assetDownload', { versionID });
    checkAbort(signal);
    if (value.data.length > Math.ceil(16 * 1024 * 1024 * 4 / 3) + 4) throw new Error('原件超过本地 16 MB 预览上限，请使用保存原件。');
    const decoded = atob(value.data), bytes = Uint8Array.from(decoded, character => character.charCodeAt(0));
    if (bytes.length > 16 * 1024 * 1024) throw new Error('原件超过本地 16 MB 预览上限，请使用保存原件。');
    const name = value.fileName || filename, extension = name.split('.').at(-1)?.toLowerCase() || '';
    const contentType = value.mimeType && value.mimeType !== 'application/octet-stream' ? value.mimeType.split(';')[0].toLowerCase() : (mediaType || '').split(';')[0].toLowerCase();
    const image = imageType(bytes), pdf = new TextDecoder('ascii').decode(bytes.slice(0, 5)) === '%PDF-';
    const unsafe = ['text/html', 'application/xhtml+xml', 'image/svg+xml'].includes(contentType) || ['html', 'htm', 'svg'].includes(extension);
    const kind: PreviewKind = unsafe ? 'unsupported' : pdf ? 'pdf' : image ? 'image'
      : ['audio/mpeg', 'audio/mp3', 'audio/mp4', 'audio/x-m4a', 'audio/aac', 'audio/wav', 'audio/x-wav', 'audio/ogg', 'audio/webm', 'audio/flac', 'audio/x-flac', 'audio/aiff', 'audio/x-aiff'].includes(contentType) ? 'audio'
      : ['video/mp4', 'video/x-m4v', 'video/webm', 'video/ogg', 'video/quicktime'].includes(contentType) ? 'video'
      : ['doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'docm', 'xlsm', 'pptm', 'odt', 'ods', 'odp'].includes(extension) ? 'office'
      : ['txt', 'md', 'csv', 'tsv', 'log'].includes(extension) || ['text/plain', 'text/markdown', 'text/csv'].includes(contentType) ? 'text' : 'unsupported';
    return { kind, filename: name, contentType: image || contentType || 'application/octet-stream', ...(['office', 'unsupported'].includes(kind) ? {} : { bytes }) };
  }
  const probe = await response(api, path, signal, 'bytes=0-4095');
  const header = await readBytes(probe, 4096, signal, true); checkAbort(signal);
  filename = filenameHeader(probe.headers.get('Content-Disposition'), filename);
  const wireType = (probe.headers.get('Content-Type') || '').split(';')[0].toLowerCase();
  const hint = (mediaType || '').split(';')[0].toLowerCase();
  const contentType = wireType && wireType !== 'application/octet-stream' ? wireType : hint;
  const extension = filename.split('.').at(-1)?.toLowerCase() || '';
  const safeImageType = imageType(header);
  const isPDF = new TextDecoder('ascii').decode(header.slice(0, 5)) === '%PDF-';
  let kind: PreviewKind = 'unsupported';
  if (isPDF) kind = 'pdf';
  else if (safeImageType) kind = 'image';
  else if (['audio/mpeg', 'audio/mp3', 'audio/mp4', 'audio/x-m4a', 'audio/aac', 'audio/wav', 'audio/x-wav', 'audio/ogg', 'audio/webm', 'audio/flac', 'audio/x-flac', 'audio/aiff', 'audio/x-aiff'].includes(contentType)) kind = 'audio';
  else if (['video/mp4', 'video/x-m4v', 'video/webm', 'video/ogg', 'video/quicktime'].includes(contentType)) kind = 'video';
  else if (['doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'docm', 'xlsm', 'pptm', 'odt', 'ods', 'odp'].includes(extension)) kind = 'office';
  else if (['txt', 'md', 'csv', 'tsv', 'log'].includes(extension) || ['text/plain', 'text/markdown', 'text/csv'].includes(contentType)) kind = 'text';
  // HTML/SVG have no executable preview path, regardless of the supplied filename.
  if (['text/html', 'application/xhtml+xml', 'image/svg+xml'].includes(contentType) || ['html', 'htm', 'svg'].includes(extension)) kind = 'unsupported';
  if (kind === 'audio' || kind === 'video') return { kind, filename, contentType, url: api.url(path) };
  if (kind === 'office' || kind === 'unsupported') return { kind, filename, contentType };
  const limit = kind === 'text' ? MAX_TEXT : MAX_PREVIEW;
  const total = Number(probe.headers.get('Content-Range')?.split('/')[1] || (probe.status === 200 ? probe.headers.get('Content-Length') : 0));
  if (total > limit) throw new Error(`文件超过 ${limit / 1024 / 1024} MB 的浏览器预览上限，请下载原件查看。`);
  const full = await response(api, path, signal);
  return { kind, filename, contentType: safeImageType || contentType, bytes: await readBytes(full, limit, signal) };
}
