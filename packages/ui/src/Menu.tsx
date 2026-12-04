import { useEffect, useId, useRef, type KeyboardEvent, type ReactNode } from 'react';
import { Check } from 'lucide-react';

/**
 * 菜单：按钮用 popovertarget 打开原生 popover，贴着按钮弹出（ui.css 的 position-area；Safari 18 由 compat.ts 回退）。
 * 点外面、按 Esc 自动关；上下键在项之间移动，打开时焦点落在第一项。
 */
export function Menu({
  trigger,
  label,
  className = 'btn btn-ghost btn-sm',
  children,
}: {
  trigger: ReactNode;
  /** 按钮只有图标时必填 */
  label?: string;
  className?: string;
  children: (close: () => void) => ReactNode;
}) {
  const id = useId();
  const menu = useRef<HTMLDivElement>(null);
  const close = () => menu.current?.hidePopover();

  useEffect(() => {
    const element = menu.current;
    if (!element) return;
    const toggled = (event: Event) => {
      if ((event as ToggleEvent).newState === 'open') element.querySelector<HTMLElement>('.menu-item:not(:disabled)')?.focus();
    };
    element.addEventListener('toggle', toggled);
    return () => element.removeEventListener('toggle', toggled);
  }, []);

  const move = (event: KeyboardEvent<HTMLDivElement>) => {
    const items = [...event.currentTarget.querySelectorAll<HTMLElement>('.menu-item:not(:disabled)')];
    const index = items.indexOf(document.activeElement as HTMLElement);
    const next = { ArrowDown: index + 1, ArrowUp: index - 1, Home: 0, End: items.length - 1 }[event.key];
    if (next === undefined || !items.length) return;
    event.preventDefault();
    items[(next + items.length) % items.length].focus();
  };

  return (
    <>
      <button className={className} type="button" popoverTarget={id} aria-label={label} aria-haspopup="menu">
        {trigger}
      </button>
      <div className="menu" popover="auto" id={id} ref={menu} role="menu" onKeyDown={move}>
        {children(close)}
      </div>
    </>
  );
}

export function MenuItem({
  icon,
  children,
  hint,
  checked,
  onSelect,
}: {
  icon?: ReactNode;
  children: ReactNode;
  /** 右侧的快捷键或补充说明 */
  hint?: ReactNode;
  /** 单选项：传 true/false；普通动作不传 */
  checked?: boolean;
  onSelect: () => void;
}) {
  return (
    <button
      className="menu-item"
      type="button"
      role={checked === undefined ? 'menuitem' : 'menuitemradio'}
      aria-checked={checked}
      onClick={onSelect}
    >
      {icon}
      <span className="grow">{children}</span>
      {hint}
      {checked && <Check className="i" aria-hidden="true" />}
    </button>
  );
}

export const MenuLabel = ({ children }: { children: ReactNode }) => <div className="menu-label">{children}</div>;
export const MenuSeparator = () => <div className="menu-sep" role="separator" />;
