import { NativeUploadPanel } from './NativeUploadPanel';
import { useEffect, useId, useRef, useState, type CSSProperties, type DragEvent } from 'react';
import { FileUp, Pause, Upload, X } from 'lucide-react';
import { ApiError } from '../../workbench/src/api';
import { useRefresh, useRuntime } from '../../workbench/src/runtime';
import { hashFile } from './hash';
import { listUploads, saveUpload, type UploadRecord } from './upload-store';
import { aborted, checkAbort, errorMessage, permissionFailure, runUpload, type UploadProgress } from './upload';
import type { UploadPanelProps } from './types';

function bytes(value: number) {
  const unit = value >= 1024 ** 3 ? 'GB' : value >= 1024 ** 2 ? 'MB' : 'KB';
  return `${(value / (unit === 'GB' ? 1024 ** 3 : unit === 'MB' ? 1024 ** 2 : 1024)).toLocaleString('zh-CN', { maximumFractionDigits: 1 })} ${unit}`;
}
function uploadError(error: unknown) {
  if (error instanceof ApiError && [409, 412].includes(error.status)) return '云端版本或上传状态已变化。原操作保持暂停，请重新查看资料并处理冲突；不会自动覆盖新版本。';
  if (error instanceof ApiError && error.status === 410) return '原上传会话已过期或原件已移除。请重新查看资料；不会自动创建替代版本。';
  return errorMessage(error);
}
export function UploadPanel(props: UploadPanelProps) {
  const { actor, surface, generation, desktop } = useRuntime();
  if (desktop) return <NativeUploadPanel {...props} />;
  return <UploadPanelSession key={`${actor.id}:${surface}:${generation}:${props.projectID || ''}:${props.asset?.id || ''}`} {...props} />;
}
function UploadPanelSession({ projectID, asset, onUploaded, onClose }: UploadPanelProps) {
  const { api, actor, surface } = useRuntime();
  const refresh = useRefresh();
  const scope = JSON.stringify([api.base, actor.id, surface, projectID || null, asset?.id || null]);
  const inputID = useId(), fileInput = useRef<HTMLInputElement>(null), controller = useRef<AbortController | null>(null);
  const mounted = useRef(true), busyRef = useRef(false), selectedRecovery = useRef<UploadRecord | undefined>(undefined);
  const [records, setRecords] = useState<UploadRecord[]>([]), [record, setRecord] = useState<UploadRecord>();
  const [file, setFile] = useState<File>(), [busy, setBusy] = useState(false), [over, setOver] = useState(false);
  const [error, setError] = useState(''), [closed, setClosed] = useState(false), [done, setDone] = useState(false);
  const [progress, setProgress] = useState<UploadProgress>({ phase: '选择文件后可开始上传' });
  useEffect(() => {
    mounted.current = true;
    void listUploads(scope).then(value => { if (mounted.current) setRecords(value); }).catch(error => { if (mounted.current) setError(errorMessage(error)); });
    const stop = () => { controller.current?.abort(); setClosed(true); setFile(undefined); };
    window.addEventListener('fde-logout', stop);
    return () => { mounted.current = false; controller.current?.abort(); window.removeEventListener('fde-logout', stop); };
  }, [scope]);
  const pause = () => { controller.current?.abort(); setProgress({ phase: '已暂停，原上传记录已保留' }); };
  const close = () => { pause(); setClosed(true); setFile(undefined); onClose?.(); };
  async function selectFile(selected?: File) {
    if (!selected || busyRef.current) return;
    if (selected.size <= 0 || selected.size > 10 * 1024 ** 3) { setError('请选择大于 0 字节且不超过 10 GB 的文件。'); return; }
    if (surface === 'portal' && !projectID) { setError('请先选择要提交资料的项目。'); return; }
    const operation = new AbortController(); controller.current = operation;
    busyRef.current = true; setBusy(true); setDone(false); setError(''); setFile(undefined); setRecord(undefined);
    try {
      setProgress({ phase: '正在校验本地文件', fraction: 0 });
      const hash = await hashFile(selected, operation.signal, fraction => setProgress({ phase: '正在校验本地文件', fraction }));
      checkAbort(operation.signal);
      const saved = await listUploads(scope); checkAbort(operation.signal); setRecords(saved);
      let restored = selectedRecovery.current;
      if (restored && (restored.sha256 !== hash || restored.size !== selected.size)) throw new Error('所选文件与原操作的哈希不一致。请选择原文件，原上传记录仍保留。');
      if (restored && restored.expiresAt <= Date.now()) throw new Error('所选续传记录已过期，请重新查看资料后开始新上传。');
      restored ??= saved.find(value => value.sha256 === hash && value.size === selected.size && value.filename === selected.name && value.stage !== 'complete');
      const path = asset?.path || selected.name;
      const next: UploadRecord = restored || {
        id: crypto.randomUUID(), scope, sha256: hash, size: selected.size, filename: selected.name,
        createdAt: Date.now(), expiresAt: Date.now() + 24 * 60 * 60 * 1000,
        createKey: crypto.randomUUID(), completeKey: crypto.randomUUID(), commitKey: crypto.randomUUID(), parts: {}, stage: 'selected',
        assetRevision: asset?.revision,
        intent: { ...(projectID ? { project_id: projectID } : {}), ...(asset ? { asset_id: asset.id, base_version_id: asset.current_version_id } : {}),
          filename: path.split('/').at(-1)!, path, size: selected.size,
          media_type: /^[\w.+-]+\/[\w.+-]+$/.test(selected.type) ? selected.type : 'application/octet-stream',
          audience: surface === 'internal' && projectID ? 'internal' : 'private' },
      };
      await saveUpload(next); checkAbort(operation.signal);
      selectedRecovery.current = undefined; setRecord(next); setFile(selected);
      setProgress({ phase: restored ? '原文件哈希已匹配，可继续原操作' : '文件校验完成，尚未开始传输' });
    } catch (error) { if (mounted.current && !aborted(error)) setError(errorMessage(error)); }
    finally { busyRef.current = false; if (mounted.current) setBusy(false); }
  }
  async function begin() {
    if (!file || !record || busyRef.current) return;
    busyRef.current = true; setBusy(true); setError(''); const operation = new AbortController(); controller.current = operation;
    try {
      const version = await runUpload(api, file, record, operation.signal, value => { if (mounted.current && !operation.signal.aborted) setProgress(value); });
      checkAbort(operation.signal);
      if (mounted.current) { void refresh(); setDone(true); setProgress({ phase: '固定版本已保存，处理结果稍后更新', fraction: 1 }); onUploaded(version); }
    } catch (error) {
      if (mounted.current && permissionFailure(error)) { setClosed(true); setFile(undefined); onClose?.(); }
      else if (mounted.current && (!aborted(error) || !operation.signal.aborted)) {
        setError(aborted(error) ? '连接等待超时。原操作已保留，请继续查询结果或重传未确认的分片。' : uploadError(error));
        setProgress({ phase: '原操作已保留，等待继续' });
      }
    } finally { busyRef.current = false; if (mounted.current) setBusy(false); }
  }
  function drop(event: DragEvent) {
    event.preventDefault(); setOver(false);
    if (busyRef.current) return;
    if (event.dataTransfer.files.length !== 1) { setError('每次请选择一个文件；本次尚未开始上传。'); return; }
    selectedRecovery.current = undefined; void selectFile(event.dataTransfer.files[0]);
  }
  if (closed) return <div className="alert alert-info" role="status">上传面板已关闭。未完成的原操作仍可在本账号中恢复。</div>;
  const remaining = records.filter(value => value.stage !== 'complete' && value.id !== record?.id);
  return <section className="stack" aria-label="上传文件" data-upload-panel>
    <header className="row between"><h2 className="dialog-title">{asset ? '上传新版本' : '上传文件'}</h2>{onClose && <button type="button" className="btn btn-ghost btn-icon" aria-label="关闭上传" onClick={close}><X className="i" /></button>}</header>
    <p className="hint">{surface === 'portal' ? '文件先保存为你的私有资料。发送资料时，再按页面说明共享给项目。' : projectID ? '文件将进入本项目，项目成员可按权限查看。' : '文件将保存到你的受限收件箱。'}</p>
    {asset && <p className="hint">保留现有版本，以当前版本为基础保存新版本；云端有更新时会提示冲突。</p>}
    <input ref={fileInput} id={inputID} type="file" className="sr-only" tabIndex={-1} disabled={busy} aria-label="选择上传文件" onChange={event => { void selectFile(event.target.files?.[0]); event.target.value = ''; }} />
    <button type="button" className={`upload${over ? ' is-over' : ''}`} disabled={busy} onClick={() => { selectedRecovery.current = undefined; fileInput.current?.click(); }}
      onDragOver={event => { event.preventDefault(); if (!busy) setOver(true); }} onDragLeave={() => setOver(false)} onDrop={drop} aria-describedby={`${inputID}-hint`}>
      <FileUp className="i" /><span>{file ? file.name : '选择文件，或拖放到这里'}</span><span className="hint" id={`${inputID}-hint`}>{file ? bytes(file.size) : '单文件不超过 10 GB，暂停后可选择同一文件继续'}</span>
    </button>
    <div className="stack" role="status" aria-live="polite">
      <div className="row between"><span className="text-2">{progress.phase}</span>{progress.fraction !== undefined && <span className="num hint">{Math.round(progress.fraction * 100)}%</span>}</div>
      {progress.fraction !== undefined && <div className="progress" role="progressbar" aria-label={progress.phase} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(progress.fraction * 100)} style={{ '--pct': `${progress.fraction * 100}%` } as CSSProperties} />}
    </div>
    {error && <p className="alert alert-danger" role="alert">{error}</p>}
    <div className="toolbar">
      <button type="button" className="btn btn-primary" disabled={!file || !record || busy || done} aria-busy={busy} data-state={done ? 'done' : busy ? 'busy' : 'idle'} onClick={() => void begin()}>
        <span className="btn-face" data-face="idle"><Upload className="i" />{record?.uploadID || error ? '继续原操作' : '开始上传'}</span>
        <span className="btn-face" data-face="busy">处理中…</span><span className="btn-face" data-face="done">已保存版本</span>
      </button>
      {busy && <button type="button" className="btn" onClick={pause}><Pause className="i" />暂停上传</button>}
    </div>
    {remaining.length > 0 && <details className="expand"><summary>可恢复的上传（{remaining.length}）</summary><div className="list">{remaining.map(value => <div className="list-row" key={value.id}>
      <div className="grow"><p className="list-title">{value.filename}</p><p className="list-desc num">{bytes(value.size)} · 有效至 {new Date(value.expiresAt).toLocaleString('zh-CN')}</p></div>
      <button type="button" className="btn btn-sm" disabled={busy} onClick={() => { selectedRecovery.current = value; fileInput.current?.click(); }}>选择原文件</button>
    </div>)}</div></details>}
    <p className="hint">续传记录只保留上传标识、哈希和进度，不保存文件正文或登录凭证。关闭页面不会取消已到达服务端的请求。</p>
  </section>;
}
