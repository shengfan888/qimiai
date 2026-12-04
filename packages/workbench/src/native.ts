import { randomUUID } from './uuid';
import type { Identity } from './api';

type NativeHost = Window & { webkit?: { messageHandlers?: Record<string, { postMessage(value: unknown): void }> } };
export type DesktopBootstrap = {
  actor: Identity; cloudConnected: boolean; backendOrigin: string; webOrigin: string;
  /** 原生桥 1.1 起返回（B0）；没有就是 1.0 */
  bridgeVersion?: string;
  /** 原生桥 1.1 起返回（B0）：前端按能力开功能，不按应用版本号判断 */
  capabilities?: string[];
};

/**
 * 现有操作的名字：与 Mac 端的白名单一致（WorkbenchCore 的 LocalWorkbenchBoundary.swift、StructuredCLI.swift）。
 * B0 的合同生成物（contracts/typescript/bridge.d.ts）落地后改为从那里引入，连同每个操作的参数和返回。
 */
export type WorkbenchOp =
  | 'bootstrap' | 'status' | 'request' | 'preferencesGet' | 'preferencesSet'
  | 'nativeLogin' | 'openCloud' | 'openSync' | 'openSettings' | 'openTerminal'
  | 'materialsList' | 'materialRead' | 'materialPreview' | 'materialOpen' | 'materialSave' | 'materialAssign' | 'importFiles'
  | 'assetUpload' | 'assetUploadsList' | 'assetUploadRead' | 'assetExport' | 'assetDownload'
  | 'captureStart' | 'capturePause' | 'captureStop' | 'captureMark' | 'capturePromptClaim';
export type AgentOp =
  | 'capabilities' | 'installStatus' | 'installCLI' | 'list' | 'read' | 'create' | 'send' | 'stop' | 'rename' | 'archive'
  | 'configure' | 'chooseWorkspace' | 'chooseFiles' | 'attachFiles' | 'listFiles' | 'readFile' | 'openBrowser'
  | 'newWindow' | 'personas' | 'persona' | 'refreshContext' | 'historyList' | 'historyRead' | 'historyOpen';
export type NativeChannel = 'workbench' | 'agentSession';

/** 错误码（CONTRACTS.md 第 4 节）：界面按错误码决定怎么处理，文字只用来显示。 */
export const NATIVE_ERROR_CODES = [
  'invalidArgument', 'notFound', 'conflict', 'needsConsent', 'needsLogin', 'notInstalled',
  'unavailable', 'tooLarge', 'identityChanged', 'cancelled', 'internal',
] as const;
export type NativeErrorCode = (typeof NATIVE_ERROR_CODES)[number];

/** 本机操作失败。旧的 Mac 包（桥 1.0）不回错误码，这时 code 为空，只有给人看的文字。 */
export class NativeError extends Error {
  override name = 'NativeError';
  constructor(
    message: string,
    readonly code?: NativeErrorCode,
    readonly retryable = false,
    readonly details?: Record<string, unknown>,
  ) {
    super(message);
  }
}
const isCode = (value: unknown): value is NativeErrorCode => (NATIVE_ERROR_CODES as readonly unknown[]).includes(value);
const isRecord = (value: unknown): value is Record<string, unknown> => !!value && typeof value === 'object' && !Array.isArray(value);
/** 按错误码分支时用：不是 NativeError 或没有错误码时返回 undefined */
export const nativeErrorCode = (error: unknown) => (error instanceof NativeError ? error.code : undefined);

let actorID: string | undefined;
export function hasNativeBridge(channel: NativeChannel = 'workbench') {
  return !!(window as NativeHost).webkit?.messageHandlers?.[channel];
}
export function bindNativeActor(id: string) { actorID = id; }
export function nativeRequest<T>(channel: 'workbench', op: WorkbenchOp, args?: Record<string, unknown>): Promise<T>;
export function nativeRequest<T>(channel: 'agentSession', op: AgentOp, args?: Record<string, unknown>): Promise<T>;
export function nativeRequest<T>(channel: NativeChannel, op: WorkbenchOp | AgentOp, args: Record<string, unknown> = {}): Promise<T> {
  return new Promise((resolve, reject) => {
    const handler = (window as NativeHost).webkit?.messageHandlers?.[channel];
    if (!handler) return reject(new NativeError('此操作需要 Mac 工作台。', 'unavailable'));
    const id = randomUUID(), eventName = channel === 'workbench' ? 'fde-workbench-response' : 'fde-agent-response';
    const expectedActorID = actorID;
    if (channel === 'workbench' && op !== 'bootstrap' && !expectedActorID) return reject(new NativeError('本机身份尚未就绪，请重新打开工作台。', 'unavailable'));
    const cleanup = () => { clearTimeout(timer); window.removeEventListener(eventName, listener); };
    const listener = (event: Event) => {
      const reply = (event as CustomEvent).detail;
      if (reply?.id !== id) return;
      cleanup();
      // 身份变了：沿用 AbortError，调用方把它当作"已取消"处理（与 HTTP 客户端一致）
      if (channel === 'workbench' && op !== 'bootstrap' && actorID !== expectedActorID) return reject(new DOMException('身份已变化', 'AbortError'));
      if (reply.ok) resolve(reply.result as T);
      else reject(new NativeError(
        typeof reply.error === 'string' && reply.error ? reply.error : '本机操作未完成。',
        isCode(reply.errorCode) ? reply.errorCode : undefined,
        reply.retryable === true,
        isRecord(reply.details) ? reply.details : undefined,
      ));
    };
    // 120 秒没有回复：报出来，不自动重发（CONTRACTS.md 第 3 节）
    const timer = setTimeout(() => { cleanup(); reject(new NativeError('本机操作尚未返回，请检查 Mac 窗口。不会自动重发。', 'unavailable')); }, 120000);
    window.addEventListener(eventName, listener);
    try { handler.postMessage({ ...args, id, op, ...(channel === 'workbench' && op !== 'bootstrap' ? { expectedActorID } : {}) }); }
    catch (error) { cleanup(); reject(error); }
  });
}
export const workbenchNative = <T,>(op: WorkbenchOp, args: Record<string, unknown> = {}) => nativeRequest<T>('workbench', op, args);
export const agentNative = <T,>(op: AgentOp, args: Record<string, unknown> = {}) => nativeRequest<T>('agentSession', op, args);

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
