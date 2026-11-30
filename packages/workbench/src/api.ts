import { randomUUID } from './uuid';
import type { paths } from "../../../contracts/typescript/schema";

export type Surface = "internal" | "portal";
export type Row = { id: string; revision?: number; [key: string]: unknown };
export type Page<T = Row> = { items: T[]; next_cursor?: string | null };
export type Identity = {
  id: string;
  display_name: string;
  kind: string;
  is_admin: boolean;
  device_id?: string | null;
};
export type Success<
  P extends keyof paths,
  M extends keyof paths[P] = "get" & keyof paths[P],
> = paths[P][M] extends { responses: infer R }
  ? R extends { 200: { content: { "application/json": infer T } } }
    ? T
    : never
  : never;

export class ApiError extends Error {
  constructor(
    public status: number,
    public code: string,
    message: string,
    public correlation?: string,
    public fields?: { location: (string | number)[]; code: string }[],
  ) {
    super(message);
  }
}
export type WriteOptions = {
  method?: "POST" | "PUT" | "PATCH" | "DELETE";
  revision?: number;
  key?: string;
  signal?: AbortSignal;
};
export type NativeTransport = (request: {
  path: string; method: string; body?: unknown; revision?: number; key?: string; expectedActorID: string;
}) => Promise<{ status: number; body: unknown; headers?: { etag?: string } }>;

