export function hashFile(file: File, signal: AbortSignal, progress: (value: number) => void): Promise<string> {
  return new Promise((resolve, reject) => {
    if (signal.aborted) { reject(new DOMException('已暂停', 'AbortError')); return; }
    const worker = new Worker(new URL('./hash.worker.ts', import.meta.url), { type: 'module' });
    const dispose = () => { signal.removeEventListener('abort', abort); worker.terminate(); };
    const abort = () => { dispose(); reject(new DOMException('已暂停', 'AbortError')); };
    signal.addEventListener('abort', abort, { once: true });
    worker.onmessage = (event: MessageEvent<{ progress?: number; hash?: string; error?: string }>) => {
      if (event.data.error) { dispose(); reject(new Error(event.data.error)); }
      else if (event.data.hash) { dispose(); resolve(event.data.hash); }
      else if (event.data.progress !== undefined) progress(event.data.progress);
    };
    worker.onerror = () => { dispose(); reject(new Error('文件校验模块未能加载，请刷新后重试。')); };
    worker.postMessage({ file });
  });
}
