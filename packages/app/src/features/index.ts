/**
 * 新界面的全部功能模块。加一个功能 = 在 features/<名字>/ 写一个 FeatureModule，再在这里加一行。
 * 顺序不重要：侧栏入口按 nav.order 排。
 */
import { FolderKanban, Layers, Rss } from 'lucide-react';
import type { FeatureModule } from '../registry';
import { home } from './home';
import { settings } from './settings';
import { upcoming } from './upcoming';

export const features: FeatureModule[] = [
  home,
  upcoming({ id: 'materials', label: '资料', icon: Layers, path: '/materials', order: 20, phase: 'F4' }),
  upcoming({ id: 'radar', label: '雷达', icon: Rss, path: '/radar', order: 30, phase: 'F4' }),
  upcoming({ id: 'projects', label: '项目', icon: FolderKanban, path: '/projects', order: 40, phase: 'F5' }),
  settings,
];
