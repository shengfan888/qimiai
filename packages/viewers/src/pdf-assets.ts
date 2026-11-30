// Vite emits these vetted package resources locally; document-supplied URLs never
// select a font, CMap or decoder dependency. No CDN or document JavaScript is used.
const assets = import.meta.glob<string>([
  '../../../node_modules/pdfjs-dist/cmaps/*.bcmap',
  '../../../node_modules/pdfjs-dist/standard_fonts/*.pfb',
  '../../../node_modules/pdfjs-dist/standard_fonts/*.ttf',
  '../../../node_modules/pdfjs-dist/wasm/openjpeg.wasm',
  '../../../node_modules/pdfjs-dist/wasm/jbig2.wasm',
  '../../../node_modules/pdfjs-dist/wasm/qcms_bg.wasm',
], { eager: true, query: '?url', import: 'default' });
const urls = new Map<string, string>();
for (const [path, url] of Object.entries(assets)) {
  const kind = path.includes('/cmaps/') ? 'cMapUrl' : path.includes('/standard_fonts/') ? 'standardFontDataUrl' : 'wasmUrl';
  urls.set(`${kind}:${path.split('/').at(-1)}`, url);
}
export function bundledPDFData(signal: AbortSignal) {
  return class LocalPDFData {
    async fetch({ kind, filename }: { kind: string; filename: string }) {
      const url = urls.get(`${kind}:${filename}`);
      if (!url) throw new Error('PDF dependency is not in the local allowlist');
      const result = await fetch(url, { credentials: 'omit', redirect: 'error', signal });
      if (!result.ok) throw new Error('Local PDF dependency unavailable');
      return new Uint8Array(await result.arrayBuffer());
    }
  };
}
