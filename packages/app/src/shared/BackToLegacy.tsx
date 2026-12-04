import { useState } from 'react';
import { Undo2 } from 'lucide-react';
import { switchShell } from '../appearance';
import { usePlatform } from '../platform/context';

/** 过渡期的出口：回到旧界面（整页重新载入）。保存失败就留在这里并说明原因。 */
export function BackToLegacy({ primary = false }: { primary?: boolean }) {
  const { preferences } = usePlatform();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();
  const back = () => {
    setBusy(true);
    setError(undefined);
    switchShell('legacy', preferences).catch((reason: unknown) => {
      setBusy(false);
      setError(reason instanceof Error && reason.message ? reason.message : '没有保存成功，请重试。');
    });
  };
  return (
    <>
      <button className={primary ? 'btn btn-primary' : 'btn'} type="button" onClick={back} disabled={busy}>
        <Undo2 className="i" />
        回到旧界面
      </button>
      {error && <p className="field-error" role="alert">{error}</p>}
    </>
  );
}
