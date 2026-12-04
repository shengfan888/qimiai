import { useEffect, useState } from 'react';
import { Monitor, Moon, Settings, Sun, Undo2 } from 'lucide-react';
import { Menu, MenuItem, MenuLabel, MenuSeparator } from '../../../ui/src';
import { navigate, useRuntime } from '../../../workbench/src/runtime';
import { readTheme, saveTheme, switchShell, type ThemeChoice } from '../appearance';
import { usePlatform } from '../platform/context';

/** 标题栏右侧：账号、明暗、设置、回到旧界面。菜单贴着头像弹出。 */
export function AccountMenu({ onError }: { onError: (message: string) => void }) {
  const { actor } = useRuntime();
  const { preferences } = usePlatform();
  const [theme, setTheme] = useState<ThemeChoice>('system');
  useEffect(() => { void readTheme(preferences).then(setTheme); }, [preferences]);

  const choose = (value: ThemeChoice) => {
    setTheme(value);
    void saveTheme(value, preferences).catch(() => undefined); // 立即生效；没存上只影响下次打开
  };
  const back = () => switchShell('legacy', preferences).catch((reason: unknown) => {
    onError(reason instanceof Error && reason.message ? reason.message : '没有切回旧界面，请重试。');
  });

  return (
    <Menu
      label={`${actor.display_name}：账号和外观`}
      className="btn btn-ghost btn-icon btn-sm"
      trigger={<span className="avatar avatar-sm" data-id="1">{actor.display_name?.slice(0, 1) || '我'}</span>}
    >
      {(close) => (
        <>
          <MenuLabel>{actor.display_name}</MenuLabel>
          <MenuSeparator />
          <MenuLabel>明暗</MenuLabel>
          <MenuItem icon={<Monitor className="i" />} checked={theme === 'system'} onSelect={() => choose('system')}>跟随系统</MenuItem>
          <MenuItem icon={<Sun className="i" />} checked={theme === 'light'} onSelect={() => choose('light')}>浅色</MenuItem>
          <MenuItem icon={<Moon className="i" />} checked={theme === 'dark'} onSelect={() => choose('dark')}>深色</MenuItem>
          <MenuSeparator />
          <MenuItem icon={<Settings className="i" />} onSelect={() => { close(); navigate('/settings'); }}>设置</MenuItem>
          <MenuItem icon={<Undo2 className="i" />} onSelect={() => { close(); void back(); }}>回到旧界面</MenuItem>
        </>
      )}
    </Menu>
  );
}
