import { createContext, useContext, useEffect, useRef, useState, type ReactNode } from 'react';
import { Check, Download, FilePenLine, FileUp, Mic, Monitor, Pause, Play, Square } from 'lucide-react';
import { ApiError, object, text, type Row } from '../../../packages/workbench/src/api';
import { navigate, route, useRefresh, useRuntime } from '../../../packages/workbench/src/runtime';
import { Dialog, ErrorNotice, Markdown } from '../../../packages/workbench/src/ui';
import { BatchUploadPanel } from '../../../packages/viewers/src';
import { hashFile } from '../../../packages/viewers/src/hash';
import { checkAbort, errorMessage, runUpload, type UploadProgress } from '../../../packages/viewers/src/upload';
import { saveUpload, type UploadRecord } from '../../../packages/viewers/src/upload-store';
import { ProjectLink, ProjectPicker } from './operations/shared';
import { newDraft, readCapture, readDraft, removeCapture, saveCapture, writeDraft, type BrowserCapture, type NoteDraft } from './capture-store';

const MAX_BYTES = 256 * 1024 * 1024;
const MAX_DURATION = 60 * 60 * 1000;
type CaptureMode = 'audio' | 'screen';
type Panel = CaptureMode | 'import' | 'note' | 'result';
type Context = {
  open: (panel: Panel) => void;
  edit: (item: Row) => void;
  draft: NoteDraft;
  recording: boolean;
  paused: boolean;
  elapsed: number;
  mode?: CaptureMode;
  captured?: BrowserCapture;
  pause: () => void;
  stop: () => void;
  beforeLogout: () => boolean | Promise<boolean>;
};
const CaptureContext = createContext<Context | null>(null);
export function useQuickCapture() {
  const value = useContext(CaptureContext);
  if (!value) throw new Error('缺少全局采集上下文');
  return value;
}
function duration(ms: number) {
  const seconds = Math.floor(ms / 1000);
  return `${Math.floor(seconds / 60).toString().padStart(2, '0')}:${(seconds % 60).toString().padStart(2, '0')}`;
}
function mediaError(error: unknown) {
  if (!(error instanceof DOMException)) return errorMessage(error);
  if (error.name === 'NotAllowedError') return '未获得录制权限，或你取消了来源选择。允许本站使用麦克风/屏幕后可重新开始。';
  if (error.name === 'NotFoundError') return '没有找到可用的录制设备。请连接麦克风后重试。';
  if (error.name === 'NotReadableError') return '设备或屏幕暂时无法读取。请检查系统录音与屏幕录制权限，以及其他应用的占用。';
  return `录制未开始：${error.message || error.name}`;
}
function supported(mode: CaptureMode) {
  if (!window.isSecureContext) return '录制需要 HTTPS 安全连接。请通过工作台的 HTTPS 地址访问。';
  if (!window.MediaRecorder || !navigator.mediaDevices?.getUserMedia) return '此浏览器不支持录制。请在最新版 Chrome、Edge 或 Safari 中打开，或使用 Mac 客户端的原生采集入口。';
  if (mode === 'screen' && !navigator.mediaDevices.getDisplayMedia) return '此浏览器或内嵌窗口不支持选择屏幕。请在 Chrome、Edge 或 Safari 中打开当前地址；Mac 内嵌窗口请使用客户端的原生录屏入口。';
  return '';
}

