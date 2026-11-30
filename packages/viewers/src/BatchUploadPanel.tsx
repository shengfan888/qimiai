import { NativeUploadPanel } from './NativeUploadPanel';
import { useEffect, useId, useRef, useState, type CSSProperties, type DragEvent } from 'react';
import { Check, FileUp, Pause, RotateCcw, Upload, X } from 'lucide-react';
import { ApiError } from '../../workbench/src/api';
import { useRefresh, useRuntime } from '../../workbench/src/runtime';
import { hashFile } from './hash';
import { listUploads, saveUpload, type UploadRecord } from './upload-store';
import { aborted, checkAbort, errorMessage, permissionFailure, runUpload, type UploadProgress } from './upload';
import type { BatchUploadPanelProps } from './types';

type ItemStatus = 'waiting' | 'hashing' | 'ready' | 'uploading' | 'paused' | 'failed' | 'complete';
type Item = {
  id: string; name: string; size: number; file: File; status: ItemStatus;
  record?: UploadRecord; recovery?: UploadRecord; progress: UploadProgress; error?: string;
};
const statusLabel: Record<ItemStatus, string> = {
  waiting: '等待校验', hashing: '校验中', ready: '待上传', uploading: '处理中',
  paused: '已暂停', failed: '未完成', complete: '已保存',
};
function bytes(value: number) {
  const unit = value >= 1024 ** 3 ? 'GB' : value >= 1024 ** 2 ? 'MB' : 'KB';
  return `${(value / (unit === 'GB' ? 1024 ** 3 : unit === 'MB' ? 1024 ** 2 : 1024)).toLocaleString('zh-CN', { maximumFractionDigits: 1 })} ${unit}`;
}
function uploadError(error: unknown) {
  if (error instanceof ApiError && [409, 412].includes(error.status)) return '云端版本或上传状态已变化。请查看资料并处理冲突，原操作不会自动覆盖其他版本。';
  if (error instanceof ApiError && error.status === 410) return '原上传会话已过期或原件已移除。请重新查看资料，原操作不会自动创建替代版本。';
  return aborted(error) ? '连接等待超时。原操作已保留，可重试未确认的步骤。' : errorMessage(error);
}

