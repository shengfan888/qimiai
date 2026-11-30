import type { Row } from '../../../packages/workbench/src/api';
import type { UploadRecord } from '../../../packages/viewers/src/upload-store';

export type BrowserCapture = {
  scope: string;
  id: string;
  mode: 'audio' | 'screen';
  filename: string;
  blob: Blob;
  duration: number;
  createdAt: number;
  audioSources: string[];
  upload?: UploadRecord;
  item?: Row;
};

// A finished recording is kept under its actor-specific key until the user
// dismisses the successful receipt. In-progress chunks remain bounded in RAM.
function open(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open('fde-browser-capture-v1', 1);
    request.onupgradeneeded = () => request.result.createObjectStore('captures', { keyPath: 'scope' });
    request.onsuccess = () => resolve(request.result);
    request.onerror = request.onblocked = () => reject(new Error('浏览器未能保存本地录制副本，请先下载文件。'));
  });
}
async function access<T>(scope: string, mode: IDBTransactionMode, value?: BrowserCapture | null): Promise<T> {
  const db = await open();
  try {
    return await new Promise<T>((resolve, reject) => {
      const tx = db.transaction('captures', mode), store = tx.objectStore('captures');
      const request = value === null ? store.delete(scope) : value ? store.put(value) : store.get(scope);
      tx.oncomplete = () => resolve(request.result as T);
      tx.onerror = tx.onabort = () => reject(new Error('本地副本未能写入浏览器存储，当前页面中的录制仍可下载。'));
    });
  } finally { db.close(); }
}
export const readCapture = (scope: string) => access<BrowserCapture | undefined>(scope, 'readonly');
export const saveCapture = (value: BrowserCapture) => access<void>(value.scope, 'readwrite', value);
export const removeCapture = (scope: string) => access<void>(scope, 'readwrite', null);

export type NoteDraft = {
  key: string;
  title: string;
  note: string;
  updatedAt: number;
  item?: Row;
  dirty: boolean;
  pending?: { key: string; body: Record<string, unknown>; itemID?: string; revision?: number };
};
export function newDraft(): NoteDraft {
  return { key: crypto.randomUUID(), title: '', note: '', updatedAt: Date.now(), dirty: false };
}
export function readDraft(scope: string): NoteDraft | undefined {
  try {
    const raw = localStorage.getItem(`fde-note:${scope}`);
    if (!raw) return undefined;
    const value = JSON.parse(raw) as NoteDraft;
    if (typeof value.key !== 'string' || typeof value.title !== 'string' || typeof value.note !== 'string') return undefined;
    return value;
  } catch { return undefined; }
}
export function writeDraft(scope: string, draft: NoteDraft) {
  localStorage.setItem(`fde-note:${scope}`, JSON.stringify(draft));
}
