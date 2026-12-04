/**
 * 兼容底线：Mac 内嵌页按 macOS 15 的 WKWebView（Safari 18）做。Safari 18 缺两样，这里补上：
 *
 * 1. 锚点定位（position-area、anchor()）：没有它，菜单和浮层会落到窗口左上角。
 *    回退：记住是哪个按钮打开的浮层，打开时按按钮的位置算坐标，放不下就上下翻、左右翻，
 *    和 ui.css 的 `position-area: block-end span-inline-end; position-try-fallbacks: flip-block, flip-inline` 一致。
 * 2. field-sizing: content：没有它，输入框不会按内容长高。回退：输入时按内容高度设高度。
 *
 * 只在浏览器不支持时启用；启用后给 <html> 加 data-no-anchor / data-no-field-sizing，
 * 对应的样式写在 app.css 第 10 节。脚本只给坐标和高度（CSS 变量），样式仍在 CSS 里。
 *
 * 在 Chrome 里检查回退：localStorage.setItem('fde.debug.compat', 'safari18') 后刷新。
 */

const GAP = 6; // 浮层和按钮的间距，与 ui.css 的 margin-block: 6px 一致
const EDGE = 8; // 浮层离窗口边缘至少留这么多
const POPOVER = '[popover]:is(.menu, .popover)';
export const AUTOSIZE = '.textarea, .composer textarea, .float-panel textarea';

export const supportsAnchor = () => typeof CSS !== 'undefined' && CSS.supports('anchor-name: --a');
export const supportsFieldSizing = () => typeof CSS !== 'undefined' && CSS.supports('field-sizing: content');

let anchorFallback = false;
let autosizeFallback = false;
const anchors = new WeakMap<HTMLElement, Element>();
const open = new Set<HTMLElement>();

/** 用脚本打开的浮层（showPopover）要先说明贴着谁；用 popovertarget 打开的会自动记住。 */
export function setPopoverAnchor(popover: HTMLElement, anchor: Element) {
  anchors.set(popover, anchor);
}

function place(popover: HTMLElement) {
  const anchor = anchors.get(popover);
  if (!anchor?.isConnected || !popover.matches(':popover-open')) return;
  const a = anchor.getBoundingClientRect();
  const width = popover.offsetWidth, height = popover.offsetHeight; // 不受打开动画的缩放影响
  const vw = document.documentElement.clientWidth, vh = document.documentElement.clientHeight;
  let top = a.bottom + GAP, side = 'bottom';
  if (top + height > vh - EDGE && a.top - GAP - height >= EDGE) { top = a.top - GAP - height; side = 'top'; }
  let left = a.left, align = 'start';
  if (left + width > vw - EDGE && a.right - width >= EDGE) { left = a.right - width; align = 'end'; }
  left = Math.max(EDGE, Math.min(left, vw - EDGE - width));
  top = Math.max(EDGE, top);
  popover.style.setProperty('--pop-top', `${Math.round(top)}px`);
  popover.style.setProperty('--pop-left', `${Math.round(left)}px`);
  popover.dataset.popSide = side;
  popover.dataset.popAlign = align;
}

let frame = 0;
function placeOpen() {
  if (frame) return;
  frame = requestAnimationFrame(() => { frame = 0; open.forEach(place); });
}

function installAnchorFallback() {
  document.addEventListener('click', (event) => {
    const invoker = (event.target as Element | null)?.closest?.('[popovertarget]');
    const target = invoker && document.getElementById(invoker.getAttribute('popovertarget') || '');
    if (target) anchors.set(target, invoker);
  }, true);
  // beforetoggle 和 toggle 都不冒泡，在捕获阶段统一接
  document.addEventListener('beforetoggle', (event) => {
    const popover = event.target as HTMLElement;
    if (!(popover instanceof HTMLElement) || !popover.matches(POPOVER)) return;
    if ((event as ToggleEvent).newState !== 'open') { open.delete(popover); return; }
    open.add(popover);
    requestAnimationFrame(() => place(popover)); // 下一帧画出来之前，按真实尺寸放好
  }, true);
  window.addEventListener('resize', placeOpen);
  document.addEventListener('scroll', placeOpen, { capture: true, passive: true });
}

/** 按内容设高度。支持 field-sizing 的浏览器上什么也不做。 */
export function fitTextarea(element: HTMLTextAreaElement | null) {
  if (!autosizeFallback || !element?.isConnected) return;
  element.style.setProperty('--autosize-h', 'auto');
  const style = getComputedStyle(element);
  const outside = style.boxSizing === 'border-box'
    ? parseFloat(style.borderTopWidth) + parseFloat(style.borderBottomWidth)
    : -(parseFloat(style.paddingTop) + parseFloat(style.paddingBottom));
  element.style.setProperty('--autosize-h', `${element.scrollHeight + outside}px`);
}

function installAutosize() {
  document.addEventListener('input', (event) => {
    const target = event.target;
    if (target instanceof HTMLTextAreaElement && target.matches(AUTOSIZE)) fitTextarea(target);
  }, true);
  window.addEventListener('resize', () => {
    document.querySelectorAll<HTMLTextAreaElement>('textarea').forEach((element) => {
      if (element.matches(AUTOSIZE)) fitTextarea(element);
    });
  });
}

function forced() {
  try { return localStorage.getItem('fde.debug.compat') === 'safari18'; } catch { return false; }
}

/** 新界面挂载前调用一次。 */
export function installCompat() {
  if (typeof document === 'undefined' || document.documentElement.dataset.compat === 'ready') return;
  const root = document.documentElement;
  root.dataset.compat = 'ready';
  const force = forced();
  if (force || !supportsAnchor()) { anchorFallback = true; root.toggleAttribute('data-no-anchor', true); installAnchorFallback(); }
  if (force || !supportsFieldSizing()) { autosizeFallback = true; root.toggleAttribute('data-no-field-sizing', true); installAutosize(); }
}

export const compatState = () => ({ anchorFallback, autosizeFallback });