export function QuickCaptureProvider({ children }: { children: ReactNode }) {
  const { api, actor, surface } = useRuntime();
  const refresh = useRefresh();
  const scope = JSON.stringify([api.base, actor.id, surface]);
  const [panel, setPanel] = useState<Panel>();
  const [mode, setMode] = useState<CaptureMode>();
  const [recording, setRecording] = useState(false), [paused, setPaused] = useState(false);
  const [starting, setStarting] = useState(false), [restoring, setRestoring] = useState(true);
  const [elapsed, setElapsed] = useState(0), [microphone, setMicrophone] = useState(false);
  const [capture, setCapture] = useState<BrowserCapture>();
  const [localSaved, setLocalSaved] = useState(false), [error, setError] = useState(''), [notice, setNotice] = useState('');
  const [discarding, setDiscarding] = useState(false);
  const [closingImport, setClosingImport] = useState(false), [leaving, setLeaving] = useState(false);
  const leaveDecision = useRef<((proceed: boolean) => void) | undefined>(undefined);
  const [uploading, setUploading] = useState(false), [progress, setProgress] = useState<UploadProgress>({ phase: '' });
  const [importPending, setImportPending] = useState(false);
  const [draft, setDraftState] = useState<NoteDraft>(() => readDraft(scope) || newDraft());
  const mounted = useRef(true), busy = useRef(false), captureRef = useRef<BrowserCapture | undefined>(undefined);
  const recorder = useRef<MediaRecorder | undefined>(undefined), media = useRef<MediaStream[]>([]), audioContext = useRef<AudioContext | undefined>(undefined);
  const uploadController = useRef<AbortController | undefined>(undefined);
  const clock = useRef({ start: 0, pausedAt: 0, pausedTotal: 0 });
  const chunks = useRef<Blob[]>([]), size = useRef(0);
  const objectURL = useRef<string | undefined>(undefined);
  const [downloadURL, setDownloadURL] = useState<string>();
  function setDraft(value: NoteDraft) {
    setDraftState(value);
    try { writeDraft(scope, value); }
    catch { setError('浏览器无法保存文稿草稿。请保持页面打开，并将内容保存到资料收件箱。'); }
  }
  function releaseMedia() {
    for (const stream of media.current) for (const track of stream.getTracks()) track.stop();
    media.current = [];
    void audioContext.current?.close(); audioContext.current = undefined;
  }
  function showCapture(value: BrowserCapture) {
    captureRef.current = value; setCapture(value);
    if (objectURL.current) URL.revokeObjectURL(objectURL.current);
    objectURL.current = URL.createObjectURL(value.blob); setDownloadURL(objectURL.current);
  }
  useEffect(() => {
    mounted.current = true;
    void readCapture(scope).then(value => {
      if (!mounted.current) return;
      if (value) { showCapture(value); setLocalSaved(true); }
    }).catch(value => { if (mounted.current) setError(errorMessage(value)); })
      .finally(() => { if (mounted.current) setRestoring(false); });
    return () => {
      mounted.current = false; uploadController.current?.abort();
      leaveDecision.current?.(false);
      if (recorder.current?.state !== 'inactive') recorder.current?.stop();
      releaseMedia();
      if (objectURL.current) URL.revokeObjectURL(objectURL.current);
    };
  }, [scope]);
  const needsAttention = recording || starting || uploading || importPending || !!capture && !capture.item || draft.dirty;
  useEffect(() => {
    if (!needsAttention) return;
    const leave = (event: BeforeUnloadEvent) => { event.preventDefault(); event.returnValue = ''; };
    window.addEventListener('beforeunload', leave);
    return () => window.removeEventListener('beforeunload', leave);
  }, [needsAttention]);
  useEffect(() => {
    if (!recording) return;
    const timer = window.setInterval(() => {
      const now = Date.now(), value = (clock.current.pausedAt || now) - clock.current.start - clock.current.pausedTotal;
      setElapsed(value);
      if (now - clock.current.start >= MAX_DURATION) {
        setNotice('已达到单次 60 分钟上限，录制已结束并保留。可保存后开始下一段。'); stop();
      }
    }, 500);
    return () => window.clearInterval(timer);
  }, [recording]);
  function stop() {
    if (recorder.current && recorder.current.state !== 'inactive') recorder.current.stop();
  }
  function pause() {
    const value = recorder.current;
    if (!value || value.state === 'inactive') return;
    if (value.state === 'paused') {
      clock.current.pausedTotal += Date.now() - clock.current.pausedAt; clock.current.pausedAt = 0;
      value.resume(); setPaused(false);
    } else { clock.current.pausedAt = Date.now(); value.pause(); setPaused(true); }
  }
  async function persist(value: BrowserCapture) {
    try { await saveCapture(value); if (mounted.current) setLocalSaved(true); }
    catch (value) { if (mounted.current) { setLocalSaved(false); setError(errorMessage(value)); } }
  }
  async function upload(value: BrowserCapture) {
    if (busy.current || value.item) return;
    busy.current = true; setUploading(true); setError('');
    const operation = new AbortController(); uploadController.current = operation;
    try {
      const file = new File([value.blob], value.filename, { type: value.blob.type });
      let record = value.upload;
      if (!record) {
        const hash = await hashFile(file, operation.signal, fraction => setProgress({ phase: '正在校验录制文件', fraction }));
        checkAbort(operation.signal);
        record = {
          id: value.id, scope: JSON.stringify([api.base, actor.id, surface, null, null]), sha256: hash,
          filename: file.name, size: file.size, createdAt: Date.now(), expiresAt: Date.now() + 24 * 60 * 60 * 1000,
          createKey: `capture-upload:${value.id}`, completeKey: `capture-complete:${value.id}`, commitKey: `capture-commit:${value.id}`,
          parts: {}, stage: 'selected', intent: { filename: file.name, path: file.name, size: file.size,
            media_type: file.type.split(';')[0] || 'application/octet-stream', audience: 'private' },
        } satisfies UploadRecord;
        value = { ...value, upload: record }; captureRef.current = value; setCapture(value);
        await saveUpload(record); await persist(value); checkAbort(operation.signal);
      }
      const version = await runUpload(api, file, record, operation.signal, setProgress);
      checkAbort(operation.signal);
      setProgress({ phase: '原件已保存，正在登记到个人暂存', fraction: 1 });
      const item = await api.write<Row>('/v1/inbox', {
        title: value.filename.replace(/\.[^.]+$/, ''), source_kind: 'manual_upload', source_reference: value.filename,
        completeness: 'complete', asset_version_id: version.id,
        metadata: { capture_mode: value.mode, capture_id: value.id, duration_ms: Math.round(value.duration), audio_sources: value.audioSources },
      }, { key: `capture-inbox:${value.id}`, signal: operation.signal });
      checkAbort(operation.signal);
      const saved = { ...value, upload: record, item }; showCapture(saved); await persist(saved);
      setProgress({ phase: '已保存到个人暂存，可以现在归项目，也可以稍后整理', fraction: 1 });
      void refresh();
    } catch (value) {
      if (mounted.current) { setError(errorMessage(value)); setProgress({ phase: '本地录制仍保留，可以下载或继续原上传' }); }
    } finally { busy.current = false; if (mounted.current) setUploading(false); }
  }
  async function start(nextMode: CaptureMode) {
    if (recorder.current && recorder.current.state !== 'inactive' || starting || busy.current) return;
    const reason = supported(nextMode); if (reason) { setError(reason); return; }
    if (captureRef.current && !captureRef.current.item) { setPanel('result'); return; }
    setStarting(true); setError(''); setNotice(''); setMode(nextMode);
    try {
      let input: MediaStream;
      const sources: string[] = [];
      if (nextMode === 'audio') {
        input = await navigator.mediaDevices.getUserMedia({ audio: true, video: false });
        media.current.push(input); sources.push('microphone');
      } else {
        input = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: { ideal: 15, max: 30 } }, audio: true });
        media.current.push(input);
        if (input.getAudioTracks().length) sources.push('shared_source');
        if (microphone) {
          const mic = await navigator.mediaDevices.getUserMedia({ audio: true, video: false }); media.current.push(mic); sources.push('microphone');
          if (input.getAudioTracks().length) {
            const context = new AudioContext(); audioContext.current = context;
            const destination = context.createMediaStreamDestination();
            context.createMediaStreamSource(input).connect(destination); context.createMediaStreamSource(mic).connect(destination);
            await context.resume(); input = new MediaStream([...input.getVideoTracks(), ...destination.stream.getAudioTracks()]);
          } else input = new MediaStream([...input.getVideoTracks(), ...mic.getAudioTracks()]);
        }
        if (!sources.length) setNotice('当前来源没有音轨，此次只录画面。需要声音时，请重新选择可共享声音的标签页，或开启麦克风。');
      }
      if (!mounted.current) { releaseMedia(); return; }
      const mime = (nextMode === 'audio'
        ? ['audio/webm;codecs=opus', 'audio/mp4', 'audio/ogg;codecs=opus']
        : ['video/webm;codecs=vp8,opus', 'video/webm', 'video/mp4']).find(value => MediaRecorder.isTypeSupported(value));
      const recording = new MediaRecorder(input, { ...(mime ? { mimeType: mime } : {}), audioBitsPerSecond: 128000,
        ...(nextMode === 'screen' ? { videoBitsPerSecond: 1200000 } : {}) });
      recorder.current = recording; chunks.current = []; size.current = 0;
      const id = crypto.randomUUID(), createdAt = Date.now();
      clock.current = { start: createdAt, pausedAt: 0, pausedTotal: 0 };
      recording.ondataavailable = event => {
        if (!event.data.size) return;
        chunks.current.push(event.data); size.current += event.data.size;
        if (size.current >= MAX_BYTES && recording.state !== 'inactive') {
          setNotice('已达到单次 256 MB 上限，录制已结束并保留。可保存后开始下一段。'); recording.stop();
        }
      };
      recording.onerror = () => { if (mounted.current) setNotice('录制设备出现异常，已尽可能保留此前内容。'); if (recording.state !== 'inactive') recording.stop(); };
      recording.onstop = () => {
        releaseMedia();
        const blob = new Blob(chunks.current, { type: recording.mimeType || mime || (nextMode === 'audio' ? 'audio/webm' : 'video/webm') });
        chunks.current = []; recorder.current = undefined;
        if (mounted.current) { setRecording(false); setPaused(false); }
        if (!blob.size) { if (mounted.current) setError('录制没有产生可保存内容，请重新开始。'); return; }
        const extension = blob.type.includes('mp4') ? 'mp4' : blob.type.includes('ogg') ? 'ogg' : 'webm';
        const value: BrowserCapture = { scope, id, mode: nextMode, blob, createdAt, audioSources: sources,
          duration: (clock.current.pausedAt || Date.now()) - createdAt - clock.current.pausedTotal,
          filename: `${nextMode === 'audio' ? '录音' : '录屏'} ${new Date(createdAt).toLocaleString('sv-SE').replace(/:/g, '-')}.${extension}` };
        if (mounted.current) { showCapture(value); setLocalSaved(false); setPanel('result'); }
        // Preserve under the original actor even if the auth boundary unmounted us.
        void persist(value).then(() => { if (mounted.current) void upload(value); });
      };
      for (const track of input.getTracks()) track.addEventListener('ended', () => { if (recording.state !== 'inactive') recording.stop(); }, { once: true });
      recording.start(1000); captureRef.current = undefined; setCapture(undefined);
      if (objectURL.current) URL.revokeObjectURL(objectURL.current);
      objectURL.current = undefined; setDownloadURL(undefined);
      setRecording(true); setPaused(false); setElapsed(0);
    } catch (value) { releaseMedia(); if (mounted.current) setError(mediaError(value)); }
    finally { if (mounted.current) setStarting(false); }
  }
  function open(next: Panel) {
    setError(''); setPanel(recording && (next === 'audio' || next === 'screen') ? mode : next);
  }
  useEffect(() => {
    const receive = (event: Event) => { const action = (event as CustomEvent).detail; if (action === 'import' || action === 'note') open(action); };
    window.addEventListener('fde-quick-capture', receive);
    return () => window.removeEventListener('fde-quick-capture', receive);
  }, [recording, mode]);
  function edit(item: Row) {
    if ((draft.dirty || draft.pending) && draft.item?.id !== item.id) {
      setPanel('note'); setError('请先保存当前草稿，再打开另一份资料；当前内容已保留。'); return;
    }
    if (draft.item?.id !== item.id || !draft.dirty && !draft.pending) setDraft({ key: crypto.randomUUID(), title: text(item, 'title'), note: text(object(item.metadata), 'note'),
      item, updatedAt: Date.now(), dirty: false });
    setPanel('note');
  }
  async function dismissResult(discard = false) {
    if ((!capture?.item && !discard) || uploading) return;
    try {
      await removeCapture(scope); captureRef.current = undefined; setCapture(undefined); setPanel(undefined); setDiscarding(false);
      if (objectURL.current) URL.revokeObjectURL(objectURL.current); objectURL.current = undefined; setDownloadURL(undefined);
    } catch (value) { setError(errorMessage(value)); }
  }
  const context: Context = { open, edit, draft, recording, paused, elapsed, mode, captured: capture, pause, stop,
    beforeLogout: () => !needsAttention || new Promise<boolean>(resolve => { leaveDecision.current = resolve; setLeaving(true); }) };
  return <CaptureContext.Provider value={context}>
    {children}
    {(panel === 'audio' || panel === 'screen') && <Dialog title={panel === 'audio' ? '随手录音' : '随手录屏'} onClose={() => setPanel(undefined)}>
      <div className="stack capture-panel">
        <div className="capture-symbol">{panel === 'audio' ? <Mic aria-hidden="true" /> : <Monitor aria-hidden="true" />}</div>
        {recording ? <>
          <p className="capture-clock num" role="timer">{duration(elapsed)}</p>
          <p className="text-2">{paused ? '录制已暂停' : '正在录制'} · 可以关闭这个窗口，继续在工作台处理其他事情。</p>
          <div className="toolbar"><button className="btn" onClick={pause}>{paused ? <Play className="i" /> : <Pause className="i" />}{paused ? '继续' : '暂停'}</button><button className="btn btn-primary" onClick={stop}><Square className="i" />结束并保存</button></div>
        </> : <>
          <p className="text-2">{panel === 'audio' ? '只录麦克风，不开启摄像头。结束后先保留在个人暂存，再选择项目。' : '接下来由你选择标签页、窗口或整个屏幕。浏览器是否提供共享声音取决于所选来源。'}</p>
          {panel === 'screen' && <label className="row"><input type="checkbox" checked={microphone} disabled={starting} onChange={event => setMicrophone(event.target.checked)} />同时录制麦克风</label>}
          {supported(panel) && <p className="alert alert-info">{supported(panel)}</p>}
          <button className="btn btn-primary" disabled={starting || restoring || !!supported(panel)} onClick={() => void start(panel)}>{starting ? '等待系统授权…' : panel === 'audio' ? '开始录音' : '选择来源并开始录屏'}</button>
        </>}
        {notice && <p className="alert alert-info" role="status">{notice}</p>}
        {error && <p className="alert alert-danger" role="alert">{error}</p>}
        <p className="hint">单次最多 60 分钟或 256 MB，到达上限会自动结束保留。录制中请保持此标签页打开；切换工作台页面不会中断。结束后自动上传，网络失败仍可下载本地原件。</p>
      </div>
    </Dialog>}
    {panel === 'result' && capture && <Dialog title="已保留这次采集" wide onClose={() => setPanel(undefined)}><div className="stack">
      <div className="row"><Check className="i" /><strong className="grow">{capture.filename}</strong><span className="badge">{duration(capture.duration)}</span></div>
      {downloadURL && (capture.mode === 'audio' ? <audio controls src={downloadURL} aria-label="录音预览" /> : <video controls src={downloadURL} aria-label="录屏预览" className="capture-video" />)}
      <p className="hint">{localSaved ? '本地副本已保存在此浏览器中，重新打开本站仍可继续。' : '本地副本仍在当前页面中，请先下载；关闭或刷新可能丢失。'} 原件仅自己可见。</p>
      {notice && <p className="alert alert-info" role="status">{notice}</p>}
      <p role="status" aria-live="polite">{progress.phase || (capture.item ? '已保存到个人暂存' : '本地录制已保留，等待上传')}</p>
      {error && <p className="alert alert-danger" role="alert">{error}</p>}
      <div className="toolbar">
        {downloadURL && <a className="btn" href={downloadURL} download={capture.filename}><Download className="i" />下载原件</a>}
        {!capture.item && <button className="btn btn-primary" disabled={uploading} onClick={() => void upload(capture)}>{uploading ? '正在保存…' : '继续保存到个人暂存'}</button>}
        {uploading && <button className="btn" onClick={() => uploadController.current?.abort()}>暂停上传</button>}
        {!capture.item && !uploading && <button className="btn btn-ghost" onClick={() => setDiscarding(true)}>清除这份本地副本</button>}
      </div>
      {capture.item && <><QuickAssign item={capture.item} onDone={item => { const value = { ...capture, item }; showCapture(value); void persist(value); }} />
        <div className="toolbar"><a className="btn" href={route(`/inbox/${capture.item.id}`)} onClick={() => setPanel(undefined)}>打开资料</a><button className="btn" onClick={() => void dismissResult()}>完成，回到工作台</button></div></>}
    </div></Dialog>}
    {discarding && <Dialog title="清除本地录制副本" onClose={() => setDiscarding(false)}><div className="stack">
      <p>这段录制尚未确认保存到个人暂存。请先下载原件；清除后可开始下一段录制，但不能从本页找回这份副本。</p>
      <div className="toolbar"><button className="btn" onClick={() => setDiscarding(false)}>返回保留</button><button className="btn btn-danger" onClick={() => void dismissResult(true)}>已下载或不再需要，清除副本</button></div>
    </div></Dialog>}
    {panel === 'import' && <Dialog title="先收进来，稍后归项目" wide onClose={() => {
      if (importPending) setClosingImport(true); else setPanel(undefined);
    }}><QuickImport onPendingChange={setImportPending} /></Dialog>}
    {closingImport && <Dialog title="还有文件未上传完成" onClose={() => setClosingImport(false)}><div className="stack"><p>关闭后会暂停当前操作。续传记录会保留，重新选择原文件即可继续。</p><div className="toolbar"><button className="btn btn-primary" onClick={() => setClosingImport(false)}>返回继续上传</button><button className="btn" onClick={() => { setClosingImport(false); setPanel(undefined); }}>暂停并关闭</button></div></div></Dialog>}
    {leaving && <Dialog title="还有未完成的工作" onClose={() => { setLeaving(false); leaveDecision.current?.(false); }}><div className="stack">
      <p>{recording || starting ? '请先结束当前录制，保留本地副本后再退出。' : capture && !localSaved && !capture.item ? '录制副本尚未写入浏览器存储，请先下载原件。退出后，当前页面中的副本可能丢失。' : '退出会暂停上传。已保存到此浏览器的文稿草稿和录制副本会留在本账号下，重新登录后可继续。'}</p>
      <div className="toolbar"><button className="btn btn-primary" onClick={() => { setLeaving(false); leaveDecision.current?.(false); }}>返回继续</button>
        {recording || starting ? <button className="btn" disabled={starting} onClick={() => { stop(); setLeaving(false); leaveDecision.current?.(false); }}>结束并保留录制</button> : <button className="btn" onClick={() => { setLeaving(false); leaveDecision.current?.(true); }}>{capture && !localSaved && !capture.item ? '已下载，退出登录' : '退出登录'}</button>}
      </div>
    </div></Dialog>}
    {panel === 'note' && <Dialog title={draft.item ? '继续编辑资料' : '随手写资料'} wide onClose={() => setPanel(undefined)}>
      {error && <p className="alert alert-danger" role="alert">{error}</p>}
      <NoteEditor draft={draft} onChange={setDraft} onOpen={id => { setPanel(undefined); navigate(`/inbox/${id}`); }} />
    </Dialog>}
  </CaptureContext.Provider>;
}

