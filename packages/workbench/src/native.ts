import { randomUUID } from './uuid';
import type { Identity } from './api';

type NativeHost = Window & { webkit?: { messageHandlers?: Record<string, { postMessage(value: unknown): void }> } };
export type DesktopBootstrap = { actor: Identity; cloudConnected: boolean; backendOrigin: string; webOrigin: string };
let actorID: string | undefined;
export function hasNativeBridge(channel: 'workbench' | 'agentSession' = 'workbench') {
  return !!(window as NativeHost).webkit?.messageHandlers?.[channel];
}
export function bindNativeActor(id: string) { actorID = id; }
export function nativeRequest<T>(channel: 'workbench' | 'agentSession', op: string, args: Record<string, unknown> = {}): Promise<T> {
  return new Promise((resolve, reject) => {
    const handler = (window as NativeHost).webkit?.messageHandlers?.[channel];
    if (!handler) return reject(new Error('此操作需要 Mac 工作台。'));
    const id = randomUUID(), eventName = channel === 'workbench' ? 'fde-workbench-response' : 'fde-agent-response';
    const expectedActorID = actorID;
    if (channel === 'workbench' && op !== 'bootstrap' && !expectedActorID) return reject(new Error('本机身份尚未就绪，请重新打开工作台。'));
    const cleanup = () => { clearTimeout(timer); window.removeEventListener(eventName, listener); };
    const listener = (event: Event) => {
      const reply = (event as CustomEvent).detail;
      if (reply?.id !== id) return;
      cleanup();
      if (channel === 'workbench' && op !== 'bootstrap' && actorID !== expectedActorID) return reject(new DOMException('身份已变化', 'AbortError'));
      if (reply.ok) resolve(reply.result as T); else reject(new Error(reply.error || '本机操作未完成。'));
    };
    const timer = setTimeout(() => { cleanup(); reject(new Error('本机操作尚未返回，请检查 Mac 窗口。不会自动重发。')); }, 120000);
    window.addEventListener(eventName, listener);
    try { handler.postMessage({ ...args, id, op, ...(channel === 'workbench' && op !== 'bootstrap' ? { expectedActorID } : {}) }); }
    catch (error) { cleanup(); reject(error); }
  });
}
export const workbenchNative = <T,>(op: string, args: Record<string, unknown> = {}) => nativeRequest<T>('workbench', op, args);
export const agentNative = <T,>(op: string, args: Record<string, unknown> = {}) => nativeRequest<T>('agentSession', op, args);

// Per-key queues keep rapid edits ordered without sharing drafts between actors.
const writes = new Map<string, Promise<unknown>>();
export async function readPreference<T>(key: string, persistent = false): Promise<T | undefined> {
  if (hasNativeBridge()) return (await workbenchNative<{ value?: T }>('preferencesGet', { key })).value;
  const raw = (persistent ? localStorage : sessionStorage).getItem(key);
  return raw ? JSON.parse(raw) as T : undefined;
}
export function writePreference(key: string, value: unknown, persistent = false): Promise<unknown> {
  if (!hasNativeBridge()) {
    try { (persistent ? localStorage : sessionStorage).setItem(key, JSON.stringify(value)); return Promise.resolve(); }
    catch (error) { return Promise.reject(error); }
  }
  const scope = `${actorID}:${key}`, prior = writes.get(scope) || Promise.resolve();
  const expected = actorID;
  const next = prior.catch(() => undefined).then(() => {
    if (expected !== actorID) throw new DOMException('身份已变化', 'AbortError');
    return workbenchNative('preferencesSet', { key, body: value });
  });
  writes.set(scope, next);
  void next.finally(() => { if (writes.get(scope) === next) writes.delete(scope); }).catch(() => undefined);
  return next;
}
