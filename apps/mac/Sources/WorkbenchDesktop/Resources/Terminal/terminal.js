'use strict';
(() => {
  const post = body => window.webkit.messageHandlers.terminal.postMessage(body);
  const styles = getComputedStyle(document.documentElement);
  const openLink = (_, uri) => post({kind: 'link', value: uri});
  const terminal = new Terminal({cursorBlink: true, cursorStyle: 'bar', fontSize: 13, screenReaderMode: true,
    fontFamily: '"SFMono-Regular", Menlo, monospace', scrollback: 5000, allowProposedApi: false,
    theme: {background: styles.getPropertyValue('--terminal-bg').trim(), foreground: styles.getPropertyValue('--terminal-fg').trim()},
    linkHandler: {activate: openLink}});
  const fit = new FitAddon.FitAddon();
  terminal.loadAddon(fit);
  terminal.loadAddon(new WebLinksAddon.WebLinksAddon(openLink));
  // Explicitly consume OSC 52, including clipboard queries. Remote output can never
  // write or read the native clipboard. OSC 8 follows the same native link prompt.
  terminal.parser.registerOscHandler(52, () => true);
  terminal.open(document.getElementById('terminal'));
  terminal.onData(value => post({kind: 'input', value}));
  terminal.onBinary(value => post({kind: 'binary', value}));
  terminal.onResize(({cols, rows}) => { if (cols >= 2 && rows >= 2 && cols <= 1000 && rows <= 1000) post({kind: 'resize', columns: cols, rows}); });
  terminal.attachCustomKeyEventHandler(event => {
    if (event.isComposing || event.keyCode === 229) return true;
    if (event.metaKey && !event.altKey && event.type === 'keydown') {
      if (event.key.toLowerCase() === 'v') { event.preventDefault(); post({kind: 'paste'}); return false; }
      if (event.key.toLowerCase() === 'c' && terminal.hasSelection()) { event.preventDefault(); post({kind: 'copy', value: terminal.getSelection()}); return false; }
    }
    return true;
  });
  document.addEventListener('paste', event => { event.preventDefault(); event.stopImmediatePropagation(); post({kind: 'paste'}); }, true);
  document.addEventListener('drop', event => event.preventDefault(), true);
  document.addEventListener('dragover', event => event.preventDefault(), true);
  const fitVisible = () => { const box = document.getElementById('terminal').getBoundingClientRect(); if (box.width < 50 || box.height < 50) return; try { fit.fit(); } catch (_) {} };
  new ResizeObserver(fitVisible).observe(document.getElementById('terminal'));
  window.fdeTerminal = Object.freeze({
    write: base64 => new Promise(resolve => terminal.write(Uint8Array.from(atob(base64), c => c.charCodeAt(0)), resolve)),
    paste: value => { terminal.paste(value); terminal.focus(); },
    selection: () => terminal.getSelection(),
    focus: () => terminal.focus(),
    // Read by the opt-in synthetic host smoke test, never sent to any server.
    inspect: () => ({columns: terminal.cols, rows: terminal.rows, text: Array.from({length: terminal.buffer.active.length}, (_, n) => terminal.buffer.active.getLine(n)?.translateToString(true) || '').join('\n')})
  });
  fitVisible(); terminal.focus(); post({kind: 'ready'});
})();
