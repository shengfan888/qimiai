import { useEffect, useState } from 'react';
import { Settings } from 'lucide-react';
import { readTheme, saveTheme, switchShell, type ThemeChoice } from '../../appearance';
import { usePlatform } from '../../platform/context';
import { defineFeature } from '../../registry';
import { Page } from '../../shared/Page';

const THEMES: { value: ThemeChoice; label: string }[] = [
  { value: 'system', label: '跟随系统' },
  { value: 'light', label: '浅色' },
  { value: 'dark', label: '深色' },
];

/** 设置。F0 只有"界面"一节；通用、快捷键、录制、CLI 与模型、角色、账号与同步在 F6 搬过来。 */
function SettingsView() {
  const { preferences } = usePlatform();
  const [theme, setTheme] = useState<ThemeChoice>();
  const [leaving, setLeaving] = useState(false);
  const [error, setError] = useState<string>();
  useEffect(() => { void readTheme(preferences).then(setTheme); }, [preferences]);

  const leave = () => {
    setLeaving(true);
    setError(undefined);
    switchShell('legacy', preferences).catch((reason: unknown) => {
      setLeaving(false);
      setError(reason instanceof Error && reason.message ? reason.message : '没有保存成功，请重试。');
    });
  };
  const choose = (value: ThemeChoice) => {
    setTheme(value);
    // 明暗立即生效；保存失败只影响下次打开时的明暗，不打断操作
    void saveTheme(value, preferences).catch(() => undefined);
  };

  return (
    <Page title="设置">
      <section className="block">
        <div className="block-head"><h2 className="h4">界面</h2></div>
        <div className="list">
          <label className="list-row">
            <div className="grow">
              <div className="list-title">使用新界面</div>
              <div className="list-desc">新界面还在分步搭建，目前只有窗口骨架。关掉后整页重新载入，回到旧界面。</div>
              {error && <p className="field-error" role="alert">{error}</p>}
            </div>
            <input className="switch" type="checkbox" role="switch" checked={!leaving} disabled={leaving} onChange={leave} />
          </label>
          <div className="list-row">
            <div className="grow">
              <div className="list-title">明暗</div>
              <div className="list-desc">跟随系统时，系统切到深色，这里也跟着变。</div>
            </div>
            <div className="seg" role="radiogroup" aria-label="明暗">
              {THEMES.map((option) => (
                <label className="seg-item" key={option.value}>
                  <input
                    type="radio"
                    name="theme"
                    value={option.value}
                    checked={theme === option.value}
                    onChange={() => choose(option.value)}
                  />
                  {option.label}
                </label>
              ))}
            </div>
          </div>
        </div>
      </section>
      <p className="hint">其余设置（通用、快捷键、录制、CLI 与模型、角色、账号与同步）在 F6 搬过来，现在仍在旧界面的设置里。</p>
    </Page>
  );
}

export const settings = defineFeature({
  id: 'settings',
  nav: { label: '设置', icon: Settings, path: '/settings', order: 90, placement: 'foot' },
  routes: [
    { path: '/settings', view: SettingsView },
    { path: '/settings/:section', view: SettingsView },
  ],
});
