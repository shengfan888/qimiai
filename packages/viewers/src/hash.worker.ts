import { sha256 } from '@noble/hashes/sha2.js';
import { bytesToHex } from '@noble/hashes/utils.js';

// File is structured-cloned, not copied into a single main-thread ArrayBuffer.
const worker = self as unknown as {
  onmessage: ((event: MessageEvent<{ file: File }>) => void) | null;
  postMessage: (message: { progress?: number; hash?: string; error?: string }) => void;
};
worker.onmessage = ({ data }) => {
  void (async () => {
    const hasher = sha256.create();
    try {
      const chunkSize = 4 * 1024 * 1024;
      for (let offset = 0; offset < data.file.size; offset += chunkSize) {
        hasher.update(new Uint8Array(await data.file.slice(offset, offset + chunkSize).arrayBuffer()));
        worker.postMessage({ progress: Math.min(1, (offset + chunkSize) / data.file.size) });
      }
      worker.postMessage({ hash: bytesToHex(hasher.digest()) });
    } catch {
      worker.postMessage({ error: '无法读取文件。请重新选择仍可访问的本地文件。' });
    } finally { hasher.destroy(); }
  })();
};
