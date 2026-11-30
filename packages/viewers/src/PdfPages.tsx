import { useEffect, useRef, useState } from 'react';
import { ChevronLeft, ChevronRight } from 'lucide-react';
import { AnnotationMode, GlobalWorkerOptions, getDocument, type PDFDocumentProxy, type RenderTask } from 'pdfjs-dist';
import workerURL from 'pdfjs-dist/build/pdf.worker.min.mjs?url';
import { bundledPDFData } from './pdf-assets';

GlobalWorkerOptions.workerSrc = workerURL;
export function PdfPages({ bytes, anchorPage }: { bytes: Uint8Array; anchorPage?: number }) {
  const [document, setDocument] = useState<PDFDocumentProxy>(), [page, setPage] = useState(anchorPage || 1);
  const [error, setError] = useState(''), [loading, setLoading] = useState(true);
  const canvas = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    let stopped = false; setLoading(true); setError(''); setDocument(undefined);
    // Canvas rendering only: no PDF scripts, XFA, links, annotations or attachments enter the DOM.
    const controller = new AbortController();
    const task = getDocument({ data: bytes.slice(), enableXfa: false, useSystemFonts: true,
      useWorkerFetch: false, BinaryDataFactory: bundledPDFData(controller.signal),
      stopAtErrors: true, maxImageSize: 24_000_000 });
    void task.promise.then(value => { if (!stopped) { setDocument(value); setPage(previous => Math.min(Math.max(1, previous), value.numPages)); } })
      .catch(() => { if (!stopped) { setError('此 PDF 无法安全渲染，可能已加密或损坏。请下载原件查看。'); setLoading(false); } });
    return () => { stopped = true; controller.abort(); void task.destroy(); };
  }, [bytes]);
  useEffect(() => { if (anchorPage) setPage(Math.max(1, Math.min(anchorPage, document?.numPages || anchorPage))); }, [anchorPage, document]);
  useEffect(() => {
    if (!document || !canvas.current) return;
    let stopped = false; let render: RenderTask | undefined; setLoading(true); setError('');
    void document.getPage(page).then(async value => {
      if (stopped || !canvas.current) return;
      const base = value.getViewport({ scale: 1 });
      // Bound the canvas allocation even for unusually large document page dimensions.
      const scale = Math.min(1.5, 1800 / Math.max(base.width, base.height));
      const viewport = value.getViewport({ scale });
      const target = canvas.current; target.width = Math.ceil(viewport.width); target.height = Math.ceil(viewport.height);
      render = value.render({ canvas: target, viewport, annotationMode: AnnotationMode.DISABLE });
      await render.promise;
      if (!stopped) setLoading(false);
    }).catch(() => { if (!stopped) { setError('这一页未能渲染，请重试其他页或下载原件。'); setLoading(false); } });
    return () => { stopped = true; render?.cancel(); };
  }, [document, page]);
  return <div className="stack" aria-label="PDF 预览">
    <div className="toolbar">
      <button type="button" className="btn btn-icon" aria-label="上一页" disabled={!document || page <= 1} onClick={() => setPage(value => value - 1)}><ChevronLeft className="i" /></button>
      <label className="row"><span className="hint">页码</span><input className="input num" aria-label="PDF 页码" type="number" min={1} max={document?.numPages || 1} value={page}
        style={{ maxWidth: 'var(--sp-20)' }} disabled={!document} onChange={event => { const value = Number(event.target.value); if (Number.isInteger(value) && value >= 1 && value <= (document?.numPages || 1)) setPage(value); }} /></label>
      <span className="hint num">/ {document?.numPages || '…'}</span>
      <button type="button" className="btn btn-icon" aria-label="下一页" disabled={!document || page >= document.numPages} onClick={() => setPage(value => value + 1)}><ChevronRight className="i" /></button>
      {anchorPage && <span className="badge badge-accent">引用第 {anchorPage} 页</span>}
    </div>
    {error && <p className="alert alert-warn" role="alert">{error}</p>}
    {loading && <div className="skeleton" style={{ minHeight: 'var(--sp-16)' }} role="status" aria-label="正在渲染 PDF 页面" />}
    <div className="table-scroll"><canvas ref={canvas} aria-label={`PDF 第 ${page} 页`} style={{ display: loading || error ? 'none' : 'block', maxWidth: '100%', height: 'auto' }} /></div>
  </div>;
}
