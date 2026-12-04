import { useLayoutEffect, type RefObject } from 'react';
import { fitTextarea } from './compat';

/**
 * 受控输入框在代码里改了内容（发送后清空、恢复草稿）时没有 input 事件，用这个补一次高度。
 * 支持 field-sizing 的浏览器上什么也不做。
 */
export function useAutosize(ref: RefObject<HTMLTextAreaElement | null>, value: string) {
  useLayoutEffect(() => { fitTextarea(ref.current); }, [ref, value]);
}