export class WorkbenchAPI {
  readonly base: string;
  private csrf?: string;
  private csrfRequest?: Promise<string>;
  private epoch = 0;
  private principal?: string;
  private requests = new Set<AbortController>();
  private mutationKeys = new Map<string, string>();
  constructor(readonly surface: Surface, readonly transport?: NativeTransport, nativeBase?: string) {
    this.base =
      nativeBase || (transport ? 'fde-workbench://local' : '') || (surface === "portal"
        ? import.meta.env.VITE_PORTAL_API_ORIGIN
        : import.meta.env.VITE_API_ORIGIN) || window.location.origin;
    const url = new URL(this.base);
    if (!transport && (
      url.protocol !== "https:" &&
      !(
        import.meta.env.DEV &&
        url.protocol === "http:" &&
        ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname)
      )
    ))
      throw new Error("API 需要 HTTPS；开发环境仅允许回环地址。");
  }
  path(path: string) {
    return `/v1${this.surface === "portal" ? "/portal" : ""}${path}`;
  }
  url(path: string) {
    if (!path.startsWith("/v1/") || path.includes("://"))
      throw new Error("无效接口路径");
    return this.base + path;
  }
  reset() {
    this.epoch++;
    this.csrf = undefined;
    this.csrfRequest = undefined;
    this.principal = undefined;
    this.mutationKeys.clear();
    for (const controller of this.requests) controller.abort();
    this.requests.clear();
  }
  bindActor(id: string) {
    if (this.principal && this.principal !== id) this.reset();
    this.principal = id;
  }
  async read<T>(path: string, signal?: AbortSignal): Promise<T> {
    return this.request<T>(path, { signal });
  }
  async get<P extends keyof paths>(
    path: P,
    signal?: AbortSignal,
  ): Promise<Success<P>> {
    return this.read<Success<P>>(path, signal);
  }
  async token() {
    if (this.csrf) return this.csrf;
    if (this.csrfRequest) return this.csrfRequest;
    const generation = this.epoch;
    const pending = this.read<{ csrf_token: string }>(
      `/v1/auth/csrf?surface=${this.surface}`,
    )
      .then((value) => {
        if (generation !== this.epoch)
          throw new DOMException("身份已变化", "AbortError");
        return (this.csrf = value.csrf_token);
      })
      .finally(() => {
        if (this.csrfRequest === pending) this.csrfRequest = undefined;
      });
    this.csrfRequest = pending;
    return pending;
  }
  async write<T = Row>(
    path: string,
    body?: unknown,
    options: WriteOptions = {},
  ): Promise<T> {
    const method = options.method || "POST",
      generation = this.epoch;
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const signature = JSON.stringify([method, path, payload, options.revision]);
    const key =
      options.key || this.mutationKeys.get(signature) || randomUUID();
    this.mutationKeys.set(signature, key);
    const headers: Record<string, string> = {
      ...(this.transport ? {} : { "X-CSRF-Token": await this.token() }),
      "Idempotency-Key": key,
    };
    if (payload !== undefined) headers["Content-Type"] = "application/json";
    if (options.revision !== undefined)
      headers["If-Match"] = String(options.revision);
    if (generation !== this.epoch)
      throw new DOMException("身份已变化", "AbortError");
    let result: T;
    try {
      result = await this.request<T>(path, {
        method,
        headers,
        body: payload,
        signal: options.signal,
      });
    } catch (error) {
      // Another tab may rotate this session's CSRF token. The server rejects it
      // before any mutation; one refresh keeps the original operation identity.
      if (
        !(error instanceof ApiError) ||
        error.code !== "csrf_invalid" ||
        generation !== this.epoch
      )
        throw error;
      this.csrf = undefined;
      headers["X-CSRF-Token"] = await this.token();
      if (generation !== this.epoch)
        throw new DOMException("身份已变化", "AbortError");
      result = await this.request<T>(path, {
        method,
        headers,
        body: payload,
        signal: options.signal,
      });
    }
    this.mutationKeys.delete(signature);
    const route = path.split("?")[0];
    if (
      (method === "POST" &&
        (/^\/v1\/projects$/.test(route) ||
          /^\/v1\/(?:portal\/)?projects\/[^/]+\/conversations(?:\/private)?$/.test(
            route,
          ) ||
          route === "/v1/portal/invitations/accept" ||
          /\/conversations\/[^/]+\/leave$/.test(route))) ||
      (method === "PUT" &&
        /\/(members|customer-contacts)\/[^/]+$|\/ai-policy$/.test(route))
    ) {
      // Start the new authorization generation before the next user interaction.
      // Waiting for the previous SSE stream would otherwise close a newly opened
      // form when it eventually notices our own membership change.
      window.dispatchEvent(new Event("fde-permissions-changed"));
    }
    return result;
  }
  private async request<T>(path: string, init: RequestInit): Promise<T> {
    const controller = new AbortController(),
      generation = this.epoch;
    this.requests.add(controller);
    const abort = () => controller.abort();
    init.signal?.addEventListener("abort", abort, { once: true });
    if (init.signal?.aborted) controller.abort();
    const timer = setTimeout(() => controller.abort(), 45000);
    try {
      const headers = new Headers(init.headers);
      // The server compares this precondition with the identity resolved from
      // this request's cookie, atomically before cached or new side effects.
      if (this.principal && path.split("?")[0] !== "/v1/auth/me")
        headers.set("X-FDE-Principal", this.principal);
      if (!path.startsWith('/v1/') || path.includes('://')) throw new Error('无效接口路径');
      const nativeResult = this.transport ? await this.transport({
        path, method: init.method || 'GET', expectedActorID: this.principal || '',
        ...(typeof init.body === 'string' ? { body: JSON.parse(init.body) } : {}),
        ...(headers.has('If-Match') ? { revision: Number(headers.get('If-Match')) } : {}),
        ...(headers.has('Idempotency-Key') ? { key: headers.get('Idempotency-Key')! } : {}),
      }) : undefined;
      if (controller.signal.aborted) throw new DOMException('请求已取消', 'AbortError');
      const response = nativeResult ? new Response(nativeResult.status === 204 ? null : JSON.stringify(nativeResult.body), {
        status: nativeResult.status, headers: nativeResult.headers,
      }) : await fetch(this.url(path), {
        ...init,
        headers,
        credentials: "include",
        redirect: "error",
        cache: "no-store",
        signal: controller.signal,
      });
      const value = response.status === 204 ? undefined : await response.json();
      if (generation !== this.epoch)
        throw new DOMException("身份或权限已变化", "AbortError");
      if (response.status === 409 && value?.code === "identity_changed")
        window.dispatchEvent(new Event("fde-permissions-changed"));
      if (response.status === 403 && ['admin_reauthentication_required', 'admin_unlock_required', 'admin_step_up_required', 'admin_locked'].includes(value?.code))
        window.dispatchEvent(new Event('fde-admin-locked'));
      if (!response.ok)
        throw new ApiError(
          response.status,
          value?.code || "request_failed",
          value?.detail || "请求未完成，请稍后重试。",
          value?.correlation_id ||
            response.headers.get("X-Correlation-ID") ||
            undefined,
          value?.errors,
        );
      return value as T;
    } catch (error) {
      if (
        error instanceof ApiError ||
        (error instanceof DOMException && error.name === "AbortError")
      )
        throw error;
      throw new ApiError(
        0,
        "network_unknown",
        init.method
          ? "连接中断，操作结果尚未确认。重试会沿用原请求标识。"
          : "无法连接服务，请检查网络后重试。",
      );
    } finally {
      clearTimeout(timer);
      this.requests.delete(controller);
      init.signal?.removeEventListener("abort", abort);
    }
  }
}
export const text = (
  row: Record<string, unknown> | undefined,
  key: string,
  fallback = "",
) => (typeof row?.[key] === "string" ? (row[key] as string) : fallback);
export const number = (
  row: Record<string, unknown> | undefined,
  key: string,
  fallback = 0,
) => (typeof row?.[key] === "number" ? (row[key] as number) : fallback);
export const object = (value: unknown): Record<string, unknown> =>
  value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
export const rows = (value: unknown): Row[] =>
  Array.isArray(value)
    ? (value.filter((v) => v && typeof v === "object") as Row[])
    : [];
export function query(
  path: string,
  values: Record<string, string | number | boolean | undefined | null>,
) {
  const params = new URLSearchParams();
  for (const [key, value] of Object.entries(values))
    if (value !== undefined && value !== null && value !== "")
      params.set(key, String(value));
  return path + (params.size ? `?${params}` : "");
}
