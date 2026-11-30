import { useCallback, useEffect, useState, type ReactNode } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { LockKeyhole, ShieldCheck } from 'lucide-react';
import { isManagementMirror, useRuntime } from '../../../packages/workbench/src/runtime';
import { Empty, ErrorNotice, Loading } from '../../../packages/workbench/src/ui';

type AdminStatus = { is_admin: boolean; unlocked: boolean; expires_at: string | null };
export function ManagementGate({ children }: { children: ReactNode }) {
  const mirror = isManagementMirror();
  const { api, actor } = useRuntime(), client = useQueryClient();
  const [locked, setLocked] = useState(false), [pending, setPending] = useState(false), [error, setError] = useState<unknown>();
  const status = useQuery({ queryKey: ['admin-status', actor.id], queryFn: ({ signal }) => api.read<AdminStatus>('/v1/auth/admin/status', signal), retry: false, refetchInterval: 30000, refetchOnWindowFocus: 'always' });
  const clearSensitive = useCallback(() => {
    setLocked(true);
    void client.cancelQueries({ predicate: query => query.queryKey[0] === 'resource' });
    client.removeQueries({ predicate: query => query.queryKey[0] === 'resource' });
  }, [client]);
  const expires = status.data?.expires_at ? Date.parse(status.data.expires_at) : 0;
  const allowed = actor.is_admin && status.data?.is_admin && status.data.unlocked && expires > Date.now() && !locked && !status.error;
  useEffect(() => {
    if (!status.data) return;
    if (!status.data.unlocked || expires <= Date.now()) { clearSensitive(); return; }
    const timer = window.setTimeout(clearSensitive, Math.max(0, expires - Date.now()));
    return () => clearTimeout(timer);
  }, [status.dataUpdatedAt, expires, clearSensitive]);
  useEffect(() => {
    const revoke = () => { clearSensitive(); void status.refetch(); };
    window.addEventListener('fde-admin-locked', revoke);
    return () => window.removeEventListener('fde-admin-locked', revoke);
  }, [clearSensitive, status.refetch]);
  useEffect(() => { if (status.error) clearSensitive(); }, [status.error, clearSensitive]);
  useEffect(() => () => {
    void client.cancelQueries({ predicate: query => query.queryKey[0] === 'resource' });
    client.removeQueries({ predicate: query => query.queryKey[0] === 'resource' });
  }, [client]);
  if (!actor.is_admin || status.data && !status.data.is_admin) return <main className="split-form"><Empty title="此入口仅对管理员开放" detail={mirror ? '请从 Mac 工具栏「工作区 → 本地工作区」返回，继续使用获准的项目功能。' : '当前账号仍可使用获准的项目功能。'} action={!mirror && <a className="btn" href="#/">返回工作台</a>} /></main>;
  if (status.isPending) return <main className="split-form"><Loading /></main>;
  if (!allowed) return <main className="split-form"><div className="stack"><LockKeyhole className="i" /><h1 className="page-title">云端管理已锁定</h1><p className="text-2">重新验证组织账号密码后，可查看项目、客户、资料与运行信息。</p><ErrorNotice error={status.error || error} retry={() => void status.refetch()} /><a className="btn btn-primary" href={api.url('/v1/auth/admin/unlock')}>验证密码，打开管理</a>{mirror ? <p className="hint">请从 Mac 工具栏「工作区 → 本地工作区」返回。</p> : <a className="btn btn-ghost" href="#/">返回工作台</a>}<p className="hint">密码由组织登录页面验证，工作台不保存密码。</p></div></main>;
  return <><div className="global-capture-bar" role="region" aria-label="管理验证状态"><ShieldCheck className="i" /><span className="text-2">云端管理 · 验证有效至 {new Date(expires).toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' })}</span><span className="grow" /><button className="btn btn-ghost btn-sm" disabled={pending} onClick={async () => { setPending(true); setError(undefined); clearSensitive(); try { await api.write('/v1/auth/admin/lock'); } catch (value) { setError(value); } finally { setPending(false); void status.refetch(); } }}><LockKeyhole className="i" />{pending ? '锁定中…' : '锁定管理'}</button></div>{children}</>;
}
