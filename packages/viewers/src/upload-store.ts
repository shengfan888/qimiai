import type { AssetVersion } from './types';

export type UploadIntent = {
  project_id?: string; asset_id?: string; base_version_id?: string;
  filename: string; path: string; size: number; media_type: string; audience: 'private' | 'internal';
};
export type UploadRecord = {
  id: string; scope: string; sha256: string; size: number; filename: string;
  createdAt: number; expiresAt: number; intent: UploadIntent; assetRevision?: number;
  createKey: string; completeKey: string; commitKey: string;
  uploadID?: string; completeRevision?: number; partSize?: number; partCount?: number;
  parts: Record<string, string>; stage: 'selected' | 'uploading' | 'verifying' | 'committing' | 'complete';
  version?: AssetVersion;
};

const DATABASE = 'fde-upload-metadata-v1';
const STORE = 'operations';
function open(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open(DATABASE, 1);
    request.onupgradeneeded = () => {
      const store = request.result.createObjectStore(STORE, { keyPath: 'id' });
      store.createIndex('scope', 'scope');
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(new Error('浏览器无法保存续传记录。请允许本站使用本地存储后重试。'));
    request.onblocked = () => reject(new Error('续传存储正在升级，请关闭本站的其他标签页后重试。'));
  });
}
export async function saveUpload(record: UploadRecord): Promise<void> {
  const db = await open();
  try {
    await new Promise<void>((resolve, reject) => {
      const tx = db.transaction(STORE, 'readwrite');
      tx.objectStore(STORE).put(record);
      tx.oncomplete = () => resolve();
      tx.onerror = tx.onabort = () => reject(new Error('续传记录未保存。操作已暂停，请检查浏览器存储空间。'));
    });
  } finally { db.close(); }
}
export async function listUploads(scope: string): Promise<UploadRecord[]> {
  const db = await open();
  try {
    return await new Promise<UploadRecord[]>((resolve, reject) => {
      const tx = db.transaction(STORE, 'readwrite'), store = tx.objectStore(STORE);
      const result: UploadRecord[] = [];
      const request = store.index('scope').openCursor(IDBKeyRange.only(scope));
      request.onsuccess = () => {
        const cursor = request.result;
        if (!cursor) return;
        const record = cursor.value as UploadRecord;
        if (record.expiresAt <= Date.now()) cursor.delete();
        else result.push(record);
        cursor.continue();
      };
      tx.oncomplete = () => resolve(result.sort((a, b) => b.createdAt - a.createdAt));
      tx.onerror = tx.onabort = () => reject(new Error('无法读取续传记录，请检查浏览器存储权限。'));
    });
  } finally { db.close(); }
}