export function GlobalCaptureBar() {
  const capture = useQuickCapture();
  return <div className="global-capture-bar" aria-label="全局采集快捷入口">
    <div className="capture-actions">
      <button className="btn" onClick={() => capture.open('audio')}><Mic className="i" />录音</button>
      <button className="btn" onClick={() => capture.open('screen')}><Monitor className="i" />录屏</button>
      <button className="btn" onClick={() => capture.open('import')}><FileUp className="i" />导入资料</button>
      <button className="btn" onClick={() => capture.open('note')}><FilePenLine className="i" />写资料</button>
    </div>
    {capture.recording ? <div className="capture-live" role="status">
      <span className="capture-indicator" data-paused={capture.paused} />
      <button className="btn btn-ghost btn-sm num" onClick={() => capture.open(capture.mode || 'audio')}>{capture.paused ? '已暂停' : capture.mode === 'audio' ? '录音中' : '录屏中'} {duration(capture.elapsed)}</button>
      <button className="btn btn-ghost btn-icon" aria-label={capture.paused ? '继续录制' : '暂停录制'} onClick={capture.pause}>{capture.paused ? <Play className="i" /> : <Pause className="i" />}</button>
      <button className="btn btn-sm" onClick={capture.stop}><Square className="i" />结束</button>
    </div> : capture.captured && <button className="btn btn-ghost btn-sm" onClick={() => capture.open('result')}>{capture.captured.item ? '查看刚才的采集' : '采集待保存'}</button>}
  </div>;
}

