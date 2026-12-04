import type { LucideIcon } from 'lucide-react';
import { Empty } from '../../../../ui/src';
import { defineFeature, type FeatureModule } from '../../registry';
import { BackToLegacy } from '../../shared/BackToLegacy';
import { Page } from '../../shared/Page';

/**
 * 还没搬过来的主入口：侧栏里先占位，页面说明哪一步搬过来、现在去哪里用。
 * 真正的功能模块落地时，在 features/index.ts 里把这一行换成它。
 */
export function upcoming({ id, label, icon, path, order, phase }: {
  id: string;
  label: string;
  icon: LucideIcon;
  path: string;
  order: number;
  phase: string;
}): FeatureModule {
  const View = () => (
    <Page title={label}>
      <Empty
        title={`${label}还没搬到新界面`}
        detail={`${label}在 ${phase} 搬过来。在那之前，旧界面里的${label}照常可用。`}
        action={<BackToLegacy />}
      />
    </Page>
  );
  return defineFeature({ id, nav: { label, icon, path, order }, routes: [{ path, view: View }] });
}
