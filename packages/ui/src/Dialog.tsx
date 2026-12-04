import { useEffect, useId, useRef, type ReactNode } from "react";
import { X } from "lucide-react";

/** 只给不可撤销的操作和必须先填的表单用；能撤销的操作直接做，给"撤销"。 */
export function Dialog({
  title,
  children,
  onClose,
  wide = false,
}: {
  title: string;
  children: ReactNode;
  onClose: () => void;
  wide?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const id = useId();
  useEffect(() => {
    const dialog = ref.current;
    dialog?.showModal();
    return () => dialog?.close();
  }, []);
  return (
    <dialog
      className="dialog"
      data-wide={wide}
      ref={ref}
      aria-labelledby={id}
      onCancel={(event) => { event.preventDefault(); onClose(); }}
    >
      <div className="dialog-head row">
        <h2 className="dialog-title grow" id={id}>
          {title}
        </h2>
        <button
          className="btn btn-ghost btn-icon"
          onClick={onClose}
          aria-label="关闭"
        >
          <X className="i" />
        </button>
      </div>
      <div className="dialog-body">{children}</div>
      <div className="dialog-foot" />
    </dialog>
  );
}
