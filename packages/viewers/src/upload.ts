import { ApiError, type WorkbenchAPI } from '../../workbench/src/api';
import { saveUpload, type UploadRecord } from './upload-store';
import type { AssetVersion } from './types';

type UploadStatus = {
  id: string; revision: number; expected_size: number; status: string; expires_at: string;
  part_size: number; part_count: number; failure_code?: string | null;
};
type SignedPart = { url: string; method: string; size: number; part_number: number; headers?: Record<string, string> };
export type UploadProgress = { phase: string; fraction?: number };
export const permissionFailure = (error: unknown) => error instanceof ApiError && [401, 403].includes(error.status);
export const aborted = (error: unknown) => error instanceof DOMException && error.name === 'AbortError';
export const errorMessage = (error: unknown) => error instanceof Error ? error.message : '操作未完成，请稍后重试。';
export function checkAbort(signal: AbortSignal) { if (signal.aborted) throw new DOMException('已暂停', 'AbortError'); }
function delay(milliseconds: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    checkAbort(signal);
    const stop = () => { clearTimeout(timer); reject(new DOMException('已暂停', 'AbortError')); };
    const timer = setTimeout(() => { signal.removeEventListener('abort', stop); resolve(); }, milliseconds);
    signal.addEventListener('abort', stop, { once: true });
  });
}
function validateStatus(value: UploadStatus, record: UploadRecord) {
  if (value.id !== record.uploadID || value.expected_size !== record.size || !Number.isSafeInteger(value.part_size)
      || value.part_size <= 0 || value.part_size > 64 * 1024 * 1024
      || value.part_count !== Math.ceil(record.size / value.part_size)) {
    throw new Error('服务端上传信息与所选文件不一致，已暂停原操作。');
  }
}
async function putPart(signed: SignedPart, bytes: Blob, signal: AbortSignal): Promise<string> {
  const url = new URL(signed.url);
  const local = import.meta.env.DEV && url.protocol === 'http:' && ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
  if (signed.method !== 'PUT' || url.username || url.password || (url.protocol !== 'https:' && !local)) {
    throw new Error('对象存储上传地址不符合安全要求。');
  }
  // Content-Length is a browser-managed forbidden request header. Blob supplies its exact length.
  const headers = new Headers();
  for (const [key, value] of Object.entries(signed.headers || {})) {
    if (/^(content-type|x-amz-[a-z0-9-]+)$/i.test(key)) headers.set(key, value);
  }
  const controller = new AbortController();
  const stop = () => controller.abort(); signal.addEventListener('abort', stop, { once: true });
  const timeout = setTimeout(stop, 120_000);
  try {
    checkAbort(signal);
    const response = await fetch(url, { method: 'PUT', body: bytes, headers, credentials: 'omit', redirect: 'error',
      referrerPolicy: 'no-referrer', signal: controller.signal });
    if (!response.ok) throw new Error('分片尚未确认。请继续原操作，系统会重新签发该分片地址。');
    const etag = response.headers.get('ETag');
    if (!etag) throw new Error('对象存储未返回可读取的 ETag。需检查存储的跨域响应配置后继续。');
    return etag;
  } finally { clearTimeout(timeout); signal.removeEventListener('abort', stop); }
}

export async function runUpload(api: WorkbenchAPI, file: File, record: UploadRecord, signal: AbortSignal,
  update: (progress: UploadProgress) => void): Promise<AssetVersion> {
  const work = async () => {
    checkAbort(signal);
    if (record.expiresAt <= Date.now()) throw new Error('原上传会话已过期。请关闭面板后重新选择文件，明确开始一次新上传。');
    // A local receipt may outlive access or an uncertain close. Reconcile the
    // original session and replay its commit key before returning that receipt.
    if (!record.uploadID) {
      update({ phase: '正在建立上传会话' });
      const created = await api.write<UploadStatus>(api.path('/uploads'), record.intent, { key: record.createKey, signal });
      record.uploadID = created.id; record.completeRevision = created.revision;
      record.partSize = created.part_size; record.partCount = created.part_count;
      record.expiresAt = Date.parse(created.expires_at);
      validateStatus(created, record);
      if (!Number.isFinite(record.expiresAt)) throw new Error('服务端上传有效期无效，已暂停。');
      record.stage = 'uploading'; await saveUpload(record);
    }
    const path = api.path(`/uploads/${encodeURIComponent(record.uploadID)}`);
    let remote = await api.read<UploadStatus>(path, signal); validateStatus(remote, record);
    if (remote.status === 'uploading') {
      for (let part = 1; part <= remote.part_count; part++) {
        checkAbort(signal);
        if (record.parts[String(part)]) continue;
        const start = (part - 1) * remote.part_size, bytes = file.slice(start, Math.min(file.size, start + remote.part_size));
        update({ phase: `正在上传第 ${part} / ${remote.part_count} 个分片`, fraction: start / file.size });
        // Signing is read-equivalent; a fresh key avoids replaying an expired five-minute URL.
        const signed = await api.write<SignedPart>(`${path}/parts/${part}`, undefined, { key: crypto.randomUUID(), signal });
        if (signed.part_number !== part || signed.size !== bytes.size) throw new Error('服务端分片大小不匹配，已暂停。');
        record.parts[String(part)] = await putPart(signed, bytes, signal);
        await saveUpload(record);
        update({ phase: `已上传 ${part} / ${remote.part_count} 个分片`, fraction: Math.min(file.size, start + bytes.size) / file.size });
      }
      checkAbort(signal);
      update({ phase: '正在确认完整文件', fraction: 1 });
      remote = await api.write<UploadStatus>(`${path}/complete`, {
        sha256: record.sha256,
        parts: Object.entries(record.parts).map(([number, etag]) => ({ number: Number(number), etag })).sort((a, b) => a.number - b.number),
      }, { key: record.completeKey, revision: record.completeRevision, signal });
      record.stage = 'verifying'; await saveUpload(record);
    }
    const until = Date.now() + 120_000;
    while (['pending_verification', 'verifying'].includes(remote.status)) {
      update({ phase: '文件已传输，等待服务端校验', fraction: 1 });
      if (Date.now() >= until) throw new Error('服务端仍在校验。原上传已保留，稍后点击「继续原操作」查询结果。');
      await delay(2000, signal); remote = await api.read<UploadStatus>(path, signal);
    }
    if (!['verified', 'committed'].includes(remote.status)) {
      throw new Error(remote.status === 'quarantined' ? '文件未通过完整性校验，已隔离；不会形成有效版本。' : `上传状态为 ${remote.status}，请检查原操作后再继续。`);
    }
    checkAbort(signal); record.stage = 'committing'; await saveUpload(record);
    update({ phase: '正在保存固定版本', fraction: 1 });
    const version = await api.write<AssetVersion>(`${path}/commit`, {
      ...(record.intent.base_version_id ? { base_version_id: record.intent.base_version_id } : {}), manifest: {},
    }, { key: record.commitKey, revision: record.assetRevision, signal });
    if (!version.id || version.sha256 !== record.sha256 || version.size !== record.size) throw new Error('版本回执与文件哈希不一致，已保留原操作待核查。');
    record.version = version; record.stage = 'complete'; await saveUpload(record);
    return version;
  };
  if (navigator.locks) return navigator.locks.request(`fde-upload:${record.id}`, { ifAvailable: true }, async lock => {
    if (!lock) throw new Error('另一个标签页正在处理此上传，请在原标签页继续。');
    return work();
  });
  return work();
}