export function QuickAssign({ item, onDone }: { item: Row; onDone?: (item: Row) => void }) {
  const { api } = useRuntime(); const refresh = useRefresh();
  const [current, setCurrent] = useState(item);
  const [project, setProject] = useState<Row>(), [busy, setBusy] = useState(false), [error, setError] = useState<unknown>();
  const [saved, setSaved] = useState(false);
  useEffect(() => { setCurrent(item); }, [item]);
  const ids = Array.isArray(current.project_ids) ? current.project_ids.filter((id): id is string => typeof id === 'string') : [];
  async function assign(projectID: string | null) {
    if (busy) return; setBusy(true); setError(undefined); setSaved(false);
    try {
      const result = await api.write<Row>(`/v1/inbox/${current.id}/assign`, { project_id: projectID }, { revision: current.revision });
      setCurrent(result); onDone?.(result); setProject(undefined); setSaved(true); void refresh();
    } catch (value) {
      setError(value);
      if (value instanceof ApiError && value.status === 412) {
        try {
          const latest = await api.read<Row>(`/v1/inbox/${current.id}`);
          setCurrent(latest); onDone?.(latest);
          setError(new Error('这份资料刚有更新，已刷新当前归属。请核对后再次确认。'));
        } catch { /* Keep the original conflict and selection. */ }
      }
    } finally { setBusy(false); }
  }
  return <section className="quick-assignment stack" aria-label="快速归项目">
    <div className="row between"><h3 className="form-section-title">归到哪个项目？</h3><span className="badge">仅自己可见</span></div>
    {ids.length ? <p className="text-2">当前归属：{ids.map((id, index) => <span key={id}>{index ? '、' : ''}<ProjectLink id={id} /></span>)}</p> : <p className="text-2">已在个人暂存。现在选择项目，或直接关闭稍后整理。</p>}
    <ProjectPicker value={project} onChange={value => { setProject(value); setSaved(false); }} optional />
    <div className="toolbar"><button className="btn btn-primary" disabled={!project || busy || ids.length > 1} onClick={() => void assign(project!.id)}>{busy ? '正在保存…' : ids.length ? '更改项目归属' : '归入项目'}</button>
      {ids.length === 1 && <button className="btn" disabled={busy} onClick={() => void assign(null)}>移回待整理</button>}
      {saved && <span role="status" className="text-2">归属已更新</span>}
    </div>
    {ids.length > 1 && <p className="hint">这份资料关联多个项目，请在下方高级归属判断中调整，避免覆盖跨项目关联。</p>}
    <ErrorNotice error={error} />
  </section>;
}

