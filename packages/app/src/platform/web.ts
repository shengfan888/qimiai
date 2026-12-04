import { preferences } from './preferences';
import type { Platform } from './types';

/** Web 只用 HTTP：没有采集、本机会话和原生投递；这些入口在 Web 上只读或隐藏。 */
export const webPlatform: Platform = {
  kind: 'web',
  capabilities: new Set(),
  preferences,
};
