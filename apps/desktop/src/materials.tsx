import { useEffect, useRef, useState } from 'react';
import { FilePenLine, FileUp, FolderOpen } from 'lucide-react';
import { useCollection, useRuntime } from '../../../packages/workbench/src/runtime';
import { text } from '../../../packages/workbench/src/api';
import { readPreference, workbenchNative, writePreference } from '../../../packages/workbench/src/native';
import { date, Dialog, Empty, ErrorNotice, Header, Loading, size } from '../../../packages/workbench/src/ui';

export type Material = { id: string; title: string; kind: 'note' | 'file' | 'capture'; fileName?: string; mimeType?: string; byteCount: number; projectID?: string; createdAt: string; updatedAt: string; revision: number; syncState: 'local' | 'pending' | 'synced' | 'error'; cloudID?: string; sourceURL?: string; sourceReference?: string; localOnly?: boolean; state?: string; syncError?: string; notice?: string };
export type NoteDraft = { title: string; text: string; materialID?: string; revision?: number; projectID?: string };
export const syncLabel = (state: Material['syncState']) => ({ local: '仅保存在本机', pending: '本机已保存 · 待同步', synced: '本机已保存 · 云端已同步', error: '本机已保存 · 同步需处理' }[state]);
export async function importMaterials(files?: File[]) {
  if (!files) return workbenchNative<{ items: Material[] }>('importFiles');
  if (!files.length) return { items: [] };
  if (files.length > 20 || files.reduce((total, file) => total + file.size, 0) > 10 * 1024 * 1024) throw new Error('每次拖入最多 20 个文件，合计不超过 10 MB。较大的文件请使用导入资料按钮。');
  const encoded = await Promise.all(files.map(file => new Promise<{ name: string; data: string }>((resolve, reject) => {
    const reader = new FileReader(); reader.onerror = () => reject(new Error(`无法读取 ${file.name}`));
    reader.onload = () => resolve({ name: file.name, data: String(reader.result).split(',')[1] }); reader.readAsDataURL(file);
  })));
  return workbenchNative<{ items: Material[] }>('importFiles', { files: encoded });
}
export function useMaterials() {
  const [items, setItems] = useState<Material[]>([]), [error, setError] = useState<unknown>(), [loading, setLoading] = useState(true);
  const mounted = useRef(true), version = useRef(0);
  async function refresh() {
    const request = ++version.current;
    try { const result = await workbenchNative<{ items: Material[] }>('materialsList'); if (mounted.current && request === version.current) { setItems(result.items); setError(undefined); } }
    catch (value) { if (mounted.current) setError(value); }
    finally { if (mounted.current) setLoading(false); }
  }
  useEffect(() => {
    mounted.current = true; void refresh();
    const change = () => { if (document.visibilityState === 'visible') void refresh(); };
    window.addEventListener('fde-workbench-changed', change); window.addEventListener('fde-materials-changed', change); window.addEventListener('focus', change);
    const timer = window.setInterval(change, 5000);
    return () => { mounted.current = false; version.current++; clearInterval(timer); window.removeEventListener('fde-workbench-changed', change); window.removeEventListener('fde-materials-changed', change); window.removeEventListener('focus', change); };
  }, []);
  return { items, error, loading, refresh };
}
export function materialsChanged() { window.dispatchEvent(new Event('fde-materials-changed')); }
export function MaterialList({ items, open }: { items: Material[]; open: (item: Material) => void }) {
  return items.length ? <div className="list">{items.map(item => <button className="list-row desktop-material-row" key={item.id} onClick={() => open(item)}><FilePenLine className="i text-3" /><span className="grow"><strong className="list-title">{item.title || item.fileName || '未命名资料'}</strong><span className="list-desc">{date(item.updatedAt)} · {syncLabel(item.syncState)}</span></span><span className="badge">{item.projectID ? '已归项目' : '待整理'}</span></button>)}</div> : <Empty title="还没有本地资料" detail="录音、录屏、导入和写资料都会保留在这里，之后再归项目。" />;
}
export function LocalMaterials({ open, importFiles }: { open: (item: Material) => void; importFiles: (files?: File[]) => void }) {
  const { items, error, loading, refresh } = useMaterials();
  const [filter, setFilter] = useState(''), [unassigned, setUnassigned] = useState(false);
  return <section onDragOver={event => event.preventDefault()} onDrop={event => { event.preventDefault(); importFiles(Array.from(event.dataTransfer.files)); }}>
    <Header title="本地资料" description="原件与文稿先存本机。项目归属与云端同步分别显示。" actions={<button className="btn btn-primary" onClick={() => importFiles()}><FileUp className="i" />导入资料</button>} />
    <div className="toolbar"><label className="field grow"><span className="sr-only">查找本地资料</span><input className="input" type="search" value={filter} onChange={event => setFilter(event.target.value)} placeholder="按标题、文件名查找" /></label><label className="row"><input type="checkbox" checked={unassigned} onChange={event => setUnassigned(event.target.checked)} />只看待整理</label></div>
    <ErrorNotice error={error} retry={() => void refresh()} />{loading ? <Loading /> : <MaterialList items={items.filter(item => (!unassigned || !item.projectID) && `${item.title} ${item.fileName || ''}`.toLowerCase().includes(filter.toLowerCase()))} open={open} />}
  </section>;
}
export function MaterialDetail({ item, onClose, edit, afterCapture = false }: { item: Material; onClose: () => void; edit: (draft: NoteDraft) => void; afterCapture?: boolean }) {
  const { cloudConnected, actor } = useRuntime(), projects = useCollection('/v1/projects');
  const [material, setMaterial] = useState(item), [preview, setPreview] = useState<{ text?: string; mimeType?: string; unsupported?: boolean }>();
  const [markers, setMarkers] = useState<Record<string, unknown>[]>([]), [error, setError] = useState<unknown>(), [pending, setPending] = useState(false);
  const [readError, setReadError] = useState<unknown>();
  const [projectID, setProjectID] = useState(item.projectID || ''), [saved, setSaved] = useState(false);
  const [assignmentRevision, setAssignmentRevision] = useState(item.revision);
  const pendingRef = useRef(false);
  const readEpoch = useRef(0);
  pendingRef.current = pending;
  useEffect(() => {
    let alive = true, reading = false;
    const read = async (initial = false) => {
      if (reading || pendingRef.current || !initial && document.visibilityState !== 'visible') return;
      reading = true;
      const epoch = readEpoch.current;
      try {
        const detail = await workbenchNative<{ material: Material; text?: string; markers?: Record<string, unknown>[] }>('materialRead', { materialID: item.id });
        if (!alive) return;
        if (epoch === readEpoch.current) { setMaterial(detail.material); setMarkers(detail.markers || []); setReadError(undefined); }
        if (initial) {
          const result = await workbenchNative<{ text?: string; mimeType: string; unsupported?: boolean }>('materialPreview', { materialID: item.id });
          if (alive) setPreview({ ...result, text: detail.text ?? result.text });
        }
      } catch (value) { if (alive) setReadError(value); }
      finally { reading = false; }
    };
    void read(true);
    const timer = window.setInterval(() => { if (item.kind === 'capture') void read(); }, 3000);
    return () => { alive = false; clearInterval(timer); };
  }, [item.id]);
  async function act(work: () => Promise<void>) { readEpoch.current++; setPending(true); pendingRef.current = true; setError(undefined); try { await work(); } catch (value) { setError(value); } finally { pendingRef.current = false; setPending(false); } }
  const capture = material.kind === 'capture';
  const active = capture && ['prepared', 'recording', 'paused'].includes(material.state || '');
  const availableProjects = projects.data?.pages.flatMap(page => page.items) || [];
  const retryingAssignment = capture && material.syncState === 'error' && projectID === material.projectID;
  const assignmentDisabled = pending || active || projectID === (material.projectID || '') && !retryingAssignment || capture && (!projectID || cloudConnected === false);
  const assignment = <div className="form-section"><div><h3 className="form-section-title">{afterCapture ? '录制已保存，放入项目' : '项目归属'}</h3><p className="form-section-desc">归属不会自动分享给项目成员或发送给 Agent。</p></div><div className="stack">
    {capture && material.localOnly && <p className="hint">归入项目会将私有副本同步到当前账号「{actor.display_name}」，原始录制继续保存在本机。</p>}
    <label className="field"><span className="label">放入项目</span><select aria-label="放入项目" className="select" value={projectID} disabled={pending || active || capture && cloudConnected === false} onChange={event => { setProjectID(event.target.value); setAssignmentRevision(material.revision); setSaved(false); }}><option value="">{capture ? '选择项目' : '稍后整理'}</option>{material.projectID && !availableProjects.some(project => project.id === material.projectID) && <option value={material.projectID}>当前关联项目</option>}{availableProjects.map(project => <option key={project.id} value={project.id}>{text(project, 'name')}</option>)}</select></label>
    {active && <p className="hint">录制尚未封存。停止后可归入项目，原件仍保留在本机。</p>}
    {cloudConnected === false && <p className="hint">云端账号尚未连接。先保留在待整理中，连接后再选择项目。</p>}
    {cloudConnected !== false && projects.isPending && <p className="hint" role="status">正在读取可访问的项目…</p>}
    {cloudConnected !== false && !projects.isPending && !projects.error && !availableProjects.length && <p className="hint">当前没有可访问的项目，可以稍后整理。</p>}
    <ErrorNotice error={projects.error} retry={() => void projects.refetch()} />{projects.hasNextPage && <button className="btn btn-ghost" onClick={() => void projects.fetchNextPage()}>加载更多项目</button>}
    <div className="row"><button className={`btn${afterCapture ? ' btn-primary' : ''}`} disabled={assignmentDisabled} onClick={() => void act(async () => { const value = await workbenchNative<Material>('materialAssign', { materialID: material.id, projectID: projectID || null, revision: retryingAssignment ? material.revision : assignmentRevision }); setMaterial(value); setAssignmentRevision(value.revision); setProjectID(value.projectID || projectID); setSaved(true); materialsChanged(); })}>{pending ? '正在保存…' : retryingAssignment ? '重试归属与同步' : capture && material.localOnly ? '归入项目并同步副本' : '保存归属'}</button>{afterCapture && <button className="btn" disabled={pending} onClick={onClose}>{saved || material.projectID ? '返回工作内容' : '稍后整理'}</button>}</div>
    {saved && <p className="hint" role="status">项目归属已保存。{syncLabel(material.syncState)}。</p>}
  </div></div>;
  return <Dialog title={afterCapture ? '录制已保存' : material.title} wide onClose={onClose}><div className="stack"><p className="hint">{material.title} · {syncLabel(material.syncState)} · {size(material.byteCount)} · {date(material.updatedAt)}</p><ErrorNotice error={error || readError} />
    {capture && material.state === 'interrupted' && <p className="alert alert-warn">录制曾中断，已保留可用片段与标记。</p>}
    {material.syncError && <p className="alert alert-warn" role="alert">{material.syncError}</p>}{material.notice && <p className="hint">{material.notice}</p>}
    {afterCapture && assignment}
    {!preview && !readError ? <Loading /> : preview?.text !== undefined ? <pre className="agent-file-preview">{preview.text}</pre> : <p className="hint">{capture ? '分段录制保留完整来源与标记，可导出封存副本查看。' : '此类型暂不提供内嵌预览。原件已保存在本机，可在 Finder 中打开。'}</p>}
    {material.sourceReference && <p className="hint">来源：{material.sourceReference}</p>}
    {markers.length > 0 && <section className="stack"><h3 className="form-section-title">录制标记</h3>{markers.map((marker, index) => <p key={String(marker.id || index)} className="hint">{String(marker.text || marker.label || `标记 ${index + 1}`)}</p>)}</section>}
    <div className="row"><button className="btn" disabled={pending || active} onClick={() => void act(async () => { await workbenchNative('materialOpen', { materialID: material.id }); })}><FolderOpen className="i" />{capture ? '导出封存副本' : '在 Finder 显示'}</button>{material.kind === 'note' && <button className="btn" disabled={!preview || pending} onClick={() => edit({ materialID: material.id, revision: material.revision, title: material.title, text: preview?.text || '', projectID: material.projectID })}>继续编辑</button>}</div>
    {!afterCapture && assignment}
  </div></Dialog>;
}