export function BatchUploadPanel(props: BatchUploadPanelProps) {
  const { actor, surface, generation, desktop } = useRuntime();
  if (desktop) return <NativeUploadPanel {...props} />;
  return <BatchUploadSession key={`${actor.id}:${surface}:${generation}:${props.projectID || ''}`} {...props} />;
}
function BatchUploadSession({ projectID, onUploaded, onClose, onPendingChange }: BatchUploadPanelProps) {
  const { api, actor, surface } = useRuntime();
  const refresh = useRefresh();
  const scope = JSON.stringify([api.base, actor.id, surface, projectID || null, null]);
  const inputID = useId(), input = useRef<HTMLInputElement>(null), recoveryInput = useRef<HTMLInputElement>(null);
  const mounted = useRef(true), closedRef = useRef(false), busyRef = useRef(false);
  const controller = useRef<AbortController | null>(null), recovery = useRef<UploadRecord | undefined>(undefined);
  const queue = useRef<Item[]>([]);
  const [items, setItems] = useState<Item[]>([]), [records, setRecords] = useState<UploadRecord[]>([]);
  const [busy, setBusy] = useState(false), [over, setOver] = useState(false), [closed, setClosed] = useState(false);
  const [error, setError] = useState(''), [notice, setNotice] = useState('');
  const hasPending = busy || items.some(item => item.status !== 'complete');
  useEffect(() => { onPendingChange?.(hasPending); }, [hasPending, onPendingChange]);
  useEffect(() => () => onPendingChange?.(false), [onPendingChange]);
  function change(update: (value: Item[]) => Item[]) {
    if (!mounted.current || closedRef.current) return;
    queue.current = update(queue.current); setItems(queue.current);
  }
  function patch(id: string, update: Partial<Item>) { change(value => value.map(item => item.id === id ? { ...item, ...update } : item)); }
  function stop(closePanel: boolean) {
    controller.current?.abort();
    if (closePanel) {
      closedRef.current = true; queue.current = []; recovery.current = undefined;
      setItems([]); setRecords([]); setClosed(true);
    } else {
      change(value => value.map(item => ['hashing', 'uploading'].includes(item.status)
        ? { ...item, status: 'paused', progress: { phase: item.record ? '已暂停，原上传记录已保留' : '本地校验已暂停，继续时重新校验' } } : item));
    }
  }
  function close() { stop(true); onClose?.(); }
  useEffect(() => {
    mounted.current = true;
    void listUploads(scope).then(value => { if (mounted.current && !closedRef.current) setRecords(value); })
      .catch(error => { if (mounted.current && !closedRef.current) setError(errorMessage(error)); });
    const logout = () => stop(true);
    window.addEventListener('fde-logout', logout);
    return () => { mounted.current = false; controller.current?.abort(); queue.current = []; window.removeEventListener('fde-logout', logout); };
  }, [scope]);

  async function prepare(item: Item, signal: AbortSignal, explicit = item.recovery): Promise<UploadRecord | undefined> {
    if (item.file.size <= 0 || item.file.size > 10 * 1024 ** 3) throw new Error('请选择大于 0 字节且不超过 10 GB 的文件。');
    patch(item.id, { status: 'hashing', error: undefined, progress: { phase: '正在校验本地文件', fraction: 0 } });
    const hash = await hashFile(item.file, signal, fraction => {
      if (!signal.aborted) patch(item.id, { progress: { phase: '正在校验本地文件', fraction } });
    });
    checkAbort(signal);
    if (explicit && (explicit.sha256 !== hash || explicit.size !== item.file.size)) throw new Error('所选文件与原操作的哈希不一致。请选择原文件，原上传记录仍保留。');
    if (explicit && explicit.expiresAt <= Date.now()) throw new Error('原上传记录已过期。请重新查看资料后明确开始新上传。');
    const saved = await listUploads(scope); checkAbort(signal); setRecords(saved);
    // Completed receipts are also reconciled with the server on an explicit
    // start. Closing just after commit must not turn re-selection into a copy.
    const restored = explicit || saved.find(value => value.sha256 === hash && value.size === item.file.size && value.filename === item.file.name);
    const duplicate = queue.current.find(value => value.id !== item.id && value.record && (
      value.record.id === restored?.id || (value.record.sha256 === hash && value.record.size === item.file.size && value.record.filename === item.file.name)
    ));
    if (duplicate) {
      change(value => value.filter(value => value.id !== item.id));
      setNotice('重复选择的文件已合并到队列中的原操作。');
      return undefined;
    }
    const record: UploadRecord = restored || {
      id: crypto.randomUUID(), scope, sha256: hash, size: item.file.size, filename: item.file.name,
      createdAt: Date.now(), expiresAt: Date.now() + 24 * 60 * 60 * 1000,
      createKey: crypto.randomUUID(), completeKey: crypto.randomUUID(), commitKey: crypto.randomUUID(), parts: {}, stage: 'selected',
      intent: { ...(projectID ? { project_id: projectID } : {}), filename: item.file.name, path: item.file.name,
        size: item.file.size, media_type: /^[\w.+-]+\/[\w.+-]+$/.test(item.file.type) ? item.file.type : 'application/octet-stream',
        audience: surface === 'internal' && projectID ? 'internal' : 'private' },
    };
    await saveUpload(record); checkAbort(signal);
    patch(item.id, { record, name: record.filename, status: 'ready', error: undefined, progress: {
      phase: restored?.stage === 'complete' ? '原操作已有回执，继续时向服务端确认' : restored ? '原文件哈希已匹配，可继续原操作' : '文件校验完成，尚未开始传输',
    } });
    return record;
  }
  function finish(operation: AbortController) {
    if (controller.current === operation) controller.current = null;
    busyRef.current = false;
    if (mounted.current && !closedRef.current) {
      if (operation.signal.aborted) change(value => value.map(item => ['waiting', 'hashing', 'uploading'].includes(item.status)
        ? { ...item, status: 'paused', progress: { phase: item.record ? '已暂停，原上传记录已保留' : '本地校验已暂停，继续时重新校验' } } : item));
      setBusy(false);
    }
  }
  async function selectFiles(files: File[], explicit?: UploadRecord) {
    if (!files.length || busyRef.current || closedRef.current) return;
    if (surface === 'portal' && !projectID) { setError('请先选择要提交资料的项目。'); return; }
    const added: Item[] = files.map(file => ({ id: crypto.randomUUID(), file, name: file.name, size: file.size,
      status: 'waiting', recovery: explicit, progress: { phase: '等待本地校验' } }));
    const operation = new AbortController(); controller.current = operation; busyRef.current = true;
    setBusy(true); setError(''); setNotice(''); change(value => [...value, ...added]);
    try {
      for (const item of added) {
        checkAbort(operation.signal);
        try { await prepare(item, operation.signal, explicit); }
        catch (error) {
          if (operation.signal.aborted) throw error;
          patch(item.id, { status: 'failed', error: errorMessage(error), progress: { phase: '本地校验未完成' } });
        }
      }
    } catch (error) { if (!operation.signal.aborted && mounted.current && !closedRef.current) setError(errorMessage(error)); }
    finally { finish(operation); }
  }
  async function begin(onlyID?: string) {
    if (busyRef.current || closedRef.current) return;
    const pending = queue.current.filter(item => item.status !== 'complete' && (!onlyID || item.id === onlyID)).map(item => item.id);
    if (!pending.length) return;
    const operation = new AbortController(); controller.current = operation; busyRef.current = true;
    setBusy(true); setError(''); setNotice('');
    try {
      for (const id of pending) {
        checkAbort(operation.signal);
        const item = queue.current.find(value => value.id === id);
        if (!item) continue;
        try {
          const record = item.record || await prepare(item, operation.signal);
          if (!record) continue;
          checkAbort(operation.signal); patch(id, { status: 'uploading', error: undefined });
          const version = await runUpload(api, item.file, record, operation.signal, progress => {
            if (!operation.signal.aborted) patch(id, { progress });
          });
          checkAbort(operation.signal);
          if (mounted.current && !closedRef.current) {
            patch(id, { progress: { phase: '版本已保存，正在登记资料', fraction: 1 } });
            await onUploaded(version);
            checkAbort(operation.signal);
            patch(id, { status: 'complete', progress: { phase: '固定版本已保存，处理结果稍后更新', fraction: 1 } });
            void refresh();
          }
        } catch (error) {
          if (operation.signal.aborted) throw error;
          if (permissionFailure(error)) { close(); break; }
          const saved = queue.current.find(value => value.id === id)?.record;
          patch(id, { status: 'failed', error: uploadError(error), progress: { phase: saved?.stage === 'complete'
            ? '版本已保存，后续登记待重试' : saved ? '原操作已保留，等待重试' : '本地校验未完成' } });
        }
      }
    } catch (error) { if (!operation.signal.aborted && mounted.current && !closedRef.current) setError(errorMessage(error)); }
    finally { finish(operation); }
  }
  function drop(event: DragEvent) {
    event.preventDefault(); setOver(false);
    if (!busyRef.current) void selectFiles(Array.from(event.dataTransfer.files));
  }
  if (closed) return <div className="alert alert-info" role="status">上传面板已关闭。重新选择原文件可恢复本账号中未过期的操作。</div>;
  const complete = items.filter(item => item.status === 'complete').length;
  const remaining = records.filter(record => record.stage !== 'complete' && !items.some(item => item.record?.id === record.id));
  return <section className="stack" aria-label="批量上传文件" data-batch-upload-panel onPaste={event => {
    const files = Array.from(event.clipboardData.files);
    if (!files.length || busyRef.current) return;
    event.preventDefault(); void selectFiles(files);
  }}>
    <header className="row between"><h2 className="dialog-title">批量上传文件</h2>{onClose && <button type="button" className="btn btn-ghost btn-icon" aria-label="关闭上传" onClick={close}><X className="i" /></button>}</header>
    <p className="hint">{surface === 'portal' ? '文件先保存为你的私有资料。发送资料时，再按页面说明共享给项目。' : projectID ? '文件将进入本项目，项目成员可按权限查看。' : '文件将保存到你的受限收件箱。'} 每次处理一个文件，失败项可单独重试。</p>
    <input ref={input} id={inputID} type="file" multiple className="sr-only" tabIndex={-1} disabled={busy} aria-label="选择多个上传文件"
      onChange={event => { void selectFiles(Array.from(event.target.files || [])); event.target.value = ''; }} />
    <input ref={recoveryInput} type="file" className="sr-only" tabIndex={-1} disabled={busy} aria-label="重新选择原文件"
      onChange={event => { const file = event.target.files?.[0], original = recovery.current; recovery.current = undefined; event.target.value = ''; if (file && original) void selectFiles([file], original); }} />
    <button type="button" className={`upload${over ? ' is-over' : ''}`} disabled={busy} onClick={() => input.current?.click()}
      onDragOver={event => { event.preventDefault(); if (!busy) setOver(true); }} onDragLeave={() => setOver(false)} onDrop={drop} aria-describedby={`${inputID}-hint`}>
      <FileUp className="i" /><span>选择多个文件，或拖放到这里</span><span className="hint" id={`${inputID}-hint`}>也可在此面板粘贴剪贴板文件或图片。单文件不超过 10 GB；校验后开始上传</span>
    </button>
    {error && <p className="alert alert-danger" role="alert">{error}</p>}
    {notice && <p className="alert alert-info" role="status">{notice}</p>}
    {items.length > 0 && <>
      <p className="hint num" role="status" aria-live="polite">已保存 {complete} / {items.length} 个文件</p>
      <ul className="list" aria-label="上传队列">{items.map(item => <li className="list-row" key={item.id} data-upload-item={item.id} data-status={item.status}>
        <div className="grow stack">
          <div className="row between"><p className="list-title" style={{ overflowWrap: 'anywhere' }}>{item.name}</p><span className="badge">{statusLabel[item.status]}</span></div>
          <p className="list-desc num">{bytes(item.size)} · {item.progress.phase}</p>
          {item.progress.fraction !== undefined && <div className="progress" role="progressbar" aria-label={`${item.name}：${item.progress.phase}`} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(item.progress.fraction * 100)} style={{ '--pct': `${item.progress.fraction * 100}%` } as CSSProperties} />}
          {item.error && <p className="alert alert-danger" role="alert">{item.error}</p>}
        </div>
        {item.status === 'complete' ? <Check className="i" aria-hidden="true" /> : ['failed', 'paused'].includes(item.status) && <button type="button" className="btn btn-sm" disabled={busy} onClick={() => void begin(item.id)} aria-label={`重试 ${item.name}`}><RotateCcw className="i" />重试此文件</button>}
        <button type="button" className="btn btn-ghost btn-icon" disabled={busy} aria-label={`移出队列 ${item.name}`} onClick={() => change(value => value.filter(value => value.id !== item.id))}><X className="i" /></button>
      </li>)}</ul>
    </>}
    <div className="toolbar">
      <button type="button" className="btn btn-primary" disabled={busy || !items.length || complete === items.length} aria-busy={busy} data-state={items.length && complete === items.length ? 'done' : busy ? 'busy' : 'idle'} onClick={() => void begin()}>
        <span className="btn-face" data-face="idle"><Upload className="i" />{items.some(item => item.record?.uploadID || item.status === 'failed' || item.status === 'paused') ? '继续未完成上传' : '开始批量上传'}</span>
        <span className="btn-face" data-face="busy">逐个处理中…</span><span className="btn-face" data-face="done">全部已保存</span>
      </button>
      {busy && <button type="button" className="btn" onClick={() => stop(false)}><Pause className="i" />暂停上传</button>}
    </div>
    {remaining.length > 0 && <details className="expand"><summary>可恢复的上传（{remaining.length}）</summary><div className="list">{remaining.map(record => <div className="list-row" key={record.id}>
      <div className="grow"><p className="list-title">{record.filename}</p><p className="list-desc num">{bytes(record.size)} · 有效至 {new Date(record.expiresAt).toLocaleString('zh-CN')}</p></div>
      <button type="button" className="btn btn-sm" disabled={busy} onClick={() => { recovery.current = record; recoveryInput.current?.click(); }}>选择原文件</button>
    </div>)}</div></details>}
    <p className="hint">关闭面板会暂停本地操作。已校验文件的续传元数据会保留，重新选择同一文件后可继续；尚未校验的文件需重新选择。移出队列只移除本地条目。不保存文件正文或登录凭证，关闭不会撤销已到达服务端的请求。</p>
  </section>;
}
