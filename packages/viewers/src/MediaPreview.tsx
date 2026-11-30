import { useEffect, useRef, useState } from 'react';
import { Play } from 'lucide-react';

export function BlobMediaPreview({ bytes, contentType, ...props }: { bytes: Uint8Array; contentType: string; kind: 'audio' | 'video'; start?: number; end?: number; onUnavailable: () => void }) {
  const [url, setURL] = useState('');
  useEffect(() => {
    const value = URL.createObjectURL(new Blob([bytes.slice().buffer], { type: contentType })); setURL(value);
    return () => { URL.revokeObjectURL(value); };
  }, [bytes, contentType]);
  return url ? <MediaPreview {...props} url={url} /> : null;
}

export function timestamp(milliseconds: number) {
  const seconds = Math.floor(milliseconds / 1000);
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
}
export function MediaPreview({ url, kind, start, end, onUnavailable }: {
  url: string; kind: 'audio' | 'video'; start?: number; end?: number; onUnavailable: () => void;
}) {
  const element = useRef<HTMLMediaElement | null>(null), [error, setError] = useState(''), [clip, setClip] = useState(false);
  const clipEnd = end !== undefined && start !== undefined && end > start ? end / 1000 : undefined;
  useEffect(() => {
    const media = element.current;
    // StrictMode replays effect setup after cleanup on the same DOM element.
    // Restore the controlled source cleared by cleanup before loading metadata.
    if (media && media.getAttribute('src') !== url) { media.src = url; media.load(); }
    return () => { media?.pause(); media?.removeAttribute('src'); media?.load(); };
  }, [url]);
  useEffect(() => { const media = element.current; if (media && start !== undefined && media.readyState >= 1 && Number.isFinite(media.duration)) media.currentTime = Math.min(start / 1000, media.duration); }, [start]);
  const props = {
    ref: (value: HTMLMediaElement | null) => { element.current = value; }, src: url, controls: true,
    crossOrigin: 'use-credentials' as const, preload: 'metadata', style: { width: '100%', maxHeight: '60vh' },
    onLoadedMetadata: () => {
      const media = element.current;
      if (media && start !== undefined && Number.isFinite(media.duration)) {
        if (start / 1000 >= media.duration) setError('引用起点超出此原件时长，已保留完整媒体供查看。');
        else media.currentTime = start / 1000;
      }
    },
    onTimeUpdate: () => { const media = element.current; if (clip && clipEnd !== undefined && media && media.currentTime >= clipEnd) { media.pause(); setClip(false); } },
    onError: () => { setError('媒体未能播放：权限可能已变化，或浏览器不支持该编码。可重新打开或下载原件。'); onUnavailable(); },
  };
  return <div className="stack">
    {kind === 'audio' ? <audio {...props} aria-label="音频原件" /> : <video {...props} playsInline aria-label="视频原件" />}
    {start !== undefined && <div className="toolbar"><span className="badge badge-accent num">引用 {timestamp(start)}{end !== undefined ? ` – ${timestamp(end)}` : ''}</span>
      <button type="button" className="btn" onClick={() => { const media = element.current; if (!media) return; media.currentTime = start / 1000; setClip(true); void media.play().catch(() => { setClip(false); setError('浏览器未开始播放，请使用播放器的播放按钮。'); }); }}><Play className="i" />播放引用片段</button>
    </div>}
    {error && <p className="alert alert-warn" role="alert">{error}</p>}
  </div>;
}
