import { lazy, Suspense, useEffect, useMemo, useRef, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import { Download, FileText, RefreshCw, X } from 'lucide-react';
import { ApiError } from '../../workbench/src/api';
import { useRuntime } from '../../workbench/src/runtime';
import { downloadPath, loadPreview, verifyDownloadAccess, type PreviewSource } from './controlled-download';
import { BlobMediaPreview, MediaPreview, timestamp } from './MediaPreview';
import { workbenchNative } from '../../workbench/src/native';
import { aborted, errorMessage, permissionFailure } from './upload';
import type { EvidenceSpan, EvidenceViewerProps, ProcessingPage, ProcessingResult } from './types';

const PdfPages = lazy(() => import('./PdfPages').then(module => ({ default: module.PdfPages })));
const asObject = (value: unknown): Record<string, unknown> => value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {};
const numeric = (value: unknown) => typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : undefined;
function locator(anchor?: Record<string, unknown>) {
  return { ...anchor, ...asObject(anchor?.locator), ...asObject(anchor?.location) };
}
function label(location: Record<string, unknown>) {
  const pieces: string[] = [];
  if (typeof location.page === 'number') pieces.push(`第 ${location.page} 页`);
  if (typeof location.slide === 'number') pieces.push(`幻灯片 ${location.slide}`);
  if (typeof location.sheet === 'string') pieces.push(location.sheet);
  if (typeof location.cell === 'string') pieces.push(location.cell);
  if (typeof location.table === 'number') pieces.push(`表 ${location.table}`);
  if (typeof location.row === 'number') pieces.push(`行 ${location.row}`);
  if (typeof location.column === 'number') pieces.push(`列 ${location.column}`);
  if (typeof location.paragraph === 'number') pieces.push(`段落 ${location.paragraph}`);
  if (typeof location.line === 'number') pieces.push(`第 ${location.line} 行`);
  if (numeric(location.start_ms) !== undefined) pieces.push(`${timestamp(Number(location.start_ms))}${numeric(location.end_ms) !== undefined ? ` – ${timestamp(Number(location.end_ms))}` : ''}`);
  return pieces.join(' · ') || (location.kind === 'image' ? '图片原件' : '原件');
}
function matches(location: Record<string, unknown>, anchor: Record<string, unknown>) {
  const keys = ['kind', 'page', 'slide', 'sheet', 'cell', 'table', 'row', 'column', 'paragraph', 'line', 'start_ms', 'end_ms'];
  const provided = keys.filter(key => anchor[key] !== undefined);
  return provided.length > 0 && provided.every(key => location[key] === anchor[key]);
}
const gone = (error: unknown) => permissionFailure(error) || error instanceof ApiError && [404, 410].includes(error.status);
const resultKind = (value: ProcessingResult) => ({ parse: '原件提取', adopted: '人工采用', correction: '纠错候选', ocr: 'OCR 候选', asr: '转写候选' }[value.kind] || value.kind);

export function EvidenceViewer(props: EvidenceViewerProps) {
  const { actor, surface, generation } = useRuntime();
  return <EvidenceViewerSession key={`${actor.id}:${surface}:${generation}:${props.versionID}`} {...props} />;
}
function SafeImage({ source }: { source: PreviewSource }) {
  const [url, setURL] = useState(''), [error, setError] = useState(false);
  useEffect(() => {
    if (!source.bytes) return;
    const value = URL.createObjectURL(new Blob([source.bytes.slice().buffer], { type: source.contentType }));
    setURL(value); setError(false);
    return () => { URL.revokeObjectURL(value); };
  }, [source]);
  return error ? <p className="alert alert-warn" role="alert">图片无法解码，请下载原件查看。</p> : url ? <img src={url} alt={source.filename} onError={() => setError(true)} style={{ maxWidth: '100%', maxHeight: '65vh', objectFit: 'contain', alignSelf: 'flex-start' }} /> : null;
}
function EvidenceViewerSession({ versionID, filename = '文件原件', mediaType, anchor, onClose }: EvidenceViewerProps) {
  const { api, actor, surface, generation } = useRuntime();
  const mounted = useRef(true), controls = useRef(new Set<AbortController>()), titleID = `evidence-${versionID}`;
  const [source, setSource] = useState<PreviewSource>(), [error, setError] = useState(''), [loading, setLoading] = useState(true);
  const [closed, setClosed] = useState(false), [attempt, setAttempt] = useState(0);
  const [exporting, setExporting] = useState(false), [exportNotice, setExportNotice] = useState('');
  const [results, setResults] = useState<ProcessingResult[]>([]), [resultID, setResultID] = useState('');
  const [selectedID, setSelectedID] = useState<string | null>(), [next, setNext] = useState<string | null>();
  const [resultsLoading, setResultsLoading] = useState(false), [resultsError, setResultsError] = useState('');
  const [spanLimit, setSpanLimit] = useState(100), [location, setLocation] = useState(() => locator(anchor));
  const result = results.find(value => value.id === resultID);
  const matched = result?.spans.findIndex(span => matches(span.location, location)) ?? -1;
  const sourcePath = useMemo(() => { try { return downloadPath(api, versionID); } catch { return undefined; } }, [api, versionID]);
  const access = useQuery({ queryKey: ['resource', surface, actor.id, generation, 'evidence-access', versionID],
    queryFn: ({ signal }) => verifyDownloadAccess(api, versionID, signal), enabled: !closed && !!sourcePath, retry: false, refetchInterval: api.transport ? 30000 : false });
  function stop() { for (const controller of controls.current) controller.abort(); controls.current.clear(); }
  function close() { stop(); setClosed(true); setSource(undefined); setResults([]); onClose?.(); }
  useEffect(() => {
    mounted.current = true;
    const revoked = () => { stop(); setClosed(true); setSource(undefined); setResults([]); };
    window.addEventListener('fde-logout', revoked);
    window.addEventListener('fde-permissions-changed', revoked);
    return () => { mounted.current = false; stop(); window.removeEventListener('fde-logout', revoked); window.removeEventListener('fde-permissions-changed', revoked); };
  }, []);
  useEffect(() => { if (gone(access.error) && !closed) close(); }, [access.error, closed]);
  useEffect(() => { setLocation(locator(anchor)); }, [anchor]);
  useEffect(() => { setSpanLimit(Math.max(100, matched >= 0 ? Math.ceil((matched + 1) / 100) * 100 : 100)); }, [resultID, matched]);
  useEffect(() => {
    if (matched >= 0) document.getElementById(`${titleID}-span-${matched}`)?.scrollIntoView({ block: 'nearest' });
  }, [matched, spanLimit, titleID]);
  useEffect(() => {
    if (closed) return;
    const controller = new AbortController(); controls.current.add(controller);
    setLoading(true); setError(''); setSource(undefined);
    const timeout = setTimeout(() => controller.abort('timeout'), 120_000);
    void loadPreview(api, versionID, filename, mediaType, controller.signal).then(value => {
      if (mounted.current && !controller.signal.aborted) setSource(value);
    }).catch(error => {
      if (!mounted.current) return;
      if (gone(error)) close();
      else if (!aborted(error) || controller.signal.reason === 'timeout') setError(controller.signal.reason === 'timeout' ? '预览读取超时，请重试或下载原件。' : errorMessage(error));
    }).finally(() => { clearTimeout(timeout); controls.current.delete(controller); if (mounted.current) setLoading(false); });
    return () => { clearTimeout(timeout); controller.abort(); controls.current.delete(controller); };
  }, [api, versionID, filename, mediaType, attempt, closed]);
  async function loadResults(after?: string) {
    if (surface !== 'internal' || closed) return;
    const controller = new AbortController(); controls.current.add(controller);
    setResultsLoading(true); setResultsError('');
    try {
      const page = await api.read<ProcessingPage>(api.path(`/assets/versions/${encodeURIComponent(versionID)}/processing-results`) + `?limit=20${after ? `&after=${encodeURIComponent(after)}` : ''}`, controller.signal);
      if (!mounted.current || controller.signal.aborted) return;
      const items = page.items.filter(value => value && typeof value.id === 'string' && Array.isArray(value.spans));
      setResults(previous => after ? [...previous, ...items.filter(value => !previous.some(old => old.id === value.id))] : items);
      setNext(page.next_cursor); setSelectedID(page.selected_result_id);
      if (!after) {
        const anchorResult = locator(anchor).processing_result_id;
        setResultID(typeof anchorResult === 'string' ? anchorResult : page.selected_result_id || [...items].reverse().find(value => value.kind === 'parse' && value.status === 'succeeded')?.id || '');
      }
    } catch (error) { if (mounted.current && gone(error)) close(); else if (mounted.current && !aborted(error)) setResultsError(errorMessage(error)); }
    finally { controls.current.delete(controller); if (mounted.current) setResultsLoading(false); }
  }
  useEffect(() => { if (!closed) void loadResults(); }, [api, versionID, surface, attempt, closed]);
  async function mediaUnavailable() {
    try { await access.refetch(); } catch { /* query error is handled by the authorization effect */ }
  }
  if (closed) return <div className="alert alert-info" role="status">预览已关闭，原件内容已从此面板释放。请从当前获准的资料重新打开。</div>;
  const page = numeric(location.page), start = numeric(location.start_ms), end = numeric(location.end_ms);
  return <section className="stack" aria-labelledby={titleID} data-evidence-viewer>
    <header className="row between wrap"><div className="grow"><h2 className="dialog-title" id={titleID} style={{ overflowWrap: 'anywhere' }}>{source?.filename || filename}</h2><p className="hint">固定文件版本 · {versionID}</p></div>
      {onClose && <button type="button" className="btn btn-ghost btn-icon" aria-label="关闭预览" onClick={close}><X className="i" /></button>}
    </header>
    <div className="toolbar">
      {sourcePath && (api.transport ? <button className="btn" disabled={exporting} onClick={async () => { setExporting(true); setExportNotice(''); try { const result = await workbenchNative<{ saved: boolean }>('assetExport', { versionID }); if (mounted.current) setExportNotice(result.saved ? '原件已保存到选择的位置。' : '已取消保存。'); } catch (value) { if (mounted.current) setError(errorMessage(value)); } finally { if (mounted.current) setExporting(false); } }}><Download className="i" />{exporting ? '正在保存…' : '保存原件'}</button> : <a className="btn" href={api.url(sourcePath)} target="_blank" rel="noreferrer" download={source?.filename || filename}><Download className="i" />下载原件</a>)}
      <button type="button" className="btn btn-ghost" disabled={loading} onClick={() => setAttempt(value => value + 1)}><RefreshCw className="i" />重新读取</button>
      {Object.keys(location).length > 0 && <span className="badge badge-accent">{label(location)}</span>}
    </div>
    {loading && <div className="stack" role="status" aria-label="正在读取获准原件"><div className="skeleton" style={{ minHeight: 'var(--sp-16)' }} /><p className="hint">正在读取获准原件…</p></div>}
    {error && <p className="alert alert-warn" role="alert">{error}</p>}
    {exportNotice && <p className="hint" role="status">{exportNotice}</p>}
    {source?.kind === 'pdf' && source.bytes && <Suspense fallback={<p className="hint" role="status">正在加载 PDF 阅读器…</p>}><PdfPages bytes={source.bytes} anchorPage={page && Number.isInteger(page) ? page : undefined} /></Suspense>}
    {source?.kind === 'image' && <SafeImage source={source} />}
    {(source?.kind === 'audio' || source?.kind === 'video') && source.url && <MediaPreview url={source.url} kind={source.kind} start={start} end={end} onUnavailable={() => void mediaUnavailable()} />}
    {(source?.kind === 'audio' || source?.kind === 'video') && source.bytes && <BlobMediaPreview bytes={source.bytes} contentType={source.contentType} kind={source.kind} start={start} end={end} onUnavailable={() => void mediaUnavailable()} />}
    {source?.kind === 'text' && source.bytes && !result && <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere', font: 'inherit', maxHeight: '60vh', overflow: 'auto' }}>{new TextDecoder('utf-8').decode(source.bytes)}</pre>}
    {source?.kind === 'office' && <p className="alert alert-info"><FileText className="i" />{surface === 'internal' ? '此文件尚无固定版页面渲染。下面展示实际提取内容及来源位置，完整排版请下载原件查看。' : '此文件尚无固定版页面渲染。请下载已获准的原件查看完整内容。'}</p>}
    {source?.kind === 'unsupported' && <p className="alert alert-info">此格式不在安全预览范围内。可下载原件查看；网页不会执行其中的 HTML、SVG 或宏。</p>}
    {surface === 'internal' && <section className="stack" aria-label="提取内容与证据位置">
      <div className="row between wrap"><h3 className="form-section-title">提取内容与证据</h3>{result && <span className={`badge ${result.id === selectedID ? 'badge-ok' : 'badge-warn'}`}>{result.id === selectedID ? '当前采用' : result.status === 'candidate' ? '待人工审核' : '处理历史版本'}</span>}</div>
      {results.length > 0 && <label className="field"><span className="label">处理版本</span><select className="select" value={resultID} onChange={event => setResultID(event.target.value)}>
        <option value="">选择处理结果</option>{resultID && !result && <option value={resultID}>引用或采用的版本尚未加载</option>}
        {results.map(value => <option key={value.id} value={value.id}>{resultKind(value)} · {new Date(value.created_at).toLocaleString('zh-CN')}{value.id === selectedID ? ' · 当前采用' : ''}{value.is_fixture ? ' · 明确标记的测试结果' : ''}</option>)}
      </select></label>}
      {resultsLoading && <p className="hint" role="status">正在读取处理结果…</p>}
      {resultsError && <div className="alert alert-warn" role="alert"><span>{resultsError}</span><button type="button" className="btn btn-sm" onClick={() => void loadResults()}>重试读取</button></div>}
      {!resultsLoading && !resultsError && results.length === 0 && <p className="hint">此版本尚无处理结果。原件仍可下载，解析结果生成后可重新读取。</p>}
      {result && result.spans.length === 0 && <p className="hint">这个处理版本没有可展示的定位文本{result.error_code ? `（${result.error_code}）` : ''}。</p>}
      {result && result.spans.length > 0 && <div className="table-scroll"><table className="table"><thead><tr><th scope="col">来源位置</th><th scope="col">提取内容</th></tr></thead><tbody>
        {result.spans.slice(0, spanLimit).map((span: EvidenceSpan, index) => <tr id={`${titleID}-span-${index}`} key={index} aria-selected={matches(span.location, location)}>
          <th scope="row" style={{ verticalAlign: 'top', whiteSpace: 'normal' }}><button type="button" className="btn btn-ghost btn-sm" style={{ whiteSpace: 'normal' }} onClick={() => setLocation(span.location)}>{label(span.location)}</button></th>
          <td style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{span.text}</td>
        </tr>)}
      </tbody></table></div>}
      {result && result.spans.length > spanLimit && <button type="button" className="btn" onClick={() => setSpanLimit(value => value + 100)}>继续显示提取内容（{spanLimit} / {result.spans.length}）</button>}
      {next && <button type="button" className="btn" disabled={resultsLoading} onClick={() => void loadResults(next)}>加载更多处理版本</button>}
    </section>}
  </section>;
}
