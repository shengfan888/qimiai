/**
 * 过渡期给旧界面用：设置页里的"使用新界面"开关。旧界面没有平台上下文，直接用默认的偏好存储。
 * F6 删掉旧界面时一起删掉这个文件夹。
 */
import { useState } from 'react';
import { switchShell } from '../appearance';

const DESCRIPTION = '新的设计正在分步搭建，目前只有窗口骨架。打开后整页重新载入；在新界面的设置里随时可以切回来。';

function useTurnOn() {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();
  const turnOn = () => {
    setBusy(true);
    setError(undefined);
    switchShell('atelier').catch((reason: unknown) => {
      setBusy(false);
      setError(reason instanceof Error && reason.message ? reason.message : '没有保存成功，请重试。');
    });
  };
  return { busy, error, turnOn };
}

function Toggle({ busy, error, turnOn }: ReturnType<typeof useTurnOn>) {
  return (
    <>
      <label className="option">
        <input className="switch" type="checkbox" role="switch" checked={busy} disabled={busy} onChange={turnOn} />
        使用新界面
      </label>
      {error && <p className="field-error" role="alert">{error}</p>}
    </>
  );
}

/** Web 旧设置页：和其他分区一样的 form-section。 */
export function ShellSwitchSection() {
  const state = useTurnOn();
  return (
    <section className="form-section">
      <div>
        <h2 className="form-section-title">新界面</h2>
        <p className="form-section-desc">{DESCRIPTION}</p>
      </div>
      <div className="stack">
        <Toggle {...state} />
      </div>
    </section>
  );
}

/** Mac 旧设置页：和旁边两张卡片同一种样子。 */
export function ShellSwitchCard() {
  const state = useTurnOn();
  return (
    <div className="lively-card tint-violet stack">
      <strong>新界面</strong>
      <p className="hint">{DESCRIPTION}</p>
      <Toggle {...state} />
    </div>
  );
}