export function useNoteDraft() {
  const [draft, setDraft] = useState<NoteDraft>({ title: '', text: '' }), [ready, setReady] = useState(false), [error, setError] = useState<unknown>();
  const [saved, setSaved] = useState(false), version = useRef(0);
  useEffect(() => { let alive = true; void readPreference<NoteDraft>('quick-note').then(value => { if (alive && version.current === 0 && value && typeof value.text === 'string') { setDraft(value); setSaved(true); } }).catch(setError).finally(() => { if (alive) setReady(true); }); return () => { alive = false; }; }, []);
  function update(value: NoteDraft) { const current = ++version.current; setDraft(value); setSaved(false); void writePreference('quick-note', value).then(() => { if (current === version.current) setSaved(true); }).catch(setError); }
  return { draft, update, ready, error, saved };
}
export function NoteEditor({ state, onClose }: { state: ReturnType<typeof useNoteDraft>; onClose: () => void }) {
  const [pending, setPending] = useState(false), [error, setError] = useState<unknown>(), [notice, setNotice] = useState('');
  return <Dialog title={state.draft.materialID ? '继续编辑资料' : '写资料'} wide onClose={onClose}><form className="stack" onSubmit={async event => { event.preventDefault(); if (pending) return; setPending(true); setError(undefined); try { const value = await workbenchNative<Material>('materialSave', { ...state.draft, title: state.draft.title.trim() || state.draft.text.trim().split('\n')[0].slice(0, 80) || '未命名资料' }); state.update({ ...state.draft, materialID: value.id, revision: value.revision, title: value.title }); materialsChanged(); setNotice(syncLabel(value.syncState)); } catch (value) { setError(value); } finally { setPending(false); } }}>
    <label className="field"><span className="label">标题（选填）</span><input className="input" maxLength={200} value={state.draft.title} disabled={pending || !state.ready} onChange={event => state.update({ ...state.draft, title: event.target.value })} /></label>
    <label className="field"><span className="label">正文</span><textarea aria-label="正文" className="textarea capture-note" rows={14} maxLength={60000} autoFocus value={state.draft.text} disabled={pending || !state.ready} onChange={event => { setNotice(''); state.update({ ...state.draft, text: event.target.value }); }} /></label>
    <ErrorNotice error={error || state.error} /><p className="hint" role="status">{notice || (state.saved ? '草稿已保存在本机，关窗后可继续。' : state.ready ? '正在保留本机草稿…' : '正在恢复本机草稿…')}</p><div className="row"><button className="btn btn-primary" disabled={pending || !state.ready || !state.draft.text.trim()}>{pending ? '正在保存…' : '保存到本地资料'}</button><button className="btn" type="button" onClick={onClose}>收起编辑器</button></div>
  </form></Dialog>;
}
