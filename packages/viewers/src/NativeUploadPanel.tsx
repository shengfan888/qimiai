import { useEffect, useRef, useState } from 'react';
import { FileUp, RefreshCw } from 'lucide-react';
import { workbenchNative } from '../../workbench/src/native';
import { useRefresh, useRuntime } from '../../workbench/src/runtime';
import { date, ErrorNotice } from '../../workbench/src/ui';
import type { AssetVersion, UploadAsset } from './types';

type Upload = { id: string; state: 'pending' | 'uploaded' | 'error'; version?: AssetVersion; error?: string; projectID?: string; assetID?: string; audience: 'internal' | 'private'; fileName?: string; createdAt?: string };
export function NativeUploadPanel({ projectID, asset, onUploaded, onClose }: { projectID?: string; asset?: UploadAsset; onUploaded: (value: AssetVersion) => void | Promise<void>; onClose?: () => void }) {
  const { cloudConnected } = useRuntime();
  const [items, setItems] = useState<Upload[]>([]), [pending, setPending] = useState(false), [error, setError] = useState<unknown>();
  const [added, setAdded] = useState<string[]>([]), refresh = useRefresh(), mounted = useRef(true), itemsRef = useRef<Upload[]>([]);
  const audience = projectID ? 'internal' : 'private';
  function accept(values: Upload[]) {
    const filtered = values.filter(value => (value.projectID || '') === (projectID || '') && (value.assetID || '') === (asset?.id || '') && value.audience === audience);
    if (filtered.some(value => value.state === 'uploaded' && itemsRef.current.find(item => item.id === value.id)?.state !== 'uploaded')) void refresh();
    itemsRef.current = filtered; setItems(filtered);
  }
  async function reconcile() {
    const result = await workbenchNative<{ items: Upload[] }>('assetUploadsList');
    if (mounted.current) accept(result.items);
  }
  useEffect(() => {
    mounted.current = true; let polling = false;
    void reconcile().catch(setError);
    const update = async () => {
      if (polling || document.visibilityState !== 'visible') return;
      const active = itemsRef.current.filter(item => item.state === 'pending'); if (!active.length) return;
      polling = true;
      try { const values = await Promise.all(active.map(item => workbenchNative<Upload>('assetUploadRead', { uploadID: item.id }))); if (mounted.current) accept(itemsRef.current.map(item => values.find(value => value.id === item.id) || item)); }
      catch (value) { if (mounted.current) setError(value); }
      finally { polling = false; }
    };
    const timer = window.setInterval(update, 2500);
    return () => { mounted.current = false; clearInterval(timer); };
  }, [projectID, asset?.id, audience]);
  async function choose() {
    setPending(true); setError(undefined);
    try {
      const value = await workbenchNative<Upload>('assetUpload', { ...(projectID ? { projectID } : {}), ...(asset ? { assetID: asset.id, baseVersionID: asset.current_version_id, assetRevision: asset.revision } : {}), audience });
      if (mounted.current) accept([value, ...itemsRef.current.filter(item => item.id !== value.id)]);
    } catch (value) {
      if (mounted.current) setError(value);
      // An interrupted reply does not prove the picker failed; reconcile persisted jobs.
      try { await reconcile(); } catch { /* Keep the original uncertain operation message. */ }
    } finally { if (mounted.current) setPending(false); }
  }
  return <div className="stack"><p className="hint">{projectID ? '文件会保存为当前项目的内部资料，项目获准成员可访问。' : '文件先保存为个人私有资料，选用后仍须通过目标内容的权限检查。'}本机保留固定文件副本与上传进度，关闭窗口后可继续。</p>
    {asset && <p className="hint">这次上传基于当前固定版本。若云端文件已被更新，会保留本地任务并提示核对，不覆盖新内容。</p>}
    <div className="row"><button className="btn btn-primary" disabled={pending || cloudConnected === false} onClick={() => void choose()}><FileUp className="i" />{pending ? '正在准备…' : asset ? '选择新版本文件' : '选择本地文件'}</button><button className="btn btn-ghost" disabled={pending} onClick={() => void reconcile().catch(setError)}><RefreshCw className="i" />核对已保存任务</button></div><ErrorNotice error={error} />
    {cloudConnected === false && <p className="hint">云端尚未连接。可先用顶部「导入资料」保存在本机。</p>}
    {!!items.length && <div className="list">{items.slice(0, 20).map(item => <div className="list-row" key={item.id}><span className="grow"><strong>{item.fileName || '已保存的上传任务'}</strong><p className="list-desc">{date(item.createdAt)} · {item.state === 'uploaded' ? '固定版本已保存到云端' : item.state === 'error' ? '需要核对目标或文件' : '本机已保存 · 正在上传或等待连接'}</p>{item.error && <p className="hint">{item.error}</p>}</span>{item.version && <button className="btn btn-sm" disabled={pending || added.includes(item.id)} onClick={async () => { setPending(true); setError(undefined); try { await onUploaded(item.version!); if (mounted.current) { setAdded(current => [...current, item.id]); void refresh(); } } catch (value) { if (mounted.current) setError(value); } finally { if (mounted.current) setPending(false); } }}>{added.includes(item.id) ? '已选用' : asset ? '完成版本更新' : '选用固定版本'}</button>}</div>)}</div>}
    {onClose && <button className="btn" onClick={onClose}>返回工作内容</button>}
  </div>;
}