function QuickImport({ onPendingChange }: { onPendingChange: (value: boolean) => void }) {
  const { api } = useRuntime();
  const [items, setItems] = useState<Row[]>([]);
  return <div className="stack"><BatchUploadPanel onPendingChange={onPendingChange} onUploaded={async version => {
    const item = await api.write<Row>('/v1/inbox', { title: version.filename, source_kind: 'manual_upload',
      source_reference: version.filename, completeness: 'complete', asset_version_id: version.id, metadata: { batch_import: true } },
      { key: `batch-inbox:${version.id}` });
    setItems(value => [...value.filter(row => row.id !== item.id), item]);
  }} />
    {!!items.length && <section className="stack"><h3 className="form-section-title">已收进个人暂存 · {items.length} 份</h3>
      {items.map(item => <details className="expand" key={item.id}><summary>{text(item, 'title')} · 归项目</summary><QuickAssign item={item} onDone={next => setItems(value => value.map(row => row.id === next.id ? next : row))} /></details>)}
      <p className="hint">现在不用决定归属，关闭后随时从「资料」继续整理。</p>
    </section>}
  </div>;
}

function NoteEditor({ draft, onChange, onOpen }: { draft: NoteDraft; onChange: (draft: NoteDraft) => void; onOpen: (id: string) => void }) {
  const { api } = useRuntime(); const refresh = useRefresh();
  const [busy, setBusy] = useState(false), [error, setError] = useState<unknown>(), [conflict, setConflict] = useState<Row>();
  const [saved, setSaved] = useState(false);
  function change(key: 'title' | 'note', value: string) { onChange({ ...draft, [key]: value, dirty: true, updatedAt: Date.now() }); setSaved(false); }
  async function save(open = false) {
    if (busy || !draft.note.trim() && !draft.item) return;
    setBusy(true); setError(undefined); setSaved(false);
    const title = draft.title.trim() || draft.note.trim().split('\n')[0].slice(0, 80) || '随手文稿';
    const operation = draft.pending || { key: `note:${draft.key}:${crypto.randomUUID()}`, itemID: draft.item?.id, revision: draft.item?.revision,
      body: draft.item ? { title, note: draft.note } : { title, source_kind: 'manual_chat', completeness: 'complete', metadata: { note: draft.note } } };
    onChange({ ...draft, pending: operation });
    try {
      const item = await api.write<Row>(operation.itemID ? `/v1/inbox/${operation.itemID}` : '/v1/inbox', operation.body,
        { method: operation.itemID ? 'PATCH' : 'POST', revision: operation.revision, key: operation.key });
      onChange({ ...draft, title: text(item, 'title'), note: text(object(item.metadata), 'note'), item, pending: undefined, dirty: false, updatedAt: Date.now() });
      setSaved(true); void refresh(); if (open) onOpen(item.id);
    } catch (value) {
      setError(value);
      if (value instanceof ApiError && ([400, 403, 404, 412, 422].includes(value.status) || value.code === 'revision_conflict')) {
        onChange({ ...draft, pending: undefined });
        if ((value.status === 412 || value.code === 'revision_conflict') && draft.item) {
          try { setConflict(await api.read<Row>(`/v1/inbox/${draft.item.id}`)); } catch { /* Original failure remains visible. */ }
        }
      }
    } finally { setBusy(false); }
  }
  return <div className="stack note-editor">
    <p className="hint">先写下来。草稿只保存在当前浏览器的本账号下；保存后进入个人暂存，再决定项目。</p>
    <label className="field"><span className="label">标题（可稍后补充）</span><input className="input" maxLength={255} placeholder="留空时取正文第一行" value={draft.title} disabled={busy || !!draft.pending} onChange={event => change('title', event.target.value)} /></label>
    <label className="field"><span className="label">正文</span><textarea className="textarea capture-note" autoFocus maxLength={20000} placeholder="会议要点、随手摘录、一个想法…" value={draft.note} disabled={busy || !!draft.pending} onChange={event => change('note', event.target.value)} /></label>
    <div className="row between"><span className="hint">{draft.dirty ? '本地草稿已更新' : draft.item ? '已保存的资料，可继续编辑' : '写下第一句话即可保存'}</span><span className="hint num">{draft.note.length} / 20000</span></div>
    <ErrorNotice error={error} />
    {draft.pending && !busy && <p className="alert alert-info">上次请求结果尚未确认。继续保存会查询原操作，不会重复新建；确认后可继续编辑。</p>}
    {conflict && <div className="stack"><details className="expand"><summary>查看云端最新内容</summary><Markdown>{text(object(conflict.metadata), 'note')}</Markdown></details><button className="btn" onClick={() => { onChange({ ...draft, item: conflict, pending: undefined }); setConflict(undefined); setError(undefined); }}>已核对，保留我的草稿继续编辑</button></div>}
    <div className="toolbar"><button className="btn btn-primary" disabled={busy || (!draft.note.trim() && !draft.item) || !!conflict} onClick={() => void save()}>{busy ? '正在保存…' : draft.pending ? '继续原保存' : '保存并继续'}</button><button className="btn" disabled={busy || (!draft.note.trim() && !draft.item) || !!conflict} onClick={() => void save(true)}>保存并打开资料</button>{saved && <span role="status">已保存到个人暂存</span>}
      {draft.item && <button className="btn btn-ghost" disabled={busy || !!draft.pending || draft.dirty} onClick={() => { onChange(newDraft()); setSaved(false); setError(undefined); }}>另写一份</button>}
    </div>
    {draft.item && <QuickAssign item={draft.item} onDone={item => onChange({ ...draft, item })} />}
  </div>;
}
